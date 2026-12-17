"""Tools ассистента: list_vehicles, get_vehicle_summary (телеметрия) и check_vehicle (правила и аналитика).

Все числа считает код: модель получает готовые агрегаты по параметрам, а не ряды по точкам, поэтому размер ответа
зависит от числа параметров, но не от длины периода. «Нет данных» и «0» различаются явно: агрегаты считаются только
по интервалам с данными, доля таких интервалов — в `coverage`; параметры без единого значения — в `noDataParameters`,
параметры, весь период равные 0, — отдельно в `allZeroParameters` (машина стояла или датчик не подключён).
"""

from datetime import datetime, timedelta, timezone
from typing import Any

from ..config import Settings
from ..memory.resolver import VehicleResolver, vehicle_label as _vehicle_label
from ..rules.check import AnomalyCheckService, CheckResult
from ..telemetry.mapper import BuildResult
from ..telemetry.service import TelemetryService
from .tools import Tool, ToolContext

_TIME = "%Y-%m-%dT%H:%M"


def _parse_time(value: Any, name: str) -> datetime | None:
    if value is None or value == "":
        return None
    try:
        dt = datetime.fromisoformat(str(value))
    except ValueError:
        raise ValueError(f"{name}: ожидается время вида 2026-09-16T08:00") from None
    if dt.tzinfo is not None:
        raise ValueError(f"{name}: время указывается без часового пояса, как местное время пользователя")
    return dt


def local_now(ctx: ToolContext) -> datetime:
    """Текущее местное время пользователя без пояса, с точностью до минуты."""
    now = datetime.now(timezone.utc) + timedelta(minutes=ctx.utc_offset_minutes)
    return now.replace(tzinfo=None, second=0, microsecond=0)


def period_args(args: dict[str, Any], ctx: ToolContext) -> tuple[datetime, datetime]:
    """Период из аргументов from/to (местное время); по умолчанию — последние 24 часа."""
    to = _parse_time(args.get("to"), "to") or local_now(ctx)
    from_ = _parse_time(args.get("from"), "from") or to - timedelta(hours=24)
    return from_, to


async def find_vehicle_id(service: TelemetryService, ctx: ToolContext, vehicle_id: str) -> str:
    """Совместимая точка входа старого поиска без персональной памяти."""
    return await VehicleResolver(service).resolve(ctx, vehicle_id)


def _round(x: float) -> float:
    return round(x, 1)


def summarize(result: BuildResult) -> dict[str, Any]:
    """Сводка VehicleTelemetry для модели: агрегаты по каждому параметру за период."""
    t = result.telemetry
    intervals = 0
    parameters = []
    for table in t.tables.values():
        intervals = len(table.timestamps)
        for column in table.columns:
            points = [(ts, v) for ts, v in zip(table.timestamps, column.values) if v is not None]
            values = [v for _, v in points]
            p = column.parameter
            last_time, last = points[-1]
            parameters.append({
                "name": p.name,
                "caption": p.caption,
                "unit": p.unit,
                "category": p.category.value,
                "min": _round(min(values)),
                "max": _round(max(values)),
                "mean": _round(sum(values) / len(values)),
                "last": last,
                "lastTime": last_time.strftime(_TIME),
                "coverage": round(len(values) / len(table.timestamps), 2),
            })
    summary: dict[str, Any] = {
        "vehicle": {
            "id": t.vehicle.id,
            "name": t.vehicle.name,
            "plate": t.vehicle.plate,
            "label": _vehicle_label(t.vehicle),
            "group": t.vehicle.group,
        },
        "period": {
            "from": t.from_.strftime(_TIME),
            "to": t.to.strftime(_TIME),
            "bucketMinutes": int(result.bucket.total_seconds() // 60),
            "intervals": intervals,
        },
        "parameters": parameters,
        "noDataParameters": [p.caption for p in result.empty],
        "allZeroParameters": [p.caption for p in result.zero],
    }
    if not parameters:
        summary["message"] = "За период нет данных ни по одному параметру"
    return summary


def _kind(anomaly_id: str) -> str:
    """Тип из id `<источник>|<тип>|…` (как Anomaly.kind в приложении); id аналитики без «|» — пустой тип."""
    parts = anomaly_id.split("|")
    return parts[1] if len(parts) > 1 else ""


def check_summary(result: CheckResult, max_anomalies: int) -> dict[str, Any]:
    """Итог проверки для модели: один из трёх исходов и явное поле о доступности аналитики."""
    r = result.response
    t = result.telemetry.telemetry
    analytics = {
        name: {"status": s.status, "detail": s.detail, "anomaliesFound": s.anomalies_found,
               "modelVersion": s.model_version}
        for name, s in (("predictive", r.analytics.predictive), ("antifraud", r.analytics.antifraud))
    }
    available = r.models_ready
    if r.anomalies:
        outcome = "anomalies_found"
    elif available:
        outcome = "no_anomalies"
    else:
        outcome = "analytics_unavailable"
    summary: dict[str, Any] = {
        "vehicle": {
            "id": t.vehicle.id,
            "name": t.vehicle.name,
            "plate": t.vehicle.plate,
            "label": _vehicle_label(t.vehicle),
            "group": t.vehicle.group,
        },
        "period": {"from": t.from_.strftime(_TIME), "to": t.to.strftime(_TIME)},
        "outcome": outcome,
        "total": len(r.anomalies),
        "rulesAnomalies": r.rules_anomalies,
        "anomalies": [
            {"type": _kind(a.id), "title": a.title, "severity": a.severity.value, "eventTime": a.event_time,
             "parameter": a.parameter_caption, "value": a.value, "description": a.description, "source": a.source}
            for a in r.anomalies[:max_anomalies]
        ],
        "truncated": len(r.anomalies) > max_anomalies,
        "predictiveCheckAvailable": available,
        "analytics": analytics,
    }
    if not available:
        reasons = "; ".join(s["detail"] for s in analytics.values() if s["detail"])
        summary["message"] = (
            "Проверка выполнена только по правилам: предиктивная проверка недоступна"
            + (f" ({reasons})" if reasons else "")
            + ". Отсутствие аномалий по правилам не означает, что нарушений нет."
        )
    return summary


def build_fleet_tools(settings: Settings, service: TelemetryService, checks: AnomalyCheckService,
                      resolver: VehicleResolver | None = None) -> list[Tool]:
    resolver = resolver or VehicleResolver(service)
    async def list_vehicles(args: dict[str, Any], ctx: ToolContext) -> dict[str, Any]:
        vehicles = await resolver.vehicles(ctx)
        aliases = await resolver.aliases(ctx, vehicles)
        query = str(args.get("query") or "").strip().lower()
        if query:
            vehicles = [
                v for v in vehicles
                if query in v.name.lower()
                or query in (v.plate or "").lower()
                or query in _vehicle_label(v).lower()
                or query in (v.group or "").lower()
                or any(query in alias.lower() for alias in aliases.get(v.id, []))
            ]
        limit = settings.tool_max_vehicles
        return {
            "total": len(vehicles),
            "vehicles": [
                {"id": v.id, "name": v.name, "plate": v.plate, "label": _vehicle_label(v), "group": v.group,
                 **({"aliases": aliases[v.id]} if v.id in aliases else {})}
                for v in vehicles[:limit]
            ],
            "truncated": len(vehicles) > limit,
        }

    async def vehicle_and_period(args: dict[str, Any], ctx: ToolContext) -> tuple[str, datetime, datetime]:
        vehicle_id = str(args.get("vehicle_id") or "").strip()
        if not vehicle_id:
            raise ValueError("не указан vehicle_id")
        from_, to = period_args(args, ctx)
        return await resolver.resolve(ctx, vehicle_id), from_, to

    async def get_vehicle_summary(args: dict[str, Any], ctx: ToolContext) -> dict[str, Any]:
        vehicle_id, from_, to = await vehicle_and_period(args, ctx)
        result = await service.telemetry(
            ctx.session, ctx.schema_id, vehicle_id, from_, to, ctx.utc_offset_minutes
        )
        return summarize(result)

    async def check_vehicle(args: dict[str, Any], ctx: ToolContext) -> dict[str, Any]:
        vehicle_id, from_, to = await vehicle_and_period(args, ctx)
        result = await checks.check(ctx.session, ctx.schema_id, vehicle_id, from_, to, ctx.utc_offset_minutes)
        return check_summary(result, settings.tool_max_anomalies)

    async def get_vehicle_location(args: dict[str, Any], ctx: ToolContext) -> dict[str, Any]:
        vehicle_id = str(args.get("vehicle_id") or "").strip()
        if not vehicle_id:
            raise ValueError("не указан vehicle_id")
        resolved = await resolver.resolve(ctx, vehicle_id)
        fleet = await service.online_info(
            ctx.session, ctx.schema_id, ctx.utc_offset_minutes, [resolved],
        )
        info = fleet.vehicles[0] if fleet.vehicles else None
        if info is None:
            return {"vehicleId": resolved, "known": False}
        pos = info.position
        return {
            "vehicleId": info.id,
            "name": info.name,
            "known": pos is not None,
            "lat": pos.lat if pos else None,
            "lng": pos.lng if pos else None,
            "at": info.at.isoformat(timespec="minutes") if info.at else None,
            "state": info.state.value if info.state else None,
            "speedKmh": info.speed_kmh,
            "course": info.course,
            "address": info.address,
        }

    max_hours = settings.telemetry_max_period_hours
    period = {
        "from": {"type": "string", "description": "Начало периода, местное время (необязательно)"},
        "to": {"type": "string", "description": "Конец периода, местное время (необязательно)"},
    }
    vehicle_ref = {"type": "string", "description": "ID, точное имя, номер или личное прозвище машины; неоднозначную ссылку уточни"}
    return [
        Tool(
            name="list_vehicles",
            description="Список машин автопарка: id, name, plate (гос. номер), label (имя с номером), группа. "
            "В ответах пользователю называй машины по label или plate. query — подстрока названия, гос. номера или группы.",
            parameters={
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Подстрока названия, гос. номера или группы"},
                },
            },
            handler=list_vehicles,
            log_arguments=False,
        ),
        Tool(
            name="get_vehicle_summary",
            description="Сводка телеметрии машины за период: по каждому параметру (топливо, аккумулятор, двигатель, "
            "движение) минимум, максимум, среднее по интервалам с данными, последнее значение и его время, доля "
            "интервалов с данными (coverage, 0..1), единицы измерения. noDataParameters — параметры, по которым "
            "за период не пришло ни одного значения (это не ноль). allZeroParameters — параметры, весь период "
            "равные 0: показатель действительно нулевой (например, машина стояла, сливов не было) или датчик не "
            "подключён — по этим данным их не различить. Для Power, DIgnition, DIgnitionCAN значения 1/0: среднее — доля "
            "времени во включённом состоянии. Время — местное время пользователя без пояса, формат 2026-09-16T08:00. "
            f"По умолчанию — последние 24 часа; период не длиннее {max_hours} ч.",
            parameters={
                "type": "object",
                "properties": {"vehicle_id": vehicle_ref, **period},
                "required": ["vehicle_id"],
            },
            handler=get_vehicle_summary,
            log_arguments=False,
        ),
        Tool(
            name="get_vehicle_location",
            description="Последнее известное местоположение машины из AutoGRAPH GetOnlineInfo: lat/lng, адрес "
            "(если есть), скорость, состояние PARK/MOVE/FLIGHT, время координат (местное). known=false — координат "
            "нет. Для вопросов «где машина», «на каком адресе», «координаты».",
            parameters={
                "type": "object",
                "properties": {"vehicle_id": vehicle_ref},
                "required": ["vehicle_id"],
            },
            handler=get_vehicle_location,
            log_arguments=False,
        ),
        Tool(
            name="check_vehicle",
            description="Проверка машины на аномалии за период: пороговые правила (слив и резкое падение топлива, "
            "пропадание питания, напряжение, перегрев, давление масла, тормоза) и сервисы аналитики (предиктивная "
            "аналитика и антифрод). outcome: anomalies_found — аномалии найдены (список в anomalies); "
            "no_anomalies — правила и аналитика отработали и ничего не нашли; analytics_unavailable — правила ничего "
            "не нашли, но предиктивная проверка или антифрод недоступны (predictiveCheckAvailable=false, причина в "
            "analytics) — в этом случае нельзя утверждать, что нарушений нет. Время — местное время пользователя, "
            f"по умолчанию последние 24 часа; период не длиннее {max_hours} ч.",
            parameters={
                "type": "object",
                "properties": {"vehicle_id": vehicle_ref, **period},
                "required": ["vehicle_id"],
            },
            handler=check_vehicle,
            log_arguments=False,
        ),
    ]

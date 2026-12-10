from datetime import date, datetime
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query, status

from ..config import Settings, get_settings
from ..limits import Limits
from ..schemas.contract import Vehicle, VehicleTelemetry
from ..schemas.widgets import WidgetStatsResponse
from ..store.repository import AnomalyRepository
from ..telemetry.activity import FleetActivityResponse
from ..telemetry.online import FleetOnlineResponse
from ..telemetry.service import PeriodInvalid, TelemetryService, VehicleNotFound
from .deps import UserSession, get_limits, get_store, get_telemetry_service, require_session
from .errors import UNPROCESSABLE

router = APIRouter(prefix="/v1", tags=["telemetry"])

Service = Annotated[TelemetryService, Depends(get_telemetry_service)]
User = Annotated[UserSession, Depends(require_session)]
Store = Annotated[AnomalyRepository, Depends(get_store)]
Config = Annotated[Settings, Depends(get_settings)]
StandLimits = Annotated[Limits, Depends(get_limits)]


@router.get("/vehicles", response_model=list[Vehicle], response_model_by_alias=True)
async def vehicles(user: User, service: Service) -> list[Vehicle]:
    """Машины выбранной схемы, доступные пользователю (EnumDevices), по имени."""
    return await service.vehicles(user.session, user.schema_id)


@router.get("/telemetry", response_model=VehicleTelemetry, response_model_by_alias=True)
async def telemetry(
    user: User,
    service: Service,
    limits: StandLimits,
    vehicle_id: Annotated[str, Query(alias="vehicleId", min_length=1)],
    from_: Annotated[datetime, Query(alias="from", description="Местное время пользователя без пояса")],
    to: Annotated[datetime, Query(description="Местное время пользователя без пояса")],
    utc_offset_minutes: Annotated[int, Query(alias="utcOffsetMinutes", ge=-14 * 60, le=14 * 60)],
) -> VehicleTelemetry:
    """VehicleTelemetry машины за период: интервалы и свёртка — как в приложении (TripTablesMapper).

    Одновременных запросов — не больше FS_TELEMETRY_CONCURRENCY; очередь полна — 503 + Retry-After.
    """
    try:
        async with limits.telemetry.slot():
            result = await service.telemetry(user.session, user.schema_id, vehicle_id, from_, to, utc_offset_minutes)
    except PeriodInvalid as e:
        raise HTTPException(UNPROCESSABLE, str(e)) from None
    except VehicleNotFound as e:
        raise HTTPException(status.HTTP_404_NOT_FOUND, str(e)) from None
    return result.telemetry


@router.get("/fleet/activity", response_model=FleetActivityResponse, response_model_by_alias=True)
async def fleet_activity(
    user: User,
    service: Service,
    utc_offset_minutes: Annotated[int, Query(alias="utcOffsetMinutes", ge=-14 * 60, le=14 * 60)],
    lookback_hours: Annotated[
        int | None,
        Query(alias="lookbackHours", description="Часов назад; по умолчанию FS_FLEET_ACTIVITY_DEFAULT_LOOKBACK_HOURS"),
    ] = None,
) -> FleetActivityResponse:
    """Активность всего парка за короткое окно — один запрос вместо N×/v1/telemetry.

    Не занимает слоты admission GET /v1/telemetry: внутри — общий предел AutoGRAPH и кэш ответа.
    """
    try:
        return await service.fleet_activity(user.session, user.schema_id, utc_offset_minutes, lookback_hours)
    except PeriodInvalid as e:
        raise HTTPException(UNPROCESSABLE, str(e)) from None


@router.get("/fleet/online", response_model=FleetOnlineResponse, response_model_by_alias=True)
async def fleet_online(
    user: User,
    service: Service,
    utc_offset_minutes: Annotated[int, Query(alias="utcOffsetMinutes", ge=-14 * 60, le=14 * 60)],
    vehicle_ids: Annotated[
        str | None,
        Query(alias="vehicleIds", description="ID машин через запятую; пусто — все доступные пользователю"),
    ] = None,
) -> FleetOnlineResponse:
    """Последнее местоположение ТС (AutoGRAPH GetOnlineInfo): координаты, скорость, адрес, состояние."""
    ids = [p.strip() for p in (vehicle_ids or "").split(",") if p.strip()] or None
    try:
        return await service.online_info(user.session, user.schema_id, utc_offset_minutes, ids)
    except VehicleNotFound as e:
        raise HTTPException(status.HTTP_404_NOT_FOUND, str(e)) from None


@router.get("/widget-stats", response_model=WidgetStatsResponse, response_model_by_alias=True)
async def widget_stats(
    user: User,
    service: Service,
    store: Store,
    settings: Config,
    from_: Annotated[date, Query(alias="from")],
    to: Annotated[date, Query()],
) -> WidgetStatsResponse:
    """Готовые суточные суммы для главной; AutoGRAPH здесь не вызывается.

    Клиент для месяца/квартала и «своего» запрашивает текущее окно + прошлое (для %),
    поэтому потолок шире, чем у живой телеметрии: это чтение из БД, не GetTripTables.
    """
    # Не меньше 400 суток (~2× квартал + запас): иначе месяц/3 месяца на проде с коротким
    # FS_TELEMETRY_MAX_PERIOD_HOURS дают 422 и виджеты показывают нули.
    max_days = max(400, (settings.telemetry_max_period_hours // 24) * 2)
    if to < from_ or (to - from_).days > max_days:
        raise HTTPException(UNPROCESSABLE, f"Период виджетов должен быть от 0 до {max_days} дней")
    visible = {v.id for v in await service.vehicles(user.session, user.schema_id)}
    items = [item for item in await store.widget_stats(user.schema_id, from_.isoformat(), to.isoformat())
             if item.vehicle.id in visible]
    return WidgetStatsResponse(from_=from_, to=to, items=items)

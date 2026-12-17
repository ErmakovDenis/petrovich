"""Чтение и явное изменение только нашего разбора, без записи во внешний API."""

import re

from pydantic import BaseModel, ConfigDict, Field, ValidationError
from typing import Literal

from ..identity.principal import IdentityRejected
from ..autograph.errors import SchemaForbidden, SessionInvalid
from ..store.incidents import IncidentConflict, IncidentNotFound, IncidentReviews
from ..store.repository import now_ms
from .tools import Tool


class ReviewQuery(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    id: str = Field(min_length=1, max_length=512)
    limit: int = Field(default=20, ge=1, le=50)
    offset: int = Field(default=0, ge=0)
    source_version: int | None = Field(default=None, ge=1)
    include_originals: bool = True


class ReviewChange(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    id: str = Field(min_length=1, max_length=512)
    expected_version: int = Field(ge=0)
    stage: Literal["new", "in_progress", "closed"] | None = None
    result: Literal["confirmed", "false_alarm"] | None = None
    reason: str | None = Field(default=None, min_length=1, max_length=500)
    comment: str | None = Field(default=None, min_length=1, max_length=4000)
    action: str | None = Field(default=None, min_length=1, max_length=4000)


def review_intent(message, contextual_id=None):
    """Намерение берётся из последней команды пользователя, не из аргументов LLM."""
    text = message.strip()
    patterns = [
        (r"(?:Возьми|Переведи) (.+?) в работу", {"stage": "in_progress"}),
        (r"Возьми в работу (.+)", {"stage": "in_progress"}),
        (r"Закрой (.+)", {"stage": "closed"}),
        (r"Верни (.+?) в новые", {"stage": "new"}),
        (r"Сними решение (?:по )?(.+)", {"result": None}),
    ]
    reference, patch = None, None
    for pattern, value in patterns:
        match = re.fullmatch(pattern, text, re.IGNORECASE)
        if match:
            reference, patch = match[1], value
            break
    if patch is None:
        match = re.fullmatch(r"Подтверди (.+?)(?:\s*:\s+(.+))?", text, re.IGNORECASE)
        if match:
            reference, patch = match[1], {"result": "confirmed"}
            if match[2]:
                patch["reason"] = match[2]
    if patch is None:
        for pattern, field in [
            (r"Отметь (.+?) ложной тревогой\s*:\s+(.+)", "false_alarm"),
            (r"Добавь комментарий (?:к )?(.+?)\s*:\s+(.+)", "comment"),
            (r"Зафиксируй выполненное (?:по )?(.+?)\s*:\s+(.+)", "action"),
            (r"Укажи причину (?:по )?(.+?)\s*:\s+(.+)", "reason"),
        ]:
            match = re.fullmatch(pattern, text, re.IGNORECASE)
            if match:
                reference = match[1]
                patch = {"result": "false_alarm", "reason": match[2]} if field == "false_alarm" else {field: match[2]}
                break
    if patch is None:
        match = re.fullmatch(r"Обнови инцидент:\s*(.+?)\s+\|\s+(.+)", text, re.IGNORECASE)
        if match:
            reference, patch = match[1], {}
            fields = {"этап": "stage", "результат": "result", "причина": "reason",
                      "комментарий": "comment", "выполнено": "action"}
            for part in re.split(r"\s+\|\s+", match[2]):
                name, separator, value = part.partition("=")
                key = fields.get(name.strip().lower())
                if not separator or key is None or key in patch:
                    return None
                value = value.strip()
                if key == "stage":
                    value = {"новое": "new", "в работе": "in_progress", "закрыто": "closed"}.get(value.lower())
                    if value is None:
                        return None
                elif key == "result":
                    mapping = {"подтверждён": "confirmed", "подтвержден": "confirmed",
                               "ложная тревога": "false_alarm", "без решения": None}
                    if value.lower() not in mapping:
                        return None
                    value = mapping[value.lower()]
                patch[key] = value
    if reference is None or not patch:
        return None
    reference = re.sub(r"^(?:инцидент|событие)\s+", "", reference.strip(), flags=re.IGNORECASE)
    if reference.lower() in ("этот инцидент", "это событие", "его"):
        reference = contextual_id
    if not reference or not reference.startswith("api|"):
        return None
    return reference, patch


def build_incident_review_tools(telemetry, store, resolver):
    reviews = IncidentReviews(store)

    async def get(args, ctx):
        try:
            query = ReviewQuery.model_validate(args)
            visible = {v.id for v in await telemetry.fresh_vehicles(ctx.session, ctx.schema_id)}
            return await reviews.get(ctx.schema_id, query.id, visible, limit=query.limit, offset=query.offset,
                                     source_version=query.source_version, include_originals=query.include_originals)
        except ValidationError:
            return {"status": "invalid_arguments", "message": "Нужны ID инцидента и корректные параметры истории"}
        except IncidentNotFound:
            return {"status": "not_found"}
        except Exception:
            return {"status": "unavailable", "message": "История разбора сейчас недоступна"}

    async def mutate(args, ctx):
        try:
            principal = await resolver.principal(ctx)
            if not ctx.operation_id:
                return {"status": "unauthorized", "message": "Для записи нужен чат с подтверждённой личностью и историей"}
            if ctx.operation_id in ctx.incident_review_conflicts:
                return {"status": "conflict", "message": "После конфликта нужна новая команда пользователя"}
            parsed = ReviewChange.model_validate(args)
            patch = parsed.model_dump(exclude={"id", "expected_version"}, exclude_unset=True)
            intent = review_intent(ctx.user_message, ctx.anomaly_id)
            if intent != (parsed.id, patch):
                return {"status": "confirmation_required", "message":
                        "Нужна явная команда с конкретным событием, например «Возьми в работу ID», "
                        "«Подтверди инцидент ID: причина», «Добавь комментарий к ID: текст»"}
            visible = {v.id for v in await telemetry.fresh_vehicles(ctx.session, ctx.schema_id)}
            await resolver.principal(ctx)
            actor_name = ctx.user_name if ctx.user_name and not ctx.user_name.startswith("__principal__:") else None
            return await reviews.update(ctx.schema_id, parsed.id, visible, patch, parsed.expected_version,
                                        principal.principal_id, actor_name, ctx.operation_id, now_ms())
        except (IdentityRejected, SchemaForbidden, SessionInvalid):
            return {"status": "unauthorized", "message": "Личность не подтверждена; запись не выполнена"}
        except IncidentNotFound:
            return {"status": "not_found"}
        except IncidentConflict:
            ctx.incident_review_conflicts.add(ctx.operation_id)
            return {"status": "conflict", "message": "Разбор уже изменён. Перечитайте его; для записи нужна новая команда пользователя"}
        except (ValidationError, ValueError):
            return {"status": "invalid_arguments", "message": "Недопустимое изменение; для ложной тревоги нужна причина"}
        except Exception:
            # Исключение SQL может содержать личный комментарий или исходный JSON: их не отдаём модели.
            return {"status": "unavailable", "message": "Хранилище разбора недоступно; запись не подтверждена"}

    return [
        Tool("get_incident_review", "Прочитать наш разбор инцидента: этап, результат, причину, версию, "
             "общие комментарии, выполненные действия, журнал с авторами и отдельные исходные факты API. "
             "История постраничная, limit до 50 и offset; перед изменением получи актуальную версию. "
             "originals.versionHistory содержит версии исходных фактов: source_version позволяет прочитать "
             "конкретную старую версию без изменения нашего разбора. Если исходный ответ большой, "
             "include_originals=false оставит только метаданные источника и наш разбор.",
             ReviewQuery.model_json_schema(), get, log_arguments=False),
        Tool("update_incident_review", "Изменить только наш разбор по явной последней команде пользователя. "
             "Не изменяет сервис команды аналитики и исходные факты. stage=new|in_progress|closed отдельно "
             "от result=confirmed|false_alarm|null. Причина решения — reason, новый общий комментарий — comment, "
             "выполненное действие со слов пользователя — action. expected_version возьми из get_incident_review. "
             "Не передавай поля, которых нет в команде. Команды: «Возьми в работу ID», «Закрой ID», "
             "«Верни ID в новые», «Подтверди инцидент ID: причина», «Отметь ID ложной тревогой: причина», "
             "«Сними решение по ID», «Укажи причину по ID: текст», «Добавь комментарий к ID: текст», "
             "«Зафиксируй выполненное по ID: текст». В карточке вместо ID можно «этот инцидент». "
             "Для нескольких полей: «Обнови инцидент: ID | этап=в работе | результат=подтверждён | причина=текст "
             "| комментарий=текст | выполнено=текст». Для result=null — «результат=без решения». "
             "При конфликте не повторяй запись автоматически. Подтверждай успех только по status=saved.",
             ReviewChange.model_json_schema(), mutate, mutates=True, log_arguments=False),
    ]

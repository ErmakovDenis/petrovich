"""P4: персональные разговоры; legacy /v1/chat не меняет протокол хранения."""

import asyncio
import json
from dataclasses import dataclass, field
from typing import Annotated, Callable, Awaitable

from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request, Response

from ..agent.llm import llm_scope
from ..agent.mail_tools import EMAIL
from ..agent.prompt import build_messages
from ..agent.tools import ToolContext
from ..autograph.errors import SchemaForbidden
from ..identity.principal import IdentityRejected, Principal
from ..memory.aliases import ALIASES, alias_intent, memory_reply
from ..memory.conversations import ConversationInterrupted, ConversationRepository, clean_text
from ..memory.preferences import (
    PREFERENCES,
    PreferenceService,
    local_overrides,
    preference_intent,
    preference_reply,
)
from ..memory.turn_journal import TurnJournal
from ..memory.repository import MemoryRepository
from ..schemas.chat import ChatRequest, ChatTurn
from ..schemas.conversations import (
    CreateConversation,
    ConversationView,
    DurableChatRequest,
    DurableChatResponse,
    DurableDraft,
    IncidentCase,
    MessageView,
)
from ..schemas.emails import EmailContacts, EmailResult, EmailRecipientView
from ..mail.service import EmailRefused
from ..mail.inbox import read_inbox
from ..schemas.emails import Inbox
from ..memory.repository import MemoryConflict, MemoryNotFound
from .chat import RESERVE_NOTICE
from .deps import _bearer, _unauthorized, require_bot
from .identity import get_identity, no_cache, require_principal
from .identity_telegram import _private, get_telegram_identity

router = APIRouter(prefix="/v2", tags=["conversations"])


@dataclass(frozen=True)
class Actor:
    principal: Principal
    session: str = field(repr=False)
    channel: str
    check: Callable[[], Awaitable[Principal]]

    @property
    def mail_owner(self):
        return "__principal__:" + self.principal.principal_id


async def actor(
    request: Request,
    response: Response,
    authorization: Annotated[str | None, Header()] = None,
    credential: Annotated[str | None, Header(alias="X-Identity-Credential", max_length=128)] = None,
    schema_id: Annotated[str | None, Header(alias="X-Schema-Id")] = None,
    chat_id: Annotated[str | None, Header(alias="X-Telegram-Chat-Id")] = None,
    user_id: Annotated[str | None, Header(alias="X-Telegram-User-Id")] = None,
    chat_type: Annotated[str | None, Header(alias="X-Telegram-Chat-Type")] = None,
) -> Actor:
    settings = request.app.state.settings
    if not settings.chat_v2_enabled:
        raise HTTPException(503, "Серверная история разговоров выключена")
    identity = get_identity(request, settings)
    no_cache(response)
    if chat_id is not None:
        require_bot(settings, authorization)
        peer = _private(chat_id, user_id, chat_type)
        service = get_telegram_identity(request, identity)
        try:
            bound = await service.authenticate(*peer)
        except IdentityRejected:
            raise _unauthorized("Подтвердите личность Telegram заново") from None
        except SchemaForbidden:
            raise HTTPException(403, "Схема AutoGRAPH недоступна этой учётной записи") from None

        async def check():
            fresh = await service.authenticate(*peer)
            if fresh.principal != bound.principal or fresh.session != bound.session:
                raise IdentityRejected()
            return fresh.principal

        return Actor(bound.principal, bound.session, "telegram", check)
    principal = await require_principal(identity, credential, authorization, schema_id, None)
    session = _bearer(authorization)

    async def check():
        fresh = await identity.authenticate(credential or "", session, principal.tenant_id)
        if fresh != principal:
            raise IdentityRejected()
        return fresh

    return Actor(principal, session, "android", check)


User = Annotated[Actor, Depends(actor)]


def repository(request):
    return ConversationRepository(request.app.state.store)


def translate(error):
    if isinstance(error, MemoryNotFound):
        return HTTPException(404, "Разговор не найден или недоступен")
    if isinstance(error, (IdentityRejected,)):
        return _unauthorized("Подтверждение личности истекло или отозвано — войдите повторно")
    if isinstance(error, (PermissionError, SchemaForbidden)):
        return HTTPException(403, "Права на данные разговора изменились; содержимое недоступно")
    if isinstance(error, (MemoryConflict, ConversationInterrupted)):
        return HTTPException(409, "Разговор уже обрабатывается или его версия изменилась; обновите историю")
    return error


@router.post("/conversations", response_model=ConversationView)
async def create(body: CreateConversation, request: Request, user: User):
    allowed = {"android", "ios"} if user.channel == "android" else {user.channel}
    if body.channel not in allowed:
        raise HTTPException(422, "Канал разговора не соответствует подтверждённому клиенту")
    repo = repository(request)
    cid = await repo.create_conversation(user.principal, body.channel)
    return ConversationView.model_validate(await repo.metadata(user.principal, cid))


@router.get("/conversations")
async def conversations(
    request: Request,
    user: User,
    limit: Annotated[int, Query(ge=1, le=100)] = 50,
    offset: Annotated[int, Query(ge=0)] = 0,
):
    rows = await repository(request).conversations(user.principal, limit=limit, offset=offset)
    return {"conversations": [ConversationView.model_validate(row).model_dump(by_alias=True) for row in rows]}


@router.get("/conversations/{cid}", response_model=ConversationView)
async def conversation(cid: str, request: Request, user: User):
    try:
        return ConversationView.model_validate(await repository(request).metadata(user.principal, cid))
    except (MemoryNotFound, IdentityRejected) as error:
        raise translate(error) from None


@router.get("/conversations/{cid}/messages")
async def messages(
    cid: str,
    request: Request,
    user: User,
    limit: Annotated[int, Query(ge=1, le=100)] = 50,
    offset: Annotated[int, Query(ge=0)] = 0,
):
    try:
        visible = {
            v.id
            for v in await request.app.state.telemetry_service.fresh_vehicles(
                user.session, user.principal.tenant_id
            )
        }
        rows = await repository(request).page(user.principal, cid, visible, limit, offset)
        for row in rows:
            row["drafts"], row["unavailable_draft_ids"] = await drafts(request, user, row.pop("draft_ids"))
            if row["drafts"] or row["unavailable_draft_ids"]:
                row["content"] = draft_status(row["drafts"], row["unavailable_draft_ids"], row["content"])
        await user.check()
        return {"messages": [MessageView.model_validate(row).model_dump(by_alias=True) for row in rows]}
    except (MemoryNotFound, IdentityRejected, SchemaForbidden) as error:
        raise translate(error) from None


@router.delete("/conversations/{cid}", status_code=204)
async def delete(cid: str, request: Request, user: User):
    try:
        await repository(request).delete_conversation(user.principal, cid)
    except (MemoryNotFound, IdentityRejected) as error:
        raise translate(error) from None


async def drafts(request, user, identifiers):
    service = request.app.state.emails
    result, unavailable = [], []
    for identifier in identifiers:
        try:
            if service is None:
                raise EmailRefused(503, "Письма не настроены")
            draft = await service._owned(identifier, user.principal.tenant_id, user.mail_owner)
            result.append(
                DurableDraft(
                    id=draft.id,
                    recipients=[
                        EmailRecipientView(id=r.id, name=r.name, role=r.role, email=r.email)
                        for r in draft.recipients
                    ],
                    subject=draft.subject,
                    body=draft.body,
                    expires_at=draft.expires_at,
                    status=(
                        "expired"
                        if draft.status == "draft" and draft.expires_at <= service.clock()
                        else draft.status
                    ),
                    sent_at=draft.sent_at,
                )
            )
        except EmailRefused:
            unavailable.append(identifier)
    return result, unavailable


def draft_status(items, unavailable, original):
    labels = {
        "draft": "ждёт подтверждения",
        "sent": "отправлено",
        "cancelled": "отменено",
        "expired": "срок истёк",
        "sending": "отправка выполняется",
        "failed": "отправка не подтверждена",
    }
    states = list(dict.fromkeys(labels.get(item.status, "статус недоступен") for item in items))
    if unavailable:
        states.append("черновик больше недоступен")
    text = "Письма: " + "; ".join(states) + "."
    if original.endswith(RESERVE_NOTICE):
        text += "\n\n" + RESERVE_NOTICE
    return text


async def answer_view(request, user, repo, turn, response):
    state = turn["state"]
    result = DurableChatResponse(
        conversation_id=turn["conversation_id"],
        client_message_id=turn["client_message_id"],
        user_message_id=turn["user_message_id"],
        assistant_message_id=turn.get("assistant_message_id"),
        version=turn["base_version"] + (1 if state == "completed" else 0),
        state=(
            "completed" if state == "completed" else "interrupted" if state == "interrupted" else "processing"
        ),
    )
    if state == "completed":
        # Не читаем весь разговор ради одного ответа.
        result.reply = await repo.reply(user.principal, turn["id"])
        result.drafts, result.unavailable_draft_ids = await drafts(
            request, user, json.loads(turn["draft_ids_json"])
        )
        if result.drafts or result.unavailable_draft_ids:
            result.reply = draft_status(result.drafts, result.unavailable_draft_ids, result.reply)
    elif state == "interrupted":
        response.status_code = 409
        result.drafts, result.unavailable_draft_ids = await drafts(
            request, user, json.loads(turn["draft_ids_json"])
        )
        result.reply = "Запрос прерван: результат начатого действия неизвестен. Автоматический повтор отключён; проверьте результат перед новым запросом."
    else:
        response.status_code = 202
        response.headers["Retry-After"] = "2"
    await user.check()
    return result


@router.post("/chat", response_model=DurableChatResponse)
async def chat(body: DurableChatRequest, request: Request, response: Response, user: User):
    state = request.app.state
    settings, telemetry = state.settings, state.telemetry_service
    if not settings.llm_configured:
        raise HTTPException(503, "Ассистент на стенде не настроен")
    safe_content = clean_text(body.content)
    if not safe_content.strip() or len(safe_content) > min(
        settings.chat_max_message_chars, settings.chat_history_max_chars
    ):
        raise HTTPException(422, "Пустой вопрос или превышен допустимый размер сообщения")
    repo, turn, acquired = repository(request), None, False
    try:
        with llm_scope(settings.chat_timeout_seconds) as scope:
            async with asyncio.timeout(settings.chat_timeout_seconds):
                visible = {
                    v.id for v in await telemetry.fresh_vehicles(user.session, user.principal.tenant_id)
                }
                channel = user.channel
                if body.conversation_id is not None and channel == "android":
                    # Личность приложения общая для Android и iOS; канал задан при создании разговора.
                    meta = await repo.metadata(user.principal, body.conversation_id)
                    if meta["channel"] in {"android", "ios"}:
                        channel = meta["channel"]
                turn, acquired = await repo.claim(
                    user.principal,
                    body,
                    channel,
                    visible,
                    int((settings.chat_timeout_seconds + 30) * 1000),
                )
                if not acquired:
                    return await answer_view(request, user, repo, turn, response)
                # Идентификатор известен клиенту даже при ошибке генерации.
                response.headers["X-Conversation-Id"] = turn["conversation_id"]
                response.headers["X-Client-Message-Id"] = body.client_message_id
                features = frozenset({ALIASES} if settings.memory_aliases_enabled else set())
                if settings.memory_investigations_enabled:
                    features |= {"memory_investigations"}
                if settings.memory_preferences_enabled:
                    features |= {PREFERENCES}
                if body.allow_email and settings.email_configured:
                    features |= {EMAIL}
                    if state.mail_cases and user.channel == "android":
                        features |= {"mail_cases"}
                calls = await repo.calls(user.principal, turn["id"])
                journal = TurnJournal(repo, user, turn, telemetry)
                ctx = ToolContext(
                    user.session,
                    user.principal.tenant_id,
                    body.utc_offset_minutes,
                    user_name=user.mail_owner,
                    features=features,
                    principal=user.principal,
                    check_principal=user.check,
                    journal=journal,
                    user_message=body.content,
                    operation_id=turn["id"],
                    anomaly_id=body.anomaly_id,
                    read_only_recovery=bool(calls),
                    alias_intent=alias_intent(body.content) if settings.memory_aliases_enabled else None,
                    preference_intent=(
                        preference_intent(body.content) if settings.memory_preferences_enabled else None
                    ),
                )
                existing_drafts, _ = await drafts(request, user, json.loads(turn["draft_ids_json"]))
                ctx.drafts.extend(existing_drafts)
                history, overrides, draft_refs = await repo.context(
                    user.principal,
                    turn["conversation_id"],
                    visible,
                    settings.chat_max_messages - 1,
                    max(1, (settings.chat_history_max_chars - len(safe_content)) // (2 if calls else 1)),
                )
                for message, identifiers in zip(history, draft_refs):
                    if identifiers:
                        items, unavailable = await drafts(request, user, identifiers)
                        message.content = draft_status(items, unavailable, message.content)
                while (
                    history
                    and sum(len(m.content) for m in history) + len(safe_content)
                    > settings.chat_history_max_chars
                ):
                    history.pop(0)
                current = ChatTurn(role="user", content=safe_content)
                chat_request = ChatRequest(
                    messages=[*history, current],
                    utc_offset_minutes=body.utc_offset_minutes,
                    anomaly_id=body.anomaly_id,
                    allow_email=body.allow_email,
                )
                preferences = (
                    await PreferenceService(repo).load(ctx) if settings.memory_preferences_enabled else None
                )
                stored = None
                if body.anomaly_id:
                    record = await state.store.get(user.principal.tenant_id, body.anomaly_id, visible)
                    if record:
                        stored = record.to_api(body.utc_offset_minutes).model_dump(by_alias=True, mode="json")
                if body.email_contacts is not None and state.emails is not None:
                    await state.emails.sync_contacts(
                        user.principal.tenant_id, user.mail_owner, body.email_contacts
                    )
                prompt = build_messages(
                    state.system_prompt,
                    chat_request,
                    stored_anomaly=stored,
                    preferences=preferences,
                    conversation_overrides=overrides if settings.memory_preferences_enabled else None,
                    server_history=True,
                )
                prompt.extend(
                    await journal.resume(
                        ctx,
                        max(
                            0,
                            settings.chat_history_max_chars
                            - len(safe_content)
                            - sum(len(m.content) for m in history),
                        ),
                    )
                )
                key = "conversation:" + user.principal.principal_id + ":" + user.principal.tenant_id
                state.limits.chat_rate.take(key)
                async with state.limits.chat.slot():
                    result = await state.agent.run(prompt, ctx)
                reply = preference_reply(ctx, memory_reply(ctx, result.reply), extraction_enabled=settings.memory_extraction_enabled)
                if ctx.drafts:
                    reply = "Черновики писем подготовлены и ждут отдельного подтверждения пользователя."
                if settings.llm_reserve_degraded and "reserve" in scope.routes:
                    reply += "\n\n" + RESERVE_NOTICE
                reply = clean_text(reply)
                if len(reply) > 32000:
                    raise HTTPException(502, "Ответ модели слишком длинный и не сохранён")
                await user.check()
                fresh = {v.id for v in await telemetry.fresh_vehicles(user.session, user.principal.tenant_id)}
                if not visible.issubset(fresh):
                    raise PermissionError()
                local, _ = local_overrides([current])
                overrides.update(local)
                await repo.complete(
                    user.principal,
                    turn["id"],
                    turn["lease_token"],
                    reply,
                    [d.id for d in ctx.drafts],
                    ctx.alias_results,
                    ctx.preference_results,
                    overrides,
                )
                return await answer_view(
                    request, user, repo, await repo.get_turn(user.principal, turn["id"]), response
                )
    except (
        MemoryNotFound,
        MemoryConflict,
        IdentityRejected,
        PermissionError,
        SchemaForbidden,
        ConversationInterrupted,
    ) as error:
        raise translate(error) from None
    except TimeoutError:
        raise HTTPException(504, "Ответ не завершён; повторите тот же clientMessageId") from None
    finally:
        if acquired and turn is not None:
            # Завершённый/deleted turn или новая аренда не затрагиваются. Отмена не теряет durable состояние.
            try:
                await asyncio.shield(repo.release(user.principal, turn["id"], turn["lease_token"]))
            except (MemoryNotFound, IdentityRejected):
                pass


@router.post("/emails/{identifier}/{action}", response_model=EmailResult)
async def email_action(
    identifier: str, action: str, request: Request, user: User, body: EmailContacts | None = None
):
    if action not in {"confirm", "cancel"}:
        raise HTTPException(404, "Действие не найдено")
    service = request.app.state.emails
    if service is None:
        raise HTTPException(503, "Письма не настроены")
    try:
        if body is not None and body.email_contacts is not None:
            await service.sync_contacts(user.principal.tenant_id, user.mail_owner, body.email_contacts)
        result = await (service.confirm if action == "confirm" else service.cancel)(
            identifier, user.principal.tenant_id, user.mail_owner
        )
        return EmailResult(
            id=result.id, status="sent" if action == "confirm" else "cancelled", sent_at=result.sent_at
        )
    except EmailRefused as error:
        raise HTTPException(error.status, str(error)) from None


@router.get("/me/memory")
async def personal_memory(request: Request, response: Response, user: User,
                          limit: Annotated[int, Query(ge=1, le=100)] = 50,
                          offset: Annotated[int, Query(ge=0)] = 0):
    """Просмотр и экспорт личных записей без передачи служебных полей хранения."""

    no_cache(response)
    repo = MemoryRepository(request.app.state.store)
    aliases = await repo.aliases(user.principal, limit=limit, offset=offset)
    preferences = await repo.preference_records(user.principal)
    from ..memory.investigations import Investigations
    visible = {v.id for v in await request.app.state.telemetry_service.fresh_vehicles(user.session, user.principal.tenant_id)}
    notes = await Investigations(request.app.state.store).all_notes(user.principal, visible, limit, offset)
    await user.check()
    return {
        "notes": [{"id": n["id"], "anomalyId": n["anomaly_id"], "vehicleId": n["vehicle_id"],
                   "note": n["note"], "status": n["status"], "authorId": n["author_id"],
                   "createdAt": n["created_at"], "source": n["source_type"], "sourceMessageId": n["source_message_id"]} for n in notes],
        "hasMore": len(aliases) == limit or len(notes) == limit,
        "extractionAvailable": request.app.state.settings.memory_extraction_enabled,
        "autoExtractEnabled": (await repo.preferences(user.principal)).get("auto_extract_enabled", False),
        "aliases": [{"id": r["id"], "alias": r["alias"], "vehicleId": r["entity_id"]} for r in aliases if r["entity_id"] in visible],
        "preferences": [{"id": r["id"], "key": r["key"], "value": json.loads(r["value_json"])} for r in preferences],
        "limit": limit, "offset": offset,
    }


@router.delete("/me/memory/{kind}/{identifier}", status_code=204)
async def delete_personal_memory(kind: str, identifier: str, request: Request, response: Response, user: User):

    if kind not in {"alias", "preference", "investigation_note"}:
        raise HTTPException(422, "Неизвестный тип памяти")
    await user.check()
    try:
        if kind == 'investigation_note':
            from ..memory.investigations import Investigations
            await Investigations(request.app.state.store).delete(user.principal, identifier)
        else:
            await MemoryRepository(request.app.state.store).delete_item(user.principal, kind, identifier)
    except MemoryNotFound:
        raise HTTPException(404, "Запись памяти не найдена") from None
    no_cache(response)


@router.patch('/me/memory')
async def memory_settings(body: dict, request: Request, user: User):
    if set(body) != {'autoExtractEnabled'} or type(body['autoExtractEnabled']) is not bool:
        raise HTTPException(422, 'Ожидается autoExtractEnabled: true или false')
    if body['autoExtractEnabled'] and not request.app.state.settings.memory_extraction_enabled:
        raise HTTPException(503, 'Предложения памяти на стенде выключены')
    await user.check()
    await MemoryRepository(request.app.state.store).set_preference(
        user.principal, 'auto_extract_enabled', body['autoExtractEnabled'])
    return {'autoExtractEnabled': body['autoExtractEnabled']}


@router.get('/me/memory/candidates')
async def memory_candidates(request: Request, user: User):
    from ..memory.extraction import ExtractionRepository
    if not request.app.state.settings.memory_extraction_enabled:
        raise HTTPException(503, 'Предложения памяти на стенде выключены')
    rows = await ExtractionRepository(request.app.state.store).candidates(user.principal)
    # Список предложений также фильтруется по свежей видимости сущностей.
    visible = {v.id for v in await request.app.state.telemetry_service.fresh_vehicles(user.session, user.principal.tenant_id)}
    result = []
    for row in rows:
        payload = json.loads(row['payload_json'])
        if payload.get('vehicle_id') and payload['vehicle_id'] not in visible:
            continue
        if payload.get('anomaly_id') and not await request.app.state.store.get(user.principal.tenant_id, payload['anomaly_id'], visible):
            continue
        result.append({'id': row['id'], 'kind': row['kind'], 'payload': payload,
                       'evidenceMessageId': row['evidence_message_id'], 'expiresAt': row['expires_at']})
    await user.check()
    return {'candidates': result}


@router.post('/me/memory/candidates/{identifier}/{action}')
async def review_memory(identifier: str, action: str, request: Request, user: User):
    from ..memory.extraction import ExtractionRepository
    from ..memory.resolver import official_matches
    if action not in {'accept', 'reject'}:
        raise HTTPException(404, 'Действие не найдено')
    settings = request.app.state.settings
    if not settings.memory_extraction_enabled:
        raise HTTPException(503, 'Предложения памяти на стенде выключены')

    async def validate(candidate):
        if ((candidate.kind == 'alias' and not settings.memory_aliases_enabled) or
            (candidate.kind == 'preference' and not settings.memory_preferences_enabled) or
            (candidate.kind == 'investigation_note' and not settings.memory_investigations_enabled)):
            raise HTTPException(503, 'Этот тип памяти на стенде выключен')
        if candidate.vehicle_id:
            vehicles = await request.app.state.telemetry_service.fresh_vehicles(user.session, user.principal.tenant_id)
            visible = {v.id for v in vehicles}
            if candidate.vehicle_id not in visible:
                raise HTTPException(404, 'Машина недоступна')
            if candidate.kind == 'alias' and any(v.id != candidate.vehicle_id for v in official_matches(vehicles, candidate.alias)):
                raise HTTPException(409, 'Прозвище совпадает с другой машиной')
            if candidate.anomaly_id:
                record = await request.app.state.store.get(user.principal.tenant_id, candidate.anomaly_id, visible)
                if not record or record.vehicle_id != candidate.vehicle_id:
                    raise HTTPException(404, 'Событие недоступно')
        await user.check()

    await user.check()
    try:
        return await ExtractionRepository(request.app.state.store).review(user.principal, identifier, action == 'accept', validate)
    except (MemoryNotFound, MemoryConflict, IdentityRejected) as error:
        raise translate(error) from None


async def owned_cases(request, user):
    from sqlalchemy import select
    from ..store.db import mail_cases as C

    state = request.app.state
    if not state.mail_cases:
        raise HTTPException(503, "Почта расследований не настроена")
    visible = {v.id for v in await state.telemetry_service.fresh_vehicles(user.session, user.principal.tenant_id)}
    return await state.store.run(lambda conn: conn.execute(select(C).where(
        C.c.schema_id == user.principal.tenant_id, C.c.owner == user.mail_owner,
        C.c.vehicle_id.in_(visible),
    ).order_by(C.c.created_at.desc())).all())


@router.get("/incidents", response_model=list[IncidentCase])
async def incidents(request: Request, response: Response, user: User):
    response.headers["Cache-Control"] = "no-store"
    result = []
    for case in await owned_cases(request, user):
        result.append(IncidentCase(
            id=case.id, anomaly_id=case.anomaly_id, subject=case.subject, stage=case.stage,
            step="done" if case.report else "security" if case.analysis else "analyst",
            report=case.report, letters=json.loads(case.letters), error=case.error,
        ))
    return result


@router.get("/emails/inbox", response_model=Inbox)
async def inbox(request: Request, response: Response, user: User, limit: int = Query(5, ge=0, le=5)):
    """При limit=0 проверяем поступление писем без загрузки содержимого."""
    no_cache(response)
    settings = request.app.state.settings
    if not (settings.inbox_principal_id and settings.inbox_schema_id
            and user.principal.principal_id == settings.inbox_principal_id
            and user.principal.tenant_id == settings.inbox_schema_id
            and settings.imap_host and settings.imap_username and settings.imap_password
            and settings.imap_password.get_secret_value()):
        raise HTTPException(404, "Входящая почта не подключена для этого профиля")
    request.app.state.limits.chat_rate.take("inbox:" + user.principal.principal_id)
    try:
        result = await asyncio.to_thread(read_inbox, settings, limit)
    except Exception:
        raise HTTPException(502, "Не удалось проверить входящую почту") from None
    try:
        await user.check()
    except (IdentityRejected, SchemaForbidden) as error:
        raise translate(error) from None
    return result

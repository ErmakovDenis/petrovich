"""Точка входа: uvicorn --factory fleet_service.main:create_app

Приложение создаётся фабрикой, а не при импорте: импорт модуля в тестах не читает .env и переменные окружения.
Фоновая проверка (background/scheduler.py) идёт в том же процессе — запускайте стенд одним процессом uvicorn.
"""

import asyncio
import logging
from contextlib import asynccontextmanager, suppress
from datetime import timedelta

import httpx
from fastapi import FastAPI
from prometheus_fastapi_instrumentator import Instrumentator

from . import __version__
from .agent.fleet_tools import build_fleet_tools
from .agent.llm import ChatCompletionsClient, LLMClient
from .agent.loop import Agent
from .agent.mail_tools import build_mail_tools
from .agent.memory_tools import build_memory_tools
from .agent.investigation_tools import build_investigation_tools
from .agent.incident_tools import build_incident_review_tools
from .memory.extraction import ExtractionRepository, ExtractionWorker
from .agent.preference_tools import build_preference_tools
from .agent.prompt import load_system_prompt
from .agent.store_tools import build_store_tools
from .agent.tools import ToolRegistry
from .analytics.client import AnalyticsClient
from .api import anomalies as anomalies_api
from .api import background as background_api
from .api import chat, emails as emails_api, health
from .api import status as status_api
from .api import conversations as conversations_api
from .api import identity as identity_api
from .api import identity_telegram as identity_telegram_api
from .api import telegram as telegram_api
from .api import telemetry as telemetry_api
from .api.errors import install_error_handlers
from .autograph.client import AutoGraphClient
from .autograph.session import AutoGraphSessionChecker
from .background.access import AccessRepository
from .background.crypto import SecretBox
from .background.scheduler import BackgroundScanner
from .breaker import CircuitBreaker
from .config import Settings, get_settings
from .identity.repository import IdentityRepository
from .identity.service import IdentityService
from .identity.telegram import TelegramIdentityService
from .limits import AdmissionLimiter, Limits, TokenBuckets, UpstreamLimiter
from .log_masking import configure_logging
from .metrics import Metrics
from .memory.aliases import AliasService
from .memory.repository import MemoryRepository
from .memory.preferences import PreferenceService
from .memory.resolver import VehicleResolver
from .mail.recipients import Recipients
from .mail.sender import SmtpSender
from .mail.cases import MailCases, case_tool
from .mail.service import EmailService
from .petrovich_ai import PetrovichAiClient
from .rules.check import AnomalyCheckService
from .store.db import create_db_engine
from .store.migrate import upgrade
from .store.repository import AnomalyRepository
from .store.scan import ScanService
from .telegram.links import TelegramLinks
from .telegram.notify import TelegramNotifier
from .telegram.reports import TelegramReports
from .telegram.sessions import TelegramSessions
from .telemetry.service import TelemetryService

log = logging.getLogger(__name__)


def build_tools(
    settings: Settings, telemetry: TelemetryService, checks: AnomalyCheckService, store: AnomalyRepository,
    emails: EmailService | None = None,
) -> ToolRegistry:
    """Tools ассистента: чтение телеметрии и инцидентов команды аналитики, личная память,
    черновики писем (только если письма настроены и разрешены в запросе)."""
    registry = ToolRegistry(max_result_chars=settings.tool_max_result_chars)
    memory = MemoryRepository(store) if (settings.memory_aliases_enabled or settings.memory_preferences_enabled) else None
    resolver = VehicleResolver(telemetry, memory if settings.memory_aliases_enabled else None)
    tools = [*build_fleet_tools(settings, telemetry, checks, resolver),
             *build_store_tools(settings, telemetry, store, resolver),
             *build_incident_review_tools(telemetry, store, resolver)]
    if memory is not None and settings.memory_aliases_enabled:
        tools += build_memory_tools(AliasService(memory, resolver), settings.tool_max_vehicles)
    if memory is not None and settings.memory_preferences_enabled:
        tools += build_preference_tools(PreferenceService(memory), extraction_enabled=settings.memory_extraction_enabled)
    if settings.memory_investigations_enabled:
        tools += build_investigation_tools(settings, telemetry, store, resolver)
    if emails is not None:
        tools += build_mail_tools(settings, emails)
        if settings.investigation_mail_configured:
            tools.append(case_tool(settings, emails, store, telemetry))
    for tool in tools:
        registry.register(tool)
    return registry


def build_store(settings: Settings) -> AnomalyRepository:
    """Хранилище: миграции схемы (FS_DB_AUTO_MIGRATE) и репозиторий на канонической сетке проверок."""
    engine = create_db_engine(settings.db_url)
    if settings.db_auto_migrate:
        upgrade(settings.db_url)
    return AnomalyRepository(
        engine,
        bucket=timedelta(minutes=settings.scan_bucket_minutes),
        drop_cooldown=timedelta(minutes=settings.rules.fuel_drop_cooldown_minutes),
        retention=timedelta(days=settings.store_retention_days),
    )


def create_app(
    settings: Settings | None = None,
    http: httpx.AsyncClient | None = None,
    llm: LLMClient | None = None,
    tools: ToolRegistry | None = None,
    background_loop: bool = True,
) -> FastAPI:
    """[http], [llm], [tools] подменяются в тестах подставными серверами и моделью; [background_loop] = False —
    фоновая проверка не запускается по расписанию (тесты вызывают app.state.background.run_once())."""
    settings = settings or get_settings()
    configure_logging(settings.log_level)
    # Промпт и ключ шифрования читаются сразу: ошибка видна при старте, а не на первом запросе.
    system_prompt = load_system_prompt(settings)
    key = settings.access_encryption_key.get_secret_value() if settings.access_encryption_key else ""
    box = SecretBox(key) if key else None
    # Файл получателей писем читается при старте: ошибка в нём видна сразу.
    recipients = Recipients.load(settings.email_recipients_path) if settings.email_configured else None
    # Метрики (metrics.py): свой реестр на приложение; /metrics — при FS_METRICS_ENABLED.
    metrics = Metrics()
    metrics.llm_provider_info.labels(settings.llm_provider).set(1)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        client = http or httpx.AsyncClient()
        app.state.system_prompt = system_prompt
        # Пределы нагрузки на процесс (limits.py): общие для чата, проверок, scan и фоновой проверки.
        autograph_limit = UpstreamLimiter(
            "autograph", settings.autograph_concurrency, settings.autograph_queue_max,
        )
        predictive_limit = UpstreamLimiter(
            "predictive", settings.predictive_concurrency, settings.predictive_queue_max,
        )
        app.state.limits = Limits(
            chat_rate=TokenBuckets(settings.chat_rate_per_minute, settings.chat_burst),
            chat=AdmissionLimiter("chat", settings.effective_chat_concurrency, settings.chat_queue_max),
            telemetry=AdmissionLimiter("telemetry", settings.telemetry_concurrency, settings.telemetry_queue_max),
            scan=AdmissionLimiter("scan", settings.scan_http_concurrency, settings.scan_http_queue_max),
            autograph=autograph_limit,
            predictive=predictive_limit,
        )
        # Circuit breaker'ы на процесс (breaker.py): состояние — в /health и /v1/status.
        breakers = {name: CircuitBreaker(name, settings.breaker_failures, settings.breaker_window_seconds,
                                         settings.breaker_open_seconds)
                    for name in ("llm", "autograph", "predictive")}
        app.state.breakers = breakers
        metrics.watch(breakers, app.state.limits)
        app.state.session_checker = AutoGraphSessionChecker(settings, client, autograph_limit, breakers["autograph"],
                                                            metrics)
        autograph = AutoGraphClient(settings, client, autograph_limit, breakers["autograph"], metrics)
        telemetry = TelemetryService(settings, autograph, metrics=metrics)
        analytics = AnalyticsClient(settings, client, predictive_limit, breakers["predictive"], metrics)
        ai = PetrovichAiClient(settings, client)
        store = build_store(settings)
        checks = AnomalyCheckService(settings, telemetry, analytics, ai, store)
        app.state.identity = IdentityService(IdentityRepository(store), autograph, settings.autograph_base_url)
        app.state.identity_rate = TokenBuckets(rate_per_minute=5, burst=5)
        app.state.telegram_identity = TelegramIdentityService(store, autograph, settings.autograph_base_url, box)
        access = AccessRepository(store, box)
        scans = ScanService(settings, telemetry, checks, store, ai)
        background = BackgroundScanner(settings, telemetry, autograph, scans, store, access, app.state.limits)
        emails = EmailService(settings, recipients, SmtpSender(settings), store) if recipients is not None else None
        app.state.emails = emails
        app.state.autograph_client = autograph
        app.state.telemetry_service = telemetry
        app.state.check_service = checks
        app.state.store = store
        app.state.scan_service = scans
        app.state.access = access
        app.state.background = background
        # Telegram-бот (ml/telegram_bot): подключения чатов и уведомления по доступу фоновой проверки пользователя.
        telegram_links = TelegramLinks(store)
        telegram_sessions = TelegramSessions(access, app.state.session_checker, autograph)
        app.state.telegram_links = telegram_links
        app.state.telegram_sessions = telegram_sessions
        app.state.telegram_reports = TelegramReports(
            settings, store, lambda: breakers["predictive"].state == "closed",
            telemetry=telemetry, sessions=telegram_sessions,
        )
        app.state.telegram_notifier = TelegramNotifier(settings, telegram_links, telegram_sessions, telemetry, store,
                                                       app.state.telegram_reports, client=autograph)
        model = llm or ChatCompletionsClient(settings, client, breakers["llm"], metrics)
        app.state.agent = Agent(
            model,
            tools if tools is not None else build_tools(settings, telemetry, checks, store, emails),
            settings.agent_max_iterations,
        )
        cases_task = None
        app.state.mail_cases = None
        if emails and settings.investigation_mail_configured:
            app.state.mail_cases = MailCases(settings, emails, store, model)
            if background_loop:
                cases_task = asyncio.create_task(app.state.mail_cases.run_forever(), name="mail-cases")
        extraction_task = None
        app.state.memory_worker = ExtractionWorker(ExtractionRepository(store), model)
        if settings.memory_extraction_enabled and background_loop:
            extraction_task = asyncio.create_task(app.state.memory_worker.run_forever(), name="memory-extraction")
        task = None
        if settings.background_configured and background_loop:
            task = asyncio.create_task(background.run_forever(), name="background-scan")
        elif not settings.background_configured:
            log.info("фоновая проверка выключена (FS_BACKGROUND_ENABLED или не задан FS_ACCESS_ENCRYPTION_KEY)")
        try:
            yield
        finally:
            if cases_task is not None:
                cases_task.cancel()
                with suppress(asyncio.CancelledError):
                    await cases_task
            if extraction_task is not None:
                extraction_task.cancel()
                with suppress(asyncio.CancelledError):
                    await extraction_task
            if task is not None:
                task.cancel()
                with suppress(asyncio.CancelledError):
                    await task
            store.dispose()
            if http is None:
                await client.aclose()

    app = FastAPI(title=settings.app_name, version=__version__, lifespan=lifespan)
    app.dependency_overrides[get_settings] = lambda: settings
    app.state.settings = settings
    install_error_handlers(app)
    app.include_router(health.router)
    app.include_router(chat.router)
    app.include_router(conversations_api.router)
    app.include_router(identity_api.router)
    app.include_router(identity_telegram_api.router)
    app.include_router(telemetry_api.router)
    app.include_router(anomalies_api.router)
    app.include_router(background_api.router)
    app.include_router(emails_api.router)
    app.include_router(status_api.router)
    app.include_router(telegram_api.router)
    app.state.metrics = metrics
    if settings.metrics_enabled:
        # HTTP-метрики стенда: неизвестные пути — без рядов (их адрес и метод выбирает клиент, в том числе без токена).
        Instrumentator(
            should_group_status_codes=False, should_ignore_untemplated=True,
            excluded_handlers=["/metrics", "/health"], registry=metrics.registry,
        ).add(metrics.http_response).instrument(app).expose(app, include_in_schema=False)
    return app

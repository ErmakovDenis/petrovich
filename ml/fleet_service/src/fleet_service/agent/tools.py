"""Tools ассистента: регистрация, описание для модели и исполнение.

Ошибки исполнения (неизвестный tool, невалидные аргументы, исключение в обработчике) не прерывают ответ: они
возвращаются модели как `{"error": ...}`, и модель сообщает пользователю, что данных нет.
"""

import json
import logging
import time
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable

from ..identity.principal import Principal
from ..memory.aliases import AliasIntent
from ..memory.preferences import PreferenceIntent
from ..memory.resolver import VehicleAmbiguous, vehicle_label

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class ToolContext:
    """От чьего имени вызывается tool: токен сессии AutoGRAPH, схема и смещение пояса пользователя; логин
    (X-User-Name) и возможности, разрешённые в этом запросе ([features], например «email»). [drafts] — черновики
    писем, подготовленные за этот ответ: стенд возвращает их приложению вместе с текстом."""

    session: str
    schema_id: str
    utc_offset_minutes: int
    user_name: str | None = None
    features: frozenset[str] = frozenset()
    drafts: list[Any] = field(default_factory=list)
    # Только серверная аутентификация; модель и X-User-Name эти поля не заполняют.
    principal: Principal | None = field(default=None, repr=False)
    check_principal: Callable[[], Awaitable[Principal]] | None = field(default=None, repr=False)
    alias_intent: AliasIntent | None = field(default=None, repr=False)
    alias_results: list[dict[str, Any]] = field(default_factory=list, repr=False)
    preference_intent: PreferenceIntent | None = field(default=None, repr=False)
    preference_results: list[dict[str, Any]] = field(default_factory=list, repr=False)
    journal: Any | None = field(default=None, repr=False)
    read_only_recovery: bool = False
    user_message: str = field(default="", repr=False)
    operation_id: str = ""
    anomaly_id: str | None = None
    incident_review_conflicts: set[str] = field(default_factory=set, repr=False)


ToolHandler = Callable[[dict[str, Any], ToolContext], Awaitable[Any]]


@dataclass(frozen=True)
class Tool:
    name: str
    description: str
    # JSON Schema аргументов (type: object).
    parameters: dict[str, Any]
    handler: ToolHandler
    # Возможность, без которой tool модели не предлагается и не исполняется (None — доступен всегда).
    feature: str | None = None
    # false — аргументы не пишутся в лог (в них текст письма).
    log_arguments: bool = True
    # При восстановлении после сбоя новые побочные эффекты запрещены.
    mutates: bool = False


class ToolRegistry:
    def __init__(self, max_result_chars: int | None = None) -> None:
        self._tools: dict[str, Tool] = {}
        # Предохранитель FS_TOOL_MAX_RESULT_CHARS: слишком большой ответ tool не уходит модели целиком.
        self._max_result_chars = max_result_chars

    def register(self, tool: Tool) -> None:
        if tool.name in self._tools:
            raise ValueError(f"tool {tool.name} уже зарегистрирован")
        self._tools[tool.name] = tool

    def __len__(self) -> int:
        return len(self._tools)

    def specs(self, features: frozenset[str] = frozenset(), read_only: bool = False) -> list[dict[str, Any]]:
        """Описание tools в формате OpenAI `tools` — только доступных при [features]."""
        return [
            {"type": "function", "function": {"name": t.name, "description": t.description, "parameters": t.parameters}}
            for t in self._tools.values() if self.allows(t.name, features, read_only)
        ]

    def allows(self, name: str, features: frozenset[str], read_only: bool = False) -> bool:
        tool = self._tools.get(name)
        return tool is not None and (tool.feature is None or tool.feature in features) and not (read_only and tool.mutates)

    def logs_arguments(self, name: str) -> bool:
        tool = self._tools.get(name)
        return tool is not None and tool.log_arguments

    async def execute(self, name: str, raw_arguments: str | None, ctx: ToolContext) -> str:
        """Исполняет tool и возвращает результат JSON-строкой для сообщения role=tool."""
        tool = self._tools.get(name)
        if not self.allows(name, ctx.features, ctx.read_only_recovery):
            return _error(f"неизвестный tool {name}")
        try:
            args = json.loads(raw_arguments or "{}")
        except ValueError:
            return _error("аргументы не в формате JSON")
        if not isinstance(args, dict):
            return _error("аргументы должны быть объектом JSON")
        start = time.monotonic()
        try:
            result = await tool.handler(args, ctx)
        except VehicleAmbiguous as error:
            result = {"status": "confirmation_required", "message": str(error),
                      "vehicles": [{"id": v.id, "label": vehicle_label(v)} for v in error.vehicles]}
        except Exception as e:  # noqa: BLE001 — сбой tool не должен ронять ответ ассистента
            log.warning("tool %s: ошибка за %.0f мс: %s", name, (time.monotonic() - start) * 1000, e)
            return _error(f"{name} не выполнен: {e}")
        text = json.dumps(result, ensure_ascii=False, default=str)
        log.info("tool %s: выполнен за %.0f мс, %d символов", name, (time.monotonic() - start) * 1000, len(text))
        if self._max_result_chars is not None and len(text) > self._max_result_chars:
            log.warning("tool %s: ответ %d символов больше предела %d", name, len(text), self._max_result_chars)
            return _error(f"{name}: ответ слишком большой, уточните запрос")
        return text


def _error(message: str) -> str:
    return json.dumps({"error": message}, ensure_ascii=False)

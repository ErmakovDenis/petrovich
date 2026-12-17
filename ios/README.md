# Петрович (iOS)

Нативный клиент на SwiftUI — порт Android-приложения в общем репозитории.
Состояние по исходникам на 14.12.2026 — в [сводке проекта](../ml/docs/current-status.md).
Ходит в те же AutoGRAPH и стенд `fleet_service`.

## Требования

- macOS + Xcode 15+ (iOS 17 SDK)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

На Linux можно править исходники; локально собрать и запустить — только на Mac.

## Сборка на iPhone без Mac

Локально с Linux поставить приложение на iPhone нельзя. Рабочий путь:

**правки на Linux → push → [Codemagic](https://codemagic.io) (облачный macOS) → TestFlight → iPhone**

1. Нужен **Apple Developer Program** и приложение в App Store Connect (`ru.petrovich.telemetry`).
2. Подключить репо к Codemagic, API key с именем `Petrovich App Store Connect`, подпись App Store.
3. Конфиг: корневой [`codemagic.yaml`](../codemagic.yaml) (workflow `ios-testflight`, ветка `feature/ios-app`).
4. На iPhone: приложение TestFlight → Install после успешного билда.

Подробный чеклист секретов и ASC — в [TESTFLIGHT.md](TESTFLIGHT.md).

Отладка как `adb` с Linux недоступна: смотрите демо/стенд и краши в TestFlight.

## Генерация проекта и запуск

```bash
cd ios
xcodegen generate          # создаёт Petrovich.xcodeproj из project.yml
open Petrovich.xcodeproj
```

В Xcode: схему **Petrovich** → симулятор → Run.

Для установки по кабелю выберите схему **Petrovich Local**, iPhone и свою Team
в **Signing & Capabilities**. Эта схема всегда использует **Debug** и не запрашивает
APNs и подходит для бесплатной Personal Team; локальные уведомления работают.
APNs также отключён в Release, чтобы Xcode мог проверять подпись обеих конфигураций
с Personal Team. Для включения серверных push нужна платная Apple Developer Program,
entitlement `aps-environment` и удаление `DISABLE_APNS` из выбранной конфигурации.

Либо из CLI на Mac:

```bash
xcodegen generate
xcodebuild -scheme Petrovich -destination 'platform=iOS Simulator,name=iPhone 16' build
```

## Конфиг

В `project.yml` / Info.plist:

| Ключ | По умолчанию |
|------|----------------|
| `STAND_URL` | `https://petrovichai.ru` |
| `AUTOGRAPH_BASE_URL` | `https://web.tk-ekat.ru/ServiceJSON/` |

Пароль AutoGRAPH — в Keychain; остальное — UserDefaults.

## API стенда (как Android)

Клиент совместим с `fleet_service` / Android `StandClient`:

| | |
|--|--|
| Auth | `Authorization: Bearer <session>`, `X-Schema-Id`, `X-User-Name` |
| Парк | `GET /v1/vehicles` |
| Аномалии | `GET /v1/anomalies?utcOffsetMinutes=&limit=` |
| Виджеты | `GET /v1/widget-stats?from=&to=` (чанки по 13 дней при ошибке) |
| Чат v1 | `POST /v1/chat` (`messages`, `utcOffsetMinutes`, опционально `anomalyId`) |
| Личность и чат v2 | `AssistantIdentityStore`, `DurableChatService`: `/v2/identity`, `/v2/chat`, `/v2/conversations`; настройка `serverChatHistory`, секреты в Keychain |
| Telegram | `GET /v1/telegram/chats`, `POST /v1/telegram/pair|link`, unlink по сегментам пути |
| Scan | `POST /v1/anomalies/scan` (`fallbackRules` из настроек) |

При 401 клиент заново логинится в AutoGRAPH и повторяет запрос один раз.

Чат v2 и серверная история включены по умолчанию; доступ требует проверенной личности.
Отсутствие ключа `serverChatHistory` включает историю, явно сохранённое `false` сохраняется. Миграция
`0016` добавляет канал `ios`; наличие истории v2 не подтверждает полный паритет
Android UI управления памятью. Актуальная сборка и ручная приёмка в сверке
14.12.2026 не выполнялись.

Серверные push пока не завершены: `DISABLE_APNS` задан в обеих конфигурациях,
клиентский вызов `v1/devices/push-token` есть, но соответствующего API и отправителя
APNs в `fleet_service` нет. Последняя позиция машины не заменяет дневной трек:
экран карты показывает демо-схему или отсутствие маршрута.

### Антифрод (API 1 курса)

Креды и вход в API Антифрод — **на стенде** (`FS_PETROVICH_AI_URL/USER/PASSWORD`). Контракт сервиса: cookie-сессия `petrovich_session` через `POST /api/v1/auth/login` (HTTP Basic больше не работает).

iOS читает ленту через стенд и показывает дисклеймер по `feedSource` (`api` / `api_cache` / `rules` / `unavailable`). Переключатель «общие правила при недоступности» — в «Подключение и данные». Прямой `PetrovichAiClient` (cookie-auth) сохранён в исходниках, но `FleetRepository` его не использует.
Текущая [карта источников](../ml/docs/data-sources.md) описывает также резервные правила
на устройстве; интеграция API параллельной команды ожидает документацию.

## Структура

```
Petrovich/
  App/           # @main, RootView, табы
  Design/        # палитра и компоненты как на Android
  Data/          # settings, AutoGRAPH, стенд, репозиторий
  Features/      # Onboarding, Home, Park, Problems, Chat, Report, Settings, Telegram
  Support/       # Keychain, форматтеры
  Resources/     # Info.plist, Assets
```

## Волны плана

0. Каркас + тема  
1. Онбординг / сессия  
2. Парк + настройки подключения  
3. Проблемы, главная, widget-stats  
4. Чат, доклад  
5. Telegram UI, APNs-регистрация  
6. Паритет / TestFlight — см. [TESTFLIGHT.md](TESTFLIGHT.md)

## Демо

На первом экране — «Демо-режим без логина»: синтетический парк, аномалии и виджеты без стенда.

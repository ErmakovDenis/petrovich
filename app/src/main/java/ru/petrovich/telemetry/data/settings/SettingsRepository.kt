package ru.petrovich.telemetry.data.settings

import ru.petrovich.telemetry.BuildConfig

import android.content.Context
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import java.time.DayOfWeek
import java.time.LocalTime

/** Оформление: следовать системе или зафиксировать светлую/тёмную тему. */
enum class ThemeMode(val title: String) { SYSTEM("Системная"), LIGHT("Светлая"), DARK("Тёмная") }

/** Будни по умолчанию для утреннего доклада — Пн–Пт. */
val DefaultReportDays = setOf(DayOfWeek.MONDAY, DayOfWeek.TUESDAY, DayOfWeek.WEDNESDAY, DayOfWeek.THURSDAY, DayOfWeek.FRIDAY)

data class AppSettings(
    val demoMode: Boolean = false,
    val userName: String = "",
    val password: String = "",
    val schemaId: String = "",
    val schemaName: String = "",
    /** Только AES-GCM шифротекст пары для персонального API; ключ хранится в Android Keystore. */
    val identityCiphertext: String = "",
    /** Меняется при каждом переходе между аккаунтами/схемами/стендами, включая переход обратно. */
    val identityGeneration: Long = 0,
    /** Пара уже недоступна приложению, но должна быть отозвана на исходном стенде. */
    val identityNeedsRevocation: Boolean = false,
    /** Личная история включена по умолчанию; явный отказ сохраняется, без личности v1 не подставляется. */
    val serverChatHistory: Boolean = true,
    /** Зашифрованные pointer и один pending запрос; полной локальной копии истории нет. */
    val conversationCiphertext: String = "",
    val backgroundChecks: Boolean = true,
    /** Пройден ли первый запуск (выбор источника данных). */
    val onboarded: Boolean = false,
    /** Раскладка виджетов сводки: `id:размер,id:размер`; пусто — набор по умолчанию. */
    val widgetLayout: String = "",
    val pushCritical: Boolean = true,
    val pushWarning: Boolean = true,
    /**
     * Системные push с телефона. Выключить можно только при [telegramLinked] — иначе дубли с ботом.
     * Без Telegram push всегда идут, даже если здесь false.
     */
    val appPushEnabled: Boolean = true,
    /** Есть хотя бы один подключённый чат бота (кэш с последнего опроса стенда). */
    val telegramLinked: Boolean = false,
    val themeMode: ThemeMode = ThemeMode.SYSTEM,
    /** Когда последняя проверка данных завершилась успешно (epoch millis); 0 — ещё не проверяли. */
    val lastScanAt: Long = 0,
    /** Время утреннего доклада, "HH:mm". */
    val reportTime: String = "08:00",
    /** Дни недели, в которые приходит доклад. */
    val reportDays: Set<DayOfWeek> = DefaultReportDays,
    /** Доклад можно не только читать, но и слушать (синтез речи). */
    val voiceReportEnabled: Boolean = true,
    /** Ночью (между [quietHoursStart] и [quietHoursEnd]) присылать push только для срочных случаев. */
    val quietHoursEnabled: Boolean = true,
    /** Начало тихих часов, "HH:mm". */
    val quietHoursStart: String = "22:00",
    /** Конец тихих часов, "HH:mm". */
    val quietHoursEnd: String = "07:00",
    /**
     * Выключенные типы событий ([ru.petrovich.telemetry.data.TELEGRAM_KINDS]): не показываются в списках
     * приложения и не приходят уведомлением, даже срочные. Те же типы можно выключить в Telegram.
     */
    val mutedKinds: Set<String> = emptySet(),
    /**
     * Общая сводка по всем схемам AutoGRAPH логина (дом, доклад, Telegram при подключённом боте).
     * Уведомления и отчёты всё равно формируются отдельно по каждой схеме.
     */
    val combineSchemas: Boolean = false,
    /** Не больше 3 обычных (не срочных) push в день — срочные идут без ограничения. */
    val limitDailyPush: Boolean = true,
    /** За какой день (yyyy-MM-dd) уже отправлен доклад — чтобы не дублировать. */
    val lastReportDate: String = "",
    /** За какой день считаем обычные push, и сколько их уже ушло сегодня. */
    val pushCountDate: String = "",
    val pushCountToday: Int = 0,
    /** Сотрудники, которым Петрович может позвонить или написать. */
    val contacts: List<Contact> = emptyList(),
    /**
     * Снимок состояния парка с последней проверки: «на линии» (едет) / «стоят» (на связи, не едут) /
     * «без связи» (нет свежих данных). Считается по реальной телеметрии в [ru.petrovich.telemetry.anomaly.AnomalyScanner],
     * а не живой статус трекера — обновляется так же редко, как сама проверка.
     */
    val fleetOnline: Int = 0,
    val fleetIdle: Int = 0,
    val fleetOffline: Int = 0,
    val fleetUpdatedAt: Long = 0,
    /**
     * Адрес стенда fleet_service. В приложении по умолчанию [BuildConfig.STAND_URL]; пусто только в тестах —
     * тогда пути через стенд выключены.
     */
    val serverUrl: String = "",
    /**
     * Устаревшие переключатели «через стенд»: в UI больше нет, в DataStore могут остаться.
     * Маршрутизация смотрит только на [serverUrl] и [backgroundChecks] — см. геттеры ниже.
     */
    val assistantViaServer: Boolean = true,
    val telemetryViaServer: Boolean = true,
    val anomaliesViaServer: Boolean = true,
    /** Отладка: считать аномалии и на устройстве, и на стенде, расхождения — в лог (только debug-сборка). */
    val anomalyCompare: Boolean = false,
    val anomalyStoreViaServer: Boolean = true,
    val backgroundViaServer: Boolean = true,
    /** Согласие хранить пароль на стенде (зашифрованным): стенд сам входит в AutoGRAPH, когда сессия истекла. */
    val standPasswordConsent: Boolean = false,
    /** Случайный id установки приложения: им стенд различает доступ устройств и отзывает его. */
    val deviceId: String = "",
    /** Стенд получил доступ этого устройства для фоновой проверки (нужно отозвать, когда она выключится). */
    val standAccessGranted: Boolean = false,
    /** Интервал фоновой проверки на стенде, мин (из ответа стенда) — чтобы сводка поняла, что проверка отстала. */
    val standScanIntervalMinutes: Int = 15,
    /** SHA-256 пароля, который стенд не принял: тот же пароль повторно не отправляется (не блокировать учётную запись). */
    val standPasswordRejected: String = "",
    val emailViaServer: Boolean = true,
    /**
     * Устарело: API Антифрод подключается на стенде (FS_PETROVICH_AI_*). Поля остаются в DataStore
     * для совместимости; UI и маршрутизация на них не опираются при заданном адресе стенда.
     */
    val anomalyApiEnabled: Boolean = false,
    val anomalyApiUser: String = "",
    val anomalyApiPassword: String = "",
    val anomalyApiDegraded: Boolean = false,
    /**
     * При недоступности антифрода (API Антифрод) стенд считает аномалии общими правилами.
     * Выключено — последний кэш API; чувствительность правил может быть выше.
     */
    val anomalyFallbackRules: Boolean = false,
    /** Последний источник ленты со стенда (api / api_cache / rules / unavailable) — для дисклеймеров. */
    val anomalyFeedSource: String = "",
    /** Когда лента API Антифрод последний раз успешно обновилась, epoch millis; 0 — ещё не было. */
    val anomalyApiUpdatedAt: Long = 0,
) {
    /** Стенд задан — чат, письма, телеметрия и аномалии всегда через него (без демо и локальных заглушек). */
    val chatHistoryOnServer: Boolean get() = assistantOnServer && serverChatHistory
    val assistantOnServer: Boolean get() = serverUrl.isNotBlank()

    val emailsOnServer: Boolean get() = assistantOnServer

    val telemetryOnServer: Boolean get() = serverUrl.isNotBlank()

    val anomaliesOnServer: Boolean get() = serverUrl.isNotBlank()

    val anomalyStoreOnServer: Boolean get() = serverUrl.isNotBlank()

    /** Фоновая проверка на стенде; выключенная «Фоновая проверка» на телефоне выключает и её. */
    val backgroundOnServer: Boolean get() = serverUrl.isNotBlank() && backgroundChecks

    /** API детекции действует только с реальными данными, включённым переключателем и заданными логином/паролем. */
    val anomaliesViaApi: Boolean get() = !demoMode && anomalyApiEnabled && anomalyApiUser.isNotBlank() && anomalyApiPassword.isNotBlank()

    /**
     * Слать ли OS-push с приложения: без Telegram — всегда да; с подключённым ботом — по [appPushEnabled].
     */
    fun shouldSendAppPush(): Boolean = appPushEnabled || !telegramLinked

    /**
     * Местное [now] попадает в тихие часы. Как у Telegram-бота: некритичное в это время не присылается,
     * срочное — приходит. Окно через полночь (22:00–07:00) считается; одинаковые границы и выключенная
     * настройка — тихих часов нет.
     */
    fun isQuietAt(now: LocalTime): Boolean {
        if (!quietHoursEnabled) return false
        val start = runCatching { LocalTime.parse(quietHoursStart) }.getOrNull() ?: return false
        val end = runCatching { LocalTime.parse(quietHoursEnd) }.getOrNull() ?: return false
        if (start == end) return false
        return if (start < end) !now.isBefore(start) && now.isBefore(end) else !now.isBefore(start) || now.isBefore(end)
    }

    /**
     * Можно ли сейчас отправить утренний доклад (ещё не смотрим [lastReportDate] / день недели).
     * Как LATE_HOURS у Telegram: только в первые [lateHours] после [reportTime] (окно может через
     * полночь), и не в тихие часы — иначе «замечаний нет» улетало вечером, если утром тик не успел.
     */
    fun isDailyReportDueAt(now: LocalTime, lateHours: Long = 3): Boolean {
        val slot = runCatching { LocalTime.parse(reportTime) }.getOrDefault(LocalTime.of(8, 0))
        val deadline = slot.plusHours(lateHours)
        val inWindow = if (deadline.isAfter(slot)) {
            !now.isBefore(slot) && now.isBefore(deadline)
        } else {
            // 22:00 + 3ч → 01:00: [22:00, 24:00) ∪ [00:00, 01:00)
            !now.isBefore(slot) || now.isBefore(deadline)
        }
        return inWindow && !isQuietAt(now)
    }
}

/** Применяется атомарно вместе с настройками: старая личность не оживает при возврате к прежнему аккаунту. */
fun AppSettings.invalidatingIdentityFrom(previous: AppSettings): AppSettings {
    val changed = serverUrl != previous.serverUrl || userName != previous.userName || password != previous.password ||
        schemaId != previous.schemaId || demoMode != previous.demoMode
    return copy(
        identityGeneration = previous.identityGeneration + if (changed) 1 else 0,
        conversationCiphertext = if (changed) "" else conversationCiphertext,
        identityNeedsRevocation = if (changed) identityCiphertext.isNotEmpty() else identityNeedsRevocation,
    )
}

private val Context.dataStore by preferencesDataStore("settings")

private val serverChatHistoryKey = booleanPreferencesKey("server_chat_history")

/** Отсутствие старого ключа включает историю, явно сохранённый отказ остаётся в силе. */
internal fun Preferences.serverChatHistoryEnabled(): Boolean = this[serverChatHistoryKey] ?: true

class SettingsRepository(private val context: Context) {
    internal suspend fun inboxCursor(): String? = context.dataStore.data.first()[Keys.inboxCursor]

    internal suspend fun saveInboxCursor(value: String) {
        context.dataStore.edit { it[Keys.inboxCursor] = value }
    }

    private object Keys {
        val inboxCursor = stringPreferencesKey("inbox_cursor")
        val demo = booleanPreferencesKey("demo_mode")
        val user = stringPreferencesKey("user_name")
        // TODO: для продакшена хранить пароль/токен в зашифрованном виде (Android Keystore).
        val password = stringPreferencesKey("password")
        val schemaId = stringPreferencesKey("schema_id")
        val schemaName = stringPreferencesKey("schema_name")
        val identityCiphertext = stringPreferencesKey("identity_ciphertext_v1")
        val identityGeneration = longPreferencesKey("identity_generation")
        val identityNeedsRevocation = booleanPreferencesKey("identity_needs_revocation")
        val conversationCiphertext = stringPreferencesKey("conversation_ciphertext_v1")
        val background = booleanPreferencesKey("background_checks")
        val onboarded = booleanPreferencesKey("onboarded")
        val widgetLayout = stringPreferencesKey("widget_layout")
        val pushCritical = booleanPreferencesKey("push_critical")
        val pushWarning = booleanPreferencesKey("push_warning")
        val appPushEnabled = booleanPreferencesKey("app_push_enabled")
        val telegramLinked = booleanPreferencesKey("telegram_linked")
        val themeMode = stringPreferencesKey("theme_mode")
        val lastScanAt = longPreferencesKey("last_scan_at")
        val reportTime = stringPreferencesKey("report_time")
        val reportDays = stringPreferencesKey("report_days")
        val voiceReportEnabled = booleanPreferencesKey("voice_report_enabled")
        val quietHoursEnabled = booleanPreferencesKey("quiet_hours_enabled")
        val quietHoursStart = stringPreferencesKey("quiet_hours_start")
        val quietHoursEnd = stringPreferencesKey("quiet_hours_end")
        val mutedKinds = stringPreferencesKey("muted_kinds")
        val combineSchemas = booleanPreferencesKey("combine_schemas")
        val limitDailyPush = booleanPreferencesKey("limit_daily_push")
        val lastReportDate = stringPreferencesKey("last_report_date")
        val pushCountDate = stringPreferencesKey("push_count_date")
        val pushCountToday = intPreferencesKey("push_count_today")
        val contacts = stringPreferencesKey("contacts_json")
        val fleetOnline = intPreferencesKey("fleet_online")
        val fleetIdle = intPreferencesKey("fleet_idle")
        val fleetOffline = intPreferencesKey("fleet_offline")
        val fleetUpdatedAt = longPreferencesKey("fleet_updated_at")
        val serverUrl = stringPreferencesKey("server_url")
        val assistantViaServer = booleanPreferencesKey("assistant_via_server")
        val telemetryViaServer = booleanPreferencesKey("telemetry_via_server")
        val anomaliesViaServer = booleanPreferencesKey("anomalies_via_server")
        val anomalyCompare = booleanPreferencesKey("anomaly_compare")
        val anomalyStoreViaServer = booleanPreferencesKey("anomaly_store_via_server")
        val backgroundViaServer = booleanPreferencesKey("background_via_server")
        val standPasswordConsent = booleanPreferencesKey("stand_password_consent")
        val deviceId = stringPreferencesKey("device_id")
        val standAccessGranted = booleanPreferencesKey("stand_access_granted")
        val standScanIntervalMinutes = intPreferencesKey("stand_scan_interval_minutes")
        val standPasswordRejected = stringPreferencesKey("stand_password_rejected")
        val emailViaServer = booleanPreferencesKey("email_via_server")
        val anomalyApiEnabled = booleanPreferencesKey("anomaly_api_enabled")
        val anomalyApiUser = stringPreferencesKey("anomaly_api_user")
        // TODO: для продакшена хранить пароль в зашифрованном виде (Android Keystore) — как у AutoGRAPH выше.
        val anomalyApiPassword = stringPreferencesKey("anomaly_api_password")
        val anomalyApiDegraded = booleanPreferencesKey("anomaly_api_degraded")
        val anomalyFallbackRules = booleanPreferencesKey("anomaly_fallback_rules")
        val anomalyFeedSource = stringPreferencesKey("anomaly_feed_source")
        val anomalyApiUpdatedAt = longPreferencesKey("anomaly_api_updated_at")
    }

    private fun Preferences.toSettings() = AppSettings(
        // Демо и локальные обходы больше не предлагаем: данные и ассистент — со стенда.
        demoMode = false,
        userName = this[Keys.user].orEmpty(),
        password = this[Keys.password].orEmpty(),
        schemaId = this[Keys.schemaId].orEmpty(),
        schemaName = this[Keys.schemaName].orEmpty(),
        identityCiphertext = this[Keys.identityCiphertext].orEmpty(),
        identityGeneration = this[Keys.identityGeneration] ?: 0,
        identityNeedsRevocation = this[Keys.identityNeedsRevocation] ?: false,
        serverChatHistory = serverChatHistoryEnabled(),
        conversationCiphertext = this[Keys.conversationCiphertext].orEmpty(),
        backgroundChecks = this[Keys.background] ?: true,
        onboarded = this[Keys.onboarded] ?: false,
        widgetLayout = this[Keys.widgetLayout].orEmpty(),
        pushCritical = this[Keys.pushCritical] ?: true,
        pushWarning = this[Keys.pushWarning] ?: true,
        appPushEnabled = this[Keys.appPushEnabled] ?: true,
        telegramLinked = this[Keys.telegramLinked] ?: false,
        lastScanAt = this[Keys.lastScanAt] ?: 0,
        themeMode = ThemeMode.entries.firstOrNull { it.name == this[Keys.themeMode] } ?: ThemeMode.SYSTEM,
        reportTime = this[Keys.reportTime] ?: "08:00",
        reportDays = this[Keys.reportDays]?.let { raw ->
            raw.split(',').mapNotNull { it.trim().toIntOrNull() }.mapNotNull { n -> DayOfWeek.entries.firstOrNull { it.value == n } }.toSet()
        }?.takeIf { it.isNotEmpty() } ?: DefaultReportDays,
        voiceReportEnabled = this[Keys.voiceReportEnabled] ?: true,
        quietHoursEnabled = this[Keys.quietHoursEnabled] ?: true,
        quietHoursStart = this[Keys.quietHoursStart] ?: "22:00",
        quietHoursEnd = this[Keys.quietHoursEnd] ?: "07:00",
        mutedKinds = this[Keys.mutedKinds].orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }.toSet(),
        combineSchemas = this[Keys.combineSchemas] ?: false,
        limitDailyPush = this[Keys.limitDailyPush] ?: true,
        lastReportDate = this[Keys.lastReportDate].orEmpty(),
        pushCountDate = this[Keys.pushCountDate].orEmpty(),
        pushCountToday = this[Keys.pushCountToday] ?: 0,
        contacts = decodeContacts(this[Keys.contacts].orEmpty()),
        fleetOnline = this[Keys.fleetOnline] ?: 0,
        fleetIdle = this[Keys.fleetIdle] ?: 0,
        fleetOffline = this[Keys.fleetOffline] ?: 0,
        fleetUpdatedAt = this[Keys.fleetUpdatedAt] ?: 0,
        serverUrl = this[Keys.serverUrl].takeUnless { it.isNullOrBlank() } ?: BuildConfig.STAND_URL,
        assistantViaServer = true,
        telemetryViaServer = true,
        anomaliesViaServer = true,
        anomalyCompare = this[Keys.anomalyCompare] ?: false,
        anomalyStoreViaServer = true,
        backgroundViaServer = true,
        standPasswordConsent = this[Keys.standPasswordConsent] ?: false,
        deviceId = this[Keys.deviceId].orEmpty(),
        standAccessGranted = this[Keys.standAccessGranted] ?: false,
        standScanIntervalMinutes = this[Keys.standScanIntervalMinutes] ?: 15,
        standPasswordRejected = this[Keys.standPasswordRejected].orEmpty(),
        emailViaServer = true,
        anomalyApiEnabled = this[Keys.anomalyApiEnabled] ?: false,
        anomalyApiUser = this[Keys.anomalyApiUser].orEmpty(),
        anomalyApiPassword = this[Keys.anomalyApiPassword].orEmpty(),
        anomalyApiDegraded = this[Keys.anomalyApiDegraded] ?: false,
        anomalyFallbackRules = this[Keys.anomalyFallbackRules] ?: false,
        anomalyFeedSource = this[Keys.anomalyFeedSource].orEmpty(),
        anomalyApiUpdatedAt = this[Keys.anomalyApiUpdatedAt] ?: 0,
    )

    val settings: Flow<AppSettings> = context.dataStore.data.map { it.toSettings() }

    suspend fun current(): AppSettings = settings.first()

    suspend fun update(transform: (AppSettings) -> AppSettings) {
        context.dataStore.edit { p ->
            val previous = p.toSettings()
            val new = transform(previous).invalidatingIdentityFrom(previous)
            p[Keys.demo] = new.demoMode
            p[Keys.user] = new.userName
            p[Keys.password] = new.password
            p[Keys.schemaId] = new.schemaId
            p[Keys.schemaName] = new.schemaName
            p[Keys.identityCiphertext] = new.identityCiphertext
            p[Keys.identityGeneration] = new.identityGeneration
            p[Keys.identityNeedsRevocation] = new.identityNeedsRevocation
            p[serverChatHistoryKey] = new.serverChatHistory
            p[Keys.conversationCiphertext] = new.conversationCiphertext
            p[Keys.background] = new.backgroundChecks
            p[Keys.onboarded] = new.onboarded
            p[Keys.widgetLayout] = new.widgetLayout
            p[Keys.pushCritical] = new.pushCritical
            p[Keys.pushWarning] = new.pushWarning
            p[Keys.appPushEnabled] = new.appPushEnabled
            p[Keys.telegramLinked] = new.telegramLinked
            p[Keys.themeMode] = new.themeMode.name
            p[Keys.lastScanAt] = new.lastScanAt
            p[Keys.reportTime] = new.reportTime
            p[Keys.reportDays] = new.reportDays.joinToString(",") { it.value.toString() }
            p[Keys.voiceReportEnabled] = new.voiceReportEnabled
            p[Keys.quietHoursEnabled] = new.quietHoursEnabled
            p[Keys.quietHoursStart] = new.quietHoursStart
            p[Keys.quietHoursEnd] = new.quietHoursEnd
            p[Keys.mutedKinds] = new.mutedKinds.joinToString(",")
            p[Keys.combineSchemas] = new.combineSchemas
            p[Keys.limitDailyPush] = new.limitDailyPush
            p[Keys.lastReportDate] = new.lastReportDate
            p[Keys.pushCountDate] = new.pushCountDate
            p[Keys.pushCountToday] = new.pushCountToday
            p[Keys.contacts] = encodeContacts(new.contacts)
            p[Keys.fleetOnline] = new.fleetOnline
            p[Keys.fleetIdle] = new.fleetIdle
            p[Keys.fleetOffline] = new.fleetOffline
            p[Keys.fleetUpdatedAt] = new.fleetUpdatedAt
            p[Keys.serverUrl] = new.serverUrl
            p[Keys.assistantViaServer] = new.assistantViaServer
            p[Keys.telemetryViaServer] = new.telemetryViaServer
            p[Keys.anomaliesViaServer] = new.anomaliesViaServer
            p[Keys.anomalyCompare] = new.anomalyCompare
            p[Keys.anomalyStoreViaServer] = new.anomalyStoreViaServer
            p[Keys.backgroundViaServer] = new.backgroundViaServer
            p[Keys.standPasswordConsent] = new.standPasswordConsent
            p[Keys.deviceId] = new.deviceId
            p[Keys.standAccessGranted] = new.standAccessGranted
            p[Keys.standScanIntervalMinutes] = new.standScanIntervalMinutes
            p[Keys.standPasswordRejected] = new.standPasswordRejected
            p[Keys.emailViaServer] = new.emailViaServer
            p[Keys.anomalyApiEnabled] = new.anomalyApiEnabled
            p[Keys.anomalyApiUser] = new.anomalyApiUser
            p[Keys.anomalyApiPassword] = new.anomalyApiPassword
            p[Keys.anomalyApiDegraded] = new.anomalyApiDegraded
            p[Keys.anomalyFallbackRules] = new.anomalyFallbackRules
            p[Keys.anomalyFeedSource] = new.anomalyFeedSource
            p[Keys.anomalyApiUpdatedAt] = new.anomalyApiUpdatedAt
        }
    }
}

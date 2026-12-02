package ru.petrovich.telemetry.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.runtime.*
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*
import ru.petrovich.telemetry.ServiceLocator
import ru.petrovich.telemetry.data.settings.AppSettings
import ru.petrovich.telemetry.data.api.ApiFactory
import ru.petrovich.telemetry.ui.common.PrimaryButton
import ru.petrovich.telemetry.ui.common.SectionLabel
import ru.petrovich.telemetry.ui.common.SoftButton
import ru.petrovich.telemetry.ui.theme.Petrovich
import ru.petrovich.telemetry.util.runCatchingCancellable

private fun preferenceLabel(key: String): String = when (key) {
    "response_length" -> "Длина ответа"
    "response_format" -> "Формат ответа"
    "technical_detail" -> "Технические подробности"
    "language" -> "Язык"
    "preferred_terms" -> "Предпочитаемые названия"
    "auto_extract_enabled" -> "Предложения памяти"
    else -> key
}

private fun memoryValue(value: JsonElement): String = when (value.toString().trim('"')) {
    "short" -> "Кратко"
    "normal" -> "Обычно"
    "detailed" -> "Подробно"
    "prose" -> "Связный текст"
    "bullets" -> "Список"
    "conclusion_then_facts" -> "Вывод, затем факты"
    "basic" -> "Основные сведения"
    "advanced" -> "Расширенные сведения"
    "ru" -> "Русский"
    "true" -> "Включено"
    "false" -> "Выключено"
    else -> if (value is JsonObject) value.values.joinToString { it.jsonPrimitive.content } else value.toString()
}

private fun noteLabel(status: String): String = when (status) {
    "observation" -> "Наблюдение"
    "hypothesis" -> "Гипотеза"
    "verified_reason" -> "Причина со свидетельством пользователя"
    "action" -> "Выполненное действие"
    else -> status
}

/** Доступ к памяти использует аккаунт приложения. */
@Composable
fun AssistantIdentitySection(settings: AppSettings) {
    val identity = ServiceLocator.assistantIdentity
    val scope = rememberCoroutineScope()
    val c = Petrovich.colors
    var status by remember(settings.identityGeneration) { mutableStateOf("Для памяти достаточно войти в приложение и включить сохранение разговоров на сервере.") }
    var entries by remember(settings.identityGeneration) { mutableStateOf<List<Triple<String, String, String>>>(emptyList()) }
    val clipboard = LocalClipboardManager.current
    var extractionAvailable by remember(settings.identityGeneration) { mutableStateOf(false) }
    var extractionEnabled by remember(settings.identityGeneration) { mutableStateOf(false) }
    var candidates by remember(settings.identityGeneration) { mutableStateOf<JsonArray>(JsonArray(emptyList())) }
    var exportJson by remember(settings.identityGeneration) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    fun action(block: suspend () -> Unit) {
        busy = true
        scope.launch {
            try {
                runCatchingCancellable { block() }.onFailure { status = it.message ?: "Память недоступна" }
            } finally { busy = false }
        }
    }
    suspend fun refresh() {
        identity.ensureConnected()
        val owner = identity.conversationScope()
        val all = mutableListOf<Triple<String, String, String>>()
        val pages = mutableListOf<JsonElement>()
        var offset = 0
        do {
            val response = identity.personalRequest(owner, "GET", listOf("v2", "me", "memory"), query = mapOf("limit" to "100", "offset" to offset.toString()))
            check(response.code == 200) { "Не удалось загрузить память (${response.code})" }
            val data = ApiFactory.json.parseToJsonElement(response.body).jsonObject
            pages += data
            extractionAvailable = data["extractionAvailable"]?.jsonPrimitive?.booleanOrNull == true
            extractionEnabled = data["autoExtractEnabled"]?.jsonPrimitive?.booleanOrNull == true
            val notes = data["notes"]?.jsonArray ?: JsonArray(emptyList())
            notes.forEach { item ->
                val row = item.jsonObject
                all += Triple("investigation_note", row.getValue("id").jsonPrimitive.content,
                    noteLabel(row.getValue("status").jsonPrimitive.content) + ": " + row.getValue("note").jsonPrimitive.content)
            }
            val aliases = data.getValue("aliases").jsonArray
            aliases.forEach { item ->
                val row = item.jsonObject
                all += Triple("alias", row.getValue("id").jsonPrimitive.content, "Прозвище: " + row.getValue("alias").jsonPrimitive.content)
            }
            if (offset == 0) data.getValue("preferences").jsonArray.forEach { item ->
                val row = item.jsonObject
                all += Triple("preference", row.getValue("id").jsonPrimitive.content, preferenceLabel(row.getValue("key").jsonPrimitive.content) + ": " + memoryValue(row.getValue("value")))
            }
            val hasMore = data["hasMore"]?.jsonPrimitive?.booleanOrNull == true
            offset += 100
        } while (hasMore)
        val proposals = if (extractionAvailable) {
            val response = identity.personalRequest(owner, "GET", listOf("v2", "me", "memory", "candidates"))
            check(response.code == 200) { "Не удалось загрузить предложения памяти" }
            ApiFactory.json.parseToJsonElement(response.body).jsonObject.getValue("candidates").jsonArray
        } else JsonArray(emptyList())
        check(owner == identity.conversationScope()) { "Аккаунт изменился" }
        candidates = proposals
        exportJson = buildJsonObject { put("pages", JsonArray(pages)); put("candidates", proposals) }.toString()
        entries = all
        status = if (all.isEmpty()) "Сохранённых записей пока нет" else "Сохранённые записи памяти"
    }
    SectionLabel("Память ассистента")
    SettingsCard {
        Column(Modifier.padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(status, style = MaterialTheme.typography.bodySmall, color = c.muted)
            PrimaryButton(
                text = "Показать память",
                enabled = !busy && settings.assistantOnServer,
                onClick = { action { refresh() } },
                modifier = Modifier.fillMaxWidth(),
            )
            if (exportJson.isNotEmpty()) SoftButton(
                text = "Экспорт памяти",
                enabled = !busy,
                onClick = {
                    clipboard.setText(AnnotatedString(exportJson))
                    status = "Экспорт памяти скопирован в буфер обмена (JSON)"
                },
                modifier = Modifier.fillMaxWidth(),
            )
            if (extractionAvailable) {
                SettingsSwitchRow(
                    title = "Предложения памяти",
                    subtitle = "Предлагать память из новых сообщений. Каждую запись нужно подтвердить; для этого текст сообщения обрабатывает модель.",
                    checked = extractionEnabled,
                    enabled = !busy,
                    onChecked = { enabled ->
                        action {
                            identity.ensureConnected()
                            val owner = identity.conversationScope()
                            val response = identity.personalRequest(owner, "PATCH", listOf("v2", "me", "memory"),
                                buildJsonObject { put("autoExtractEnabled", enabled) }.toString())
                            check(response.code == 200) { "Не удалось изменить настройку памяти" }
                            refresh()
                        }
                    },
                )
            }
            candidates.forEach { item ->
                val row = item.jsonObject
                val id = row.getValue("id").jsonPrimitive.content
                val payload = row.getValue("payload").jsonObject
                Text("Предложение: " + when (row.getValue("kind").jsonPrimitive.content) {
                    "alias" -> "прозвище «${payload["alias"]?.jsonPrimitive?.content}» для ${payload["vehicle_id"]?.jsonPrimitive?.content}"
                    "preference" -> preferenceLabel(payload.getValue("key").jsonPrimitive.content) + ": " + memoryValue(payload.getValue("value"))
                    else -> payload["note"]?.jsonPrimitive?.content.orEmpty()
                })
                Text("Источник: «${payload["evidence"]?.jsonPrimitive?.content.orEmpty()}»",
                    style = MaterialTheme.typography.bodySmall, color = c.muted)
                listOf("accept" to "Сохранить", "reject" to "Отклонить").forEach { (verb, label) ->
                    SoftButton(
                        text = label,
                        enabled = !busy,
                        onClick = {
                            action {
                                identity.ensureConnected()
                                val owner = identity.conversationScope()
                                val response = identity.personalRequest(owner, "POST", listOf("v2", "me", "memory", "candidates", id, verb), "{}")
                                check(response.code == 200) { if (response.code == 409) "Есть конфликт с сохранённой записью. Удалите прежнюю запись или отклоните предложение." else "Не удалось обработать предложение" }
                                refresh()
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            entries.forEach { (kind, id, label) ->
                Text(label)
                SoftButton(
                    text = "Удалить запись",
                    enabled = !busy,
                    onClick = {
                        action {
                            identity.ensureConnected()
                            val owner = identity.conversationScope()
                            val result = identity.personalRequest(owner, "DELETE", listOf("v2", "me", "memory", kind, id))
                            check(result.code == 204) { "Не удалось удалить запись (${result.code})" }
                            refresh()
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (busy) CircularProgressIndicator(color = c.accent)
        }
    }
}

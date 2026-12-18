package ru.petrovich.telemetry.ui.chat

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.delay
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import ru.petrovich.telemetry.ServiceLocator
import java.text.DateFormat
import java.util.Date
import ru.petrovich.telemetry.data.StandRequests
import ru.petrovich.telemetry.util.runCatchingCancellable

@Serializable
internal data class IncidentLetter(val title: String, val body: String, val at: Long)

@Serializable
internal data class IncidentCase(
    val id: String, val anomalyId: String, val subject: String, val stage: String,
    val step: String, val report: String? = null, val letters: List<IncidentLetter>,
    val error: String? = null,
) {
    val label: String get() = when (stage) {
        "draft" -> if (step == "analyst") "Отправляем запрос аналитику" else "Отправляем запрос службе безопасности"
        "analyzing" -> "Обрабатываем ответ"
        "waiting" -> if (step == "analyst") "Ждём ответ аналитика" else "Ждём ответ службы безопасности"
        "failed" -> "Проверьте доставку у получателя"
        "done" -> "Отчёт готов"
        else -> "Статус недоступен"
    }
}

@Composable
internal fun IncidentWindow(close: () -> Unit) {
    val identity = ServiceLocator.assistantIdentity
    var cases by remember { mutableStateOf<List<IncidentCase>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var refresh by remember { mutableIntStateOf(0) }
    LaunchedEffect(refresh) {
        while (true) {
            runCatchingCancellable {
                identity.ensureConnected()
                val scope = identity.conversationScope()
                val response = identity.personalRequest(scope, "GET", listOf("v2", "incidents"))
                error = null
                cases = StandRequests.decode(ListSerializer(IncidentCase.serializer()), response.body)
            }.onFailure {
                cases = null
                error = it.message ?: "Не удалось загрузить инциденты"
            }
            delay(30000)
        }
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.safeDrawingPadding().padding(16.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("Инциденты", style = MaterialTheme.typography.titleLarge)
                    TextButton(onClick = { error = null; refresh++ }) { Text("Обновить") }
                    TextButton(onClick = close) { Text("Закрыть") }
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                if (cases == null && error == null) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (cases?.isEmpty() == true) Text("Попросите Петровича расследовать инцидент в чате.")
                LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(cases.orEmpty(), key = { it.id }) { item ->
                        Card(Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text(item.subject, style = MaterialTheme.typography.titleMedium)
                                Text(item.label, color = MaterialTheme.colorScheme.primary)
                                item.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                                item.report?.let { Text("Итоговый отчёт\n$it") }
                                var expanded by remember(item.id) { mutableStateOf(false) }
                                if (item.letters.isNotEmpty()) {
                                    TextButton(onClick = { expanded = !expanded }) {
                                        Text(if (expanded) "Скрыть переписку" else "Ход разбора · ${item.letters.size}")
                                    }
                                }
                                if (expanded) item.letters.forEach { letter ->
                                    HorizontalDivider()
                                    Text(letter.title, style = MaterialTheme.typography.titleSmall)
                                    Text(DateFormat.getDateTimeInstance().format(Date(letter.at)),
                                        style = MaterialTheme.typography.bodySmall)
                                    Text(letter.body)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

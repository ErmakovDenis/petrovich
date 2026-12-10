package ru.petrovich.telemetry.ui.problems

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import ru.petrovich.telemetry.ServiceLocator
import ru.petrovich.telemetry.anomaly.FeedSource
import ru.petrovich.telemetry.anomaly.Resolution
import ru.petrovich.telemetry.ui.common.PrimaryButton
import ru.petrovich.telemetry.ui.common.SectionLabel
import ru.petrovich.telemetry.ui.common.SoftButton
import ru.petrovich.telemetry.ui.common.SurfaceCard
import ru.petrovich.telemetry.ui.common.VehicleFilterBar
import ru.petrovich.telemetry.ui.common.hhmm
import ru.petrovich.telemetry.ui.common.isNew
import ru.petrovich.telemetry.ui.common.shown
import ru.petrovich.telemetry.ui.common.title
import ru.petrovich.telemetry.ui.home.AnomalyOrder
import ru.petrovich.telemetry.ui.theme.Petrovich
import ru.petrovich.telemetry.util.runCatchingCancellable
import java.time.Instant
import java.time.ZoneId

enum class ProblemsTab(val title: String) { NEW("Новые"), IN_PROGRESS("В работе"), CLOSED("Закрыты") }

@Composable
fun ProblemsScreen(
    tab: ProblemsTab,
    onTab: (ProblemsTab) -> Unit,
    onOpenCard: (String) -> Unit,
    onAsk: (String) -> Unit,
    onTriage: () -> Unit = {},
) {
    val store = ServiceLocator.anomalyStore
    val all by store.anomalies.collectAsStateWithLifecycle()
    val settings by ServiceLocator.settings.settings.collectAsStateWithLifecycle(initialValue = null)
    val anomalies = remember(all, settings?.mutedKinds) { all.shown(settings?.mutedKinds.orEmpty()) }
    var scanning by remember { mutableStateOf(false) }
    var archiving by remember { mutableStateOf(false) }
    var vehicleId by remember { mutableStateOf<String?>(null) }
    val fleet by ServiceLocator.fleetCache.state.collectAsStateWithLifecycle()
    val vehicles = remember(fleet.vehicles, anomalies) {
        val fromFleet = fleet.vehicles
        if (fromFleet.isNotEmpty()) fromFleet
        else anomalies.map { a ->
            ru.petrovich.telemetry.data.Vehicle(id = a.vehicleId, name = a.vehicleName)
        }.distinctBy { it.id }.sortedBy { it.name }
    }
    val scoped = remember(anomalies, vehicleId) {
        if (vehicleId == null) anomalies else anomalies.filter { it.vehicleId == vehicleId }
    }
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val c = Petrovich.colors

    val newCount = scoped.count { it.isNew }
    val progressCount = scoped.count { it.resolution == Resolution.IN_PROGRESS }
    val closedCount = scoped.count { it.resolution == Resolution.CONFIRMED || it.resolution == Resolution.FALSE_ALARM }

    val inProgress = scoped.filter { it.resolution == Resolution.IN_PROGRESS }.sortedByDescending { it.eventTime }
    val shown = when (tab) {
        ProblemsTab.NEW -> scoped.filter { it.isNew }.sortedWith(AnomalyOrder)
        ProblemsTab.IN_PROGRESS -> inProgress
        ProblemsTab.CLOSED -> scoped.filter { it.resolution == Resolution.CONFIRMED || it.resolution == Resolution.FALSE_ALARM }.sortedByDescending { it.eventTime }
    }

    // Хранилище на стенде: лента — со стенда; без сети остаётся последняя загруженная.
    LaunchedEffect(Unit) {
        runCatchingCancellable { ServiceLocator.fleetCache.ensureFresh() }
        runCatchingCancellable { ServiceLocator.anomalySync.refresh() }
            .onFailure { snackbar.showSnackbar("Лента со стенда не обновилась: ${it.message}. Показана последняя загруженная") }
    }

    fun scan() {
        if (scanning) return
        scanning = true
        scope.launch {
            val prefs = ServiceLocator.settings.current()
            // Фон на стенде — poll ленты; иначе полный scan (телеметрия по машинам).
            val msg = runCatchingCancellable {
                if (prefs.backgroundOnServer) ServiceLocator.anomalyScanner.poll()
                else ServiceLocator.anomalyScanner.scan(lookbackHours = 24)
            }.fold(
                onSuccess = { r ->
                    buildString {
                        if (prefs.backgroundOnServer) {
                            append("Лента обновлена, новых проблем: ${r.newAnomalies.size}")
                        } else {
                            append("Проверено машин: ${r.checkedVehicles}, новых проблем: ${r.newAnomalies.size}")
                            if (r.errors.isNotEmpty()) append(". Ошибок: ${r.errors.size}")
                        }
                        when (ServiceLocator.settings.current().anomalyFeedSource) {
                            FeedSource.RULES -> append(". Антифрод недоступен — показаны общие правила")
                            FeedSource.API_CACHE -> append(". Антифрод недоступен — показан последний снимок")
                            FeedSource.UNAVAILABLE -> append(". Антифрод недоступен")
                        }
                    }
                },
                onFailure = { "Ошибка проверки: ${it.message}" },
            )
            scanning = false
            snackbar.showSnackbar(msg)
        }
    }

    fun archiveOld() {
        if (archiving) return
        archiving = true
        scope.launch {
            val msg = runCatchingCancellable { ServiceLocator.anomalySync.archiveOlderThan(7) }.fold(
                onSuccess = { n -> if (n == 0) "Старых открытых событий нет" else "В архив закрыто: $n" },
                onFailure = { "Не удалось архивировать: ${it.message}" },
            )
            archiving = false
            snackbar.showSnackbar(msg)
        }
    }

    Scaffold(snackbarHost = { SnackbarHost(snackbar) }, containerColor = c.bg, contentWindowInsets = WindowInsets(0, 0, 0, 0)) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).statusBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp, top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Всё, что заметил Петрович", style = MaterialTheme.typography.labelMedium, color = c.muted)
                    Text("Проблемы", fontFamily = Petrovich.display, fontWeight = FontWeight.Bold, fontSize = 19.sp)
                }
                IconButton(onClick = ::scan, enabled = !scanning) {
                    if (scanning) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = c.accent)
                    else Icon(Icons.Filled.Search, "Проверить сейчас")
                }
            }
            ProblemsTabBar(
                tab = tab,
                newCount = newCount,
                progressCount = progressCount,
                closedCount = closedCount,
                onTab = onTab,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
            )
            if (vehicles.isNotEmpty()) {
                VehicleFilterBar(
                    vehicles = vehicles,
                    selectedId = vehicleId,
                    onSelect = { vehicleId = it },
                    modifier = Modifier.padding(horizontal = 16.dp).padding(bottom = 8.dp),
                )
            }
            FeedDisclaimer(
                feedSource = settings?.anomalyFeedSource.orEmpty(),
                apiUpdatedAt = settings?.anomalyApiUpdatedAt ?: 0L,
                modifier = Modifier.padding(horizontal = 16.dp),
            )
            // На вкладке «Новые» дополнительно видно, что уже передано в работу — чтобы не потерялось из виду.
            val teaser = if (tab == ProblemsTab.NEW) inProgress else emptyList()
            if (shown.isEmpty() && teaser.isEmpty()) {
                EmptyProblems(
                    tab = tab,
                    hasAny = anomalies.isNotEmpty(),
                    filteredEmpty = vehicleId != null && scoped.isEmpty() && anomalies.isNotEmpty(),
                    onScan = ::scan,
                )
            } else {
                LazyColumn(
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (tab == ProblemsTab.NEW && newCount > 0) {
                        item(key = "triage") {
                            PrimaryButton(
                                "Разобрать по порядку · $newCount ${pluralNew(newCount)}",
                                onClick = onTriage,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                        item(key = "archive") {
                            SoftButton(
                                if (archiving) "Архивируем…" else "В архив старше 7 дней",
                                onClick = ::archiveOld,
                                modifier = Modifier.fillMaxWidth(),
                                enabled = !archiving && !scanning,
                            )
                        }
                    }
                    items(shown, key = { it.id }) { a ->
                        if (tab == ProblemsTab.NEW) NewProblemCard(a, onOpen = { onOpenCard(a.id) }, onAsk = { onAsk(a.id) })
                        else ProblemRow(a, onClick = { onOpenCard(a.id) })
                    }
                    if (teaser.isNotEmpty()) {
                        item(key = "in-progress-label") { SectionLabel("В работе") }
                        items(teaser, key = { "teaser-${it.id}" }) { a -> ProblemRow(a, onClick = { onOpenCard(a.id) }) }
                    }
                }
            }
        }
    }
}

private fun pluralNew(n: Int): String {
    val m = n % 10
    val h = n % 100
    return when {
        m == 1 && h != 11 -> "новая"
        m in 2..4 && h !in 12..14 -> "новых"
        else -> "новых"
    }
}

/** Дисклеймер, когда антифрод (API Антифрод) не в живой выдаче. */
@Composable
fun FeedDisclaimer(feedSource: String, apiUpdatedAt: Long, modifier: Modifier = Modifier) {
    val text = when (feedSource) {
        FeedSource.RULES ->
            "Антифрод сейчас не работает — показаны проблемы по общим правилам. " +
                "Чувствительность оценки может быть выше, чем у антифрода."
        FeedSource.API_CACHE -> {
            val whenText = if (apiUpdatedAt > 0) {
                val at = Instant.ofEpochMilli(apiUpdatedAt).atZone(ZoneId.systemDefault()).toLocalDateTime()
                "последнее обновление ${at.toLocalDate().title()}, ${at.hhmm()}"
            } else {
                "время последнего обновления неизвестно"
            }
            "Антифрод сейчас недоступен — показан последний снимок ($whenText). " +
                "Если список устарел, обратитесь к разработчикам или в поддержку."
        }
        FeedSource.UNAVAILABLE ->
            "Антифрод сейчас недоступен, кэша ещё нет. Обратитесь к разработчикам или в поддержку."
        else -> null
    } ?: return
    val c = Petrovich.colors
    Text(
        text,
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(c.highSoft)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        style = MaterialTheme.typography.bodySmall,
        color = c.high,
    )
}

/**
 * Переключатель как в карте экранов: серая «дорожка», выбранный сегмент — белая плашка,
 * подпись «Новые · 5».
 */
@Composable
private fun ProblemsTabBar(
    tab: ProblemsTab,
    newCount: Int,
    progressCount: Int,
    closedCount: Int,
    onTab: (ProblemsTab) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Petrovich.colors
    Row(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(c.surface2)
            .padding(4.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        ProblemsTab.entries.forEach { t ->
            val count = when (t) {
                ProblemsTab.NEW -> newCount
                ProblemsTab.IN_PROGRESS -> progressCount
                ProblemsTab.CLOSED -> closedCount
            }
            val selected = tab == t
            Box(
                Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(10.dp))
                    .background(if (selected) c.surface else c.surface2)
                    .clickable { onTab(t) }
                    .padding(vertical = 10.dp, horizontal = 4.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    "${t.title} · $count",
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                    color = if (selected) c.ink else c.muted,
                    textAlign = TextAlign.Center,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun EmptyProblems(
    tab: ProblemsTab,
    hasAny: Boolean,
    filteredEmpty: Boolean = false,
    onScan: () -> Unit,
) {
    val c = Petrovich.colors
    Box(Modifier.fillMaxSize().padding(16.dp), contentAlignment = Alignment.TopCenter) {
        SurfaceCard(Modifier.fillMaxWidth().padding(top = 8.dp), shape = RoundedCornerShape(20.dp)) {
            Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    when {
                        filteredEmpty -> "По этой машине в разделе «${tab.title}» ничего нет."
                        tab == ProblemsTab.NEW && !hasAny -> "Здесь пусто. Петрович сообщит, если что-то случится."
                        tab == ProblemsTab.NEW -> "Новых проблем нет — и это хорошо."
                        tab == ProblemsTab.IN_PROGRESS -> "Здесь пусто. Ничего не передано в работу."
                        else -> "Здесь пусто. Закрытых случаев пока нет."
                    },
                    style = MaterialTheme.typography.titleMedium,
                )
                if (tab == ProblemsTab.NEW && !hasAny && !filteredEmpty) {
                    Text(
                        "Петрович проверяет данные каждые 15 минут. Можно запустить проверку сейчас.",
                        style = MaterialTheme.typography.bodyMedium, color = c.muted,
                    )
                    PrimaryButton("Проверить сейчас", onScan, Modifier.fillMaxWidth())
                }
            }
        }
    }
}

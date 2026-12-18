package ru.petrovich.telemetry.ui.chat

import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.onEmpty
import ru.petrovich.telemetry.ServiceLocator
import ru.petrovich.telemetry.chat.Author
import ru.petrovich.telemetry.chat.ChatAgent
import ru.petrovich.telemetry.chat.ChatMessage
import ru.petrovich.telemetry.chat.DraftState
import ru.petrovich.telemetry.chat.uiState
import ru.petrovich.telemetry.chat.EmailActions
import ru.petrovich.telemetry.chat.StandEmailDraft
import ru.petrovich.telemetry.chat.meansAlreadySent
import ru.petrovich.telemetry.data.StandException
import ru.petrovich.telemetry.chat.SwitchingChatAgent
import ru.petrovich.telemetry.ui.common.AppTopBar
import ru.petrovich.telemetry.ui.common.EmailDraftCard
import ru.petrovich.telemetry.ui.common.PChip
import ru.petrovich.telemetry.ui.common.SoftButton
import ru.petrovich.telemetry.ui.common.SurfaceCard
import ru.petrovich.telemetry.ui.common.PrimaryButton
import ru.petrovich.telemetry.ui.common.hhmm
import ru.petrovich.telemetry.ui.common.rememberVoiceInput
import ru.petrovich.telemetry.ui.common.time
import ru.petrovich.telemetry.ui.theme.Petrovich
import ru.petrovich.telemetry.util.runCatchingCancellable

data class ChatUiState(val messages: List<ChatMessage>, val agentTyping: Boolean = false, val serverHistory: Boolean = false)

class ChatViewModel(
    private val agent: ChatAgent = ServiceLocator.chatAgent,
    private val emails: EmailActions = ServiceLocator.emails,
) : ViewModel() {
    // Текст первой реплики — как в макете (3.11): «Здравствуйте! Я слежу за парком. Спросите голосом
    // или выберите вопрос ниже.»
    private val greeting = ChatMessage(
        author = Author.AGENT,
        text = "Здравствуйте! Я слежу за парком. Спросите голосом или выберите вопрос ниже.",
    )
    private val _state = MutableStateFlow(ChatUiState(listOf(greeting)))
    val state: StateFlow<ChatUiState> = _state.asStateFlow()

    /** false — стенд без модели или без адреса; в приложении чат всегда идёт через стенд. */
    val connected: StateFlow<Boolean> = (agent as? SwitchingChatAgent)?.connectedState ?: MutableStateFlow(agent.connected)

    private var epoch = 0L
    private var requestJob: Job? = null
    /** Госномер/имя машины с карточки ТС — вопросы без номера всё равно уходят про неё. */
    private var vehicleFocus: String? = null

    init {
        viewModelScope.launch {
            agent.conversationEpoch.onEmpty { emit("") }.collectLatest {
                epoch += 1
                requestJob?.cancel()
                val current = epoch
                _state.value = ChatUiState(listOf(greeting), agentTyping = true)
                runCatchingCancellable { restore(current) }.onFailure { showError(current, it) }
                if (epoch == current) _state.update { it.copy(agentTyping = false) }
            }
        }
    }

    /**
     * Привязка чата к машине: чип контекста + префикс «Про машину …» у исходящих вопросов.
     * Если диалог ещё только с приветствием — меняем его на приветствие про эту машину.
     */
    fun bindVehicle(label: String?) {
        val focus = label?.trim()?.takeIf { it.isNotEmpty() }
        vehicleFocus = focus
        if (focus == null) return
        _state.update { st ->
            val onlyGreeting = st.messages.size == 1 &&
                st.messages.first().author == Author.AGENT &&
                !st.agentTyping
            if (!onlyGreeting) st
            else st.copy(
                messages = listOf(
                    ChatMessage(
                        author = Author.AGENT,
                        text = "Смотрю на $focus. Спросите про расход, связь или аномалии — уже в контексте этой машины.",
                    ),
                ),
            )
        }
    }

    private suspend fun restore(current: Long): Boolean {
        val messages = agent.history() ?: return false
        if (epoch == current) _state.update { it.copy(messages = listOf(greeting) + messages, serverHistory = true) }
        return true
    }

    private fun showError(current: Long, error: Throwable) {
        if (epoch == current) _state.update {
            it.copy(messages = it.messages + ChatMessage(author = Author.AGENT, text = "Ошибка: ${error.message}", isError = true))
        }
    }

    fun send(text: String, contextAnomalyId: String?) {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || _state.value.agentTyping) return
        val current = epoch
        val local = ru.petrovich.telemetry.chat.isMailCommand(trimmed)
        val forAgent = if (local) trimmed else withVehicleFocus(trimmed)
        _state.update { it.copy(messages = it.messages + ChatMessage(author = Author.USER, text = forAgent, localOnly = local), agentTyping = true) }
        requestJob = viewModelScope.launch {
            try {
                if (local) {
                    val answer = runCatchingCancellable { ServiceLocator.mailCommands.reply(trimmed) }
                        .getOrElse { "Не удалось выполнить команду. Проверьте подключение и настройки профиля." }
                    if (epoch == current) _state.update { it.copy(messages = it.messages +
                        ChatMessage(author = Author.AGENT, text = answer, localOnly = true)) }
                    return@launch
                }
                runCatchingCancellable { agent.reply(_state.value.messages.filterNot { it.localOnly }, contextAnomalyId) }.fold(
                    onSuccess = { reply ->
                        val restored = runCatchingCancellable { restore(current) }.getOrDefault(false)
                        if (!restored && epoch == current) _state.update { it.copy(messages = it.messages +
                            ChatMessage(author = Author.AGENT, text = reply.text, openAnomalyId = reply.openAnomalyId,
                                actionLabel = reply.actionLabel, emailDraft = reply.emailDraft, assignable = reply.assignable) +
                            reply.standDrafts.map { d -> ChatMessage(author = Author.AGENT, text = "", standDraft = d, draftState = d.uiState()) }) }
                    },
                    onFailure = { error ->
                        runCatchingCancellable { restore(current) }
                        showError(current, error)
                    },
                )
            } finally {
                if (epoch == current) _state.update { it.copy(agentTyping = false) }
            }
        }
    }

    fun retry(contextAnomalyId: String?) {
        _state.value.messages.lastOrNull { it.author == Author.USER }?.let { send(it.text, contextAnomalyId) }
    }

    /**
     * «Отправить»: письмо уходит только отсюда. Отказ стенда (в том числе истёкший срок — его проверяет стенд по своим
     * часам) или ошибка почтового сервера — в сообщении, письмо не отправлено.
     */
    fun sendDraft(messageId: String) {
        val draft = draftOf(messageId) ?: return
        updateDraft(messageId) { it.copy(draftState = DraftState.SENDING, draftError = null) }
        viewModelScope.launch {
            val result = runCatchingCancellable { emails.send(draft) }
            val error = result.exceptionOrNull()
            if (error == null || (error is StandException && error.meansAlreadySent())) {
                updateDraft(messageId) { it.copy(draftState = DraftState.SENT, draftError = null) }
            } else {
                updateDraft(messageId) { it.copy(draftState = DraftState.FAILED, draftError = error.message ?: error.toString()) }
            }
        }
    }

    /** «Отменить»: черновик на стенде закрывается, отправить его потом нельзя. */
    fun cancelDraft(messageId: String) {
        val draft = draftOf(messageId) ?: return
        updateDraft(messageId) { it.copy(draftState = DraftState.CANCELLING, draftError = null) }
        viewModelScope.launch {
            runCatchingCancellable { emails.cancel(draft) }
                .onSuccess { updateDraft(messageId) { it.copy(draftState = DraftState.CANCELLED, draftError = null) } }
                .onFailure { e -> updateDraft(messageId) { it.copy(draftState = DraftState.PENDING, draftError = e.message ?: e.toString()) } }
        }
    }

    /** Черновик, с которым можно действовать (не отправляется, не отправлен и не отменён). */
    private fun draftOf(messageId: String): StandEmailDraft? = _state.value.messages
        .firstOrNull { it.id == messageId && it.draftState in setOf(DraftState.PENDING, DraftState.FAILED) }?.standDraft

    private fun updateDraft(messageId: String, transform: (ChatMessage) -> ChatMessage) {
        _state.update { st -> st.copy(messages = st.messages.map { if (it.id == messageId) transform(it) else it }) }
    }

    private fun restart(delete: Boolean) {
        epoch += 1
        val current = epoch
        requestJob?.cancel()
        _state.value = ChatUiState(listOf(greeting), agentTyping = true, serverHistory = _state.value.serverHistory)
        requestJob = viewModelScope.launch {
            try {
                runCatchingCancellable {
                    if (delete) agent.deleteConversation() else agent.newConversation()
                    restore(current)
                }.onFailure { showError(current, it) }
            } finally {
                if (epoch == current) _state.update { it.copy(agentTyping = false) }
            }
        }
    }

    fun refreshHistory() {
        if (_state.value.agentTyping) return
        val current = epoch
        _state.update { it.copy(agentTyping = true) }
        requestJob = viewModelScope.launch {
            try {
                runCatchingCancellable { restore(current) }.onFailure { showError(current, it) }
            } finally {
                if (epoch == current) _state.update { it.copy(agentTyping = false) }
            }
        }
    }

    fun clear() = restart(delete = false)
    fun deleteConversation() = restart(delete = true)

    private fun withVehicleFocus(text: String): String {
        val focus = vehicleFocus ?: return text
        val compactText = text.lowercase().replace(" ", "")
        val compactFocus = focus.lowercase().replace(" ", "")
        if (compactFocus.isNotEmpty() && compactText.contains(compactFocus)) return text
        return "Про машину $focus: $text"
    }
}

private val suggestions = listOf(
    "Что у меня не так?",
    "Аномалии за неделю",
    "Кто больше всех жжёт топливо?",
    "Есть проблемы со связью?",
)

private val contextSuggestions = listOf("Он раньше так делал?", "Как это доказать?")

private val vehicleSuggestions = listOf(
    "Что с этой машиной?",
    "Откуда повышенный расход?",
    "Аномалии за неделю",
    "Есть проблемы со связью?",
)

/**
 * [anomalyId] — чат из карточки аномалии.
 * [vehicleId] — чат с карточки машины: вопросы сразу про это ТС.
 */
@Composable
fun ChatScreen(
    anomalyId: String?,
    vehicleId: String? = null,
    onBack: (() -> Unit)?,
    onOpenCard: (String) -> Unit,
    vm: ChatViewModel = viewModel(),
) {
    val state by vm.state.collectAsStateWithLifecycle()
    val anomalies by ServiceLocator.anomalyStore.anomalies.collectAsStateWithLifecycle()
    val context = anomalyId?.let { id -> anomalies.firstOrNull { it.id == id } }
    var vehicle by remember(vehicleId) { mutableStateOf<ru.petrovich.telemetry.data.Vehicle?>(null) }
    val connected by vm.connected.collectAsStateWithLifecycle()
    var input by rememberSaveable { mutableStateOf("") }
    var incidents by remember { mutableStateOf(false) }
    if (incidents && state.serverHistory) IncidentWindow { incidents = false }
    var confirmDelete by remember { mutableStateOf(false) }
    val listState = rememberLazyListState()
    val c = Petrovich.colors
    val appContext = LocalContext.current
    val focusManager = LocalFocusManager.current
    val keyboardController = LocalSoftwareKeyboardController.current
    fun hideKeyboard() {
        focusManager.clearFocus(force = true)
        keyboardController?.hide()
    }
    val voiceInput = rememberVoiceInput(
        onResult = { input = it },
        onUnavailable = { Toast.makeText(appContext, "Голосовой ввод недоступен на этом устройстве", Toast.LENGTH_SHORT).show() },
    )

    LaunchedEffect(vehicleId) {
        vehicle = if (vehicleId.isNullOrBlank()) {
            null
        } else {
            runCatchingCancellable {
                ServiceLocator.telemetry.vehicles().firstOrNull { it.id == vehicleId }
            }.getOrNull()
        }
        vm.bindVehicle(vehicle?.shortLabel)
    }

    // Скролл ленты — привычный жест спрятать клавиатуру (как в мессенджерах).
    LaunchedEffect(listState.isScrollInProgress) {
        if (listState.isScrollInProgress) hideKeyboard()
    }

    LaunchedEffect(state.messages.size, state.agentTyping) {
        val count = state.messages.size + if (state.agentTyping) 1 else 0
        if (count > 0) listState.animateScrollToItem(count - 1)
    }

    if (confirmDelete) androidx.compose.material3.AlertDialog(
        onDismissRequest = { confirmDelete = false }, title = { Text("Удалить разговор?") },
        text = { Text("Сообщения этого разговора будут удалены с сервера.") },
        confirmButton = { androidx.compose.material3.TextButton(onClick = { confirmDelete = false; vm.deleteConversation() }) { Text("Удалить") } },
        dismissButton = { androidx.compose.material3.TextButton(onClick = { confirmDelete = false }) { Text("Отмена") } },
    )

    Scaffold(
        topBar = {
            AppTopBar(
                title = "Петрович",
                subtitle = if (connected) null else "Работает по данным парка, без внешней ИИ-модели",
                onBack = onBack,
                actions = {
                    IconButton(onClick = vm::clear) { Icon(Icons.Filled.Add, "Новый разговор") }
                    if (state.serverHistory) IconButton(onClick = vm::refreshHistory, enabled = !state.agentTyping) { Icon(Icons.Filled.Refresh, "Обновить историю") }
                    if (state.serverHistory) androidx.compose.material3.TextButton(onClick = { confirmDelete = true }) { Text("Удалить") }
                },
            )
        },
        containerColor = c.bg,
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).imePadding()) {
            if (state.serverHistory) androidx.compose.material3.TextButton(
                onClick = { incidents = true }, modifier = Modifier.fillMaxWidth(),
            ) { Text("Инциденты") }
            LazyColumn(
                state = listState,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    // Тап по ленте (не по кнопкам внутри пузырей) снимает фокус с поля ввода.
                    .pointerInput(Unit) { detectTapGestures(onTap = { hideKeyboard() }) },
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (state.messages.lastOrNull()?.isError == true && !state.agentTyping) item(key = "retry") {
                    androidx.compose.material3.TextButton(onClick = { vm.retry(anomalyId) }) { Text("Повторить вопрос") }
                }
                if (context != null) item(key = "ctx") {
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        Text(
                            "Контекст: ${context.title.lowercase()} · ${context.vehicleName}" + (context.time?.let { " · ${it.hhmm()}" } ?: ""),
                            Modifier.clip(RoundedCornerShape(12.dp)).background(c.surface2).padding(horizontal = 10.dp, vertical = 6.dp),
                            style = MaterialTheme.typography.labelSmall, color = c.muted,
                        )
                    }
                } else if (vehicle != null) item(key = "ctx-vehicle") {
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        Text(
                            "Контекст: ${vehicle!!.shortLabel}" +
                                vehicle!!.takeIf { it.plate != null && it.nameWithoutPlate != it.shortLabel }
                                    ?.nameWithoutPlate?.let { " · $it" }.orEmpty(),
                            Modifier.clip(RoundedCornerShape(12.dp)).background(c.surface2).padding(horizontal = 10.dp, vertical = 6.dp),
                            style = MaterialTheme.typography.labelSmall, color = c.muted,
                        )
                    }
                }
                items(state.messages, key = { it.id }) { m ->
                    if (m.standDraft != null) StandDraftCard(m, onSend = { vm.sendDraft(m.id) }, onCancel = { vm.cancelDraft(m.id) })
                    else MessageBubble(m, onOpenCard)
                }
                if (state.agentTyping) item { TypingBubble() }
            }
            // Подсказки видны всегда, как в макете — не только пока диалог пуст.
            LazyRow(
                contentPadding = PaddingValues(horizontal = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.padding(bottom = 8.dp),
            ) {
                items(
                    when {
                        context != null -> contextSuggestions
                        vehicle != null -> vehicleSuggestions
                        else -> suggestions
                    },
                ) { s ->
                    PChip(s, selected = false, onClick = {
                        hideKeyboard()
                        vm.send(s, anomalyId)
                    })
                }
            }
            Row(
                Modifier.fillMaxWidth().background(c.surface).padding(start = 10.dp, end = 10.dp, top = 8.dp, bottom = 10.dp),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = input,
                    onValueChange = { input = it },
                    modifier = Modifier.weight(1f),
                    placeholder = { Text("Спросите Петровича") },
                    maxLines = 4,
                    shape = RoundedCornerShape(22.dp),
                    // Done на клавиатуре — свернуть (Enter в многострочном всё ещё перенос, где его даёт IME).
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { hideKeyboard() }),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = c.bg, unfocusedContainerColor = c.bg,
                        focusedBorderColor = c.accent, unfocusedBorderColor = c.line,
                    ),
                )
                // При вводе текста микрофон меняется на «Отправить» — одна кнопка, а не две (3.11).
                val canSend = input.isNotBlank() && !state.agentTyping
                FilledIconButton(
                    onClick = {
                        if (canSend) {
                            vm.send(input, anomalyId)
                            input = ""
                        } else {
                            hideKeyboard()
                            voiceInput()
                        }
                    },
                    enabled = !state.agentTyping,
                    modifier = Modifier.size(48.dp),
                    colors = IconButtonDefaults.filledIconButtonColors(
                        containerColor = if (canSend) c.accent else c.surface2,
                        contentColor = if (canSend) c.onAccent else c.ink,
                    ),
                ) {
                    if (canSend) Icon(Icons.AutoMirrored.Filled.Send, "Отправить") else Icon(Icons.Filled.Mic, "Сказать голосом")
                }
            }
        }
    }
}

@Composable
private fun MessageBubble(msg: ChatMessage, onOpenCard: (String) -> Unit) {
    val c = Petrovich.colors
    // Владелец — акцент справа; Петрович — светлый пузырь слева с аватаром (контраст к bg).
    if (msg.author == Author.USER) {
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
            Surface(
                color = c.accent,
                contentColor = c.onAccent,
                shape = RoundedCornerShape(topStart = 18.dp, topEnd = 18.dp, bottomStart = 18.dp, bottomEnd = 6.dp),
                modifier = Modifier.widthIn(max = 320.dp),
            ) {
                Text(msg.text, Modifier.padding(horizontal = 13.dp, vertical = 10.dp), style = MaterialTheme.typography.bodyMedium)
            }
        }
        return
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PetrovichAvatar()
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Surface(
                color = c.surface,
                contentColor = if (msg.isError) c.high else c.ink,
                shape = RoundedCornerShape(topStart = 6.dp, topEnd = 18.dp, bottomStart = 18.dp, bottomEnd = 18.dp),
                modifier = Modifier.widthIn(max = 320.dp),
            ) {
                Text(
                    msg.text,
                    Modifier.padding(horizontal = 13.dp, vertical = 10.dp),
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (msg.isError) c.high else c.ink,
                )
            }
            if (msg.openAnomalyId != null) {
                SoftButton(
                    msg.actionLabel ?: "Открыть карточку", onClick = { onOpenCard(msg.openAnomalyId) },
                    container = c.accent, content = c.onAccent,
                )
            }
            if (msg.assignable != null) AssignChip(msg.assignable)
            msg.emailDraft?.let { draft -> EmailDraftCard(draft, Modifier.fillMaxWidth()) }
        }
    }
}

/** Круглый аватар «П» — по макету сопровождает ответы Петровича в чате. */
@Composable
private fun PetrovichAvatar() {
    val c = Petrovich.colors
    Box(Modifier.size(32.dp).clip(CircleShape).background(c.accent), contentAlignment = Alignment.Center) {
        Text("П", color = c.onAccent, fontFamily = Petrovich.display, fontWeight = FontWeight.Bold, fontSize = 14.sp)
    }
}

@Composable
private fun AssignChip(suggestion: ru.petrovich.telemetry.chat.AssignSuggestion) {
    val scope = rememberCoroutineScope()
    var done by remember(suggestion.anomalyId) { mutableStateOf(false) }
    val c = Petrovich.colors
    if (done) {
        Text("✓ Передано «${suggestion.assigneeName}»", style = MaterialTheme.typography.labelMedium, color = c.muted)
    } else {
        SoftButton(
            "Передать «${suggestion.assigneeName}»",
            onClick = { scope.launch { ServiceLocator.anomalyStore.markInProgress(suggestion.anomalyId, "${suggestion.assigneeName} · ${suggestion.assigneeRole}") }; done = true },
        )
    }
}

/**
 * Черновик письма от ассистента на стенде: кому (имя, роль, адрес из списка стенда), тема, текст и кнопки. Письмо
 * отправляет стенд и только по «Отправить» (в отличие от [EmailDraftCard] локального Петровича — тот открывает
 * почтовый клиент устройства).
 */
@Composable
private fun StandDraftCard(msg: ChatMessage, onSend: () -> Unit, onCancel: () -> Unit) {
    val draft = msg.standDraft ?: return
    val c = Petrovich.colors
    SurfaceCard(Modifier.fillMaxWidth(), shape = RoundedCornerShape(18.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("ЧЕРНОВИК ПИСЬМА · СТЕНД", style = MaterialTheme.typography.labelSmall, color = c.accent, fontWeight = FontWeight.Bold)
            draft.recipients.forEach { r ->
                Text("Кому: ${r.name}${if (r.role.isNotBlank()) ", ${r.role.lowercase()}" else ""} · ${r.email}", style = MaterialTheme.typography.bodyMedium)
            }
            Text(draft.subject, style = MaterialTheme.typography.titleSmall)
            Text(
                draft.body, style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(c.surface2).padding(12.dp),
            )
            val status = when (msg.draftState) {
                DraftState.SENT -> "✓ Отправлено"
                DraftState.CANCELLED -> "Отменено — письмо не отправлялось"
                DraftState.EXPIRED -> "Срок подтверждения истёк"
                DraftState.SENDING -> "Отправляем…"
                DraftState.CANCELLING -> "Отменяем…"
                DraftState.FAILED -> "Не отправлено: ${msg.draftError}"
                DraftState.PENDING -> msg.draftError?.let { "Не получилось: $it" }
                    ?: "Письмо уйдёт, только если вы нажмёте «Отправить»"
            }
            Text(status, style = MaterialTheme.typography.labelMedium, color = if (msg.draftState == DraftState.FAILED || msg.draftError != null) c.high else c.muted)
            if (msg.draftState == DraftState.PENDING || msg.draftState == DraftState.FAILED) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PrimaryButton("Отправить", onClick = onSend, modifier = Modifier.weight(1f))
                    SoftButton("Отменить", onClick = onCancel, modifier = Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun TypingBubble() {
    val c = Petrovich.colors
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        PetrovichAvatar()
        Surface(
            color = c.surface,
            contentColor = c.muted,
            shape = RoundedCornerShape(topStart = 6.dp, topEnd = 18.dp, bottomStart = 18.dp, bottomEnd = 18.dp),
        ) {
            Text(
                "Петрович печатает…",
                Modifier.padding(horizontal = 13.dp, vertical = 10.dp),
                style = MaterialTheme.typography.bodySmall,
                color = c.muted,
            )
        }
    }
}

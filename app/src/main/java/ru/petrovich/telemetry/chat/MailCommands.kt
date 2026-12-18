package ru.petrovich.telemetry.chat

import kotlinx.serialization.Serializable
import ru.petrovich.telemetry.data.AssistantIdentity
import ru.petrovich.telemetry.data.StandRequests
import ru.petrovich.telemetry.data.settings.Contact
import ru.petrovich.telemetry.data.settings.SettingsRepository
import java.security.MessageDigest

private val addCommand = Regex(
    """^(?:петрович[, ]+)?(?:пожалуйста[, ]+)?(?:добавь|запиши|сохрани)\s+(?:в\s+контакты|(?:новый |новые )?контакт(?:ы|а)?|сотрудника)\b[\s:,-]*""",
    RegexOption.IGNORE_CASE,
)
private val inboxCommand = Regex(
    """(?:петрович[, ]+)?(?:проверь|покажи|прочитай|разбери|проанализируй)\s+(?:мою |новые |последние )?(?:почту|входящие(?: письма)?|письма(?: на почте)?)|что (?:нового )?(?:на почте|во входящих)|есть (?:ли )?новые письма""",
    RegexOption.IGNORE_CASE,
)
private val address = Regex("""(?<!\S)[\w.+%-]+@[\w.-]+\.[\p{L}]{2,}(?!\S)""")
private val number = Regex("""(?<!\S)\+?\d[\d ()-]{5,}\d(?!\S)""")

internal fun isMailCommand(text: String) = addCommand.containsMatchIn(text) ||
    inboxCommand.matches(text.trimEnd('.', '!', '?'))

internal fun parseContact(line: String): Contact? {
    val cleaned = line.trim().trimEnd('.', '!').replace(Regex("""(?i)\b(?:имя|роль|телефон|тел|почта|email)\s*[:.]\s*"""), " ")
    val fields = cleaned.replace(Regex("""[,;<>]"""), " ")
    val email = address.find(fields)?.value.orEmpty()
    val phone = number.find(fields)?.value.orEmpty()
    if (email.isEmpty() && phone.isEmpty()) return null
    if (email.length > 320 || phone.isNotEmpty() && phone.count(Char::isDigit) !in 7..15) return null
    var rest = cleaned
    if (email.isNotEmpty()) rest = rest.replaceFirst(email, "")
    if (phone.isNotEmpty()) rest = rest.replaceFirst(phone, "")
    rest = rest.replace(Regex("""(?i)\b(?:телефон|тел|почта|email)\b"""), "")
        .trim(' ', ',', ';', '<', '>', '\t')
    val parts = rest.split(Regex("""\s*[,;–—]\s*""")).filter(String::isNotBlank)
    if (parts.size !in 1..2 || parts.any { it.none(Char::isLetter) || it.length > 200 || !it.matches(Regex("""[\p{L} .'-]+""")) }) return null
    return Contact(name = parts.first(), role = parts.getOrElse(1) { "Сотрудник" }, phone = phone, email = email)
}

internal fun Contact.duplicates(other: Contact): Boolean {
    fun digits(value: String) = value.filter(Char::isDigit).replace(Regex("^8(?=\\d{10}$)"), "7")
    return email.isNotBlank() && email.equals(other.email.trim(), true) ||
        phone.isNotBlank() && digits(phone) == digits(other.phone)
}

@Serializable
internal data class InboxLetter(val sender: String, val subject: String, val summary: String)

@Serializable
internal data class Inbox(val validity: Long, val latest: Long, val letters: List<InboxLetter>) {
    fun overview() = if (letters.isEmpty()) "Входящих писем нет." else
        letters.joinToString("\n\n", prefix = "Последние входящие письма\n\n") {
            "От кого — ${it.sender}\n${it.subject}\n${it.summary}"
        }

    fun hasNew(previous: String?, key: String) = previous?.substringBeforeLast(':') == "$key:$validity" &&
        latest > (previous.substringAfterLast(':').toLongOrNull() ?: Long.MAX_VALUE)
}

internal class MailCommands(private val settings: SettingsRepository, private val identity: AssistantIdentity) {
    suspend fun reply(text: String): String {
        val command = addCommand.find(text)
        if (command == null) {
            if (!settings.current().chatHistoryOnServer) return "Для входящей почты включите серверную историю чата."
            identity.ensureConnected()
            return inbox(identity.conversationScope(), 5).overview()
        }
        val lines = text.drop(command.value.length).lines().filter(String::isNotBlank)
        val contacts = lines.mapNotNull(::parseContact)
        if (contacts.size != lines.size || lines.size !in 1..20) {
            return "Ничего не добавил. Напишите «Добавь контакт Иван Петров, механик, ivan@example.org». " +
                "Можно указать телефон. Для нескольких контактов укажите каждого с новой строки."
        }
        val results = mutableListOf<String>()
        settings.update { current ->
            val list = current.contacts.toMutableList()
            for (contact in contacts) {
                results += when {
                    list.any(contact::duplicates) -> "${contact.name} — телефон или почта уже есть в контактах."
                    list.size >= 500 -> "${contact.name} — достигнут предел контактов."
                    else -> {
                        list.add(contact)
                        "Добавил в контакты — ${contact.name}, ${contact.role}."
                    }
                }
            }
            current.copy(contacts = list)
        }
        return results.joinToString("\n")
    }

    private suspend fun inbox(owner: String, limit: Int): Inbox {
        val result = identity.personalRequest(owner, "GET", listOf("v2", "emails", "inbox"),
            query = mapOf("limit" to limit.toString()))
        return StandRequests.decode(Inbox.serializer(), result.body)
    }

    suspend fun check(notify: () -> Unit) {
        val owner = identity.conversationScope()
        val key = MessageDigest.getInstance("SHA-256").digest(owner.toByteArray()).joinToString("") { "%02x".format(it) }
        val status = inbox(owner, 0)
        val previous = settings.inboxCursor()
        if (status.hasNew(previous, key)) notify()
        if (status.hasNew(previous, key) || previous == null || !previous.startsWith("$key:${status.validity}:")) {
            settings.saveInboxCursor("$key:${status.validity}:${status.latest}")
        }
    }
}

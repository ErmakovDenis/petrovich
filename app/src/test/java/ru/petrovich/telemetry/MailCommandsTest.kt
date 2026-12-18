package ru.petrovich.telemetry

import java.io.File
import ru.petrovich.telemetry.data.api.ApiFactory
import org.junit.Assert.*
import org.junit.Test
import ru.petrovich.telemetry.chat.*

class MailCommandsTest {
    @Test fun explicitCommandsOnly() {
        assertTrue(isMailCommand("Петрович, добавь в контакты Иван, механик, ivan@example.org"))
        assertTrue(isMailCommand("Разбери входящие письма"))
        assertFalse(isMailCommand("Не добавь контакт Иван"))
        assertFalse(isMailCommand("Напиши письмо Ивану"))
        assertFalse(isMailCommand("Иван, ivan@example.org"))
    }

    @Test fun contacts() {
        val contact = parseContact("Иван Петров, Механик, +7 (900) 123-45-67, ivan@example.org")!!
        assertEquals("Иван Петров", contact.name)
        assertEquals("Механик", contact.role)
        assertEquals("ivan@example.org", contact.email)
        assertTrue(contact.duplicates(parseContact("Иван 89001234567")!!))
        assertTrue(contact.duplicates(parseContact("Иван IVAN@example.org")!!))
        assertNull(parseContact("Иван, broken@"))
        assertNull(parseContact("Иван, a@example.org, b@example.org"))
    }

    @Test fun inboxContract() {
        val raw = File(TripTablesGolden.repoRoot(), "testdata/contract/inbox-response.json").readText()
        val inbox = ApiFactory.json.decodeFromString(Inbox.serializer(), raw)
        assertEquals(23L, inbox.latest)
        assertTrue(inbox.overview().contains("Прошу ответить до 15 часов."))
    }

    @Test fun inboxCursor() {
        val inbox = Inbox(1, 23, emptyList())
        assertFalse(inbox.hasNew(null, "a"))
        assertFalse(inbox.hasNew("a:1:23", "a"))
        assertFalse(inbox.hasNew("b:1:22", "a"))
        assertFalse(inbox.hasNew("a:2:22", "a"))
        assertTrue(inbox.hasNew("a:1:22", "a"))
    }
}

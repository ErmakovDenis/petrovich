package ru.petrovich.telemetry

import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.preferencesOf
import org.junit.Assert.*
import org.junit.Test
import ru.petrovich.telemetry.data.settings.AppSettings
import ru.petrovich.telemetry.data.settings.serverChatHistoryEnabled

class MemorySettingsTest {
    @Test fun missingHistorySettingEnablesMemoryButExplicitRefusalSurvives() {
        val key = booleanPreferencesKey("server_chat_history")
        assertTrue(emptyPreferences().serverChatHistoryEnabled())
        assertFalse(preferencesOf(key to false).serverChatHistoryEnabled())
        assertTrue(preferencesOf(key to true).serverChatHistoryEnabled())
    }

    @Test fun defaultHistoryNeedsServerAndAllowsExplicitOptOut() {
        val settings = AppSettings(serverUrl = "https://stand.example")
        assertTrue(settings.chatHistoryOnServer)
        assertFalse(settings.copy(serverChatHistory = false).chatHistoryOnServer)
        assertFalse(settings.copy(serverUrl = "").chatHistoryOnServer)
    }
}

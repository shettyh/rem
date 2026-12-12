package com.shettyh.rem.reminders

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.shettyh.rem.contracts.ReminderPreferences
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import java.io.IOException

/**
 * Storage abstraction for daily study reminder preferences so [DailyReminderScheduler]
 * can be backed by AndroidX DataStore in production and an in-memory store in fast tests.
 */
interface ReminderPrefsStorage {
    val flow: Flow<ReminderPreferences>

    suspend fun readCurrent(): ReminderPreferences
    suspend fun update(transform: (ReminderPreferences) -> ReminderPreferences): ReminderPreferences
}

class InMemoryReminderPrefsStorage(
    initial: ReminderPreferences = ReminderPreferences(),
) : ReminderPrefsStorage {
    private val state = MutableStateFlow(sanitize(initial))

    override val flow: Flow<ReminderPreferences> = state

    override suspend fun readCurrent(): ReminderPreferences = state.value

    override suspend fun update(
        transform: (ReminderPreferences) -> ReminderPreferences,
    ): ReminderPreferences {
        val next = sanitize(transform(state.value))
        state.value = next
        return next
    }

    private fun sanitize(prefs: ReminderPreferences): ReminderPreferences = prefs.copy(
        hour = prefs.hour.coerceIn(0, 23),
        minute = prefs.minute.coerceIn(0, 59),
    )
}

private val Context.reminderPrefsDataStore: DataStore<Preferences> by preferencesDataStore(
    name = DataStoreReminderPrefsStorage.DATASTORE_NAME,
    corruptionHandler = ReplaceFileCorruptionHandler { emptyPreferences() },
)

class DataStoreReminderPrefsStorage(
    context: Context,
) : ReminderPrefsStorage {
    private val dataStore = context.applicationContext.reminderPrefsDataStore

    override val flow: Flow<ReminderPreferences> = dataStore.data
        .catch { err ->
            if (err is IOException) emit(emptyPreferences()) else throw err
        }
        .map { prefs -> prefs.toReminderPreferences() }

    override suspend fun readCurrent(): ReminderPreferences = flow.first()

    override suspend fun update(
        transform: (ReminderPreferences) -> ReminderPreferences,
    ): ReminderPreferences {
        var result = ReminderPreferences()
        dataStore.edit { mutable ->
            val current = mutable.toReminderPreferences()
            val updated = transform(current)
            val safeHour = updated.hour.coerceIn(0, 23)
            val safeMinute = updated.minute.coerceIn(0, 59)
            mutable[KEY_ENABLED] = updated.enabled
            mutable[KEY_HOUR] = safeHour
            mutable[KEY_MINUTE] = safeMinute
            result = ReminderPreferences(
                enabled = updated.enabled,
                hour = safeHour,
                minute = safeMinute,
            )
        }
        return result
    }

    private fun Preferences.toReminderPreferences(): ReminderPreferences = ReminderPreferences(
        enabled = this[KEY_ENABLED] ?: false,
        hour = (this[KEY_HOUR] ?: DEFAULT_HOUR).coerceIn(0, 23),
        minute = (this[KEY_MINUTE] ?: DEFAULT_MINUTE).coerceIn(0, 59),
    )

    companion object {
        const val DATASTORE_NAME = "rem_reminder_preferences"
        const val DEFAULT_HOUR = 9
        const val DEFAULT_MINUTE = 0

        private val KEY_ENABLED = booleanPreferencesKey("enabled")
        private val KEY_HOUR = intPreferencesKey("hour")
        private val KEY_MINUTE = intPreferencesKey("minute")
    }
}

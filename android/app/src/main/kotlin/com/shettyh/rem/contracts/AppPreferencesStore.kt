package com.shettyh.rem.contracts

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStoreFile
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import java.io.IOException

data class AppPreferences(
    val appearance: AppAppearance = AppAppearance.System,
    val cardTextSize: CardTextSize = CardTextSize.Default,
    val hasCompletedOnboarding: Boolean = false,
    val lastSelectedDeckId: String? = null,
)

interface AppPreferencesStore {
    val preferences: StateFlow<AppPreferences>

    suspend fun setAppearance(appearance: AppAppearance)
    suspend fun setCardTextSize(size: CardTextSize)
    suspend fun setHasCompletedOnboarding(completed: Boolean)
    suspend fun setLastSelectedDeckId(deckId: String?)
}

class InMemoryAppPreferencesStore(
    initial: AppPreferences = AppPreferences(),
) : AppPreferencesStore {
    private val _preferences = MutableStateFlow(initial)
    override val preferences: StateFlow<AppPreferences> = _preferences.asStateFlow()

    override suspend fun setAppearance(appearance: AppAppearance) {
        _preferences.value = _preferences.value.copy(appearance = appearance)
    }

    override suspend fun setCardTextSize(size: CardTextSize) {
        _preferences.value = _preferences.value.copy(cardTextSize = size)
    }

    override suspend fun setHasCompletedOnboarding(completed: Boolean) {
        _preferences.value = _preferences.value.copy(hasCompletedOnboarding = completed)
    }

    override suspend fun setLastSelectedDeckId(deckId: String?) {
        _preferences.value = _preferences.value.copy(lastSelectedDeckId = deckId)
    }
}

class DataStoreAppPreferencesStore(
    context: Context,
    scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) : AppPreferencesStore {

    private val dataStore: DataStore<Preferences> = PreferenceDataStoreFactory.create(
        produceFile = { context.applicationContext.preferencesDataStoreFile(DATASTORE_NAME) },
    )

    override val preferences: StateFlow<AppPreferences> = dataStore.data
        .catch { err -> if (err is IOException) emit(emptyPreferences()) else throw err }
        .map { prefs ->
            AppPreferences(
                appearance = AppAppearance.fromKey(prefs[KEY_APPEARANCE]),
                cardTextSize = CardTextSize.fromKey(prefs[KEY_CARD_TEXT_SIZE]),
                hasCompletedOnboarding = prefs[KEY_ONBOARDING_COMPLETED] ?: false,
                lastSelectedDeckId = prefs[KEY_LAST_DECK_ID],
            )
        }
        .stateIn(
            scope = scope,
            started = SharingStarted.Eagerly,
            initialValue = AppPreferences(),
        )

    override suspend fun setAppearance(appearance: AppAppearance) {
        dataStore.edit { it[KEY_APPEARANCE] = appearance.key }
    }

    override suspend fun setCardTextSize(size: CardTextSize) {
        dataStore.edit { it[KEY_CARD_TEXT_SIZE] = size.key }
    }

    override suspend fun setHasCompletedOnboarding(completed: Boolean) {
        dataStore.edit { it[KEY_ONBOARDING_COMPLETED] = completed }
    }

    override suspend fun setLastSelectedDeckId(deckId: String?) {
        dataStore.edit { prefs ->
            if (deckId == null) prefs.remove(KEY_LAST_DECK_ID)
            else prefs[KEY_LAST_DECK_ID] = deckId
        }
    }

    companion object {
        const val DATASTORE_NAME = "rem_app_preferences"
        private val KEY_APPEARANCE = stringPreferencesKey("appearance")
        private val KEY_CARD_TEXT_SIZE = stringPreferencesKey("card_text_size")
        private val KEY_ONBOARDING_COMPLETED = booleanPreferencesKey("onboarding_completed")
        private val KEY_LAST_DECK_ID = stringPreferencesKey("last_selected_deck_id")
    }
}

package com.shettyh.rem.contracts

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class ReminderPreferences(
    val enabled: Boolean = false,
    val hour: Int = 9,
    val minute: Int = 0,
)

interface ReminderCoordinator {
    val preferences: StateFlow<ReminderPreferences>

    suspend fun setEnabled(enabled: Boolean)
    suspend fun setTime(hour: Int, minute: Int)
    suspend fun rescheduleIfEnabled()
}

class NoOpReminderCoordinator : ReminderCoordinator {
    private val _preferences = MutableStateFlow(ReminderPreferences())
    override val preferences: StateFlow<ReminderPreferences> = _preferences.asStateFlow()

    override suspend fun setEnabled(enabled: Boolean) {
        _preferences.value = _preferences.value.copy(enabled = enabled)
    }

    override suspend fun setTime(hour: Int, minute: Int) {
        _preferences.value = _preferences.value.copy(hour = hour, minute = minute)
    }

    override suspend fun rescheduleIfEnabled() = Unit
}

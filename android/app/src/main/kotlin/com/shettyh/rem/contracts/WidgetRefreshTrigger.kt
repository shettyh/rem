package com.shettyh.rem.contracts

interface WidgetRefreshTrigger {
    suspend fun refreshWidgets()
    fun requestRefreshAsync()
}

class NoOpWidgetRefreshTrigger : WidgetRefreshTrigger {
    var refreshCount: Int = 0
        private set

    override suspend fun refreshWidgets() {
        refreshCount++
    }

    override fun requestRefreshAsync() {
        refreshCount++
    }
}

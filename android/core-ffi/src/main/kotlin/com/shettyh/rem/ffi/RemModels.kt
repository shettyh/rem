package com.shettyh.rem.ffi

/**
 * Pure-Kotlin domain models and exception hierarchy bridging `uniffi.rem_ffi` to `:app`.
 * Keeping `:app` insulated from UniFFI/JNA classes lets host-JVM and Robolectric tests run
 * without touching Android Bionic `.so` libraries.
 */

enum class GradeModel {
    Again,
    Hard,
    Good,
    Easy,
}

enum class LeechNoticeModel {
    Tagged,
    Suspended,
}

enum class SyncModeModel {
    Local,
    Cloud,
}

enum class OAuthProviderModel {
    Apple,
    Google,
}

enum class InsertionOrderModel {
    Sequential,
    Random,
}

enum class LeechActionModel {
    Tag,
    Suspend,
}

enum class CustomStudyModeModel {
    StudyAhead,
    IncreaseNew,
    ReviewForgotten,
    PreviewNew,
}

enum class EntitlementStateModel {
    SelfHosted,
    None,
    Trialing,
    Active,
    PastDue,
    Expired,
}

sealed class DeckIconPatch {
    data class Set(val icon: String) : DeckIconPatch()
    data object Clear : DeckIconPatch()
}

data class DeckSettingsModel(
    val newPerDay: UInt = 20u,
    val maxReviews: UInt = 200u,
    val learnSteps: String = "1m 10m",
    val insertionOrder: InsertionOrderModel = InsertionOrderModel.Sequential,
    val relearnSteps: String = "10m",
    val minimumInterval: UInt = 1u,
    val leechThreshold: UInt = 8u,
    val leechAction: LeechActionModel = LeechActionModel.Tag,
    val buryRelated: Boolean = true,
    val showTimer: Boolean = false,
    val desiredRetention: Double = 0.90,
    val maximumInterval: UInt = 36500u,
    val hasPersonalizedWeights: Boolean = false,
)

data class DeckSettingsPatch(
    val newPerDay: UInt,
    val maxReviews: UInt,
    val learnSteps: String,
    val insertionOrder: InsertionOrderModel,
    val relearnSteps: String,
    val minimumInterval: UInt,
    val leechThreshold: UInt,
    val leechAction: LeechActionModel,
    val buryRelated: Boolean,
    val showTimer: Boolean,
    val desiredRetention: Double,
    val maximumInterval: UInt,
)

data class DeckFsrsStatusModel(
    val hasPersonalizedWeights: Boolean,
    val reviewCount: UInt,
    val canOptimize: Boolean,
)

data class DeckModel(
    val id: String,
    val name: String,
    val color: String,
    val icon: String?,
    val createdAt: Long,
    val updatedAt: Long,
    val desiredRetention: Double,
    val newPerDay: UInt,
    val maxReviews: UInt,
    val settings: DeckSettingsModel,
)

data class DeckSummaryModel(
    val id: String,
    val name: String,
    val color: String,
    val icon: String?,
    val totalCards: UInt,
    val dueCount: UInt,
    val newDueCount: UInt,
    val masteredRatio: Double,
    val desiredRetention: Double,
)

data class TodaySummaryModel(
    val totalDue: UInt,
    val newDue: UInt,
    val reviewDue: UInt,
    val estimatedMinutes: UInt,
    val reviewedToday: UInt,
    val recallTodayPercent: UInt?,
    val currentStreakDays: UInt,
    val decks: List<DeckSummaryModel>,
)

data class DraftSourceModel(
    val locator: String,
    val label: String?,
)

data class CardModel(
    val id: String,
    val deckId: String,
    val front: String,
    val back: String,
    val tags: List<String>,
    val suspended: Boolean,
    val createdAt: Long,
    val updatedAt: Long,
    val due: Long,
    val state: UByte,
    val reps: UInt,
    val lapses: UInt,
    val assetHashes: List<String>,
    val rationale: String?,
    val sources: List<DraftSourceModel>,
    val proposedBy: String?,
    val siblingGroupId: String?,
    val clozeIndex: UInt?,
)

data class CardSearchHitModel(
    val card: CardModel,
    val deckName: String,
    val deckColor: String,
    val deckIcon: String?,
)

data class AssetDataModel(
    val hash: String,
    val mime: String,
    val bytes: ByteArray,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is AssetDataModel) return false
        return hash == other.hash && mime == other.mime && bytes.contentEquals(other.bytes)
    }

    override fun hashCode(): Int {
        var result = hash.hashCode()
        result = 31 * result + mime.hashCode()
        result = 31 * result + bytes.contentHashCode()
        return result
    }
}

data class GradeIntervalsModel(
    val again: String,
    val hard: String,
    val good: String,
    val easy: String,
)

data class StudyViewModelData(
    val current: CardModel?,
    val deckName: String?,
    val revealed: Boolean,
    val intervals: GradeIntervalsModel?,
    val reviewed: UInt,
    val remaining: UInt,
    val preview: Boolean,
    val canUndo: Boolean,
    val showTimer: Boolean,
    val leechNotice: LeechNoticeModel?,
)

data class StudyGradeOutcomeModel(
    val conflictCardId: String?,
    val view: StudyViewModelData,
)

data class ApkgImportPreviewModel(
    val added: List<String>,
    val replaced: List<String>,
    val totalCards: UInt,
    val mediaCount: UInt,
    val reviewLogs: UInt,
    val warnings: List<String>,
)

data class ApkgImportResultModel(
    val added: List<String>,
    val replaced: List<String>,
    val importedCards: UInt,
    val importedReviews: UInt,
    val importedMedia: UInt,
    val warnings: List<String>,
)

data class BackupPreviewModel(
    val added: List<String>,
    val replaced: List<String>,
    val totalCards: UInt,
)

data class ImportResultModel(
    val added: List<String>,
    val replaced: List<String>,
)

data class DailyActivityModel(
    val day: String,
    val count: UInt,
)

data class ForecastDayModel(
    val day: String,
    val timestampMs: Long,
    val count: UInt,
)

data class DeckStatsModel(
    val deckId: String,
    val deckName: String,
    val deckColor: String,
    val deckIcon: String?,
    val reviews: UInt,
    val recallRatePercent: UInt?,
)

data class StatsModel(
    val reviews: UInt,
    val recallRatePercent: UInt?,
    val currentStreakDays: UInt,
    val activeDays: UInt,
    val dailyActivity: List<DailyActivityModel>,
    val againCount: UInt,
    val hardCount: UInt,
    val goodCount: UInt,
    val easyCount: UInt,
    val byDeck: List<DeckStatsModel>,
    val upcoming7d: List<ForecastDayModel>,
)

data class StorageSummaryModel(
    val totalDecks: UInt,
    val totalCards: UInt,
    val assetCount: ULong,
    val assetBytes: ULong,
)

data class AuthProvidersModel(
    val google: Boolean,
    val apple: Boolean,
    val devToken: Boolean,
    val subscriptionRequired: Boolean,
    val upgradeUrl: String?,
)

data class OAuthStartModel(
    val authorizeUrl: String,
    val state: String,
    val pkceVerifier: String,
    val redirectUri: String,
)

data class ConnectResultModel(
    val accountId: String,
    val email: String?,
    val provider: String,
    val serverUrl: String,
    val enqueuedBootstrapOps: UInt,
)

data class SyncStatusModel(
    val mode: SyncModeModel,
    val signedIn: Boolean,
    val serverUrl: String?,
    val defaultServerUrl: String,
    val accountId: String?,
    val email: String?,
    val provider: String?,
    val pendingOutboxCount: ULong,
    val lastSeq: ULong,
)

data class SyncReportModel(
    val uploadedAssets: UInt,
    val pushedOps: UInt,
    val pulledOps: UInt,
    val appliedOps: UInt,
    val downloadedAssets: UInt,
    val latestSeq: ULong,
)

data class PokeAuthModel(
    val serverUrl: String,
    val deviceId: String,
    val accessToken: String,
)

data class EntitlementInfoModel(
    val state: EntitlementStateModel,
    val syncEnabled: Boolean,
    val provider: String?,
    val plan: String?,
    val expiresAt: Long?,
    val cancelAtPeriodEnd: Boolean,
    val canStartTrial: Boolean,
    val trialDays: UInt,
    val priceDisplay: String,
    val canSubscribePolar: Boolean,
    val canManageBilling: Boolean,
)

data class AccountProfileModel(
    val id: String,
    val email: String?,
    val providers: List<String>,
    val authMethod: String,
    val syncEnabled: Boolean,
    val entitlement: EntitlementInfoModel?,
)

sealed class RemEngineException(
    override val message: String,
    cause: Throwable? = null,
) : Exception(message, cause) {
    class Storage(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class InvalidInput(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class NotFound(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class Conflict(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class NotConfigured(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class NotAuthenticated(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class AccountMismatch(
        val boundServerUrl: String,
        val boundAccountId: String,
        val incomingServerUrl: String,
        val incomingAccountId: String,
        cause: Throwable? = null,
    ) : RemEngineException(
        "Collection is already bound to account $boundAccountId on $boundServerUrl; " +
            "cannot switch to $incomingAccountId on $incomingServerUrl without resetting sync binding",
        cause,
    )

    class SubscriptionRequired(
        message: String,
        val upgradeUrl: String?,
        cause: Throwable? = null,
    ) : RemEngineException(message, cause)

    class Network(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class CredentialStore(message: String, cause: Throwable? = null) : RemEngineException(message, cause)
    class Sync(
        message: String,
        val httpStatus: Int? = extractHttpStatus(message),
        val errorCode: String? = extractErrorCode(message),
        cause: Throwable? = null,
    ) : RemEngineException(message, cause) {
        val isTerminalBillingRejection: Boolean
            get() = httpStatus == 400 || httpStatus == 403 || httpStatus == 409
    }

    companion object {
        private val HTTP_STATUS_REGEX = Regex("""HTTP\s+(\d{3})""")
        private val ERROR_CODE_REGEX = Regex("""\[([a-zA-Z0-9_.-]+)]""")

        fun extractHttpStatus(message: String): Int? =
            HTTP_STATUS_REGEX.find(message)?.groupValues?.getOrNull(1)?.toIntOrNull()

        fun extractErrorCode(message: String): String? =
            ERROR_CODE_REGEX.find(message)?.groupValues?.getOrNull(1)
    }
}

package com.shettyh.rem.ffi

import android.content.Context
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.rem_ffi.AccountProfileDto
import uniffi.rem_ffi.ApkgImportPreviewDto
import uniffi.rem_ffi.ApkgImportResultDto
import uniffi.rem_ffi.AssetDataDto
import uniffi.rem_ffi.AuthProvidersDto
import uniffi.rem_ffi.BackupPreviewDto
import uniffi.rem_ffi.CardDto
import uniffi.rem_ffi.CardSearchHitDto
import uniffi.rem_ffi.ConnectResultDto
import uniffi.rem_ffi.CustomStudyModeDto
import uniffi.rem_ffi.DailyActivityDto
import uniffi.rem_ffi.DeckDto
import uniffi.rem_ffi.DeckFsrsStatusDto
import uniffi.rem_ffi.DeckIconPatchDto
import uniffi.rem_ffi.DeckSettingsDto
import uniffi.rem_ffi.DeckSettingsPatchDto
import uniffi.rem_ffi.DeckStatsDto
import uniffi.rem_ffi.DeckSummaryDto
import uniffi.rem_ffi.DraftSourceDto
import uniffi.rem_ffi.EntitlementInfoDto
import uniffi.rem_ffi.EntitlementStateDto
import uniffi.rem_ffi.FfiCredentialStore
import uniffi.rem_ffi.ForecastDayDto
import uniffi.rem_ffi.GradeDto
import uniffi.rem_ffi.GradeIntervalsDto
import uniffi.rem_ffi.ImportResultDto
import uniffi.rem_ffi.InsertionOrderDto
import uniffi.rem_ffi.LeechActionDto
import uniffi.rem_ffi.LeechNoticeDto
import uniffi.rem_ffi.OAuthProviderDto
import uniffi.rem_ffi.OAuthStartDto
import uniffi.rem_ffi.PokeAuthDto
import uniffi.rem_ffi.RemClient
import uniffi.rem_ffi.RemFfiException
import uniffi.rem_ffi.RemStudySession
import uniffi.rem_ffi.StatsDto
import uniffi.rem_ffi.StorageSummaryDto
import uniffi.rem_ffi.StudyGradeOutcomeDto
import uniffi.rem_ffi.StudyViewDto
import uniffi.rem_ffi.SyncModeDto
import uniffi.rem_ffi.SyncReportDto
import uniffi.rem_ffi.SyncStatusDto
import uniffi.rem_ffi.TodaySummaryDto
import java.io.File

interface StudySessionHandle : AutoCloseable {
    suspend fun currentView(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    suspend fun reveal(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    suspend fun grade(
        grade: GradeModel,
        nowMs: Long = System.currentTimeMillis(),
    ): StudyGradeOutcomeModel

    suspend fun undoLastGrade(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    suspend fun suspendCurrent(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    suspend fun advancePreview(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    suspend fun reloadCurrent(nowMs: Long = System.currentTimeMillis()): StudyViewModelData
    override fun close()
}

interface RemEngine {
    suspend fun defaultCloudServerUrl(): String
    suspend fun getTodaySummary(nowMs: Long = System.currentTimeMillis()): TodaySummaryModel
    suspend fun listDecks(): List<DeckModel>
    suspend fun getDeck(id: String): DeckModel?
    suspend fun createDeck(
        name: String,
        color: String?,
        icon: String?,
        nowMs: Long = System.currentTimeMillis(),
    ): DeckModel

    suspend fun updateDeck(
        id: String,
        name: String?,
        color: String?,
        icon: DeckIconPatch?,
        settings: DeckSettingsPatch?,
        nowMs: Long = System.currentTimeMillis(),
    ): DeckModel

    suspend fun deleteDeck(id: String, nowMs: Long = System.currentTimeMillis())
    suspend fun deleteDeckTree(path: String, nowMs: Long = System.currentTimeMillis()): List<String>
    suspend fun getDeckFsrsStatus(deckId: String): DeckFsrsStatusModel
    suspend fun optimizeDeckFsrs(deckId: String, nowMs: Long = System.currentTimeMillis()): DeckModel
    suspend fun resetDeckFsrs(deckId: String, nowMs: Long = System.currentTimeMillis()): DeckModel
    suspend fun listCards(deckId: String?): List<CardModel>
    suspend fun getCard(id: String): CardModel?
    suspend fun createCardOrCloze(
        deckId: String,
        front: String,
        back: String,
        tags: List<String>,
        nowMs: Long = System.currentTimeMillis(),
    ): List<CardModel>

    suspend fun updateCard(
        id: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        suspended: Boolean?,
        nowMs: Long = System.currentTimeMillis(),
    ): CardModel

    suspend fun updateClozeNote(
        noteId: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        nowMs: Long = System.currentTimeMillis(),
    ): List<CardModel>

    suspend fun deleteCard(id: String, nowMs: Long = System.currentTimeMillis())
    suspend fun searchCards(
        query: String,
        deckId: String?,
        limit: UInt = 100u,
    ): List<CardSearchHitModel>

    suspend fun putAsset(
        bytes: ByteArray,
        mimeType: String,
        nowMs: Long = System.currentTimeMillis(),
    ): String

    suspend fun getAsset(hash: String): AssetDataModel?
    suspend fun getStorageSummary(): StorageSummaryModel
    suspend fun sweepOrphanAssets(nowMs: Long = System.currentTimeMillis()): UInt
    suspend fun startStudySession(
        deckId: String?,
        customMode: CustomStudyModeModel? = null,
        customValue: UInt? = null,
        nowMs: Long = System.currentTimeMillis(),
    ): StudySessionHandle

    suspend fun getStats(
        days: UInt,
        deckId: String?,
        nowMs: Long = System.currentTimeMillis(),
    ): StatsModel

    suspend fun exportBackupJson(nowMs: Long = System.currentTimeMillis()): String
    suspend fun previewBackupJson(json: String): BackupPreviewModel
    suspend fun importBackupJson(
        json: String,
        replaceExisting: Boolean,
        nowMs: Long = System.currentTimeMillis(),
    ): ImportResultModel

    suspend fun previewApkgPath(path: String): ApkgImportPreviewModel
    suspend fun importApkgPath(
        path: String,
        nowMs: Long = System.currentTimeMillis(),
    ): ApkgImportResultModel

    suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel
    suspend fun beginOAuth(serverUrl: String, provider: OAuthProviderModel): OAuthStartModel
    suspend fun finishOAuth(
        serverUrl: String,
        code: String,
        pkceVerifier: String,
        resetExistingBinding: Boolean,
        nowMs: Long = System.currentTimeMillis(),
    ): ConnectResultModel

    suspend fun connectDevToken(
        serverUrl: String,
        token: String,
        resetExistingBinding: Boolean,
        nowMs: Long = System.currentTimeMillis(),
    ): ConnectResultModel

    suspend fun syncStatus(): SyncStatusModel
    suspend fun syncNow(nowMs: Long = System.currentTimeMillis()): SyncReportModel
    suspend fun preparePokeAuth(
        nowMs: Long = System.currentTimeMillis(),
        forceRefresh: Boolean = false,
    ): PokeAuthModel

    suspend fun fetchAccount(nowMs: Long = System.currentTimeMillis()): AccountProfileModel
    suspend fun startTrial(nowMs: Long = System.currentTimeMillis()): AccountProfileModel
    suspend fun verifyGooglePurchase(
        purchaseToken: String,
        productId: String,
        nowMs: Long = System.currentTimeMillis(),
    ): AccountProfileModel

    suspend fun signOut(nowMs: Long = System.currentTimeMillis())
    suspend fun deleteCloudAccount(nowMs: Long = System.currentTimeMillis())
}

/**
 * Production [RemEngine] backed by UniFFI [RemClient].
 *
 * - Never loads `librem_ffi.so`, initializes TLS, or opens SQLite in the constructor.
 * - On the first engine call, bootstraps `AndroidTlsInit.init(appContext)` once on [ioDispatcher]
 *   and opens `filesDir/rem/rem.sqlite` under a coroutine [Mutex].
 * - Serializes all SQLite/network FFI calls cleanly via [ioDispatcher] + [Mutex].
 */
class NativeRemEngine(
    context: Context,
    private val credentialStore: FfiCredentialStore = AndroidCredentialStore(context),
    private val dbFile: File = File(File(context.applicationContext.filesDir, "rem"), "rem.sqlite"),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val nativeBootstrap: (Context) -> Unit = { ctx -> AndroidTlsInit.init(ctx) },
) : RemEngine, AutoCloseable {

    private val appContext = context.applicationContext ?: context
    private val mutex = Mutex()

    @Volatile
    private var client: RemClient? = null

    @Volatile
    private var closed: Boolean = false

    private suspend fun <T> withClient(block: (RemClient) -> T): T = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                val active = ensureClientLocked()
                block(active)
            } catch (e: RemFfiException) {
                throw e.toEngineException()
            }
        }
    }

    private fun ensureClientLocked(): RemClient {
        if (closed) {
            throw RemEngineException.Storage("RemEngine has been closed")
        }
        client?.let { return it }
        nativeBootstrap(appContext)
        dbFile.parentFile?.mkdirs()
        val opened = RemClient.open(dbFile.absolutePath, credentialStore)
        client = opened
        return opened
    }

    override fun close() {
        closed = true
        if (mutex.tryLock()) {
            try {
                val current = client
                client = null
                current?.close()
            } finally {
                mutex.unlock()
            }
        }
    }

    suspend fun closeAsync() = withContext(ioDispatcher) {
        mutex.withLock {
            closed = true
            val current = client
            client = null
            current?.close()
        }
    }

    override suspend fun defaultCloudServerUrl(): String = withClient {
        it.defaultCloudServerUrl()
    }

    override suspend fun getTodaySummary(nowMs: Long): TodaySummaryModel = withClient {
        it.getTodaySummary(nowMs).toModel()
    }

    override suspend fun listDecks(): List<DeckModel> = withClient {
        it.listDecks().map { dto -> dto.toModel() }
    }

    override suspend fun getDeck(id: String): DeckModel? = withClient {
        it.getDeck(id)?.toModel()
    }

    override suspend fun createDeck(
        name: String,
        color: String?,
        icon: String?,
        nowMs: Long,
    ): DeckModel = withClient {
        it.createDeck(name, color, icon, nowMs).toModel()
    }

    override suspend fun updateDeck(
        id: String,
        name: String?,
        color: String?,
        icon: DeckIconPatch?,
        settings: DeckSettingsPatch?,
        nowMs: Long,
    ): DeckModel = withClient {
        it.updateDeck(
            id = id,
            name = name,
            color = color,
            icon = icon?.toFfi(),
            settings = settings?.toFfi(),
            nowMs = nowMs,
        ).toModel()
    }

    override suspend fun deleteDeck(id: String, nowMs: Long) {
        withClient { it.deleteDeck(id, nowMs) }
    }

    override suspend fun deleteDeckTree(path: String, nowMs: Long): List<String> = withClient {
        it.deleteDeckTree(path, nowMs)
    }

    override suspend fun getDeckFsrsStatus(deckId: String): DeckFsrsStatusModel = withClient {
        it.getDeckFsrsStatus(deckId).toModel()
    }

    override suspend fun optimizeDeckFsrs(deckId: String, nowMs: Long): DeckModel = withClient {
        it.optimizeDeckFsrs(deckId, nowMs).toModel()
    }

    override suspend fun resetDeckFsrs(deckId: String, nowMs: Long): DeckModel = withClient {
        it.resetDeckFsrs(deckId, nowMs).toModel()
    }

    override suspend fun listCards(deckId: String?): List<CardModel> = withClient { c ->
        if (deckId != null) {
            c.listCards(deckId).map { it.toModel() }
        } else {
            c.listDecks().flatMap { deck -> c.listCards(deck.id).map { it.toModel() } }
        }
    }

    override suspend fun getCard(id: String): CardModel? = withClient {
        it.getCard(id)?.toModel()
    }

    override suspend fun createCardOrCloze(
        deckId: String,
        front: String,
        back: String,
        tags: List<String>,
        nowMs: Long,
    ): List<CardModel> = withClient {
        it.createCardOrCloze(deckId, front, back, tags, nowMs).map { dto -> dto.toModel() }
    }

    override suspend fun updateCard(
        id: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        suspended: Boolean?,
        nowMs: Long,
    ): CardModel = withClient { c ->
        c.updateCard(
            id = id,
            front = front,
            back = back,
            tags = tags,
            suspended = suspended,
            nowMs = nowMs,
        )
        c.getCard(id)?.toModel()
            ?: throw RemEngineException.NotFound("Card $id not found after update")
    }

    override suspend fun updateClozeNote(
        noteId: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        nowMs: Long,
    ): List<CardModel> = withClient { c ->
        val existing = c.getCard(noteId)
            ?: throw RemEngineException.NotFound("Cloze note card $noteId not found")
        c.updateClozeNote(
            cardId = noteId,
            front = front ?: existing.front,
            back = back ?: existing.back,
            tags = tags ?: existing.tags,
            nowMs = nowMs,
        ).map { it.toModel() }
    }

    override suspend fun deleteCard(id: String, nowMs: Long) {
        withClient { it.deleteCard(id, nowMs) }
    }

    override suspend fun searchCards(
        query: String,
        deckId: String?,
        limit: UInt,
    ): List<CardSearchHitModel> = withClient {
        it.searchCards(query, deckId, limit).map { dto -> dto.toModel() }
    }

    override suspend fun putAsset(bytes: ByteArray, mimeType: String, nowMs: Long): String =
        withClient {
            it.putAsset(mime = mimeType, bytes = bytes, nowMs = nowMs)
        }

    override suspend fun getAsset(hash: String): AssetDataModel? = withClient {
        it.getAsset(hash)?.toModel()
    }

    override suspend fun getStorageSummary(): StorageSummaryModel = withClient {
        it.getStorageSummary().toModel()
    }

    override suspend fun sweepOrphanAssets(nowMs: Long): UInt = withClient {
        it.sweepOrphanAssets().toUInt()
    }

    override suspend fun startStudySession(
        deckId: String?,
        customMode: CustomStudyModeModel?,
        customValue: UInt?,
        nowMs: Long,
    ): StudySessionHandle = withClient { c ->
        val session = if (customMode != null && deckId != null) {
            c.startCustomStudy(
                deckId = deckId,
                mode = customMode.toFfi(),
                amount = customValue ?: 1u,
                nowMs = nowMs,
            )
        } else {
            c.startStudy(deckId = deckId, nowMs = nowMs)
        }
        NativeStudySessionHandle(session, mutex, ioDispatcher)
    }

    override suspend fun getStats(days: UInt, deckId: String?, nowMs: Long): StatsModel =
        withClient {
            it.getStats(deckId = deckId, days = days, nowMs = nowMs).toModel()
        }

    override suspend fun exportBackupJson(nowMs: Long): String = withClient {
        it.exportBackupJson()
    }

    override suspend fun previewBackupJson(json: String): BackupPreviewModel = withClient {
        it.previewBackupJson(json).toModel()
    }

    override suspend fun importBackupJson(
        json: String,
        replaceExisting: Boolean,
        nowMs: Long,
    ): ImportResultModel = withClient {
        it.importBackupJson(json, nowMs).toModel()
    }

    override suspend fun previewApkgPath(path: String): ApkgImportPreviewModel = withClient {
        it.previewApkgPath(path, System.currentTimeMillis()).toModel()
    }

    override suspend fun importApkgPath(path: String, nowMs: Long): ApkgImportResultModel =
        withClient {
            it.importApkgPath(path, nowMs).toModel()
        }

    override suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel = withClient {
        it.fetchAuthProviders(serverUrl).toModel()
    }

    override suspend fun beginOAuth(
        serverUrl: String,
        provider: OAuthProviderModel,
    ): OAuthStartModel = withClient {
        it.beginOauth(serverUrl, provider.toFfi()).toModel()
    }

    override suspend fun finishOAuth(
        serverUrl: String,
        code: String,
        pkceVerifier: String,
        resetExistingBinding: Boolean,
        nowMs: Long,
    ): ConnectResultModel = withClient {
        it.finishOauth(serverUrl, code, pkceVerifier, resetExistingBinding, nowMs).toModel()
    }

    override suspend fun connectDevToken(
        serverUrl: String,
        token: String,
        resetExistingBinding: Boolean,
        nowMs: Long,
    ): ConnectResultModel = withClient {
        it.connectDevToken(serverUrl, token, resetExistingBinding, nowMs).toModel()
    }

    override suspend fun syncStatus(): SyncStatusModel = withClient {
        it.syncStatus().toModel()
    }

    override suspend fun syncNow(nowMs: Long): SyncReportModel = withClient {
        it.syncNow(nowMs).toModel()
    }

    override suspend fun preparePokeAuth(
        nowMs: Long,
        forceRefresh: Boolean,
    ): PokeAuthModel = withClient {
        it.preparePokeAuth(nowMs, forceRefresh).toModel()
    }

    override suspend fun fetchAccount(nowMs: Long): AccountProfileModel = withClient {
        it.fetchAccount(nowMs).toModel()
    }

    override suspend fun startTrial(nowMs: Long): AccountProfileModel = withClient {
        it.startTrial(nowMs).toModel()
    }

    override suspend fun verifyGooglePurchase(
        purchaseToken: String,
        productId: String,
        nowMs: Long,
    ): AccountProfileModel = withClient {
        it.verifyGooglePurchase(purchaseToken, productId, nowMs).toModel()
    }

    override suspend fun signOut(nowMs: Long) {
        withClient { it.signOut() }
    }

    override suspend fun deleteCloudAccount(nowMs: Long) {
        withClient { it.deleteCloudAccount(nowMs) }
    }
}

private class NativeStudySessionHandle(
    private val session: RemStudySession,
    private val mutex: Mutex,
    private val ioDispatcher: CoroutineDispatcher,
) : StudySessionHandle {

    private suspend fun <T> runSession(block: (RemStudySession) -> T): T =
        withContext(ioDispatcher) {
            mutex.withLock {
                try {
                    block(session)
                } catch (e: RemFfiException) {
                    throw e.toEngineException()
                }
            }
        }

    override suspend fun currentView(nowMs: Long): StudyViewModelData = runSession {
        it.currentView(nowMs).toModel()
    }

    override suspend fun reveal(nowMs: Long): StudyViewModelData = runSession {
        it.reveal(nowMs).toModel()
    }

    override suspend fun grade(grade: GradeModel, nowMs: Long): StudyGradeOutcomeModel =
        runSession {
            it.grade(grade.toFfi(), nowMs).toModel()
        }

    override suspend fun undoLastGrade(nowMs: Long): StudyViewModelData = runSession {
        it.undoLastGrade(nowMs).toModel()
    }

    override suspend fun suspendCurrent(nowMs: Long): StudyViewModelData = runSession {
        it.suspendCurrent(nowMs).toModel()
    }

    override suspend fun advancePreview(nowMs: Long): StudyViewModelData = runSession {
        it.advancePreview(nowMs).toModel()
    }

    override suspend fun reloadCurrent(nowMs: Long): StudyViewModelData = runSession {
        it.reloadCurrent(nowMs).toModel()
    }

    override fun close() {
        session.close()
    }
}

internal fun RemFfiException.toEngineException(): RemEngineException = when (this) {
    is RemFfiException.Storage -> RemEngineException.Storage(detail, this)
    is RemFfiException.InvalidInput -> RemEngineException.InvalidInput(detail, this)
    is RemFfiException.NotFound -> RemEngineException.NotFound(detail, this)
    is RemFfiException.Conflict -> RemEngineException.Conflict(detail, this)
    is RemFfiException.NotConfigured -> RemEngineException.NotConfigured(detail, this)
    is RemFfiException.NotAuthenticated -> RemEngineException.NotAuthenticated(detail, this)
    is RemFfiException.AccountMismatch -> RemEngineException.AccountMismatch(
        boundServerUrl = boundServerUrl,
        boundAccountId = boundAccountId,
        incomingServerUrl = incomingServerUrl,
        incomingAccountId = incomingAccountId,
        cause = this,
    )

    is RemFfiException.SubscriptionRequired -> RemEngineException.SubscriptionRequired(
        message = detail,
        upgradeUrl = upgradeUrl,
        cause = this,
    )

    is RemFfiException.Network -> RemEngineException.Network(detail, this)
    is RemFfiException.CredentialStore -> RemEngineException.CredentialStore(detail, this)
    is RemFfiException.Sync -> RemEngineException.Sync(message = detail, cause = this)
}

private fun GradeModel.toFfi(): GradeDto = when (this) {
    GradeModel.Again -> GradeDto.AGAIN
    GradeModel.Hard -> GradeDto.HARD
    GradeModel.Good -> GradeDto.GOOD
    GradeModel.Easy -> GradeDto.EASY
}

private fun CustomStudyModeModel.toFfi(): CustomStudyModeDto = when (this) {
    CustomStudyModeModel.StudyAhead -> CustomStudyModeDto.STUDY_AHEAD
    CustomStudyModeModel.IncreaseNew -> CustomStudyModeDto.INCREASE_NEW
    CustomStudyModeModel.ReviewForgotten -> CustomStudyModeDto.REVIEW_FORGOTTEN
    CustomStudyModeModel.PreviewNew -> CustomStudyModeDto.PREVIEW_NEW
}

private fun OAuthProviderModel.toFfi(): OAuthProviderDto = when (this) {
    OAuthProviderModel.Apple -> OAuthProviderDto.APPLE
    OAuthProviderModel.Google -> OAuthProviderDto.GOOGLE
}

private fun InsertionOrderModel.toFfi(): InsertionOrderDto = when (this) {
    InsertionOrderModel.Sequential -> InsertionOrderDto.SEQUENTIAL
    InsertionOrderModel.Random -> InsertionOrderDto.RANDOM
}

private fun InsertionOrderDto.toModel(): InsertionOrderModel = when (this) {
    InsertionOrderDto.SEQUENTIAL -> InsertionOrderModel.Sequential
    InsertionOrderDto.RANDOM -> InsertionOrderModel.Random
}

private fun LeechActionModel.toFfi(): LeechActionDto = when (this) {
    LeechActionModel.Tag -> LeechActionDto.TAG
    LeechActionModel.Suspend -> LeechActionDto.SUSPEND
}

private fun LeechActionDto.toModel(): LeechActionModel = when (this) {
    LeechActionDto.TAG -> LeechActionModel.Tag
    LeechActionDto.SUSPEND -> LeechActionModel.Suspend
}

private fun LeechNoticeDto.toModel(): LeechNoticeModel = when (this) {
    LeechNoticeDto.TAGGED -> LeechNoticeModel.Tagged
    LeechNoticeDto.SUSPENDED -> LeechNoticeModel.Suspended
}

private fun SyncModeDto.toModel(): SyncModeModel = when (this) {
    SyncModeDto.LOCAL -> SyncModeModel.Local
    SyncModeDto.CLOUD -> SyncModeModel.Cloud
}

private fun EntitlementStateDto.toModel(): EntitlementStateModel = when (this) {
    EntitlementStateDto.SELF_HOSTED -> EntitlementStateModel.SelfHosted
    EntitlementStateDto.NONE -> EntitlementStateModel.None
    EntitlementStateDto.TRIALING -> EntitlementStateModel.Trialing
    EntitlementStateDto.ACTIVE -> EntitlementStateModel.Active
    EntitlementStateDto.PAST_DUE -> EntitlementStateModel.PastDue
    EntitlementStateDto.EXPIRED -> EntitlementStateModel.Expired
}

private fun DeckIconPatch.toFfi(): DeckIconPatchDto = when (this) {
    is DeckIconPatch.Set -> DeckIconPatchDto.Set(icon)
    DeckIconPatch.Clear -> DeckIconPatchDto.Clear
}

private fun DeckSettingsPatch.toFfi(): DeckSettingsPatchDto = DeckSettingsPatchDto(
    newPerDay = newPerDay,
    maxReviews = maxReviews,
    learnSteps = learnSteps,
    insertionOrder = insertionOrder.toFfi(),
    relearnSteps = relearnSteps,
    minimumInterval = minimumInterval,
    leechThreshold = leechThreshold,
    leechAction = leechAction.toFfi(),
    buryRelated = buryRelated,
    showTimer = showTimer,
    desiredRetention = desiredRetention,
    maximumInterval = maximumInterval,
)

private fun DeckSettingsDto.toModel(): DeckSettingsModel = DeckSettingsModel(
    newPerDay = newPerDay,
    maxReviews = maxReviews,
    learnSteps = learnSteps,
    insertionOrder = insertionOrder.toModel(),
    relearnSteps = relearnSteps,
    minimumInterval = minimumInterval,
    leechThreshold = leechThreshold,
    leechAction = leechAction.toModel(),
    buryRelated = buryRelated,
    showTimer = showTimer,
    desiredRetention = desiredRetention,
    maximumInterval = maximumInterval,
    hasPersonalizedWeights = hasPersonalizedWeights,
)

private fun DeckFsrsStatusDto.toModel(): DeckFsrsStatusModel = DeckFsrsStatusModel(
    hasPersonalizedWeights = hasPersonalizedWeights,
    reviewCount = reviewCount,
    canOptimize = canOptimize,
)

private fun DeckDto.toModel(): DeckModel = DeckModel(
    id = id,
    name = name,
    color = color,
    icon = icon,
    createdAt = createdAt,
    updatedAt = updatedAt,
    desiredRetention = desiredRetention,
    newPerDay = newPerDay,
    maxReviews = maxReviews,
    settings = settings.toModel(),
)

private fun DeckSummaryDto.toModel(): DeckSummaryModel = DeckSummaryModel(
    id = id,
    name = name,
    color = color,
    icon = icon,
    totalCards = totalCards,
    dueCount = dueCount,
    newDueCount = newDueCount,
    masteredRatio = masteredRatio,
    desiredRetention = desiredRetention,
)

private fun TodaySummaryDto.toModel(): TodaySummaryModel = TodaySummaryModel(
    totalDue = totalDue,
    newDue = newDue,
    reviewDue = reviewDue,
    estimatedMinutes = estimatedMinutes,
    reviewedToday = reviewedToday,
    recallTodayPercent = recallTodayPercent,
    currentStreakDays = currentStreakDays,
    decks = decks.map { it.toModel() },
)

private fun DraftSourceDto.toModel(): DraftSourceModel = DraftSourceModel(
    locator = locator,
    label = label,
)

private fun CardDto.toModel(): CardModel = CardModel(
    id = id,
    deckId = deckId,
    front = front,
    back = back,
    tags = tags,
    suspended = suspended,
    createdAt = createdAt,
    updatedAt = updatedAt,
    due = due,
    state = state,
    reps = reps,
    lapses = lapses,
    assetHashes = assetHashes,
    rationale = rationale,
    sources = sources.map { it.toModel() },
    proposedBy = proposedBy,
    siblingGroupId = siblingGroupId,
    clozeIndex = clozeIndex,
)

private fun CardSearchHitDto.toModel(): CardSearchHitModel = CardSearchHitModel(
    card = card.toModel(),
    deckName = deckName,
    deckColor = deckColor,
    deckIcon = deckIcon,
)

private fun AssetDataDto.toModel(): AssetDataModel = AssetDataModel(
    hash = hash,
    mime = mime,
    bytes = bytes,
)

private fun GradeIntervalsDto.toModel(): GradeIntervalsModel = GradeIntervalsModel(
    again = again,
    hard = hard,
    good = good,
    easy = easy,
)

private fun StudyViewDto.toModel(): StudyViewModelData = StudyViewModelData(
    current = current?.toModel(),
    deckName = deckName,
    revealed = revealed,
    intervals = intervals?.toModel(),
    reviewed = reviewed,
    remaining = remaining,
    preview = preview,
    canUndo = canUndo,
    showTimer = showTimer,
    leechNotice = leechNotice?.toModel(),
)

private fun StudyGradeOutcomeDto.toModel(): StudyGradeOutcomeModel = StudyGradeOutcomeModel(
    conflictCardId = conflictCardId,
    view = view.toModel(),
)

private fun ApkgImportPreviewDto.toModel(): ApkgImportPreviewModel = ApkgImportPreviewModel(
    added = added,
    replaced = replaced,
    totalCards = totalCards,
    mediaCount = mediaCount,
    reviewLogs = reviewLogs,
    warnings = warnings,
)

private fun ApkgImportResultDto.toModel(): ApkgImportResultModel = ApkgImportResultModel(
    added = added,
    replaced = replaced,
    importedCards = importedCards,
    importedReviews = importedReviews,
    importedMedia = importedMedia,
    warnings = warnings,
)

private fun BackupPreviewDto.toModel(): BackupPreviewModel = BackupPreviewModel(
    added = added,
    replaced = replaced,
    totalCards = totalCards,
)

private fun ImportResultDto.toModel(): ImportResultModel = ImportResultModel(
    added = added,
    replaced = replaced,
)

private fun DailyActivityDto.toModel(): DailyActivityModel = DailyActivityModel(
    day = day,
    count = count,
)

private fun ForecastDayDto.toModel(): ForecastDayModel = ForecastDayModel(
    day = day,
    timestampMs = timestampMs,
    count = count,
)

private fun DeckStatsDto.toModel(): DeckStatsModel = DeckStatsModel(
    deckId = deckId,
    deckName = deckName,
    deckColor = deckColor,
    deckIcon = deckIcon,
    reviews = reviews,
    recallRatePercent = recallRatePercent,
)

private fun StatsDto.toModel(): StatsModel = StatsModel(
    reviews = reviews,
    recallRatePercent = recallRatePercent,
    currentStreakDays = currentStreakDays,
    activeDays = activeDays,
    dailyActivity = dailyActivity.map { it.toModel() },
    againCount = againCount,
    hardCount = hardCount,
    goodCount = goodCount,
    easyCount = easyCount,
    byDeck = byDeck.map { it.toModel() },
    upcoming7d = upcoming7d.map { it.toModel() },
)

private fun StorageSummaryDto.toModel(): StorageSummaryModel = StorageSummaryModel(
    totalDecks = totalDecks,
    totalCards = totalCards,
    assetCount = assetCount,
    assetBytes = assetBytes,
)

private fun AuthProvidersDto.toModel(): AuthProvidersModel = AuthProvidersModel(
    google = google,
    apple = apple,
    devToken = devToken,
    subscriptionRequired = subscriptionRequired,
    upgradeUrl = upgradeUrl,
)

private fun OAuthStartDto.toModel(): OAuthStartModel = OAuthStartModel(
    authorizeUrl = authorizeUrl,
    state = state,
    pkceVerifier = pkceVerifier,
    redirectUri = redirectUri,
)

private fun ConnectResultDto.toModel(): ConnectResultModel = ConnectResultModel(
    accountId = accountId,
    email = email,
    provider = provider,
    serverUrl = serverUrl,
    enqueuedBootstrapOps = enqueuedBootstrapOps,
)

private fun SyncStatusDto.toModel(): SyncStatusModel = SyncStatusModel(
    mode = mode.toModel(),
    signedIn = signedIn,
    serverUrl = serverUrl,
    defaultServerUrl = defaultServerUrl,
    accountId = accountId,
    email = email,
    provider = provider,
    pendingOutboxCount = pendingOutboxCount,
    lastSeq = lastSeq,
)

private fun SyncReportDto.toModel(): SyncReportModel = SyncReportModel(
    uploadedAssets = uploadedAssets,
    pushedOps = pushedOps,
    pulledOps = pulledOps,
    appliedOps = appliedOps,
    downloadedAssets = downloadedAssets,
    latestSeq = latestSeq,
)

private fun PokeAuthDto.toModel(): PokeAuthModel = PokeAuthModel(
    serverUrl = serverUrl,
    deviceId = deviceId,
    accessToken = accessToken,
)

private fun EntitlementInfoDto.toModel(): EntitlementInfoModel = EntitlementInfoModel(
    state = state.toModel(),
    syncEnabled = syncEnabled,
    provider = provider,
    plan = plan,
    expiresAt = expiresAt,
    cancelAtPeriodEnd = cancelAtPeriodEnd,
    canStartTrial = canStartTrial,
    trialDays = trialDays,
    priceDisplay = priceDisplay,
    canSubscribePolar = canSubscribePolar,
    canManageBilling = canManageBilling,
)

private fun AccountProfileDto.toModel(): AccountProfileModel = AccountProfileModel(
    id = id,
    email = email,
    providers = providers,
    authMethod = authMethod,
    syncEnabled = syncEnabled,
    entitlement = entitlement?.toModel(),
)

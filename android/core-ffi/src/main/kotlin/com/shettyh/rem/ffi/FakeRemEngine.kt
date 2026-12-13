package com.shettyh.rem.ffi

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.security.MessageDigest
import java.util.UUID

/**
 * Pure-Kotlin in-memory [RemEngine] for host-JVM tests, Robolectric Compose UI tests,
 * and Jetpack Compose previews. Never loads any native `.so` library.
 */
class FakeRemEngine(
    private val defaultServerUrl: String = "https://rem-sync.shettyh.fyi",
) : RemEngine {

    private val mutex = Mutex()
    private val decks = LinkedHashMap<String, DeckModel>()
    private val cards = LinkedHashMap<String, CardModel>()
    private val assets = LinkedHashMap<String, AssetDataModel>()
    private val reviewHistory = mutableListOf<FakeReviewLog>()

    var authProviders: AuthProvidersModel = AuthProvidersModel(
        google = true,
        apple = true,
        devToken = false,
        subscriptionRequired = true,
        upgradeUrl = "https://rem-sync.shettyh.fyi/premium",
    )

    var syncState: SyncStatusModel = SyncStatusModel(
        mode = SyncModeModel.Local,
        signedIn = false,
        serverUrl = null,
        defaultServerUrl = defaultServerUrl,
        accountId = null,
        email = null,
        provider = null,
        pendingOutboxCount = 0uL,
        lastSeq = 0uL,
    )

    var accountProfile: AccountProfileModel? = null
    var nextSyncReport: SyncReportModel = SyncReportModel(0u, 0u, 0u, 0u, 0u, 1uL)
    var nextPokeAuth: PokeAuthModel = PokeAuthModel(
        serverUrl = defaultServerUrl,
        deviceId = "fake-device-1",
        accessToken = "fake-access-token",
    )

    /** Optional test hooks to inject failures or custom behavior. */
    var nextError: RemEngineException? = null
    var nextGradeConflictCardId: String? = null
    var nextGradeLeechNotice: LeechNoticeModel? = null
    var onVerifyGooglePurchase: ((purchaseToken: String, productId: String) -> AccountProfileModel)? = null
    var onPreviewApkgPath: ((path: String) -> ApkgImportPreviewModel)? = null
    var onImportApkgPath: ((path: String) -> ApkgImportResultModel)? = null

    var sweepOrphanAssetsCalls: Int = 0
        private set
    var syncNowCalls: Int = 0
        private set
    var verifyGooglePurchaseCalls: MutableList<Pair<String, String>> = mutableListOf()
        private set

    private data class FakeReviewLog(
        val cardId: String,
        val deckId: String,
        val grade: GradeModel,
        val reviewedAt: Long,
    )

    private fun consumeErrorIfAny() {
        val err = nextError ?: return
        nextError = null
        throw err
    }

    override suspend fun defaultCloudServerUrl(): String = defaultServerUrl

    override suspend fun getTodaySummary(nowMs: Long): TodaySummaryModel = mutex.withLock {
        consumeErrorIfAny()
        val deckSummaries = decks.values.map { deck ->
            val deckCards = cards.values.filter { it.deckId == deck.id }
            val activeCards = deckCards.filterNot { it.suspended }
            val dueCards = activeCards.filter { it.due <= nowMs }
            val newDue = dueCards.count { it.state == 0.toUByte() }
            val mastered = activeCards.count { it.state >= 2.toUByte() && it.reps > 0u }
            val ratio = if (activeCards.isEmpty()) 0.0 else mastered.toDouble() / activeCards.size
            DeckSummaryModel(
                id = deck.id,
                name = deck.name,
                color = deck.color,
                icon = deck.icon,
                totalCards = deckCards.size.toUInt(),
                dueCount = dueCards.size.toUInt(),
                newDueCount = newDue.toUInt(),
                masteredRatio = ratio,
                desiredRetention = deck.desiredRetention,
            )
        }
        val totalDue = deckSummaries.sumOf { it.dueCount }
        val newDue = deckSummaries.sumOf { it.newDueCount }
        val reviewDue = totalDue - newDue
        val reviewedToday = reviewHistory.size.toUInt()
        val passedToday = reviewHistory.count { it.grade != GradeModel.Again }
        val recallPct = if (reviewHistory.isEmpty()) null else ((passedToday * 100) / reviewHistory.size).toUInt()
        TodaySummaryModel(
            totalDue = totalDue,
            newDue = newDue,
            reviewDue = reviewDue,
            estimatedMinutes = ((totalDue.toInt() * 12) / 60).coerceAtLeast(if (totalDue > 0u) 1 else 0).toUInt(),
            reviewedToday = reviewedToday,
            recallTodayPercent = recallPct,
            currentStreakDays = if (reviewedToday > 0u) 1u else 0u,
            decks = deckSummaries,
        )
    }

    override suspend fun listDecks(): List<DeckModel> = mutex.withLock {
        consumeErrorIfAny()
        decks.values.sortedBy { it.name.lowercase() }
    }

    override suspend fun getDeck(id: String): DeckModel? = mutex.withLock {
        consumeErrorIfAny()
        decks[id]
    }

    override suspend fun createDeck(
        name: String,
        color: String?,
        icon: String?,
        nowMs: Long,
    ): DeckModel = mutex.withLock {
        consumeErrorIfAny()
        val trimmed = name.trim()
        if (trimmed.isEmpty()) throw RemEngineException.InvalidInput("Deck name cannot be empty")
        val existing = decks.values.firstOrNull { it.name.equals(trimmed, ignoreCase = true) }
        if (existing != null) return@withLock existing
        val id = "deck_${UUID.randomUUID().toString().take(8)}"
        val settings = DeckSettingsModel()
        val deck = DeckModel(
            id = id,
            name = trimmed,
            color = color?.takeIf { it.isNotBlank() } ?: "#5a47e8",
            icon = icon?.takeIf { it.isNotBlank() },
            createdAt = nowMs,
            updatedAt = nowMs,
            desiredRetention = settings.desiredRetention,
            newPerDay = settings.newPerDay,
            maxReviews = settings.maxReviews,
            settings = settings,
        )
        decks[id] = deck
        deck
    }

    override suspend fun updateDeck(
        id: String,
        name: String?,
        color: String?,
        icon: DeckIconPatch?,
        settings: DeckSettingsPatch?,
        nowMs: Long,
    ): DeckModel = mutex.withLock {
        consumeErrorIfAny()
        val existing = decks[id] ?: throw RemEngineException.NotFound("Deck $id not found")
        val nextSettings = if (settings != null) {
            if (settings.desiredRetention < 0.70 || settings.desiredRetention > 0.99) {
                throw RemEngineException.InvalidInput("Desired retention must be between 70% and 99%.")
            }
            if (settings.minimumInterval < 1u || settings.minimumInterval > 365u) {
                throw RemEngineException.InvalidInput("Minimum interval must be between 1 and 365 days.")
            }
            if (settings.maximumInterval < 1u || settings.maximumInterval > 36500u) {
                throw RemEngineException.InvalidInput("Maximum interval must be between 1 and 36500 days.")
            }
            existing.settings.copy(
                newPerDay = settings.newPerDay,
                maxReviews = settings.maxReviews,
                learnSteps = settings.learnSteps.trim(),
                insertionOrder = settings.insertionOrder,
                relearnSteps = settings.relearnSteps.trim(),
                minimumInterval = settings.minimumInterval,
                leechThreshold = settings.leechThreshold,
                leechAction = settings.leechAction,
                buryRelated = settings.buryRelated,
                showTimer = settings.showTimer,
                desiredRetention = settings.desiredRetention,
                maximumInterval = settings.maximumInterval,
            )
        } else {
            existing.settings
        }
        val nextIcon = when (icon) {
            is DeckIconPatch.Set -> icon.icon
            DeckIconPatch.Clear -> null
            null -> existing.icon
        }
        val updated = existing.copy(
            name = name?.trim()?.takeIf { it.isNotEmpty() } ?: existing.name,
            color = color?.takeIf { it.isNotBlank() } ?: existing.color,
            icon = nextIcon,
            updatedAt = nowMs,
            desiredRetention = nextSettings.desiredRetention,
            newPerDay = nextSettings.newPerDay,
            maxReviews = nextSettings.maxReviews,
            settings = nextSettings,
        )
        decks[id] = updated
        updated
    }

    override suspend fun deleteDeck(id: String, nowMs: Long) = mutex.withLock {
        consumeErrorIfAny()
        if (decks.remove(id) == null) throw RemEngineException.NotFound("Deck $id not found")
        cards.entries.removeAll { it.value.deckId == id }
        Unit
    }

    override suspend fun deleteDeckTree(path: String, nowMs: Long): List<String> = mutex.withLock {
        consumeErrorIfAny()
        val prefix = "$path::"
        val matchingIds = decks.values
            .filter { it.name == path || it.name.startsWith(prefix) }
            .map { it.id }
        matchingIds.forEach { deckId ->
            decks.remove(deckId)
            cards.entries.removeAll { it.value.deckId == deckId }
        }
        matchingIds
    }

    override suspend fun getDeckFsrsStatus(deckId: String): DeckFsrsStatusModel = mutex.withLock {
        consumeErrorIfAny()
        val deck = decks[deckId] ?: throw RemEngineException.NotFound("Deck $deckId not found")
        val logs = reviewHistory.filter { it.deckId == deckId }
        DeckFsrsStatusModel(
            hasPersonalizedWeights = deck.settings.hasPersonalizedWeights,
            reviewCount = logs.size.toUInt(),
            canOptimize = logs.size >= 2,
        )
    }

    override suspend fun optimizeDeckFsrs(deckId: String, nowMs: Long): DeckModel = mutex.withLock {
        consumeErrorIfAny()
        val deck = decks[deckId] ?: throw RemEngineException.NotFound("Deck $deckId not found")
        val updated = deck.copy(
            updatedAt = nowMs,
            settings = deck.settings.copy(hasPersonalizedWeights = true),
        )
        decks[deckId] = updated
        updated
    }

    override suspend fun resetDeckFsrs(deckId: String, nowMs: Long): DeckModel = mutex.withLock {
        consumeErrorIfAny()
        val deck = decks[deckId] ?: throw RemEngineException.NotFound("Deck $deckId not found")
        val updated = deck.copy(
            updatedAt = nowMs,
            settings = deck.settings.copy(hasPersonalizedWeights = false),
        )
        decks[deckId] = updated
        updated
    }

    override suspend fun listCards(deckId: String?): List<CardModel> = mutex.withLock {
        consumeErrorIfAny()
        if (deckId == null) cards.values.toList()
        else cards.values.filter { it.deckId == deckId }
    }

    override suspend fun getCard(id: String): CardModel? = mutex.withLock {
        consumeErrorIfAny()
        cards[id]
    }

    override suspend fun createCardOrCloze(
        deckId: String,
        front: String,
        back: String,
        tags: List<String>,
        nowMs: Long,
    ): List<CardModel> = mutex.withLock {
        consumeErrorIfAny()
        if (!decks.containsKey(deckId)) throw RemEngineException.NotFound("Deck $deckId not found")
        val clozeIndices = extractSiblingIndices(front)
        val assetHashes = extractAssetHashes("$front\n$back")
        if (clozeIndices.isEmpty()) {
            val id = "card_${UUID.randomUUID().toString().take(8)}"
            val card = CardModel(
                id = id,
                deckId = deckId,
                front = front,
                back = back,
                tags = tags.distinct(),
                suspended = false,
                createdAt = nowMs,
                updatedAt = nowMs,
                due = nowMs,
                state = 0u,
                reps = 0u,
                lapses = 0u,
                assetHashes = assetHashes,
                rationale = null,
                sources = emptyList(),
                proposedBy = null,
                siblingGroupId = null,
                clozeIndex = null,
            )
            cards[id] = card
            listOf(card)
        } else {
            val groupId = "group_${UUID.randomUUID().toString().take(8)}"
            clozeIndices.map { idx ->
                val id = "card_${UUID.randomUUID().toString().take(8)}"
                val card = CardModel(
                    id = id,
                    deckId = deckId,
                    front = front,
                    back = back,
                    tags = tags.distinct(),
                    suspended = false,
                    createdAt = nowMs,
                    updatedAt = nowMs,
                    due = nowMs,
                    state = 0u,
                    reps = 0u,
                    lapses = 0u,
                    assetHashes = assetHashes,
                    rationale = null,
                    sources = emptyList(),
                    proposedBy = null,
                    siblingGroupId = groupId,
                    clozeIndex = idx.toUInt(),
                )
                cards[id] = card
                card
            }
        }
    }

    override suspend fun updateCard(
        id: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        suspended: Boolean?,
        nowMs: Long,
    ): CardModel = mutex.withLock {
        consumeErrorIfAny()
        val existing = cards[id] ?: throw RemEngineException.NotFound("Card $id not found")
        val nextFront = front ?: existing.front
        val nextBack = back ?: existing.back
        val updated = existing.copy(
            deckId = deckId ?: existing.deckId,
            front = nextFront,
            back = nextBack,
            tags = tags?.distinct() ?: existing.tags,
            suspended = suspended ?: existing.suspended,
            updatedAt = nowMs,
            assetHashes = extractAssetHashes("$nextFront\n$nextBack"),
        )
        cards[id] = updated
        updated
    }

    override suspend fun updateClozeNote(
        noteId: String,
        deckId: String?,
        front: String?,
        back: String?,
        tags: List<String>?,
        nowMs: Long,
    ): List<CardModel> = mutex.withLock {
        consumeErrorIfAny()
        val anchor = cards[noteId] ?: throw RemEngineException.NotFound("Card $noteId not found")
        val groupId = anchor.siblingGroupId ?: "group_${UUID.randomUUID().toString().take(8)}"
        val nextFront = front ?: anchor.front
        val nextBack = back ?: anchor.back
        val nextTags = tags?.distinct() ?: anchor.tags
        val nextDeckId = deckId ?: anchor.deckId
        val nextAssetHashes = extractAssetHashes("$nextFront\n$nextBack")
        val existingSiblings = if (anchor.siblingGroupId != null) {
            cards.values.filter { it.siblingGroupId == anchor.siblingGroupId }
        } else {
            listOf(anchor)
        }
        val desiredIndices = extractSiblingIndices(nextFront)
        if (desiredIndices.isEmpty()) {
            return@withLock existingSiblings.map { sibling ->
                val updated = sibling.copy(
                    deckId = nextDeckId,
                    front = nextFront,
                    back = nextBack,
                    tags = nextTags,
                    updatedAt = nowMs,
                    assetHashes = nextAssetHashes,
                )
                cards[sibling.id] = updated
                updated
            }
        }

        val existingByIndex = existingSiblings
            .mapNotNull { card -> card.clozeIndex?.toInt()?.let { it to card } }
            .toMap()
        val desiredSet = desiredIndices.toSet()

        // Remove siblings whose index no longer exists in the note
        existingSiblings
            .filter { card -> card.clozeIndex?.toInt() !in desiredSet }
            .forEach { cards.remove(it.id) }

        desiredIndices.map { idx ->
            val existing = existingByIndex[idx]
            if (existing != null) {
                val updated = existing.copy(
                    deckId = nextDeckId,
                    front = nextFront,
                    back = nextBack,
                    tags = nextTags,
                    updatedAt = nowMs,
                    assetHashes = nextAssetHashes,
                    siblingGroupId = groupId,
                    clozeIndex = idx.toUInt(),
                )
                cards[existing.id] = updated
                updated
            } else {
                val id = "card_${UUID.randomUUID().toString().take(8)}"
                val created = CardModel(
                    id = id,
                    deckId = nextDeckId,
                    front = nextFront,
                    back = nextBack,
                    tags = nextTags,
                    suspended = false,
                    createdAt = nowMs,
                    updatedAt = nowMs,
                    due = nowMs,
                    state = 0u,
                    reps = 0u,
                    lapses = 0u,
                    assetHashes = nextAssetHashes,
                    rationale = null,
                    sources = emptyList(),
                    proposedBy = null,
                    siblingGroupId = groupId,
                    clozeIndex = idx.toUInt(),
                )
                cards[id] = created
                created
            }
        }
    }

    override suspend fun deleteCard(id: String, nowMs: Long) = mutex.withLock {
        consumeErrorIfAny()
        if (cards.remove(id) == null) throw RemEngineException.NotFound("Card $id not found")
        Unit
    }

    override suspend fun searchCards(
        query: String,
        deckId: String?,
        limit: UInt,
    ): List<CardSearchHitModel> = mutex.withLock {
        consumeErrorIfAny()
        val q = query.trim().lowercase()
        if (q.isEmpty()) return@withLock emptyList()
        cards.values
            .filter { deckId == null || it.deckId == deckId }
            .filter { card ->
                card.front.lowercase().contains(q) ||
                    card.back.lowercase().contains(q) ||
                    card.tags.any { it.lowercase().contains(q) }
            }
            .take(limit.toInt())
            .map { card ->
                val deck = decks[card.deckId]
                CardSearchHitModel(
                    card = card,
                    deckName = deck?.name ?: "Unknown",
                    deckColor = deck?.color ?: "#5a47e8",
                    deckIcon = deck?.icon,
                )
            }
    }

    override suspend fun putAsset(bytes: ByteArray, mimeType: String, nowMs: Long): String =
        mutex.withLock {
            consumeErrorIfAny()
            val hash = sha256Hex(bytes)
            assets[hash] = AssetDataModel(hash = hash, mime = mimeType, bytes = bytes.copyOf())
            hash
        }

    override suspend fun getAsset(hash: String): AssetDataModel? = mutex.withLock {
        consumeErrorIfAny()
        assets[hash]
    }

    override suspend fun getStorageSummary(): StorageSummaryModel = mutex.withLock {
        consumeErrorIfAny()
        StorageSummaryModel(
            totalDecks = decks.size.toUInt(),
            totalCards = cards.size.toUInt(),
            assetCount = assets.size.toULong(),
            assetBytes = assets.values.sumOf { it.bytes.size.toLong() }.toULong(),
        )
    }

    override suspend fun sweepOrphanAssets(nowMs: Long): UInt = mutex.withLock {
        consumeErrorIfAny()
        sweepOrphanAssetsCalls++
        val referenced = cards.values.flatMap { it.assetHashes }.toSet()
        val orphans = assets.keys.filterNot { it in referenced }
        orphans.forEach { assets.remove(it) }
        orphans.size.toUInt()
    }

    override suspend fun startStudySession(
        deckId: String?,
        customMode: CustomStudyModeModel?,
        customValue: UInt?,
        nowMs: Long,
    ): StudySessionHandle = mutex.withLock {
        consumeErrorIfAny()
        val pool = cards.values
            .filter { !it.suspended }
            .filter { deckId == null || it.deckId == deckId }
            .filter {
                when (customMode) {
                    CustomStudyModeModel.PreviewNew -> it.state == 0.toUByte()
                    CustomStudyModeModel.StudyAhead,
                    CustomStudyModeModel.IncreaseNew,
                    CustomStudyModeModel.ReviewForgotten,
                    -> true

                    null -> it.due <= nowMs
                }
            }
            .let { list ->
                if (customValue != null && customMode != null) list.take(customValue.toInt()) else list
            }
        FakeStudySessionHandle(
            queue = pool.map { it.id }.toMutableList(),
            preview = customMode == CustomStudyModeModel.PreviewNew,
        )
    }

    override suspend fun getStats(days: UInt, deckId: String?, nowMs: Long): StatsModel =
        mutex.withLock {
            consumeErrorIfAny()
            val matchingLogs = reviewHistory.filter { deckId == null || it.deckId == deckId }
            val again = matchingLogs.count { it.grade == GradeModel.Again }.toUInt()
            val hard = matchingLogs.count { it.grade == GradeModel.Hard }.toUInt()
            val good = matchingLogs.count { it.grade == GradeModel.Good }.toUInt()
            val easy = matchingLogs.count { it.grade == GradeModel.Easy }.toUInt()
            val passed = hard + good + easy
            val recall = if (matchingLogs.isEmpty()) null else ((passed * 100u) / matchingLogs.size.toUInt())
            val byDeck = decks.values
                .filter { deckId == null || it.id == deckId }
                .map { deck ->
                    val logs = matchingLogs.filter { it.deckId == deck.id }
                    val deckPassed = logs.count { it.grade != GradeModel.Again }
                    DeckStatsModel(
                        deckId = deck.id,
                        deckName = deck.name,
                        deckColor = deck.color,
                        deckIcon = deck.icon,
                        reviews = logs.size.toUInt(),
                        recallRatePercent = if (logs.isEmpty()) null else ((deckPassed * 100) / logs.size).toUInt(),
                    )
                }
            val forecast = (0 until 7).map { offset ->
                val dayStart = nowMs + offset * 86_400_000L
                val dayEnd = dayStart + 86_400_000L
                val dueCount = cards.values.count { card ->
                    !card.suspended &&
                        (deckId == null || card.deckId == deckId) &&
                        card.due in dayStart until dayEnd
                }
                ForecastDayModel(
                    day = "Day +$offset",
                    timestampMs = dayStart,
                    count = dueCount.toUInt(),
                )
            }
            StatsModel(
                reviews = matchingLogs.size.toUInt(),
                recallRatePercent = recall,
                currentStreakDays = if (matchingLogs.isNotEmpty()) 1u else 0u,
                activeDays = if (matchingLogs.isNotEmpty()) 1u else 0u,
                dailyActivity = listOf(DailyActivityModel("Today", matchingLogs.size.toUInt())),
                againCount = again,
                hardCount = hard,
                goodCount = good,
                easyCount = easy,
                byDeck = byDeck,
                upcoming7d = forecast,
            )
        }

    override suspend fun exportBackupJson(nowMs: Long): String = mutex.withLock {
        consumeErrorIfAny()
        """{"version":1,"exportedAt":$nowMs,"deckCount":${decks.size},"cardCount":${cards.size}}"""
    }

    override suspend fun previewBackupJson(json: String): BackupPreviewModel = mutex.withLock {
        consumeErrorIfAny()
        if (!json.trimStart().startsWith("{")) {
            throw RemEngineException.InvalidInput("Invalid backup JSON")
        }
        BackupPreviewModel(
            added = listOf("Imported Deck"),
            replaced = emptyList(),
            totalCards = 1u,
        )
    }

    override suspend fun importBackupJson(
        json: String,
        replaceExisting: Boolean,
        nowMs: Long,
    ): ImportResultModel = mutex.withLock {
        consumeErrorIfAny()
        if (!json.trimStart().startsWith("{")) {
            throw RemEngineException.InvalidInput("Invalid backup JSON")
        }
        ImportResultModel(added = listOf("Imported Deck"), replaced = emptyList())
    }

    override suspend fun previewApkgPath(path: String): ApkgImportPreviewModel = mutex.withLock {
        consumeErrorIfAny()
        onPreviewApkgPath?.invoke(path) ?: ApkgImportPreviewModel(
            added = listOf("Anki Deck"),
            replaced = emptyList(),
            totalCards = 10u,
            mediaCount = 2u,
            reviewLogs = 5u,
            warnings = emptyList(),
        )
    }

    override suspend fun importApkgPath(path: String, nowMs: Long): ApkgImportResultModel =
        mutex.withLock {
            consumeErrorIfAny()
            onImportApkgPath?.invoke(path) ?: ApkgImportResultModel(
                added = listOf("Anki Deck"),
                replaced = emptyList(),
                importedCards = 10u,
                importedReviews = 5u,
                importedMedia = 2u,
                warnings = emptyList(),
            )
        }

    override suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel = mutex.withLock {
        consumeErrorIfAny()
        authProviders
    }

    override suspend fun beginOAuth(
        serverUrl: String,
        provider: OAuthProviderModel,
    ): OAuthStartModel = mutex.withLock {
        consumeErrorIfAny()
        val state = "state_${UUID.randomUUID().toString().take(12)}"
        val verifier = "verifier_${UUID.randomUUID().toString().take(24)}"
        OAuthStartModel(
            authorizeUrl = "$serverUrl/v1/auth/${provider.name.lowercase()}?state=$state",
            state = state,
            pkceVerifier = verifier,
            redirectUri = "rem://auth/callback",
        )
    }

    override suspend fun finishOAuth(
        serverUrl: String,
        code: String,
        pkceVerifier: String,
        resetExistingBinding: Boolean,
        nowMs: Long,
    ): ConnectResultModel = mutex.withLock {
        consumeErrorIfAny()
        val accountId = "acct_oauth_${code.take(6)}"
        syncState = syncState.copy(
            mode = SyncModeModel.Cloud,
            signedIn = true,
            serverUrl = serverUrl,
            accountId = accountId,
            email = "user@example.com",
            provider = "google",
        )
        accountProfile = accountProfile ?: AccountProfileModel(
            id = accountId,
            email = "user@example.com",
            providers = listOf("google"),
            authMethod = "google",
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.Trialing,
                syncEnabled = true,
                provider = "trial",
                plan = "trial",
                expiresAt = nowMs + 30L * 86_400_000L,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 30u,
                priceDisplay = "$4.99/year",
                canSubscribePolar = false,
                canManageBilling = false,
            ),
        )
        ConnectResultModel(
            accountId = accountId,
            email = "user@example.com",
            provider = "google",
            serverUrl = serverUrl,
            enqueuedBootstrapOps = cards.size.toUInt(),
        )
    }

    override suspend fun connectDevToken(
        serverUrl: String,
        token: String,
        resetExistingBinding: Boolean,
        nowMs: Long,
    ): ConnectResultModel = mutex.withLock {
        consumeErrorIfAny()
        val accountId = "acct_dev"
        syncState = syncState.copy(
            mode = SyncModeModel.Cloud,
            signedIn = true,
            serverUrl = serverUrl,
            accountId = accountId,
            email = null,
            provider = "dev_token",
        )
        accountProfile = AccountProfileModel(
            id = accountId,
            email = null,
            providers = listOf("dev_token"),
            authMethod = "dev_token",
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.SelfHosted,
                syncEnabled = true,
                provider = null,
                plan = null,
                expiresAt = null,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 0u,
                priceDisplay = "",
                canSubscribePolar = false,
                canManageBilling = false,
            ),
        )
        ConnectResultModel(
            accountId = accountId,
            email = null,
            provider = "dev_token",
            serverUrl = serverUrl,
            enqueuedBootstrapOps = cards.size.toUInt(),
        )
    }

    override suspend fun syncStatus(): SyncStatusModel = mutex.withLock {
        consumeErrorIfAny()
        syncState
    }

    override suspend fun syncNow(nowMs: Long): SyncReportModel = mutex.withLock {
        consumeErrorIfAny()
        syncNowCalls++
        if (!syncState.signedIn) {
            throw RemEngineException.NotAuthenticated("Not signed in")
        }
        syncState = syncState.copy(pendingOutboxCount = 0uL, lastSeq = nextSyncReport.latestSeq)
        nextSyncReport
    }

    override suspend fun preparePokeAuth(
        nowMs: Long,
        forceRefresh: Boolean,
    ): PokeAuthModel = mutex.withLock {
        consumeErrorIfAny()
        if (!syncState.signedIn) {
            throw RemEngineException.NotAuthenticated("Not signed in")
        }
        nextPokeAuth
    }

    override suspend fun fetchAccount(nowMs: Long): AccountProfileModel = mutex.withLock {
        consumeErrorIfAny()
        accountProfile ?: throw RemEngineException.NotAuthenticated("Not signed in")
    }

    override suspend fun startTrial(nowMs: Long): AccountProfileModel = mutex.withLock {
        consumeErrorIfAny()
        val current = accountProfile ?: throw RemEngineException.NotAuthenticated("Not signed in")
        val updated = current.copy(
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.Trialing,
                syncEnabled = true,
                provider = "trial",
                plan = "trial",
                expiresAt = nowMs + 30L * 86_400_000L,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 30u,
                priceDisplay = "$4.99/year",
                canSubscribePolar = false,
                canManageBilling = false,
            ),
        )
        accountProfile = updated
        updated
    }

    override suspend fun verifyGooglePurchase(
        purchaseToken: String,
        productId: String,
        nowMs: Long,
    ): AccountProfileModel = mutex.withLock {
        consumeErrorIfAny()
        verifyGooglePurchaseCalls.add(purchaseToken to productId)
        onVerifyGooglePurchase?.invoke(purchaseToken, productId)?.also {
            accountProfile = it
            return@withLock it
        }
        val current = accountProfile ?: throw RemEngineException.NotAuthenticated("Not signed in")
        val updated = current.copy(
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.Active,
                syncEnabled = true,
                provider = "google_play",
                plan = "yearly",
                expiresAt = nowMs + 365L * 86_400_000L,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 30u,
                priceDisplay = "$4.99/year",
                canSubscribePolar = false,
                canManageBilling = true,
            ),
        )
        accountProfile = updated
        updated
    }

    override suspend fun signOut(nowMs: Long) = mutex.withLock {
        consumeErrorIfAny()
        syncState = SyncStatusModel(
            mode = SyncModeModel.Local,
            signedIn = false,
            serverUrl = null,
            defaultServerUrl = defaultServerUrl,
            accountId = null,
            email = null,
            provider = null,
            pendingOutboxCount = 0uL,
            lastSeq = 0uL,
        )
        accountProfile = null
    }

    override suspend fun deleteCloudAccount(nowMs: Long) {
        signOut(nowMs)
    }

    private inner class FakeStudySessionHandle(
        private val queue: MutableList<String>,
        private val preview: Boolean,
    ) : StudySessionHandle {
        private var index = 0
        private var revealed = false
        private var reviewed = 0u
        private var lastGradedSnapshot: UndoSnapshot? = null
        private var lastLeechNotice: LeechNoticeModel? = null

        private inner class UndoSnapshot(
            val cardBefore: CardModel,
            val previousIndex: Int,
            val previousReviewed: UInt,
        )

        private fun buildView(): StudyViewModelData {
            val currentId = queue.getOrNull(index)
            val currentCard = currentId?.let { cards[it] }
            val deck = currentCard?.let { decks[it.deckId] }
            return StudyViewModelData(
                current = currentCard,
                deckName = deck?.name,
                revealed = revealed,
                intervals = if (currentCard != null && revealed && !preview) {
                    GradeIntervalsModel(again = "1m", hard = "10m", good = "1d", easy = "4d")
                } else {
                    null
                },
                reviewed = reviewed,
                remaining = (queue.size - index).coerceAtLeast(0).toUInt(),
                preview = preview,
                canUndo = lastGradedSnapshot != null,
                showTimer = deck?.settings?.showTimer ?: false,
                leechNotice = lastLeechNotice,
            )
        }

        override suspend fun currentView(nowMs: Long): StudyViewModelData = mutex.withLock {
            buildView()
        }

        override suspend fun reveal(nowMs: Long): StudyViewModelData = mutex.withLock {
            revealed = true
            buildView()
        }

        override suspend fun grade(grade: GradeModel, nowMs: Long): StudyGradeOutcomeModel =
            mutex.withLock {
                val currentId = queue.getOrNull(index)
                    ?: return@withLock StudyGradeOutcomeModel(null, buildView())
                val currentCard = cards[currentId]
                    ?: return@withLock StudyGradeOutcomeModel(null, buildView())

                val conflictId = nextGradeConflictCardId
                if (conflictId != null) {
                    nextGradeConflictCardId = null
                    index++
                    revealed = false
                    lastLeechNotice = null
                    return@withLock StudyGradeOutcomeModel(conflictId, buildView())
                }

                lastGradedSnapshot = UndoSnapshot(currentCard, index, reviewed)
                val intervalMs = when (grade) {
                    GradeModel.Again -> 60_000L
                    GradeModel.Hard -> 600_000L
                    GradeModel.Good -> 86_400_000L
                    GradeModel.Easy -> 4L * 86_400_000L
                }
                val leechNotice = nextGradeLeechNotice
                nextGradeLeechNotice = null
                lastLeechNotice = leechNotice

                val updated = currentCard.copy(
                    due = nowMs + intervalMs,
                    state = if (grade == GradeModel.Again) 1u else 2u,
                    reps = currentCard.reps + 1u,
                    lapses = if (grade == GradeModel.Again) currentCard.lapses + 1u else currentCard.lapses,
                    suspended = leechNotice == LeechNoticeModel.Suspended || currentCard.suspended,
                    tags = if (leechNotice == LeechNoticeModel.Tagged && "leech" !in currentCard.tags) {
                        currentCard.tags + "leech"
                    } else {
                        currentCard.tags
                    },
                    updatedAt = nowMs,
                )
                cards[currentId] = updated
                reviewHistory.add(FakeReviewLog(currentId, currentCard.deckId, grade, nowMs))
                reviewed++
                index++
                revealed = false
                StudyGradeOutcomeModel(null, buildView())
            }

        override suspend fun undoLastGrade(nowMs: Long): StudyViewModelData = mutex.withLock {
            val snap = lastGradedSnapshot ?: return@withLock buildView()
            cards[snap.cardBefore.id] = snap.cardBefore
            if (reviewHistory.isNotEmpty()) {
                reviewHistory.removeAt(reviewHistory.lastIndex)
            }
            index = snap.previousIndex
            reviewed = snap.previousReviewed
            revealed = true
            lastGradedSnapshot = null
            lastLeechNotice = null
            buildView()
        }

        override suspend fun suspendCurrent(nowMs: Long): StudyViewModelData = mutex.withLock {
            val currentId = queue.getOrNull(index)
            if (currentId != null) {
                cards[currentId]?.let { cards[currentId] = it.copy(suspended = true, updatedAt = nowMs) }
                index++
                revealed = false
            }
            buildView()
        }

        override suspend fun advancePreview(nowMs: Long): StudyViewModelData = mutex.withLock {
            if (index < queue.size) {
                index++
                revealed = false
            }
            buildView()
        }

        override suspend fun reloadCurrent(nowMs: Long): StudyViewModelData = mutex.withLock {
            buildView()
        }

        override fun close() = Unit
    }

    companion object {
        private val CLOZE_REGEX = Regex("""\{\{c(\d+)::""")
        private val OCCLUSION_FENCE_REGEX = Regex(
            pattern = """```rem-occlusion\s*\n([\s\S]*?)\n```""",
        )
        private val OCCLUSION_VERSION_REGEX = Regex(""""v"\s*:\s*1\b""")
        private val OCCLUSION_MASK_ID_REGEX = Regex(""""id"\s*:\s*(\d+)""")
        private val ASSET_REGEX = Regex("""asset:([0-9a-f]{64})""")

        private fun extractSiblingIndices(text: String): List<Int> {
            val occlusionMatch = OCCLUSION_FENCE_REGEX.find(text)
            if (occlusionMatch != null) {
                val payload = occlusionMatch.groupValues[1]
                if (OCCLUSION_VERSION_REGEX.containsMatchIn(payload)) {
                    val maskIds = OCCLUSION_MASK_ID_REGEX.findAll(payload)
                        .mapNotNull { it.groupValues[1].toIntOrNull() }
                        .filter { it >= 1 }
                        .distinct()
                        .sorted()
                        .toList()
                    if (maskIds.isNotEmpty()) return maskIds
                }
            }
            return CLOZE_REGEX.findAll(text)
                .mapNotNull { it.groupValues[1].toIntOrNull() }
                .filter { it >= 1 }
                .distinct()
                .sorted()
                .toList()
        }

        private fun extractAssetHashes(text: String): List<String> =
            ASSET_REGEX.findAll(text)
                .map { it.groupValues[1] }
                .distinct()
                .toList()

        private fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256")
                .digest(bytes)
                .joinToString("") { "%02x".format(it) }
    }
}

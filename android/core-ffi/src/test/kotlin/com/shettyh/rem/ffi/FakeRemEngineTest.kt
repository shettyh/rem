package com.shettyh.rem.ffi

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FakeRemEngineTest {

    @Test
    fun deckTreeAndClozeLifecycle() = runTest {
        val engine = FakeRemEngine()
        val now = 1_700_000_000_000L

        val parent = engine.createDeck("Languages", "#5a47e8", "🌍", now)
        val child = engine.createDeck("Languages::Japanese", "#1e9b5e", "🇯🇵", now)
        assertEquals(2, engine.listDecks().size)

        val clozeCards = engine.createCardOrCloze(
            deckId = child.id,
            front = "{{c1::Tokyo}} is the capital of {{c2::Japan}}",
            back = "Geography",
            tags = listOf("geo", "jp"),
            nowMs = now,
        )
        assertEquals(2, clozeCards.size)
        assertEquals(1u, clozeCards[0].clozeIndex)
        assertEquals(2u, clozeCards[1].clozeIndex)
        assertEquals(clozeCards[0].siblingGroupId, clozeCards[1].siblingGroupId)

        val updatedCloze = engine.updateClozeNote(
            noteId = clozeCards[0].id,
            deckId = null,
            front = "{{c1::Kyoto}} was the former capital of {{c2::Japan}}",
            back = null,
            tags = listOf("history"),
            nowMs = now + 1000L,
        )
        assertEquals(2, updatedCloze.size)
        assertTrue(updatedCloze.all { it.tags == listOf("history") })

        val hits = engine.searchCards("Kyoto", deckId = child.id)
        assertEquals(2, hits.size)

        val removed = engine.deleteDeckTree("Languages", now + 2000L)
        assertEquals(setOf(parent.id, child.id), removed.toSet())
        assertTrue(engine.listDecks().isEmpty())
    }

    @Test
    fun studySessionSupportsRevealGradeUndoConflictAndLeechNotice() = runTest {
        val engine = FakeRemEngine()
        val now = 1_700_000_000_000L
        val deck = engine.createDeck("Physics", null, null, now)
        val c1 = engine.createCardOrCloze(deck.id, "Q1", "A1", emptyList(), now).single()
        val c2 = engine.createCardOrCloze(deck.id, "Q2", "A2", emptyList(), now).single()

        val session = engine.startStudySession(deck.id, nowMs = now)
        val initial = session.currentView(now)
        assertEquals(c1.id, initial.current?.id)
        assertFalse(initial.revealed)
        assertEquals(2u, initial.remaining)

        val revealed = session.reveal(now)
        assertTrue(revealed.revealed)
        assertNotNull(revealed.intervals)

        engine.nextGradeLeechNotice = LeechNoticeModel.Tagged
        val graded = session.grade(GradeModel.Again, now + 5000L)
        assertNull(graded.conflictCardId)
        assertEquals(LeechNoticeModel.Tagged, graded.view.leechNotice)
        assertEquals(1u, graded.view.reviewed)
        assertEquals(c2.id, graded.view.current?.id)
        assertTrue(graded.view.canUndo)

        val undone = session.undoLastGrade(now + 6000L)
        assertEquals(c1.id, undone.current?.id)
        assertEquals(0u, undone.reviewed)
        assertFalse(undone.canUndo)

        engine.nextGradeConflictCardId = c1.id
        val conflict = session.grade(GradeModel.Good, now + 7000L)
        assertEquals(c1.id, conflict.conflictCardId)
        assertEquals(0u, conflict.view.reviewed)
        session.close()
    }

    @Test
    fun orphanAssetSweepAndGoogleBillingVerification() = runTest {
        val engine = FakeRemEngine()
        val now = 1_700_000_000_000L
        val deck = engine.createDeck("Art", null, null, now)

        val keptHash = engine.putAsset(byteArrayOf(1, 2, 3), "image/png", now)
        val orphanHash = engine.putAsset(byteArrayOf(4, 5, 6), "image/png", now)
        engine.createCardOrCloze(deck.id, "![img](asset:$keptHash)", "Back", emptyList(), now)

        val swept = engine.sweepOrphanAssets(now)
        assertEquals(1u, swept)
        assertNotNull(engine.getAsset(keptHash))
        assertNull(engine.getAsset(orphanHash))

        engine.finishOAuth("https://rem-sync.shettyh.fyi", "code123", "verifier", false, now)
        val profile = engine.verifyGooglePurchase("tok_abc", "rem_premium_yearly", now)
        assertEquals("google_play", profile.entitlement?.provider)
        assertEquals(EntitlementStateModel.Active, profile.entitlement?.state)
        assertEquals(listOf("tok_abc" to "rem_premium_yearly"), engine.verifyGooglePurchaseCalls)
    }

    @Test
    fun imageOcclusionV1CreatesSharedIdSiblingsAndSyncsUpdates() = runTest {
        val engine = FakeRemEngine()
        val now = 1_700_000_000_000L
        val deck = engine.createDeck("Anatomy", null, null, now)
        val hash = engine.putAsset(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47), "image/png", now)

        val front = """
            Heart chambers
            ```rem-occlusion
            {
              "v": 1,
              "image": "asset:$hash",
              "mode": "hide-all",
              "masks": [
                { "id": 1, "type": "rect", "x": 0.1, "y": 0.1, "w": 0.2, "h": 0.2 },
                { "id": 1, "type": "ellipse", "x": 0.4, "y": 0.1, "w": 0.2, "h": 0.2 },
                { "id": 2, "type": "rect", "x": 0.1, "y": 0.5, "w": 0.3, "h": 0.2 }
              ]
            }
            ```
        """.trimIndent()

        val cards = engine.createCardOrCloze(deck.id, front, "Chambers", listOf("anatomy"), now)
        assertEquals(2, cards.size)
        assertEquals(listOf(1u, 2u), cards.map { it.clozeIndex })
        assertEquals(cards[0].siblingGroupId, cards[1].siblingGroupId)
        assertEquals(listOf(hash), cards[0].assetHashes)

        // Update occlusion note to drop mask 2 and add mask 3
        val updatedFront = """
            ```rem-occlusion
            {
              "v": 1,
              "image": "asset:$hash",
              "mode": "hide-one",
              "masks": [
                { "id": 1, "type": "rect", "x": 0.1, "y": 0.1, "w": 0.2, "h": 0.2 },
                { "id": 3, "type": "rect", "x": 0.5, "y": 0.5, "w": 0.2, "h": 0.2 }
              ]
            }
            ```
        """.trimIndent()

        val updated = engine.updateClozeNote(cards[0].id, null, updatedFront, null, null, now + 1000L)
        assertEquals(listOf(1u, 3u), updated.map { it.clozeIndex })
        assertEquals(cards[0].id, updated[0].id)
        assertEquals(2, engine.listCards(deck.id).size)
    }
}

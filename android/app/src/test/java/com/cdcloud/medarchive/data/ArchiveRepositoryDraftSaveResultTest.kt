package com.cdcloud.medarchive.data

import android.content.Context
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.flow.DraftSaveResult
import com.cdcloud.medarchive.core.flow.ReviewConflictPlan
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryDraftSaveResultTest {
    private lateinit var db: AppDatabase
    private lateinit var repo: ArchiveRepository

    private val failDraftUpdate = AtomicBoolean(false)
    private val failManualAdd = AtomicBoolean(false)
    private val blockDraftUpdate = AtomicBoolean(false)
    private val cancelDraftUpdate = AtomicBoolean(false)
    private val enteredCount = AtomicInteger(0)

    private val enteredRef = java.util.concurrent.atomic.AtomicReference(CountDownLatch(0))
    private val releaseRef = java.util.concurrent.atomic.AtomicReference(CountDownLatch(0))

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val cb = RoomDatabase.QueryCallback { sql, _ ->
            if (sql.startsWith("UPDATE documents SET candidatesJson = ?")) {
                if (blockDraftUpdate.get()) {
                    enteredCount.incrementAndGet()
                    enteredRef.get().countDown()
                    val ok = releaseRef.get().await(8, TimeUnit.SECONDS)
                    check(ok) { "timed out waiting release gate" }
                }
                if (cancelDraftUpdate.get()) {
                    throw kotlinx.coroutines.CancellationException("injected cancel")
                }
                if (failDraftUpdate.get()) {
                    throw RuntimeException("injected draft write failure")
                }
            }
            if (sql.startsWith("UPDATE documents SET isReady = 1, recognitionError = NULL, candidatesJson")) {
                if (failManualAdd.get()) {
                    throw RuntimeException("injected manual add failure")
                }
            }
        }
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java)
            .allowMainThreadQueries()
            .setQueryCallback(cb, Executor { it.run() })
            .build()
        repo = ArchiveRepository(context, db)
    }

    @After
    fun tearDown() {
        blockDraftUpdate.set(false)
        releaseRef.get().countDown()
        db.close()
    }

    private suspend fun seedDoc(
        cands: List<ParsedCandidate>,
        confirmed: List<Int> = emptyList(),
        isReady: Boolean = true,
        memberId: String = "m1"
    ): DocumentEntity {
        db.memberDao().upsert(MemberEntity(id = memberId, displayName = "本人"))
        val doc = DocumentEntity(
            memberId = memberId,
            title = "测试单据",
            storedFileName = "test_${java.util.UUID.randomUUID()}.jpg",
            originalFilename = "origin.jpg",
            mimeType = "image/jpeg",
            sha256 = java.util.UUID.randomUUID().toString().replace("-", "") + java.util.UUID.randomUUID().toString().replace("-", ""),
            documentDate = com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis("2026-04-18"),
            isReady = isReady,
            candidatesJson = repo.encodeCandidates(cands),
            confirmedIndices = confirmed
        )
        db.documentDao().upsert(doc)
        return db.documentDao().byId(doc.id)!!
    }

    private fun cand(id: String, value: String) = ParsedCandidate(
        id = id, kind = CandidateKind.OBSERVATION, provider = "rule", name = "项目$id", valueText = value
    )

    @Test
    fun repeatedVisitSubmissionIsIdempotentAndDoesNotReplaceAnExistingVisit() = runBlocking {
        seedDoc(emptyList())
        val a = repo.createManualEncounter("m1", null, "首次", "", "outpatient", "", "", "form-a")
        val b = repo.createManualEncounter("m1", null, "重试", "", "outpatient", "", "", "form-a")
        assertEquals(a.id, b.id)
        assertEquals("首次", db.encounterDao().all().single().hospital)
    }

    @Test
    fun unchangedIdsDoNotAllowStaleWritesAndResolutionDoesNotConfirm() = runBlocking {
        val baseline = listOf(cand("a", "6.3"))
        val local = listOf(cand("a", "9.88"))
        val latest = listOf(cand("a", "6.9"))
        val doc = seedDoc(latest)
        assertTrue(repo.saveDrafts(doc.id, local, baseline) is DraftSaveResult.CandidatesChanged)
        assertTrue(repo.confirmReviewDrafts(doc.id, local, baseline) is DraftSaveResult.CandidatesChanged)
        val plan = ReviewConflictPlan(baseline, local, latest, emptySet(), emptySet())
        assertTrue(repo.saveDrafts(doc.id, plan.resolve(setOf("a")), resolution = plan) is DraftSaveResult.Saved)
        val saved = db.documentDao().byId(doc.id)!!
        assertEquals(local, repo.decodeCandidates(saved))
        assertTrue(saved.confirmedIndices.isEmpty())
        assertTrue(repo.saveDrafts(doc.id, latest, resolution = plan) is DraftSaveResult.CandidatesChanged)
    }

    @Test
    fun aRemovedEditCanBeRestoredAsAnUnconfirmedManualItem() = runBlocking {
        val latest = listOf(cand("new", "5.6"))
        val doc = seedDoc(latest)
        val plan = ReviewConflictPlan(listOf(cand("old", "6.3")), listOf(cand("old", "9.88")), latest, emptySet(), emptySet())
        val restored = plan.resolve(setOf("old"))
        assertTrue(repo.saveDrafts(doc.id, restored, resolution = plan) is DraftSaveResult.Saved)
        val saved = db.documentDao().byId(doc.id)!!
        assertEquals(listOf("5.6", "9.88"), repo.decodeCandidates(saved).map { it.valueText })
        assertTrue(saved.confirmedIndices.isEmpty())
    }

    @Test
    fun saveDraftsReturnsSavedAndPersistsOnlyUnconfirmedItems() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "6.3"), cand("c2", "5.6")), confirmed = listOf(1))
        val edited = listOf(cand("c1", "9.1"), cand("c2", "99.9"))
        val res = repo.saveDrafts(doc.id, edited)
        assertTrue(res is DraftSaveResult.Saved)
        val saved = repo.decodeCandidates(db.documentDao().byId(doc.id)!!)
        assertEquals("9.1", saved[0].valueText)
        assertEquals("5.6", saved[1].valueText)
    }

    @Test
    fun saveDraftsReturnsCandidatesChangedOnReorderInsertOrDeleteWithoutWriting() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1"), cand("c2", "2")))
        val originalJson = db.documentDao().byId(doc.id)!!.candidatesJson

        assertTrue(repo.saveDrafts(doc.id, listOf(cand("c2", "2"), cand("c1", "9"))) is DraftSaveResult.CandidatesChanged)
        assertTrue(repo.saveDrafts(doc.id, listOf(cand("c1", "9"), cand("c2", "2"), cand("c3", "3"))) is DraftSaveResult.CandidatesChanged)
        assertTrue(repo.saveDrafts(doc.id, listOf(cand("c1", "9"))) is DraftSaveResult.CandidatesChanged)

        assertEquals(originalJson, db.documentDao().byId(doc.id)!!.candidatesJson)
    }

    @Test
    fun saveDraftsReturnsDocumentMissingForAbsentOrDeletedDoc() = runBlocking {
        assertTrue(repo.saveDrafts("no-such-id", listOf(cand("c1", "1"))) is DraftSaveResult.DocumentMissing)
        val doc = seedDoc(listOf(cand("c1", "1")))
        db.documentDao().delete(doc)
        val res = repo.saveDrafts(doc.id, listOf(cand("c1", "2")))
        assertTrue(res is DraftSaveResult.DocumentMissing)
    }

    @Test
    fun saveDraftsReturnsWriteFailedOnInjectedExceptionKeepsDbAndRetrySucceeds() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))
        val before = db.documentDao().byId(doc.id)!!.candidatesJson

        failDraftUpdate.set(true)
        val failed = repo.saveDrafts(doc.id, listOf(cand("c1", "8")))
        assertTrue(failed is DraftSaveResult.WriteFailed)
        assertTrue((failed as DraftSaveResult.WriteFailed).message.contains("injected draft write failure"))
        assertNotNull(failed.cause)
        assertEquals(before, db.documentDao().byId(doc.id)!!.candidatesJson)

        failDraftUpdate.set(false)
        val ok = repo.saveDrafts(doc.id, listOf(cand("c1", "8")))
        assertTrue(ok is DraftSaveResult.Saved)
        assertEquals("8", repo.decodeCandidates(db.documentDao().byId(doc.id)!!)[0].valueText)
    }

    @Test
    fun saveDraftsRethrowsCancellationExceptionAndDoesNotConvertToWriteFailed() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))
        cancelDraftUpdate.set(true)
        var threwCancel = false
        try {
            repo.saveDrafts(doc.id, listOf(cand("c1", "9")))
        } catch (e: kotlinx.coroutines.CancellationException) {
            threwCancel = true
        }
        assertTrue("CancellationException must propagate, not become WriteFailed", threwCancel)
        cancelDraftUpdate.set(false)
        assertEquals("1", repo.decodeCandidates(db.documentDao().byId(doc.id)!!)[0].valueText)
    }

    @Test
    fun saveDraftsEmptyOnNotReadyPreservesProtectionWithoutReportingConflict() = runBlocking {
        val doc = seedDoc(listOf(cand("k1", "1")), isReady = false)
        val res = repo.saveDrafts(doc.id, emptyList())
        assertTrue(res is DraftSaveResult.Saved)
        assertEquals("1", repo.decodeCandidates(db.documentDao().byId(doc.id)!!)[0].valueText)
    }

    @Test
    fun addManualCandidateDefaultUniqueAndExplicitCandidateIdIdempotent() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))
        val d1 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)
        val d2 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)
        assertNotNull(d1); assertNotNull(d2)
        assertEquals(2, d1!!.size)
        assertEquals(3, d2!!.size)
        assertNotEquals(d1.last().id, d2.last().id)

        val m1 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "fixed-op-id")!!
        val m2 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "fixed-op-id")!!
        val m3 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "fixed-op-id")!!
        assertEquals(4, m1.size)
        assertEquals(m1.map { it.id }, m2.map { it.id })
        assertEquals(m2.map { it.id }, m3.map { it.id })
        assertEquals(1, m3.count { it.id == "fixed-op-id" })
    }

    @Test
    fun addManualWriteFailureThrowsAndRetryWithSameCandidateIdAddsOnceIncludingLostResponse() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))

        failManualAdd.set(true)
        var threw = false
        try {
            repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "m-retry-1")
        } catch (e: Exception) {
            threw = true
        }
        assertTrue(threw)
        assertEquals(1, repo.decodeCandidates(db.documentDao().byId(doc.id)!!).size)

        failManualAdd.set(false)
        val r1 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "m-retry-1")!!
        val r2 = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "m-retry-1")!!
        assertEquals(2, r1.size)
        assertEquals(2, r2.size)

        // Simulate "committed in DB but response lost": real call then throw, then UI retries same candidateId
        var committedThrew = false
        try {
            repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "m-lost-resp").let { it ?: error("unexpected null") }
            throw RuntimeException("simulated response lost after commit")
        } catch (e: Exception) {
            committedThrew = true
        }
        assertTrue(committedThrew)
        assertTrue(repo.decodeCandidates(db.documentDao().byId(doc.id)!!).any { it.id == "m-lost-resp" })
        val afterRetry = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION, candidateId = "m-lost-resp")!!
        assertEquals(3, afterRetry.size)
        assertEquals(1, afterRetry.count { it.id == "m-lost-resp" })
    }

    @Test
    fun attachCommittedThenDraftFailureRetryOnlySavesDraftWithoutNewEncounter() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "6.3")))
        val enc = EncounterEntity(id = "enc-fixed-1", memberId = "m1", hospital = "仁和医院")
        db.encounterDao().upsert(enc)

        val ar = repo.attachDocuments("m1", enc.id, listOf(doc.id))
        assertTrue(ar.status != ArchiveRepository.AttachStatus.FAILED)
        assertEquals(enc.id, db.documentDao().byId(doc.id)!!.encounterId)
        val encCountBefore = db.encounterDao().all().size

        val edited = listOf(cand("c1", "8.8"))
        failDraftUpdate.set(true)
        val fail = repo.saveDrafts(doc.id, edited)
        assertTrue(fail is DraftSaveResult.WriteFailed)
        // Archive remains committed, not rolled back or duplicated
        assertEquals(enc.id, db.documentDao().byId(doc.id)!!.encounterId)

        failDraftUpdate.set(false)
        val ok = repo.saveDrafts(doc.id, edited)
        assertTrue(ok is DraftSaveResult.Saved)
        val reloaded = db.documentDao().byId(doc.id)!!
        assertEquals(enc.id, reloaded.encounterId)
        assertEquals("8.8", repo.decodeCandidates(reloaded)[0].valueText)
        assertEquals(encCountBefore, db.encounterDao().all().size)
        assertEquals(1, db.encounterDao().all().size)
    }

    @Test
    fun slowDraftWritesSerializeThroughRepositoryMutexWithoutInterleaving() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        enteredRef.set(entered)
        releaseRef.set(release)
        enteredCount.set(0)
        blockDraftUpdate.set(true)

        val slowOld = async(Dispatchers.Default) {
            repo.saveDrafts(doc.id, listOf(cand("c1", "111")))
        }
        try {
            if (!entered.await(6, TimeUnit.SECONDS)) {
                val sb = StringBuilder()
                Thread.getAllStackTraces().forEach { (t, st) ->
                    sb.append("THREAD ").append(t.name).append(" state=").append(t.state).append('\n')
                    st.take(35).forEach { sb.append("  at ").append(it.toString()).append('\n') }
                }
                java.io.File("/tmp/slow_debug_stacks.txt").writeText(sb.toString())
                fail("entered write gate timeout; r1done=${slowOld.isCompleted}")
            }
            val fastNew = async(Dispatchers.Default) {
                repo.saveDrafts(doc.id, listOf(cand("c1", "222")))
            }
            Thread.sleep(200)
            assertFalse("second save must wait on candidateWriteMutex while first write is gated", fastNew.isCompleted)
            assertEquals("only one write may enter SQL while gate is closed", 1, enteredCount.get())
            release.countDown()
            val r1 = slowOld.await()
            val r2 = fastNew.await()
            assertTrue("r1=$r1", r1 is DraftSaveResult.Saved)
            assertTrue("r2=$r2", r2 is DraftSaveResult.Saved)
            assertEquals("222", repo.decodeCandidates(db.documentDao().byId(doc.id)!!)[0].valueText)
        } finally {
            blockDraftUpdate.set(false)
            release.countDown()
            slowOld.join()
        }
    }

    @Test
    fun confirmReviewDraftsStrictIdsRejectsAddReplaceButAllowsPureReorder() = runBlocking {
        val cA = cand("idA", "5.6")
        val cB = cand("idB", "6.3")
        val doc = seedDoc(listOf(cA, cB), confirmed = listOf(0))
        val beforeJson = db.documentDao().byId(doc.id)!!.candidatesJson
        val beforeObsCount = db.observationDao().forDocument(doc.id).size

        // Replaced/inserted ID set -> CandidatesChanged and nothing written to business tables
        val replaced = listOf(cand("newX", "99"), cB)
        val res = repo.confirmReviewDrafts(doc.id, replaced)
        assertTrue(res is DraftSaveResult.CandidatesChanged)
        assertEquals(beforeJson, db.documentDao().byId(doc.id)!!.candidatesJson)
        assertEquals(beforeObsCount, db.observationDao().forDocument(doc.id).size)

        // Pure reorder with same IDs -> Saved: unconfirmed idB confirms with new 88.8, already-confirmed idA protected at 5.6
        val reorder = listOf(cB.copy(valueText = "88.8"), cA.copy(valueText = "1.1"))
        val ok = repo.confirmReviewDrafts(doc.id, reorder)
        assertTrue(ok is DraftSaveResult.Saved)
        val after = db.documentDao().byId(doc.id)!!
        assertTrue(after.confirmedIndices.size == 2)
        val decoded = repo.decodeCandidates(after)
        assertEquals("88.8", decoded.first { it.id == "idB" }.valueText)
        assertEquals("5.6", decoded.first { it.id == "idA" }.valueText)
    }

    @Test
    fun confirmProtectsAlreadyConfirmedValuesInCandidatesJson() = runBlocking {
        val cA = cand("keepA", "5.6")
        val cB = cand("pendB", "6.1")
        val doc = seedDoc(listOf(cA, cB), confirmed = listOf(0))
        db.observationDao().upsert(
            ObservationEntity(memberId = "m1", documentId = doc.id, indicatorId = "ind-keepA", valueNumeric = 5.6, observedAt = 1000L)
        )
        // Order [B, A] -> position 0 is B pending, position 1 is A confirmed; B needs date for observation confirm
        val docDated = db.documentDao().byId(doc.id)!!.copy(documentDate = com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis("2026-04-18"))
        db.documentDao().upsert(docDated)
        val incomingFixed = listOf(
            ParsedCandidate(id = "pendB", kind = CandidateKind.OBSERVATION, provider = "rule", name = "血糖", valueText = "6.1", valueNumeric = 6.1),
            cA.copy(valueText = "99.9")
        )
        val r = repo.confirmReviewDrafts(doc.id, incomingFixed)
        assertTrue("r=$r", r is DraftSaveResult.Saved)
        val reloaded = repo.decodeCandidates(db.documentDao().byId(doc.id)!!)
        assertEquals("5.6", reloaded.first { it.id == "keepA" }.valueText)
        assertEquals("6.1", reloaded.first { it.id == "pendB" }.valueText)
    }

    @Test
    fun unfiledIdsAmongChunksLargeListsSafely() = runBlocking {
        val doc = seedDoc(listOf(cand("c1", "1")))
        val many = (1..2105).map { "missing-$it" } + doc.id
        val res = repo.unfiledIdsAmong(many)
        assertEquals(listOf(doc.id), res)
    }

    @Test
    fun unfiledIdsAmongReturnsExactCommittedUnfiledIds() = runBlocking {
        val d1 = seedDoc(listOf(cand("c1", "1")))
        val d2 = seedDoc(listOf(cand("c2", "2")), memberId = "m1").copy(encounterId = "enc-x")
        db.documentDao().upsert(d2)
        val ids = repo.unfiledIdsAmong(listOf(d1.id, d2.id, "missing"))
        assertEquals(listOf(d1.id), ids)
        assertTrue(repo.unfiledIdsAmong(emptyList()).isEmpty())
    }
}

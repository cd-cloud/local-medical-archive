package com.cdcloud.medarchive.data

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.search.DocumentSearchEngine
import com.cdcloud.medarchive.ui.screens.buildShareIntent
import com.cdcloud.medarchive.ui.screens.planShareExportNames
import com.cdcloud.medarchive.ui.screens.stageOriginalsForShare
import com.cdcloud.medarchive.ui.screens.toSearchableDocument
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveVisitFlowTest {
    private lateinit var context: Context
    private lateinit var db: AppDatabase
    private lateinit var repo: ArchiveRepository

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        // Robolectric 每个用例使用不同的缓存目录，重新注册以刷新 FileProvider 路径缓存。
        val info = context.packageManager.resolveContentProvider(
            "${context.packageName}.fileprovider", PackageManager.GET_META_DATA
        )
        FileProvider().attachInfo(context, requireNotNull(info))
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        repo = ArchiveRepository(context, db)
    }

    @After
    fun tearDown() = db.close()

    private suspend fun visit(memberId: String) = repo.createManualEncounter(
        memberId, ArchiveRepository.parseIsoMillis("2026-03-18"), "示例医院", "眼科", "outpatient", "复查", "下次带报告"
    )

    private suspend fun add(memberId: String, number: Int, visitId: String? = null): DocumentEntity {
        val result = repo.ingestBytesDetailed(
            "sample-$number".toByteArray(), "检查单.pdf", "application/pdf", memberId, visitId
        )
        return (result as ArchiveRepository.IngestOutcome.Added).doc
    }

    @Test
    fun existingVisitAndTwentyInboxFilesCanBeFoundSharedAndUndoneIndependently() = runBlocking {
        val member = repo.createMember("家人甲")
        val other = repo.createMember("家人乙")
        val encounter = visit(member.id)
        val first = add(member.id, 0, encounter.id)
        val inbox = (1..20).map { add(member.id, it) }
        val ids = inbox.map { it.id }
        val otherFile = add(other.id, 21)
        for (doc in listOf(inbox.last(), otherFile)) {
            repo.saveRecognition(doc.id, "眼底摄影检查报告", "fixture", null)
        }

        val invalid = repo.attachDocuments(member.id, encounter.id, ids + otherFile.id)
        assertEquals(ArchiveRepository.AttachStatus.FAILED, invalid.status)
        assertEquals(listOf(first.id), db.documentDao().all().filter { it.encounterId != null }.map { it.id })

        val attached = repo.attachDocuments(member.id, encounter.id, ids + first.id + ids.first())
        assertEquals(ids, attached.addedDocIds)
        assertEquals(listOf(first.id), attached.alreadyDocIds)
        val rows = db.documentDao().all()
        val byId = rows.associateBy { it.id }
        val batch = ids.map { byId.getValue(it) }
        assertTrue(batch.all { it.encounterId == encounter.id && it.confirmedIndices.isEmpty() })
        assertTrue(db.observationDao().all().isEmpty())

        val visits = db.encounterDao().all().associateBy { it.id }
        val index = rows.map { it.toSearchableDocument(visits[it.encounterId]) }
        assertEquals(ids.last(), DocumentSearchEngine.search(index, "眼科 眼底摄影", member.id).single().id)
        assertEquals(ids.last(), DocumentSearchEngine.search(index, "眼底摄影", member.id).single().id)

        val selected = batch.reversed()
        val names = planShareExportNames(selected)
        assertEquals(20, names.distinct().size)
        val (uris, mime) = stageOriginalsForShare(context, selected, names, repo)
        val intent = buildShareIntent(uris, mime)
        assertEquals(Intent.ACTION_SEND_MULTIPLE, intent.action)
        assertEquals("application/pdf", intent.type)
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        val clip = requireNotNull(intent.clipData)
        assertEquals(20, clip.itemCount)
        for (i in selected.indices) {
            val uri = clip.getItemAt(i).uri
            assertEquals(names[i], uri.lastPathSegment)
            val bytes = context.contentResolver.openInputStream(uri)!!.use { it.readBytes() }
            assertArrayEquals("sample-${20 - i}".toByteArray(), bytes)
        }

        repo.undoAttach(requireNotNull(attached.token))
        val after = db.documentDao().all()
        assertEquals(listOf(first.id), after.filter { it.encounterId != null }.map { it.id })
        assertEquals(22, after.size)
        assertTrue(after.all { repo.originalFile(it).isFile })
        assertEquals("眼底摄影检查报告", db.documentDao().byId(ids.last())!!.ocrText)
    }

    @Test
    fun missingOriginalDiscardsOnlyTheFailedShareBatch() = runBlocking {
        val member = repo.createMember("家人甲")
        val pair = listOf(add(member.id, 1), add(member.id, 2))
        val (uris, mime) = stageOriginalsForShare(context, pair.take(1), planShareExportNames(pair.take(1)), repo)
        assertEquals(Intent.ACTION_SEND, buildShareIntent(uris, mime).action)
        val root = File(context.cacheDir, "share_exports")
        val before = root.list()!!.toSet()
        assertTrue(repo.originalFile(pair.last()).delete())
        try {
            stageOriginalsForShare(context, pair, planShareExportNames(pair), repo)
            fail("缺少第二份原件时不能只分享第一份")
        } catch (expected: IllegalStateException) {
            assertTrue(expected.message.orEmpty().contains("原件暂不可读"))
        }
        assertEquals(before, root.list()!!.toSet())
        assertTrue(repo.originalFile(pair.first()).isFile)
    }

    @Test
    fun restoreTwicePreservesVisitInboxAndOriginalBytes() = runBlocking {
        val member = repo.createMember("家人甲")
        val visit = visit(member.id)
        val filed = add(member.id, 1, visit.id)
        val inbox = add(member.id, 2)
        val password = "sample-passphrase"
        val bytes = repo.exportBackup(password)
        // 清空测试库及其两份原件，防止旧文件让恢复测试误通过。
        db.clearAllTables()
        for (doc in listOf(filed, inbox)) assertTrue(repo.originalFile(doc).delete())

        assertEquals(2, repo.importBackup(bytes, password).importedDocs)
        assertEquals(0, repo.importBackup(bytes, password).importedDocs)
        val restored = db.encounterDao().all().single()
        assertEquals("下次带报告", restored.summaryText)
        val rows = db.documentDao().all()
        assertEquals(2, rows.size)
        assertTrue(rows.all { it.memberId == restored.memberId })
        assertArrayEquals("sample-1".toByteArray(), repo.originalFile(rows.single { it.encounterId == restored.id }).readBytes())
        assertArrayEquals("sample-2".toByteArray(), repo.originalFile(rows.single { it.encounterId == null }).readBytes())
    }
}

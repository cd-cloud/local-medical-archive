package com.cdcloud.medarchive.data

import android.content.Intent
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.core.content.FileProvider
import android.content.pm.PackageManager
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.ui.screens.buildShareIntent
import com.cdcloud.medarchive.ui.screens.planShareExportNames
import com.cdcloud.medarchive.ui.screens.stageOriginalsForShare
import com.cdcloud.medarchive.ui.screens.stageOriginalsForShareWithDir
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.util.zip.ZipInputStream

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ShareSelectionGuardTest {
    private lateinit var context: MedArchiveApp
    private lateinit var db: AppDatabase
    private lateinit var repo: ArchiveRepository

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        val info = context.packageManager.resolveContentProvider(
            "${context.packageName}.fileprovider", PackageManager.GET_META_DATA
        )
        FileProvider().attachInfo(context, requireNotNull(info))
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        repo = ArchiveRepository(context, db)
    }

    @After
    fun tearDown() = db.close()

    @Test
    fun sameDisplayNameDifferentBytesShareInListOrderWithUniqueNamesAndExactBytes() = runBlocking {
        // Use two real M20 PDFs with distinct bytes but set identical display title (S2 scenario)
        val zipBytes = javaClass.getResourceAsStream("/fixtures/M20.zip")!!.use { it.readBytes() }
        val pdfBytes = ArrayList<Pair<String, ByteArray>>()
        ZipInputStream(zipBytes.inputStream()).use { zis ->
            while (true) {
                val e = zis.nextEntry ?: break
                if (e.name.endsWith(".pdf")) {
                    val name = e.name.substringAfterLast('/')
                    pdfBytes.add(name to zis.readBytes())
                }
                zis.closeEntry()
            }
        }
        assertEquals(20, pdfBytes.size)
        pdfBytes.sortBy { it.first }

        val member = repo.createMember("甲")
        val other = repo.createMember("乙")
        val b1 = repo.ingestBytes(pdfBytes[0].second, pdfBytes[0].first, "application/pdf", member.id, null)!!
        val b2 = repo.ingestBytes(pdfBytes[1].second, pdfBytes[1].first, "application/pdf", member.id, null)!!
        // Other member same title file must never sneak into selected list
        val otherDoc = repo.ingestBytes("other-member-same-title".toByteArray(), "other.pdf", "application/pdf", other.id, null)!!
        for (d in listOf(b1, b2, otherDoc)) {
            repo.updateDocumentMeta(d.id, "同名血常规报告", null, ArchiveRepository.parseIsoMillis("2026-03-18"), "示例医院")
        }

        val liveDocs = repo.documents.first().associateBy { it.id }
        // 反向勾选：先勾 b2 再勾 b1；模拟搜索页展示顺序 [b1, b2] -> 共用有序选择
        val orderedIds = com.cdcloud.medarchive.core.flow.ShareSelectionVerifier.orderedVisibleSelection(
            listOf(b1.id, b2.id), listOf(b2.id, b1.id, otherDoc.id), member.id,
            mapOf(b1.id to member.id, b2.id to member.id, otherDoc.id to other.id)
        )
        assertEquals(listOf(b1.id, b2.id), orderedIds)

        val orderedDocs = orderedIds.map { liveDocs[it]!! }
        val names = planShareExportNames(orderedDocs)
        assertEquals(2, names.size)
        assertNotEquals("同名外发文件名必须唯一", names[0], names[1])
        assertTrue(names.all { it.endsWith(".pdf") })

        val (uris, mime) = stageOriginalsForShare(context, orderedDocs, names, repo)
        val intent = buildShareIntent(uris, mime)
        assertEquals(Intent.ACTION_SEND_MULTIPLE, intent.action)
        assertEquals(uris.size, intent.clipData!!.itemCount)
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        val extraStreams = intent.getStringArrayListExtra(Intent.EXTRA_STREAM)
        assertNotNull(extraStreams)
        assertEquals(2, extraStreams!!.size)
        for (i in 0 until 2) {
            assertEquals(uris[i], intent.clipData!!.getItemAt(i).uri)
            assertEquals(uris[i], extraStreams[i])
            assertEquals(names[i], uris[i].lastPathSegment)
            val read = context.contentResolver.openInputStream(uris[i])!!.use { it.readBytes() }
            assertArrayEquals("第 $i 份交付字节必须与预览顺序对应", orderedDocs[i].let { repo.originalFile(it).readBytes() }, read)
        }
    }

    @Test
    fun t17SecondBatchFailureOrChoosFailureCleansOnlyOwnBatchAndPreservesFirstBatchAndOriginals() = runBlocking {
        val member = repo.createMember("甲")
        val d1 = repo.ingestBytes("batch1-a".toByteArray(), "a.pdf", "application/pdf", member.id, null)!!
        val d2 = repo.ingestBytes("batch1-b".toByteArray(), "b.pdf", "application/pdf", member.id, null)!!
        val d3 = repo.ingestBytes("batch2-a".toByteArray(), "c.pdf", "application/pdf", member.id, null)!!
        val d4 = repo.ingestBytes("batch2-b".toByteArray(), "d.pdf", "application/pdf", member.id, null)!!

        // 第一批成功暂存（已交付系统等待接收方读取）
        val batch1Docs = listOf(d1, d2)
        val firstTriple = stageOriginalsForShareWithDir(context, batch1Docs, planShareExportNames(batch1Docs), repo)
        val firstDir = firstTriple.third
        assertTrue(firstDir.isDirectory)
        assertEquals(2, firstDir.listFiles()!!.size)

        val root = File(context.cacheDir, "share_exports")
        val beforeSecond = root.list()!!.toSet()

        // 第二批末件不可读 -> 失败清理本批目录，第一批目录与原件不动
        val batch2Docs = listOf(d3, d4)
        assertTrue(repo.originalFile(d4).delete())
        try {
            stageOriginalsForShare(context, batch2Docs, planShareExportNames(batch2Docs), repo)
            fail("must fail on missing second item")
        } catch (expected: IllegalStateException) {
            assertTrue(expected.message.orEmpty().contains("原件暂不可读"))
        }
        assertEquals("no leftover temp dir from failed batch 2", beforeSecond, root.list()!!.toSet())
        assertTrue(firstDir.isDirectory)
        assertEquals(2, firstDir.listFiles()!!.size)
        assertTrue(repo.originalFile(d1).isFile)
        assertTrue(repo.originalFile(d2).isFile)
        assertTrue(repo.originalFile(d3).isFile)
    }
}

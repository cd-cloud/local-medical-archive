package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.text.PDFTextStripper
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryPdfCopyTest {
    private fun makeTextPdf(text: String): ByteArray {
        PDFBoxResourceLoader.init(ApplicationProvider.getApplicationContext())
        val doc = PDDocument()
        try {
            val page = PDPage(PDRectangle.A4)
            doc.addPage(page)
            PDPageContentStream(doc, page).use { s ->
                s.beginText()
                s.setFont(PDType1Font.HELVETICA, 20f)
                s.newLineAtOffset(60f, 720f)
                s.showText(text)
                s.endText()
            }
            val bos = ByteArrayOutputStream()
            doc.save(bos)
            return bos.toByteArray()
        } finally {
            doc.close()
        }
    }

    private fun copyDirFiles(context: Context): Set<String> =
        File(context.cacheDir, "share_exports/pdf_copies").list()?.toSet().orEmpty()

    @Test
    fun exportCopyKeepsOriginalsRecordsAndRequestedPageOrder() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val alphaBytes = makeTextPdf("PAGE_ALPHA_ONE")
        val betaBytes = makeTextPdf("PAGE_BETA_TWO")
        val d1 = (repo.ingestBytesDetailed(alphaBytes, "回访原单A.pdf", "application/pdf", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val d2 = (repo.ingestBytesDetailed(betaBytes, "回访原单B.pdf", "application/pdf", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        db.documentDao().updateConfirmState(d1.id, d1.candidatesJson.orEmpty(), listOf(0), d1.documentType, d1.documentDate, d1.hospital, d1.title)

        val beforeTotal = db.documentDao().all().size
        val beforeD1 = db.documentDao().byId(d1.id)!!
        val beforeD2 = db.documentDao().byId(d2.id)!!

        // 按预览顺序 d2 在前、d1 在后导出；重复调用再导一次也不影响原件
        val copy1 = repo.exportPdfCopy(listOf(d2.id, d1.id))
        val copy2 = repo.exportPdfCopy(listOf(d2.id, d1.id))

        assertTrue(copy1.exists() && copy1.length() > 0)
        assertTrue(copy2.exists() && copy1.name != copy2.name)
        PDDocument.load(copy1).use { pdf ->
            assertEquals(2, pdf.numberOfPages)
            val stripper = PDFTextStripper()
            stripper.setStartPage(1); stripper.setEndPage(1)
            val page1Text = stripper.getText(pdf)
            stripper.setStartPage(2); stripper.setEndPage(2)
            val page2Text = stripper.getText(pdf)
            assertTrue("第 1 页应为顺序首位的 B: $page1Text", page1Text.contains("PAGE_BETA_TWO"))
            assertTrue("第 2 页应为顺序次位的 A: $page2Text", page2Text.contains("PAGE_ALPHA_ONE"))
        }
        assertEquals("不新增一套单据记录", beforeTotal, db.documentDao().all().size)
        assertEquals(beforeD1, db.documentDao().byId(d1.id)!!)
        assertEquals(beforeD2, db.documentDao().byId(d2.id)!!)
        assertTrue(repo.originalFile(d1).exists() && repo.originalFile(d2).exists())
        assertTrue(db.observationDao().forDocument(d1.id).isEmpty())
        assertTrue(copy1.absolutePath.startsWith(File(context.cacheDir, "share_exports").absolutePath))
    }

    @Test
    fun exportCopyFailureCleansPartialFilesAndLeavesOriginals() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val mom = repo.createMember("爸爸")
        val good = (repo.ingestBytesDetailed(makeTextPdf("GOOD_PDF"), "good.pdf", "application/pdf", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val bad = (repo.ingestBytesDetailed("corrupted-not-an-image-or-pdf".toByteArray(), "broken.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        // 模拟原件物理文件已丢失（真机与 Robolectric 行为一致地确定失败）
        assertTrue(repo.originalFile(bad).delete())
        val beforeDir = copyDirFiles(context)
        val beforeDocs = AppDatabase.get(context).documentDao().all()

        try {
            repo.exportPdfCopy(listOf(good.id, bad.id))
            fail("损坏输入应当失败抛错")
        } catch (_: Exception) {
            // expected
        }

        assertEquals("失败不得残留 .tmp 或半成品 PDF", beforeDir, copyDirFiles(context))
        assertEquals("失败不得改动任何数据库单据记录", beforeDocs, AppDatabase.get(context).documentDao().all())
        assertTrue("正常原件仍在", repo.originalFile(good).exists())
        assertEquals("数据库记录保留未删", beforeDocs.size, AppDatabase.get(context).documentDao().all().size)
        try { repo.exportPdfCopy(listOf(good.id, "deleted-missing-doc-id")); fail("不存在单据应失败") } catch (_: Exception) { }
        assertEquals(beforeDir, copyDirFiles(context))
        assertFalse(copyDirFiles(context).any { it.endsWith(".tmp") })
    }
}

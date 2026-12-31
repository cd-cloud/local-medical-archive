package com.cdcloud.medarchive.ocr

import android.content.Context
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import androidx.test.core.app.ApplicationProvider
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class DocumentPipelineImportSafetyTest {
    private lateinit var context: Context

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        val info = context.packageManager.resolveContentProvider(
            "${context.packageName}.fileprovider", PackageManager.GET_META_DATA
        )
        FileProvider().attachInfo(context, requireNotNull(info))
    }

    private fun zipPdfEntries(): Map<String, ByteArray> {
        val map = HashMap<String, ByteArray>()
        javaClass.getResourceAsStream("/fixtures/M20.zip")!!.use { zis ->
            java.util.zip.ZipInputStream(zis).use { zip ->
                while (true) {
                    val e = zip.nextEntry ?: break
                    if (e.name.endsWith(".pdf")) map[e.name.substringAfterLast('/')] = zip.readBytes()
                    zip.closeEntry()
                }
            }
        }
        return map
    }

    @Test
    fun corruptPdfRejectedByPrecheckAndSourceFileKept() {
        val dir = File(context.cacheDir, "share_exports/pdf_precheck_${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val garbage = File(dir, "garbage.pdf").apply { writeBytes("not a pdf at all".toByteArray()) }
            val fakeHeader = File(dir, "fake_header.pdf").apply { writeBytes("%PDF-1.4\n1 0 obj\n<< broken truncated".toByteArray()) }
            for (f in listOf(garbage, fakeHeader)) {
                assertNotNull(DocumentPipeline.pdfValidationError(context, f.readBytes()))
                assertNull(DocumentPipeline.readStagedFileDownsampled(context, f, f.name, "application/pdf"))
                assertNull(DocumentPipeline.readUriDownsampled(context, FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", f), "application/pdf"))
                assertTrue("源文件必须保留", f.isFile && f.length() > 0L)
            }
        } finally {
            dir.deleteRecursively()
        }
        Unit
    }

    @Test
    fun realM20PdfPassesPrecheckUnchanged() {
        val pdfs = zipPdfEntries()
        val bytes = pdfs["M20-01.pdf"]!!
        assertNull(DocumentPipeline.pdfValidationError(context, bytes))
        val dir = File(context.cacheDir, "share_exports/pdf_ok_${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val f = File(dir, "M20-01.pdf").apply { writeBytes(bytes) }
            val pf = DocumentPipeline.readStagedFileDownsampled(context, f, "M20-01.pdf", "application/pdf")
            assertNotNull(pf)
            assertEquals("application/pdf", pf!!.mime)
            assertArrayEquals(bytes, pf.bytes)
            val pfUri = DocumentPipeline.readUriDownsampled(context, FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", f), "application/pdf")
            assertNotNull(pfUri)
            assertArrayEquals(bytes, pfUri!!.bytes)
        } finally {
            dir.deleteRecursively()
        }
        Unit
    }

    @Test
    fun passwordProtectedAndOwnerOnlyEncryptedPdfsRemainAccepted() {
        for (userPass in listOf("secret123", "")) {
            val bos = ByteArrayOutputStream()
            PDDocument().use { doc ->
                doc.addPage(PDPage())
                doc.protect(StandardProtectionPolicy("owner-$userPass", userPass, AccessPermission()))
                doc.save(bos)
            }
            val encBytes = bos.toByteArray()
            assertNull(
                "加密但结构有效的 PDF 必须正常收下（留给用户解锁），userPass=$userPass",
                DocumentPipeline.pdfValidationError(context, encBytes)
            )
            val dir = File(context.cacheDir, "pdf_enc_${UUID.randomUUID()}").apply { mkdirs() }
            try {
                val f = File(dir, "enc.pdf").apply { writeBytes(encBytes) }
                assertNotNull(DocumentPipeline.readStagedFileDownsampled(context, f, "enc.pdf", "application/pdf"))
            } finally {
                dir.deleteRecursively()
            }
        }
        Unit
    }

    @Test
    fun boundedImportStreamStopsEarlyAndReadsExactBelowCap() {
        val exact = ByteArray(2048) { (it % 251).toByte() }
        val readOk = DocumentPipeline.readBytesBounded(ByteArrayInputStream(exact), 2048)
        assertNotNull(readOk)
        assertArrayEquals(exact, readOk)
        val oversized = ByteArray(70 * 1024)
        assertNull(DocumentPipeline.readBytesBounded(ByteArrayInputStream(oversized), 64 * 1024L))
        assertEquals(128L * 1024 * 1024, DocumentPipeline.MAX_IMPORT_FILE_BYTES)
        Unit
    }
}

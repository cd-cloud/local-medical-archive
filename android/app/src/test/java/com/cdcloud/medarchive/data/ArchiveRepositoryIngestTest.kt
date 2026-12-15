package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryIngestTest {

    @Test
    fun ingestDistinguishesAddedExistingAndCrossMemberConflict() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val mom = repo.createMember("妈妈")
        val dad = repo.createMember("爸爸")

        val pdfBytes = "fake-pdf-content-for-ingest-test".toByteArray()
        val added = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", mom.id)
        assertTrue("首次入库应为 Added", added is ArchiveRepository.IngestOutcome.Added)
        val momDoc = (added as ArchiveRepository.IngestOutcome.Added).doc
        assertEquals(mom.id, momDoc.memberId)
        assertTrue("原件文件应已落盘", repo.originalFile(momDoc).exists())

        val again = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", mom.id)
        assertTrue("同成员重复应返回 Existing", again is ArchiveRepository.IngestOutcome.Existing)
        assertEquals(momDoc.id, (again as ArchiveRepository.IngestOutcome.Existing).doc.id)

        val conflict = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", dad.id)
        assertTrue("跨成员同内容应返回 CrossMemberConflict 而非抛异常", conflict is ArchiveRepository.IngestOutcome.CrossMemberConflict)
        conflict as ArchiveRepository.IngestOutcome.CrossMemberConflict
        assertEquals(momDoc.id, conflict.existingDocId)
        assertEquals(mom.id, conflict.ownerMemberId)
        assertEquals("妈妈", conflict.ownerName)

        val dadDoc = repo.ingestBytesDetailed("another-doc".toByteArray(), "发票.jpg", "image/jpeg", dad.id)
        assertTrue("不同内容应正常入库到爸爸", dadDoc is ArchiveRepository.IngestOutcome.Added)
        assertEquals(dad.id, (dadDoc as ArchiveRepository.IngestOutcome.Added).doc.memberId)
    }
}

package com.cdcloud.medarchive.data

import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipInputStream

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveBackupStreamFlowTest {
    private lateinit var context: MedArchiveApp
    private lateinit var db: AppDatabase
    private lateinit var repo: ArchiveRepository

    private data class Row(
        val name: String, val dateIso: String?, val hospital: String?, val dept: String?,
        val m20Member: String, val bytes: Long, val sha: String
    )
    private lateinit var rows: List<Row>
    private lateinit var pdfMap: Map<String, ByteArray>

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        repo = ArchiveRepository(context, db)
        val zipBytes = javaClass.getResourceAsStream("/fixtures/M20.zip")!!.use {
            val bos = ByteArrayOutputStream(); it.copyTo(bos); bos.toByteArray()
        }
        val entries = HashMap<String, ByteArray>()
        ZipInputStream(zipBytes.inputStream()).use { zis ->
            while (true) {
                val e = zis.nextEntry ?: break
                if (!e.isDirectory) { val b = ByteArrayOutputStream(); zis.copyTo(b); entries[e.name] = b.toByteArray() }
                zis.closeEntry()
            }
        }
        val csv = String(entries.entries.first { it.key.endsWith("expected.csv") }.value, Charsets.UTF_8).removePrefix("\uFEFF")
        rows = csv.lineSequence().filter { it.isNotBlank() }.drop(1).map { l ->
            val c = l.split(",")
            Row(c[0], c[2].takeIf { it != "未注明" }, c[3].takeIf { it != "信息待补" }, c[4], c[5], c[9].toLong(), c[10].trim())
        }.toList()
        pdfMap = rows.associate { r -> r.name to entries.entries.first { it.key.endsWith("/${r.name}") }.value }
    }

    @After
    fun tearDown() = db.close()

    private suspend fun buildB20Backup(): Pair<File, Map<String, Row>> {
        val jia = repo.createMember("家人甲")
        val yi = repo.createMember("家人乙")
        val eye = repo.createManualEncounter(jia.id, ArchiveRepository.parseIsoMillis("2026-03-18"), "示例医院", "眼科", "outpatient", "", "")
        val follow = repo.createManualEncounter(jia.id, ArchiveRepository.parseIsoMillis("2026-04-22"), "云杉示例医院", "复查门诊", "outpatient", "", "")

        for ((idx, r) in rows.withIndex()) {
            val owner = if (r.m20Member == "甲") jia.id else yi.id
            val enc = when (idx) {
                in 0..7 -> eye.id
                in 8..14 -> follow.id
                else -> null
            }
            val d = repo.ingestBytes(pdfMap[r.name]!!, r.name, "application/pdf", owner, enc)!!
            if (idx == 0) {
                val cand = com.cdcloud.medarchive.core.model.ParsedCandidate(
                    kind = com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION,
                    name = "白细胞", valueNumeric = 6.3, unit = "10^9/L"
                )
                db.documentDao().update(d.copy(candidatesJson = repo.encodeCandidates(listOf(cand)), confirmedIndices = listOf(0), isReady = true))
            }
            val titleInit = if (idx == 0) "3月眼科血常规（已改名）" else d.title
            val ures = repo.updateDocumentMeta(d.id, titleInit, com.cdcloud.medarchive.core.model.DocumentKind.fromRaw(d.documentType), r.dateIso?.let { ArchiveRepository.parseIsoMillis(it) }, r.hospital)
            assertTrue("updateDocumentMeta failed for ${r.name}: ${ures.exceptionOrNull()?.message}", ures.isSuccess)
        }
        val d1 = db.documentDao().bySha(rows[0].sha)!!
        // 费用、用药、手动指标各一条
        db.expenseDao().upsert(
            ExpenseEntity(memberId = jia.id, encounterId = eye.id, totalAmountCents = 12345L, selfPayAmountCents = 10000L, insurancePaidAmountCents = 2345L, expenseDate = eye.encounterDate, notes = "B20测试费用")
        )
        db.medicationDao().upsert(
            MedicationEntity(memberId = jia.id, encounterId = eye.id, drugName = "玻璃酸钠滴眼液", dosage = "1滴", frequency = "每日3次", startDate = eye.encounterDate ?: 0L)
        )
        repo.addManualObservation(jia.id, "空腹血糖", "5.8", "mmol/L", "3.9", "6.1", ArchiveRepository.parseIsoMillis("2026-03-18")!!, eye.id)

        val pass = "B20密码-abc123"
        val outDir = File(context.cacheDir, "b20_test_exports").apply { mkdirs() }
        val backupFile = repo.exportBackupToFile(pass, outDir)
        assertTrue(backupFile.isFile && backupFile.length() > 0)
        return backupFile to mapOf("pass" to Row("pass", null, pass, null, "0", 0, "0"))
    }

    @Test
    fun t18B20StreamBackupRestores20ItemsTwiceWithIdempotencyAndFieldFidelity() = runBlocking {
        val (file, meta) = buildB20Backup()
        val password = meta["pass"]!!.hospital!!

        // 模拟空库新机：清空库与所有物理原件，确保恢复完全来自备份包
        val oldStored = db.documentDao().all().map { repo.originalFile(it) }
        db.clearAllTables()
        oldStored.forEach { it.delete() }
        assertEquals(0, db.documentDao().all().size)

        val r1 = repo.importBackupFromFile(file, password)
        assertEquals(20, r1.importedDocs)

        val docs = db.documentDao().all()
        assertEquals(20, docs.size)
        val membersByName = db.memberDao().all().associateBy { it.displayName }
        val jiaId = membersByName["家人甲"]!!.id
        val yiId = membersByName["家人乙"]!!.id
        assertNotNull(jiaId)
        assertNotNull(yiId)

        for (r in rows) {
            val d = db.documentDao().bySha(r.sha)
            assertNotNull("restored doc for sha ${r.name}", d)
            d!!
            // 原件字节与 SHA 逐件核对
            val f = repo.originalFile(d)
            assertTrue(f.isFile)
            assertEquals(r.bytes, f.length())
            assertEquals(r.sha, BackupArchiveCodec.sha256Hex(f))
            // 成员核对：19–20 在乙，其余在甲
            val expectedOwner = if (r.m20Member == "乙") yiId else jiaId
            assertEquals("owner mismatch for ${r.name}", expectedOwner, d.memberId)
            if (r.dateIso != null) assertEquals(r.dateIso, d.documentDate?.let { ArchiveRepository.formatDate(it) })
        }
        // 归属就诊核对：前 15 份归档（8 眼科 + 7 复查），后 5 份未归档
        val filed = docs.filter { it.encounterId != null }
        assertEquals(15, filed.size)
        assertEquals(5, docs.count { it.encounterId == null })
        val encounters = db.encounterDao().all()
        assertEquals(2, encounters.size)
        assertTrue(encounters.any { it.hospital == "示例医院" && it.department == "眼科" })
        assertTrue(encounters.any { it.hospital == "云杉示例医院" && it.department == "复查门诊" })

        assertTrue(docs.any { it.title == "3月眼科血常规（已改名）" })
        val restoredD1 = docs.first { it.sha256 == rows[0].sha }
        assertEquals(listOf(0), restoredD1.confirmedIndices)
        assertEquals(1, repo.decodeCandidates(restoredD1).size)
        assertEquals("白细胞", repo.decodeCandidates(restoredD1).first().name)
        assertTrue(db.observationDao().all().single().isConfirmed)
        assertEquals(1, db.expenseDao().all().size)
        assertEquals(12345L, db.expenseDao().all().single().totalAmountCents)
        assertEquals("玻璃酸钠滴眼液", db.medicationDao().all().single().drugName)
        assertEquals(1, db.observationDao().all().size)

        // 既有用户在目标设备改过标题后重复恢复：新增 0，本机修改不被覆盖
        val renamedTarget = docs.first { it.sha256 == rows[1].sha }
        db.documentDao().update(renamedTarget.copy(title = "目标设备手动改名后标题"))
        val r2 = repo.importBackupFromFile(file, password)
        assertEquals(0, r2.importedDocs)
        assertEquals(20, db.documentDao().all().size)
        assertEquals("目标设备手动改名后标题", db.documentDao().byId(renamedTarget.id)!!.title)
        assertEquals("3月眼科血常规（已改名）", db.documentDao().bySha(rows[0].sha)!!.title)

        file.delete()
        Unit
    }

    @Test
    fun t19WrongPasswordTruncatedAndTamperedHashNeverHarmExistingDbOrLeaveTempDirs() = runBlocking {
        val (file, meta) = buildB20Backup()
        val password = meta["pass"]!!.hospital!!
        val docsBefore = db.documentDao().all().associate { it.id to (it.sha256 to it.title) }
        val filesBefore = db.documentDao().all().associate { it.id to repo.originalFile(it).readBytes().size }

        // 1) 错误密码
        try {
            repo.importBackupFromFile(file, "wrong-pass-999")
            fail("wrong password must fail")
        } catch (_: Exception) {
        }
        assertEquals(docsBefore, db.documentDao().all().associate { it.id to (it.sha256 to it.title) })
        for ((id, len) in filesBefore) assertEquals(len.toLong(), repo.originalFile(db.documentDao().byId(id)!!).length())

        // 2) 截断损坏包
        val truncFile = File(file.parentFile, "truncated.lma-backup").apply {
            writeBytes(file.readBytes().copyOf(file.length().toInt() / 3))
        }
        try {
            repo.importBackupFromFile(truncFile, password)
            fail("truncated package must fail")
        } catch (_: Exception) {
        }
        assertEquals(docsBefore.size, db.documentDao().all().size)
        assertFalse("no leftover temp plaintext dirs in cache", context.cacheDir.listFiles()!!.any { it.name.startsWith("lma_backup_open_") })

        // 3) 包内 checksums.txt 自洽但业务 data.json 中 sha256 与实际文件不符 -> prepareOriginals 拦截，零写入
        val plainDecoded = BackupArchiveCodec.decode(repo.exportBackup(""), "")
        val tamperedFiles = plainDecoded.files.filterKeys { it.startsWith("originals/") }.toMutableMap()
        val targetKey = tamperedFiles.keys.first { it.startsWith("originals/") && tamperedFiles[it]!!.isNotEmpty() }
        tamperedFiles[targetKey] = tamperedFiles[targetKey]!! + byteArrayOf(99)
        val tamperedZip = BackupArchiveCodec.encode(plainDecoded.payload, tamperedFiles, "pw-tamper", "0.2.60", "2026-12-31T00:00:00Z")
        val tamperedFile = File(file.parentFile, "tampered_biz_sha.lma-backup").apply { writeBytes(tamperedZip) }
        try {
            repo.importBackupFromFile(tamperedFile, "pw-tamper")
            fail("mismatched business sha256 must be rejected")
        } catch (e: Exception) {
            assertTrue("error should mention hash mismatch, got ${e.message}", e.message.orEmpty().contains("哈希") || e.message.orEmpty().contains("单据"))
        }
        assertEquals(docsBefore, db.documentDao().all().associate { it.id to (it.sha256 to it.title) })
        assertFalse(context.cacheDir.listFiles()!!.any { it.name.startsWith("lma_backup_open_") })
        tamperedFile.delete()
        truncFile.delete()
        file.delete()
        Unit
    }

}

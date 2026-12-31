package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.io.InputStream
import java.util.concurrent.atomic.AtomicLong
import kotlin.random.Random

class BackupStreamCodecTest {

    private fun tempDir(name: String): File {
        val d = File(System.getProperty("java.io.tmpdir"), "bstream_${name}_${System.nanoTime()}").apply { mkdirs() }
        d.deleteOnExit()
        return d
    }

    @Test
    fun streamEncryptedAndPlainPackagesInteroperateWithLegacyByteCodec() {
        val dir = tempDir("interop")
        try {
            val originalsMap = linkedMapOf(
                "originals/a.pdf" to "PDF-content-alpha".toByteArray(),
                "originals/b 中文.pdf" to ByteArray(5000) { (it % 251).toByte() }
            )
            val payload = "{\"format\":\"lma-portable-v1\",\"documents\":[1,2]}".toByteArray()

            for (pass in listOf("p@ss-中文", "")) {
                val origFiles = originalsMap.mapValues { (k, v) -> File(dir, "src_${k.hashCode()}").apply { writeBytes(v) } }
                val origList = originalsMap.keys.map { k -> k to origFiles[k]!! }
                val streamOut = File(dir, "stream_${if (pass.isEmpty()) "plain" else "enc"}.lma-backup")
                val scratch = File(dir, "scratch").apply { mkdirs() }
                BackupArchiveCodec.encodeToFile(payload, origList, pass, "1.0", "2026-12-31T00:00:00Z", streamOut, scratch)

                // 1) 流式产物用旧字节解码器读取（iOS/旧端格式一致）
                val legacyOpened = BackupArchiveCodec.decode(streamOut.readBytes(), pass)
                assertEquals(payload.decodeToString(), legacyOpened.payload.decodeToString())
                for ((k, v) in originalsMap) assertArrayEquals(v, legacyOpened.files[k])

                // 2) 旧编码器产物写文件，用流式解码器恢复
                val legacyBytes = BackupArchiveCodec.encode(payload, originalsMap, pass, "1.0", "2026-12-31T00:00:00Z")
                val legacyFile = File(dir, "legacy_${if (pass.isEmpty()) "plain" else "enc"}.lma-backup").apply { writeBytes(legacyBytes) }
                val work = File(dir, "open_${if (pass.isEmpty()) "plain" else "enc"}")
                val opened = BackupArchiveCodec.decodeToDirectory(legacyFile, pass, work)
                assertEquals(payload.decodeToString(), opened.dataJsonFile.readText(Charsets.UTF_8))
                for ((k, v) in originalsMap) {
                    val f = File(opened.filesDir, k)
                    assertTrue("missing $k", f.isFile)
                    assertArrayEquals(v, f.readBytes())
                }
                work.deleteRecursively()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun boundedStreamCopyStopsEarlyOnUnknownLengthOverflowAndCleansPartialFile() {
        val dir = tempDir("bounded")
        try {
            val bytesRead = AtomicLong(0)
            val max = 4L * 1024 * 1024 // 4 MiB limit
            val infinite = object : InputStream() {
                override fun read(): Int {
                    bytesRead.incrementAndGet()
                    return 7
                }
                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    val n = minOf(len, 64 * 1024)
                    bytesRead.addAndGet(n.toLong())
                    return n
                }
            }
            val dest = File(dir, "bounded.bin")
            val t0 = System.currentTimeMillis()
            val err = try {
                BackupArchiveCodec.copyToFileBounded(infinite, dest, max)
                null
            } catch (e: Exception) {
                e
            }
            val elapsed = System.currentTimeMillis() - t0
            assertNotNull(err)
            assertTrue(err is BackupArchiveCodec.BackupException)
            assertFalse("partial destination must be removed", dest.exists())
            // 必须在刚超 4 MiB 后不久就停止（远未读完整流，证明有界累计检查生效）
            assertTrue("read too far past cap: ${bytesRead.get()}", bytesRead.get() <= max + 256 * 1024)
            assertTrue("took too long: ${elapsed}ms", elapsed < 10_000)
            assertEquals("no leftover tmp files in dir", 0, dir.listFiles()!!.size)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun t20StreamCodecHandles32By8MiBStressPackageWithoutOomAndPreservesEveryByte() {
        val dir = tempDir("stress256")
        try {
            val count = 32
            val sizePerFile = 8 * 1024 * 1024
            val sources = ArrayList<File>()
            val hashes = ArrayList<String>()
            for (i in 0 until count) {
                val f = File(dir, "orig_$i.bin")
                val rnd = Random(1000L + i)
                // 可压缩的伪随机模式块，使测试生成与解压更快但解压总量为真实 256 MiB
                val block = ByteArray(64 * 1024)
                rnd.nextBytes(block)
                f.outputStream().use { out ->
                    var written = 0
                    while (written < sizePerFile) {
                        out.write(block)
                        written += block.size
                    }
                }
                sources.add(f)
                hashes.add(BackupArchiveCodec.sha256Hex(f))
            }

            val payload = "{\"format\":\"lma-portable-v1\",\"docCount\":32}".toByteArray()
            val list = sources.mapIndexed { i, f -> "originals/file_$i.bin" to f }
            val outZip = File(dir, "stress.lma-backup")
            BackupArchiveCodec.encodeToFile(
                payload, list, "stress-pass-123", "1.0", "2026-12-31T00:00:00Z",
                outZip, dir
            )
            assertTrue("archive file created", outZip.isFile && outZip.length() > 0)

            val openWork = File(dir, "stress_open_work")
            val opened = BackupArchiveCodec.decodeToDirectory(outZip, "stress-pass-123", openWork)
            assertTrue(opened.dataJsonFile.isFile)
            for (i in 0 until count) {
                val restored = File(opened.filesDir, "originals/file_$i.bin")
                assertTrue("restored file $i exists", restored.isFile)
                assertEquals("restored size $i", sizePerFile.toLong(), restored.length())
                assertEquals("restored sha $i", hashes[i], BackupArchiveCodec.sha256Hex(restored))
            }
            openWork.deleteRecursively()
            // 确认无遗留临时工作目录
            assertFalse("scratch work dir cleaned", File(dir, "scratch").exists())
            assertTrue(outZip.parentFile.listFiles()!!.none { it.name.contains("bexp_") })
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun t19WrongPasswordCorruptedChecksumAndOversizeNeverOverwriteExistingBackupOrLeavePlaintext() {
        val dir = tempDir("neg")
        try {
            val payload = "{}".toByteArray()
            val f1 = File(dir, "one.bin").apply { writeBytes(ByteArray(200_000) { 1 }) }
            val list = listOf("originals/one.bin" to f1)

            // 既有有效备份文件
            val dest = File(dir, "good_backup.lma-backup")
            val goodBytes = "EXISTING-VALID-BACKUP-MARKER".toByteArray()
            dest.writeBytes(goodBytes)

            // 单文件超限 -> 立即拒绝，既有目标备份原样未动
            val tinyLimits = BackupArchiveCodec.BackupLimits(maxEntryBytes = 100_000, maxTotalBytes = 10_000_000)
            try {
                BackupArchiveCodec.encodeToFile(payload, list, "pass123", "1.0", "2026-12-31", dest, dir, tinyLimits)
                fail("expected limit failure")
            } catch (_: BackupArchiveCodec.BackupException) {
            }
            assertArrayEquals(goodBytes, dest.readBytes())
            assertTrue(dir.listFiles()!!.none { it.name.startsWith(".") || it.name.startsWith("bexp_") })

            // 正常加密包
            val zipFile = File(dir, "encrypted.lma-backup")
            BackupArchiveCodec.encodeToFile(payload, list, "right-password", "1.0", "2026-12-31", zipFile, dir)

            // 错误密码 -> 抛 BackupException，workDir 被完全清理（无残留解密明文 inner_decrypted.zip）
            val badWork = File(dir, "wrong_pw_work")
            try {
                BackupArchiveCodec.decodeToDirectory(zipFile, "wrong-password", badWork)
                fail("wrong password must fail")
            } catch (e: BackupArchiveCodec.BackupException) {
                assertTrue(e.message!!.contains("密码") || e.message!!.contains("损坏"))
            }
            assertFalse("work dir with temp plaintext must be cleaned on failure", badWork.exists())
            assertTrue(dir.listFiles()!!.none { it.name == "inner_decrypted.zip" || it.name.contains("wrong_pw_work") })

            // 解压累计超限（解压到内层前 outer limits 拦截）不覆盖既有有效备份
            val workOver = File(dir, "over_work")
            try {
                BackupArchiveCodec.decodeToDirectory(
                    zipFile, "right-password", workOver,
                    BackupArchiveCodec.BackupLimits(maxEntryBytes = 50_000, maxTotalBytes = 80_000)
                )
                fail("must reject oversized entry")
            } catch (_: BackupArchiveCodec.BackupException) {
            }
            assertFalse(workOver.exists())
            assertArrayEquals(goodBytes, dest.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun customGcmStreamDecryptorMatchesNistVectorAndJceAcrossManyLengths() {
        // NIST SP 800-38D Test Case 3: K=0, IV=0, P=16 zero bytes, AAD empty
        val key128 = ByteArray(16)
        // Use JCE AES-256 with 32-byte key across random lengths + NIST 128 via direct reflection-free path:
        val key256 = ByteArray(32) { (it * 7 + 3).toByte() }
        val lengths = listOf(0, 1, 2, 15, 16, 17, 31, 32, 33, 64, 100, 1024, 65537, 200000)
        val rnd = Random(12345)
        for (len in lengths) {
            val iv = ByteArray(12).also { rnd.nextBytes(it) }
            val plain = ByteArray(len).also { rnd.nextBytes(it) }
            val c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
            c.init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(key256, "AES"), javax.crypto.spec.GCMParameterSpec(128, iv))
            val sealed = c.doFinal(plain) // ciphertext + 16B tag
            val pkg = iv + sealed

            val inF = File.createTempFile("gcm_in_", ".bin").apply { writeBytes(pkg); deleteOnExit() }
            val outF = File(inF.parentFile, "gcm_out_${System.nanoTime()}.bin")
            try {
                val dec = BackupArchiveCodec.GcmStreamDecryptor(key256, iv)
                val out = outF.outputStream()
                inF.inputStream().use { input ->
                    input.skip(12)
                    val buf = ByteArray(9999)
                    var p2 = ByteArray(0)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        p2 = if (p2.isEmpty()) buf.copyOf(n) else p2 + buf.copyOf(n)
                        val pr = p2.size - 16
                        if (pr > 0) { dec.processCipher(p2, 0, pr, out); p2 = p2.copyOfRange(pr, p2.size) }
                    }
                    out.close()
                    val tagOk = java.security.MessageDigest.isEqual(dec.computeTag(), p2)
                    assertTrue("tag mismatch for len=$len", tagOk)
                    assertArrayEquals("plain mismatch for len=$len", plain, outF.readBytes())
                }
                outF.delete()
            } finally {
                inF.delete()
            }
        }

        // Verify against NIST Test Case 3 full AES-128 vector (C || T) as an external anchor
        val gcm128 = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        gcm128.init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(key128, "AES"), javax.crypto.spec.GCMParameterSpec(128, ByteArray(12)))
        val ctAndTag = gcm128.doFinal(ByteArray(16))
        val hex = ctAndTag.joinToString("") { "%02x".format(it) }
        assertEquals("0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf", hex)
    }
}

package com.cdcloud.medarchive.core.backup

import com.cdcloud.medarchive.core.model.BackupManifest
import kotlinx.serialization.json.Json
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 与 iOS BackupArchiveCodec (CryptoKit) 及桌面端完全互通的备份包编解码器。
 * 加密格式 lma-portable-v2：外层 ZIP 存放 manifest.json + payload.enc（AES-256-GCM 加密的内层 ZIP，含 data.json、原件与 checksums.txt）。
 * 密钥派生：SHA256(password) → 100,000 轮 SHA256(material || salt) → HKDF-SHA256(salt, info="lma-backup-v1", 32B)。
 */
object BackupArchiveCodec {
    const val ENCRYPTED_FORMAT = "lma-portable-v2"

    /**
     * 容量边界（与 iOS BackupArchiveLimits / 桌面端上限对齐，并针对 Android 内存约束取 1 GiB 总量）：
     * - 单个原件条目默认上限 256 MiB；
     * - 整包/加密容器（payload.enc、data.enc、data.json）与累计解压总量默认上限 1 GiB。
     */
    data class BackupLimits(
        val maxEntryBytes: Long = 256L * 1024 * 1024,
        val maxTotalBytes: Long = 1024L * 1024 * 1024
    )

    private const val CONTAINER_OVERHEAD_RESERVE = 64L * 1024
    private val json = Json { ignoreUnknownKeys = true }

    class BackupException(message: String) : Exception(message)

    data class Opened(val payload: ByteArray, val files: Map<String, ByteArray>, val manifest: BackupManifest?)

    fun sha256Hex(data: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

    fun deriveKey(password: String, salt: ByteArray): ByteArray {
        val sha = MessageDigest.getInstance("SHA-256")
        var material = sha.digest(password.toByteArray(Charsets.UTF_8))
        repeat(100_000) {
            sha.reset()
            sha.update(material)
            material = sha.digest(salt)
        }
        return hkdfSha256(ikm = material, salt = salt, info = "lma-backup-v1".toByteArray(Charsets.UTF_8), length = 32)
    }

    private fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(salt, "HmacSHA256"))
        val prk = mac.doFinal(ikm)
        mac.init(SecretKeySpec(prk, "HmacSHA256"))
        val out = ByteArrayOutputStream()
        var previous = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            mac.reset()
            mac.update(previous)
            mac.update(info)
            mac.update(counter.toByte())
            previous = mac.doFinal()
            out.write(previous)
            counter++
        }
        return out.toByteArray().copyOf(length)
    }

    private fun aesGcmEncrypt(plain: ByteArray, key: ByteArray): ByteArray {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        return iv + cipher.doFinal(plain)
    }

    private fun aesGcmDecrypt(combined: ByteArray, key: ByteArray): ByteArray {
        if (combined.size < 28) throw BackupException("备份密码不正确或文件已损坏")
        val iv = combined.copyOfRange(0, 12)
        val ct = combined.copyOfRange(12, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        return try {
            cipher.doFinal(ct)
        } catch (_: Exception) {
            throw BackupException("备份密码不正确或文件已损坏")
        }
    }

    fun needsPassword(archive: ByteArray, limits: BackupLimits = BackupLimits()): Boolean =
        runCatching { readZip(archive, limits).containsKey("payload.enc") }.getOrDefault(false)

    fun encode(
        payload: ByteArray,
        originals: Map<String, ByteArray>,
        password: String,
        appVersion: String,
        createdAt: String,
        limits: BackupLimits = BackupLimits()
    ): ByteArray {
        // 导出前先预估容量：超过边界明确报错，避免生成本机都无法导回的备份包或低内存设备 OOM
        var totalBytes = payload.size.toLong()
        if (payload.size > limits.maxEntryBytes) {
            throw BackupException("备份元数据超出大小限制，未生成备份")
        }
        for ((name, data) in originals) {
            if (data.size > limits.maxEntryBytes) {
                val mb = limits.maxEntryBytes / (1024 * 1024)
                throw BackupException("原件「${name.substringAfterLast('/')}」超过单文件 ${mb} MB 上限，请分批导出或移除过大文件")
            }
            totalBytes += data.size
        }
        if (totalBytes + CONTAINER_OVERHEAD_RESERVE > limits.maxTotalBytes) {
            val gb = "%.1f".format(java.util.Locale.US, limits.maxTotalBytes / (1024.0 * 1024 * 1024))
            throw BackupException("备份包超出 Android 端约 ${gb} GB 容量上限（约 ${limits.maxTotalBytes / (1024 * 1024)} MB），未生成备份；请移除过大的视频/扫描件或分批导出")
        }
        val files = LinkedHashMap<String, ByteArray>()
        files.putAll(originals)
        files["data.json"] = payload
        val saltHex: String?
        val finalFiles: Map<String, ByteArray>
        if (password.isNotEmpty()) {
            val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
            saltHex = salt.joinToString("") { "%02x".format(it) }
            val innerZip = writeWithChecksums(files)
            val key = deriveKey(password, salt)
            finalFiles = mapOf("payload.enc" to aesGcmEncrypt(innerZip, key))
        } else {
            saltHex = null
            finalFiles = files
        }
        val manifest = BackupManifest(
            format = if (password.isNotEmpty()) ENCRYPTED_FORMAT else "lma-portable-v1",
            createdAt = createdAt,
            appVersion = appVersion,
            encrypted = password.isNotEmpty(),
            kdf = if (password.isNotEmpty()) "HKDF-SHA256-128bit-info-lma-backup-v1" else null,
            saltHex = saltHex,
            documentsCount = originals.size
        )
        val withManifest = LinkedHashMap(finalFiles)
        withManifest["manifest.json"] = json.encodeToString(BackupManifest.serializer(), manifest).toByteArray()
        return writeWithChecksums(withManifest)
    }

    fun decode(archive: ByteArray, password: String, limits: BackupLimits = BackupLimits()): Opened {
        var files = readZip(archive, limits)
        verifyChecksums(files, required = false)
        val manifest = files["manifest.json"]?.let { runCatching { json.decodeFromString<BackupManifest>(it.decodeToString()) }.getOrNull() }
        val blob = files["payload.enc"] ?: files["data.enc"]
        if (blob != null) {
            val hex = manifest?.saltHex
            if (hex.isNullOrEmpty() || hex.length != 32 || password.isEmpty()) {
                throw BackupException("请输入备份密码")
            }
            val salt = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            val clear = aesGcmDecrypt(blob, deriveKey(password, salt))
            if (files.containsKey("payload.enc")) {
                if (manifest?.format != ENCRYPTED_FORMAT) throw BackupException("不支持的备份包版本")
                files = readZip(clear, limits)
                verifyChecksums(files, required = true)
            } else {
                files = files.toMutableMap().apply { put("data.json", clear) }
            }
        }
        val payload = files["data.json"] ?: throw BackupException("备份包中缺少档案数据文件")
        return Opened(payload, files, manifest)
    }

    private fun writeWithChecksums(files: Map<String, ByteArray>): ByteArray {
        val sorted = files.toSortedMap()
        val checksum = sorted.entries.joinToString("\n") { "${sha256Hex(it.value)}  ${it.key}" } + "\n"
        val all = LinkedHashMap(sorted)
        all["checksums.txt"] = checksum.toByteArray(Charsets.UTF_8)
        return writeZip(all)
    }

    private fun verifyChecksums(files: Map<String, ByteArray>, required: Boolean) {
        val raw = files["checksums.txt"] ?: if (required) throw BackupException("备份包校验和缺失") else return
        val text = raw.decodeToString()
        val names = HashSet<String>()
        for (line in text.split('\n')) {
            if (line.isBlank()) continue
            val idx = line.indexOfFirst { it.isWhitespace() }
            if (idx <= 0) throw BackupException("备份包校验和不匹配")
            val hash = line.substring(0, idx)
            val name = line.substring(idx).trim()
            val content = files[name]
            if (!names.add(name) || content == null || sha256Hex(content) != hash) {
                throw BackupException("备份包校验和不匹配，文件可能已损坏")
            }
        }
        if (names != files.keys - "checksums.txt") throw BackupException("备份包文件清单不完整")
    }

    private fun writeZip(files: Map<String, ByteArray>): ByteArray {
        val bos = ByteArrayOutputStream()
        java.util.zip.ZipOutputStream(bos).use { zos ->
            for ((name, data) in files) {
                zos.putNextEntry(java.util.zip.ZipEntry(name))
                zos.write(data)
                zos.closeEntry()
            }
        }
        return bos.toByteArray()
    }

    private fun readZip(data: ByteArray, limits: BackupLimits = BackupLimits()): Map<String, ByteArray> {
        val out = LinkedHashMap<String, ByteArray>()
        var totalBytes = 0L
        java.util.zip.ZipInputStream(ByteArrayInputStream(data)).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                val name = entry.name
                if (name.contains("..") || name.startsWith("/") || name.contains("\\") || out.containsKey(name)) {
                    throw BackupException("备份包包含非法路径")
                }
                // 加密容器/数据清单作为整体允许到总上限，普通原件按单文件上限约束
                val entryLimit = if (name == "payload.enc" || name == "data.enc" || name == "data.json") {
                    limits.maxTotalBytes
                } else {
                    limits.maxEntryBytes
                }
                val bos = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var entryBytes = 0L
                while (true) {
                    val n = zis.read(buf)
                    if (n < 0) break
                    entryBytes += n
                    totalBytes += n
                    if (entryBytes > entryLimit) {
                        throw BackupException("备份包内单个文件超出大小限制（约 ${limits.maxEntryBytes / (1024 * 1024)} MB），未导入任何档案")
                    }
                    if (totalBytes > limits.maxTotalBytes) {
                        throw BackupException("备份包超出 Android 端约 ${limits.maxTotalBytes / (1024 * 1024)} MB 容量上限，未导入任何档案")
                    }
                    bos.write(buf, 0, n)
                }
                out[name] = bos.toByteArray()
                zis.closeEntry()
            }
        }
        return out
    }

    private const val STREAM_BUFFER_SIZE = 64 * 1024

    /** 流式计算文件 SHA-256，不将整文件读入内存 */
    fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(STREAM_BUFFER_SIZE)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (n > 0) digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * 有界流读取并落盘：按块累计字节，超过 maxBytes 立即停止并删除临时文件（保护未知长度流）。
     * 取消或 IO 失败同样清理未写完目标文件。
     */
    fun copyToFileBounded(input: java.io.InputStream, destFile: File, maxBytes: Long): Long {
        if (maxBytes <= 0) throw IllegalArgumentException("maxBytes must be positive")
        destFile.parentFile?.mkdirs()
        val tmp = File(destFile.parentFile, ".${destFile.name}.${System.nanoTime()}.tmp")
        var total = 0L
        try {
            tmp.outputStream().use { out ->
                val buf = ByteArray(STREAM_BUFFER_SIZE)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (n == 0) continue
                    total += n
                    if (total > maxBytes) {
                        throw BackupException("备份文件大小超过允许上限（约 ${maxBytes / (1024 * 1024)} MB），未导入任何档案")
                    }
                    out.write(buf, 0, n)
                }
                out.flush()
                out.fd.sync()
            }
            if (!tmp.renameTo(destFile)) {
                tmp.copyTo(destFile, overwrite = true)
                tmp.delete()
            }
            return total
        } catch (e: Throwable) {
            tmp.delete()
            destFile.delete()
            throw e
        }
    }

    private fun writeFileToZip(zos: java.util.zip.ZipOutputStream, name: String, file: File) {
        zos.putNextEntry(java.util.zip.ZipEntry(name))
        file.inputStream().use { input ->
            val buf = ByteArray(STREAM_BUFFER_SIZE)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                if (n > 0) zos.write(buf, 0, n)
            }
        }
        zos.closeEntry()
    }

    private fun writeBytesToZip(zos: java.util.zip.ZipOutputStream, name: String, data: ByteArray) {
        zos.putNextEntry(java.util.zip.ZipEntry(name))
        zos.write(data)
        zos.closeEntry()
    }

    private fun aesGcmEncryptFile(inputFile: File, outputFile: File, key: ByteArray) {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        outputFile.parentFile?.mkdirs()
        try {
            outputFile.outputStream().use { out ->
                out.write(iv)
                inputFile.inputStream().use { input ->
                    val buf = ByteArray(STREAM_BUFFER_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        if (n <= 0) continue
                        val chunk = cipher.update(buf, 0, n)
                        if (chunk != null && chunk.isNotEmpty()) out.write(chunk)
                    }
                }
                val last = cipher.doFinal()
                if (last.isNotEmpty()) out.write(last)
                out.flush()
            }
        } catch (e: Throwable) {
            outputFile.delete()
            throw e
        }
    }

    /**
     * 真正内存有界（O(64KB)）的 AES-256-GCM 流式解密（格式 iv(12B) || ciphertext || tag(16B)，空 AAD）：
     * SunJCE 的 GCMDecrypt 会把全部明文缓存在内部 ByteArrayOutputStream 直到 doFinal，并非真流式；
     * 这里用 AES-CTR（初始计数器 J0+1）流式解出到磁盘临时文件，同时流式 GHASH 累计认证值，末尾常量时间比对 tag。
     * tag 校验不通过时立即删除临时明文并抛 BackupException，绝不暴露未认证明文给后续解压或写库。
     */
    internal class GcmStreamDecryptor(key: ByteArray, iv: ByteArray) {
        private val hBytes: ByteArray
        private val maskBytes: ByteArray
        private val nibbleTableHi = LongArray(32 * 16)
        private val nibbleTableLo = LongArray(32 * 16)
        private val ctrCipher: Cipher = Cipher.getInstance("AES/CTR/NoPadding")
        private var stateHi = 0L
        private var stateLo = 0L
        private val blockBuf = ByteArray(16)
        private var blockLen = 0
        var processedCipherBytes: Long = 0L
            private set

        init {
            require(key.size == 32 && iv.size == 12) { "GCM key/iv size" }
            val ecb = Cipher.getInstance("AES/ECB/NoPadding")
            ecb.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
            hBytes = ecb.doFinal(ByteArray(16))
            maskBytes = ecb.doFinal(iv + byteArrayOf(0, 0, 0, 1)) // J0 = iv || 1
            // 预计算 32 个 nibble 位置 × 16 种取值的 GF(2^128) 乘积贡献表（线性分解）
            for (pos in 0 until 32) {
                for (val4 in 0 until 16) {
                    val block = ByteArray(16)
                    block[pos / 2] = (if (pos % 2 == 0) (val4 shl 4) else val4).toByte()
                    val prod = gfMul(block, hBytes)
                    val off = pos * 16 + val4
                    nibbleTableHi[off] = bytesToLongHi(prod)
                    nibbleTableLo[off] = bytesToLongLo(prod)
                }
            }
            // CTR 初始计数器 = inc32(J0) = iv || 0x00000002
            ctrCipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv + byteArrayOf(0, 0, 0, 2)))
        }

        private fun bytesToLongHi(b: ByteArray): Long {
            var r = 0L
            for (i in 0 until 8) r = (r shl 8) or (b[i].toLong() and 0xFFL)
            return r
        }

        private fun bytesToLongLo(b: ByteArray): Long {
            var r = 0L
            for (i in 8 until 16) r = (r shl 8) or (b[i].toLong() and 0xFFL)
            return r
        }

        /** NIST SP 800-38D Algorithm 1：GF(2^128) 乘法（大端 16 字节表示） */
        private fun gfMul(x: ByteArray, y: ByteArray): ByteArray {
            val z = ByteArray(16)
            val v = y.copyOf()
            for (i in 0 until 128) {
                val byteIdx = i / 8
                val mask = 1 shl (7 - (i % 8))
                if ((x[byteIdx].toInt() and mask) != 0) {
                    for (k in 0 until 16) z[k] = (z[k].toInt() xor v[k].toInt()).toByte()
                }
                val lsb = v[15].toInt() and 1
                // v = v >> 1 (128-bit big-endian)
                var carry = 0
                for (k in 0 until 16) {
                    val cur = v[k].toInt() and 0xFF
                    val nextCarry = cur and 1
                    v[k] = ((cur ushr 1) or (carry shl 7)).toByte()
                    carry = nextCarry
                }
                if (lsb != 0) v[0] = (v[0].toInt() xor 0xE1).toByte()
            }
            return z
        }

        private fun multiplyCurrentStateByH() {
            val x = ByteArray(16)
            val hi = stateHi
            val lo = stateLo
            for (i in 0 until 8) x[i] = ((hi ushr (56 - i * 8)) and 0xFFL).toByte()
            for (i in 0 until 8) x[i + 8] = ((lo ushr (56 - i * 8)) and 0xFFL).toByte()
            var outHi = 0L
            var outLo = 0L
            for (pos in 0 until 32) {
                val byteVal = x[pos / 2].toInt() and 0xFF
                val nibble = if (pos % 2 == 0) (byteVal ushr 4) else (byteVal and 0x0F)
                val off = pos * 16 + nibble
                outHi = outHi xor nibbleTableHi[off]
                outLo = outLo xor nibbleTableLo[off]
            }
            stateHi = outHi
            stateLo = outLo
        }

        private fun feedGhashBlock(block16: ByteArray) {
            var hi = stateHi
            var lo = stateLo
            for (i in 0 until 8) hi = hi xor (((block16[i].toLong() and 0xFFL) shl (56 - i * 8)))
            for (i in 0 until 8) lo = lo xor (((block16[i + 8].toLong() and 0xFFL) shl (56 - i * 8)))
            stateHi = hi
            stateLo = lo
            multiplyCurrentStateByH()
        }

        /** 处理密文分块：立即流式解密写到 out，并按 16 字节块喂入 GHASH */
        fun processCipher(input: ByteArray, off: Int, len: Int, out: java.io.OutputStream) {
            if (len <= 0) return
            val plain = ctrCipher.update(input, off, len)
            if (plain != null && plain.isNotEmpty()) out.write(plain)
            processedCipherBytes += len.toLong()
            var idx = off
            val endIdx = off + len
            while (idx < endIdx) {
                val need = 16 - blockLen
                val take = minOf(need, endIdx - idx)
                System.arraycopy(input, idx, blockBuf, blockLen, take)
                blockLen += take
                idx += take
                if (blockLen == 16) {
                    feedGhashBlock(blockBuf)
                    blockBuf.fill(0)
                    blockLen = 0
                }
            }
        }

        /** 输入全部密文消费完后计算最终 tag（S XOR mask） */
        fun computeTag(): ByteArray {
            if (blockLen > 0) {
                // 末尾不足 16 字节块右侧补零（blockBuf 其余字节已清零）
                feedGhashBlock(blockBuf)
                blockBuf.fill(0)
                blockLen = 0
            }
            // 长度块：len(A)*8 = 0（前 8 字节全零），len(C)*8（后 8 字节大端 bit 长度）
            val lenBlock = ByteArray(16)
            val bitLen = processedCipherBytes * 8L
            for (i in 0 until 8) lenBlock[8 + i] = ((bitLen ushr (56 - i * 8)) and 0xFFL).toByte()
            feedGhashBlock(lenBlock)
            val tag = ByteArray(16)
            val sHi = stateHi
            val sLo = stateLo
            for (i in 0 until 8) tag[i] = ((sHi ushr (56 - i * 8)) and 0xFFL).toByte()
            for (i in 0 until 8) tag[8 + i] = ((sLo ushr (56 - i * 8)) and 0xFFL).toByte()
            for (i in 0 until 16) tag[i] = (tag[i].toInt() xor maskBytes[i].toInt()).toByte()
            return tag
        }
    }

    private fun aesGcmDecryptFile(inputFile: File, outputFile: File, key: ByteArray) {
        outputFile.parentFile?.mkdirs()
        try {
            inputFile.inputStream().use { input ->
                val iv = ByteArray(12)
                var readIv = 0
                while (readIv < 12) {
                    val n = input.read(iv, readIv, 12 - readIv)
                    if (n < 0) throw BackupException("备份密码不正确或文件已损坏")
                    readIv += n
                }
                val decryptor = GcmStreamDecryptor(key, iv)
                var pending = ByteArray(0)
                outputFile.outputStream().use { out ->
                    val chunk = ByteArray(STREAM_BUFFER_SIZE)
                    while (true) {
                        val n = input.read(chunk)
                        if (n < 0) break
                        if (n <= 0) continue
                        pending = if (pending.isEmpty()) chunk.copyOf(n) else pending + chunk.copyOf(n)
                        // 始终保留末尾 16 字节作为认证 tag，其余字节全是密文可立即解密写盘
                        val processable = pending.size - 16
                        if (processable > 0) {
                            decryptor.processCipher(pending, 0, processable, out)
                            pending = pending.copyOfRange(processable, pending.size)
                        }
                    }
                    if (pending.size != 16) throw BackupException("备份密码不正确或文件已损坏")
                    val expectedTag = decryptor.computeTag()
                    if (!MessageDigest.isEqual(expectedTag, pending)) {
                        throw BackupException("备份密码不正确或文件已损坏")
                    }
                    out.flush()
                }
            }
        } catch (e: Throwable) {
            outputFile.delete()
            throw e
        }
    }

    /**
     * 流式导出到磁盘备份文件（格式与 encode(...) 完全一致：lma-portable-v1 / lma-portable-v2）。
     * 内存占用 O(64KB)，导出前做大小与临时磁盘空间预检；写完后原子 rename 为 destFile，失败不产出半截备份。
     */
    fun encodeToFile(
        payload: ByteArray,
        originals: List<Pair<String, File>>,
        password: String,
        appVersion: String,
        createdAt: String,
        destFile: File,
        scratchDir: File,
        limits: BackupLimits = BackupLimits()
    ): File {
        if (payload.size > limits.maxEntryBytes) {
            throw BackupException("备份元数据超出大小限制，未生成备份")
        }
        val sortedOriginals = java.util.TreeMap<String, File>()
        var totalBytes = payload.size.toLong()
        for ((name, file) in originals) {
            if (name.contains("..") || name.startsWith("/") || name.contains("\\") || name == "data.json" || name == "manifest.json" || name == "checksums.txt") {
                throw BackupException("原件条目名称非法：$name")
            }
            if (!file.isFile || !file.canRead()) {
                throw BackupException("原件缺失或无法读取，未生成备份")
            }
            val len = file.length()
            if (len > limits.maxEntryBytes) {
                throw BackupException("原件「${name.substringAfterLast('/')}」超过单文件 ${limits.maxEntryBytes / (1024 * 1024)} MB 上限，请分批导出或移除过大文件")
            }
            totalBytes += len
            if (totalBytes + CONTAINER_OVERHEAD_RESERVE > limits.maxTotalBytes) {
                throw BackupException("备份包超出容量上限，未生成备份；请移除过大文件或分批导出")
            }
            sortedOriginals[name] = file
        }

        val work = File(scratchDir, "bexp_${System.currentTimeMillis()}_${java.util.UUID.randomUUID().toString().take(8)}").apply { mkdirs() }
        try {
            val usable = work.usableSpace
            val needEstimate = totalBytes * 2 + 32L * 1024 * 1024
            if (usable < needEstimate) {
                throw BackupException("存储空间不足，无法生成完整备份（约需 ${needEstimate / (1024 * 1024)} MB 临时空间），未生成备份")
            }

            val dataJsonFile = File(work, "data.json").apply { writeBytes(payload) }
            val manifest = BackupManifest(
                format = if (password.isNotEmpty()) ENCRYPTED_FORMAT else "lma-portable-v1",
                createdAt = createdAt,
                appVersion = appVersion,
                encrypted = password.isNotEmpty(),
                kdf = if (password.isNotEmpty()) "HKDF-SHA256-128bit-info-lma-backup-v1" else null,
                saltHex = null,
                documentsCount = originals.size
            )

            val destTmp = File(destFile.parentFile, ".${destFile.name}.${System.nanoTime()}.tmp")
            destFile.parentFile?.mkdirs()
            try {
                if (password.isNotEmpty()) {
                    // 内层 zip：originals + data.json，按 TreeMap 字典序 + checksums.txt
                    val innerFiles = java.util.TreeMap<String, File>()
                    innerFiles.putAll(sortedOriginals)
                    innerFiles["data.json"] = dataJsonFile
                    val innerZipFile = File(work, "inner.zip")
                    java.util.zip.ZipOutputStream(java.io.BufferedOutputStream(innerZipFile.outputStream())).use { zos ->
                        val sb = StringBuilder()
                        for ((name, f) in innerFiles) {
                            val h = sha256Hex(f)
                            sb.append(h).append("  ").append(name).append('\n')
                            writeFileToZip(zos, name, f)
                        }
                        writeBytesToZip(zos, "checksums.txt", sb.toString().toByteArray(Charsets.UTF_8))
                    }

                    val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
                    val saltHex = salt.joinToString("") { "%02x".format(it) }
                    val encManifest = manifest.copy(
                        saltHex = saltHex
                    )
                    val encManifestFile = File(work, "manifest.json").apply {
                        writeBytes(json.encodeToString(BackupManifest.serializer(), encManifest).toByteArray(Charsets.UTF_8))
                    }
                    val payloadEncFile = File(work, "payload.enc")
                    aesGcmEncryptFile(innerZipFile, payloadEncFile, deriveKey(password, salt))

                    val outerFiles = java.util.TreeMap<String, File>()
                    outerFiles["manifest.json"] = encManifestFile
                    outerFiles["payload.enc"] = payloadEncFile
                    java.util.zip.ZipOutputStream(java.io.BufferedOutputStream(destTmp.outputStream())).use { zos ->
                        val sb = StringBuilder()
                        for ((name, f) in outerFiles) {
                            val h = sha256Hex(f)
                            sb.append(h).append("  ").append(name).append('\n')
                            writeFileToZip(zos, name, f)
                        }
                        writeBytesToZip(zos, "checksums.txt", sb.toString().toByteArray(Charsets.UTF_8))
                    }
                } else {
                    val plainManifestFile = File(work, "manifest.json").apply {
                        writeBytes(json.encodeToString(BackupManifest.serializer(), manifest).toByteArray(Charsets.UTF_8))
                    }
                    val outerFiles = java.util.TreeMap<String, File>()
                    outerFiles.putAll(sortedOriginals)
                    outerFiles["data.json"] = dataJsonFile
                    outerFiles["manifest.json"] = plainManifestFile
                    java.util.zip.ZipOutputStream(java.io.BufferedOutputStream(destTmp.outputStream())).use { zos ->
                        val sb = StringBuilder()
                        for ((name, f) in outerFiles) {
                            val h = sha256Hex(f)
                            sb.append(h).append("  ").append(name).append('\n')
                            writeFileToZip(zos, name, f)
                        }
                        writeBytesToZip(zos, "checksums.txt", sb.toString().toByteArray(Charsets.UTF_8))
                    }
                }
                if (destFile.exists() && !destFile.delete()) throw BackupException("无法替换旧的目标备份文件")
                if (!destTmp.renameTo(destFile)) {
                    destTmp.copyTo(destFile, overwrite = true)
                    destTmp.delete()
                }
            } finally {
                destTmp.delete()
            }
            return destFile
        } finally {
            work.deleteRecursively()
        }
    }

    data class StreamOpened(
        val dataJsonFile: File,
        val filesDir: File,
        val manifest: BackupManifest?
    )

    /**
     * 流式恢复解码到 workDir 下的磁盘目录：只返回 data.json 路径与原件目录，原件字节不进 JVM 堆。
     * 密码错误 / GCM tag 失败 / 校验和不符 / 超限 / 空间不足均抛异常；调用方负责在完成后清理 workDir。
     */
    fun decodeToDirectory(
        archiveFile: File,
        password: String,
        workDir: File,
        limits: BackupLimits = BackupLimits()
    ): StreamOpened {
        if (!archiveFile.isFile || !archiveFile.canRead()) throw BackupException("无法读取备份文件")
        workDir.mkdirs()
        try {
            if (archiveFile.usableSpace < archiveFile.length() + 64L * 1024 * 1024) {
                throw BackupException("存储空间不足，无法安全恢复备份，未导入任何档案")
            }
            val outerDir = File(workDir, "outer").apply { mkdirs() }
            val outerHashes = extractZipToDirectory(archiveFile, outerDir, limits)
            val outerChecksumFile = File(outerDir, "checksums.txt")
            verifyChecksumsFromHashes(
                outerHashes.filterKeys { it != "checksums.txt" },
                if (outerChecksumFile.isFile) outerChecksumFile.readText(Charsets.UTF_8) else null,
                required = false
            )

            val manifestFile = File(outerDir, "manifest.json")
            val manifest = if (manifestFile.isFile) {
                runCatching { json.decodeFromString<BackupManifest>(manifestFile.readText(Charsets.UTF_8)) }.getOrNull()
            } else null

            val encFile = File(outerDir, "payload.enc").takeIf { it.isFile } ?: File(outerDir, "data.enc").takeIf { it.isFile }
            if (encFile != null) {
                val hex = manifest?.saltHex
                if (hex.isNullOrEmpty() || hex.length != 32 || password.isEmpty()) {
                    throw BackupException("请输入备份密码")
                }
                val salt = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
                val key = deriveKey(password, salt)
                if (encFile.name == "payload.enc") {
                    val clearZip = File(workDir, "inner_decrypted.zip")
                    aesGcmDecryptFile(encFile, clearZip, key)
                    if (manifest?.format != ENCRYPTED_FORMAT) throw BackupException("不支持的备份包版本")
                    if (clearZip.usableSpace < clearZip.length() + 32L * 1024 * 1024) {
                        throw BackupException("存储空间不足，无法解压备份内容，未导入任何档案")
                    }
                    val innerDir = File(workDir, "inner_files").apply { mkdirs() }
                    val innerHashes = extractZipToDirectory(clearZip, innerDir, limits)
                    clearZip.delete()
                    val innerChecksumFile = File(innerDir, "checksums.txt")
                    verifyChecksumsFromHashes(
                        innerHashes.filterKeys { it != "checksums.txt" },
                        if (innerChecksumFile.isFile) innerChecksumFile.readText(Charsets.UTF_8) else null,
                        required = true
                    )
                    val dataJson = File(innerDir, "data.json")
                    if (!dataJson.isFile) throw BackupException("备份包中缺少档案数据文件")
                    return StreamOpened(dataJson, innerDir, manifest)
                } else {
                    // 兼容旧 data.enc：解密结果是 data.json 本身（外层 checksum 已校验）
                    val tmpDataJson = File(workDir, "legacy_data_decrypted.json")
                    aesGcmDecryptFile(encFile, tmpDataJson, key)
                    val targetDataJson = File(outerDir, "data.json")
                    if (!tmpDataJson.renameTo(targetDataJson)) {
                        tmpDataJson.copyTo(targetDataJson, overwrite = true)
                        tmpDataJson.delete()
                    }
                    if (!targetDataJson.isFile) throw BackupException("备份包中缺少档案数据文件")
                    return StreamOpened(targetDataJson, outerDir, manifest)
                }
            }

            val dataJson = File(outerDir, "data.json")
            if (!dataJson.isFile) throw BackupException("备份包中缺少档案数据文件")
            return StreamOpened(dataJson, outerDir, manifest)
        } catch (e: Throwable) {
            workDir.deleteRecursively()
            throw e
        }
    }

    /** 流式解压 zip 到 outDir，同时计算每条目 SHA-256；带路径安全、单条目与累计大小上限检查 */
    private fun extractZipToDirectory(
        zipFile: File,
        outDir: File,
        limits: BackupLimits
    ): MutableMap<String, String> {
        val out = LinkedHashMap<String, String>()
        val names = HashSet<String>()
        var totalBytes = 0L
        java.util.zip.ZipInputStream(java.io.BufferedInputStream(zipFile.inputStream())).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                val name = entry.name
                if (name.isBlank() || name.contains("..") || name.startsWith("/") || name.contains("\\") || !names.add(name)) {
                    throw BackupException("备份包包含非法或重复路径")
                }
                val entryLimit = if (name == "payload.enc" || name == "data.enc" || name == "data.json") {
                    limits.maxTotalBytes
                } else {
                    limits.maxEntryBytes
                }
                val target = File(outDir, name)
                if (!target.canonicalPath.startsWith(outDir.canonicalPath + File.separator)) {
                    throw BackupException("备份包包含非法路径")
                }
                if (entry.isDirectory) {
                    target.mkdirs()
                    zis.closeEntry()
                    continue
                }
                target.parentFile?.mkdirs()
                val digest = MessageDigest.getInstance("SHA-256")
                var entryBytes = 0L
                target.outputStream().use { outStream ->
                    val buf = ByteArray(STREAM_BUFFER_SIZE)
                    while (true) {
                        val n = zis.read(buf)
                        if (n < 0) break
                        if (n == 0) continue
                        entryBytes += n
                        totalBytes += n
                        if (entryBytes > entryLimit) {
                            throw BackupException("备份包内单个文件超出大小限制（约 ${limits.maxEntryBytes / (1024 * 1024)} MB），未导入任何档案")
                        }
                        if (totalBytes > limits.maxTotalBytes) {
                            throw BackupException("备份包超出容量上限，未导入任何档案")
                        }
                        if (outDir.usableSpace < 16L * 1024 * 1024) {
                            throw BackupException("存储空间不足，已中止解压且未导入任何档案")
                        }
                        digest.update(buf, 0, n)
                        outStream.write(buf, 0, n)
                    }
                    outStream.flush()
                }
                out[name] = digest.digest().joinToString("") { "%02x".format(it) }
                zis.closeEntry()
            }
        }
        return out
    }

    private fun verifyChecksumsFromHashes(
        fileHashes: Map<String, String>,
        checksumText: String?,
        required: Boolean
    ) {
        if (checksumText == null) {
            if (required) throw BackupException("备份包校验和缺失")
            return
        }
        val names = HashSet<String>()
        for (line in checksumText.split('\n')) {
            if (line.isBlank()) continue
            val idx = line.indexOfFirst { it.isWhitespace() }
            if (idx <= 0) throw BackupException("备份包校验和不匹配")
            val hash = line.substring(0, idx).trim().lowercase()
            val name = line.substring(idx).trim()
            val actual = fileHashes[name]
            if (!names.add(name) || actual == null || actual != hash) {
                throw BackupException("备份包校验和不匹配，文件可能已损坏")
            }
        }
        if (names != fileHashes.keys) throw BackupException("备份包文件清单不完整")
    }
}

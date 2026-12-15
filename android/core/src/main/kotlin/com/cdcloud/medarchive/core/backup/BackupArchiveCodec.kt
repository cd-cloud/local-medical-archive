package com.cdcloud.medarchive.core.backup

import com.cdcloud.medarchive.core.model.BackupManifest
import kotlinx.serialization.json.Json
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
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
}

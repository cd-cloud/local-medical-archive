package com.cdcloud.medarchive.core.backup

import com.cdcloud.medarchive.core.backup.BackupArchiveCodec.sha256Hex

/**
 * 跨端原件路径规范（与 iOS BackupService / 桌面 portable_backup.py 对齐）：
 * - 新包统一写 `originals/<storedFileName>`；
 * - 读取时兼容 `originals/<name>`、旧 Android `documents/<name>` 及旧裸文件名 `<name>`；
 * - 同一文件若出现多个候选路径且内容不一致，立即报错中止，绝不静默选一份。
 */
object OriginalPathResolver {
    fun canonicalExportPath(storedFileName: String): String {
        val clean = storedFileName.trimStart('/')
        require(clean.isNotEmpty() && !clean.contains("..") && !clean.contains("\\")) { "非法原件文件名" }
        return "originals/$clean"
    }

    fun candidatePaths(archiveFile: String): List<String> {
        val clean = archiveFile.trimStart('/')
        val candidates = LinkedHashSet<String>()
        candidates.add(clean)
        if (clean.startsWith("originals/")) {
            candidates.add(clean.removePrefix("originals/"))
            candidates.add("documents/" + clean.removePrefix("originals/"))
        } else if (clean.startsWith("documents/")) {
            candidates.add("originals/" + clean.removePrefix("documents/"))
            candidates.add(clean.removePrefix("documents/"))
        } else {
            candidates.add("originals/$clean")
            candidates.add("documents/$clean")
        }
        return candidates.toList()
    }

    fun resolveExistingPath(archiveFile: String, files: Map<String, ByteArray>): Pair<String, ByteArray> {
        val candidates = candidatePaths(archiveFile)
        var foundPath: String? = null
        var foundBytes: ByteArray? = null
        for (path in candidates) {
            val bytes = files[path] ?: continue
            if (foundBytes != null && !foundBytes.contentEquals(bytes)) {
                throw BackupArchiveCodec.BackupException("备份包中同一原件存在多份不一致的路径条目")
            }
            if (foundBytes == null) {
                foundPath = path
                foundBytes = bytes
            }
        }
        if (foundPath == null || foundBytes == null) {
            throw BackupArchiveCodec.BackupException("备份缺少原始单据：$archiveFile")
        }
        return foundPath to foundBytes
    }

    fun verifyOriginalBytes(dtoTitle: String, archiveFile: String, expectedSha256: String, files: Map<String, ByteArray>): ByteArray {
        val (_, bytes) = resolveExistingPath(archiveFile, files)
        if (expectedSha256.isNotEmpty() && sha256Hex(bytes) != expectedSha256.lowercase()) {
            throw BackupArchiveCodec.BackupException("原始单据与档案哈希不一致：$dtoTitle")
        }
        return bytes
    }
}

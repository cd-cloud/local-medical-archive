import CryptoKit
import Foundation

enum BackupError: Error, LocalizedError, Equatable {
    case wrongPassword
    case missingPayload
    case unsupportedFormat
    case missingOriginal
    case ambiguousOriginal
    case checksumMismatch
    case invalidMedicationData
    case archiveTooLarge
    case crossMemberReference
    case invalidBackupData(String)
    case protectedDataUnavailable

    var errorDescription: String? {
        switch self {
        case .wrongPassword: "备份密码不正确或文件已损坏"
        case .missingPayload: "备份包中缺少档案数据文件"
        case .unsupportedFormat: "不支持的备份包版本"
        case .missingOriginal: "备份缺少原始单据，未生成或导入不完整档案"
        case .ambiguousOriginal: "备份包内存在多个同名候选原件路径，为避免错配已中止导入"
        case .checksumMismatch: "备份包校验和不匹配,文件可能已损坏"
        case .invalidMedicationData: "备份包中的用药记录格式无效或与关联就诊、单据的成员不一致"
        case .archiveTooLarge: "备份包超出单包可恢复容量上限，未覆盖上次备份；请移除过大的视频文件或分批导出"
        case .crossMemberReference: "备份包中记录与就诊、单据的家人归属不一致，已中止导入以保护现有档案"
        case .invalidBackupData(let reason): "备份包数据无效：\(reason)"
        case .protectedDataUnavailable: "手机处于锁屏加密状态，请先解锁屏幕后再导出或恢复备份"
        }
    }
}

struct BackupImportReport: Sendable, Equatable {
    let importedCount: Int
    let warnings: [String]
}

/// v2 encrypts the complete inner ZIP. v1 is read-only compatibility.
enum BackupArchiveCodec {
    static let encryptedFormat = "lma-portable-v2"
    static let legacyWarning = "旧版加密备份的原始单据未受密码保护；请重新导出新版加密备份并妥善处理旧包。"

    struct Opened {
        let payload: Data
        let files: [String: Data]
    }

    static func encode(payload: Data, originals: [String: Data], password: String,
                       manifest input: BackupManifest,
                       limits: BackupArchiveLimits = .default) throws -> Data {
        // 导出前预估：原件 + data.json + checksums.txt + manifest.json + ZIP 头 + AES-GCM(28B) 预留
        let checksumReserve = (originals.count + 4) * 160
        let baseContentBytes = originals.values.reduce(payload.count) { $0 + $1.count } + checksumReserve
        for (name, data) in originals where data.count > limits.entryLimit(for: name) {
            throw BackupError.archiveTooLarge
        }
        guard originals.count + 4 <= limits.maxEntries,
              baseContentBytes <= limits.maxPayloadBytes - limits.overheadReserve else {
            throw BackupError.archiveTooLarge
        }
        if payload.count > limits.maxMetadataBytes { throw BackupError.archiveTooLarge }

        var files = originals
        files["data.json"] = payload
        var manifest = input
        manifest.encrypted = !password.isEmpty
        do {
            if manifest.encrypted {
                let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
                let key = deriveKey(password: password, salt: salt)
                // 在局部作用域内完成内层打包与加密，及时释放 inner 明文缓冲，避免手机上同时驻留多份大包
                let combined = try { () throws -> Data in
                    let inner = try writeWithChecksums(files, limits: limits)
                    guard inner.count <= limits.maxPayloadBytes - 28 else { throw BackupError.archiveTooLarge }
                    let sealed = try AES.GCM.seal(inner, using: key)
                    guard let c = sealed.combined else { throw BackupError.wrongPassword }
                    return c
                }()
                files.removeAll(keepingCapacity: false)
                files = ["payload.enc": combined]
                manifest.format = encryptedFormat
                manifest.kdf = "HKDF-SHA256-128bit-info-lma-backup-v1"
                manifest.saltHex = salt.map { String(format: "%02x", $0) }.joined()
            }
            files["manifest.json"] = try JSONEncoder().encode(manifest)
            let archive = try writeWithChecksums(files, limits: limits)
            // 生成后用同一套读取目录规则复核，不解压复制大包
            try ZipArchive.validateReadable(archive, limits: limits)
            return archive
        } catch let error as ZipArchiveError {
            throw mapZipError(error)
        }
    }

    static func needsPassword(_ archive: Data, limits: BackupArchiveLimits = .default) -> Bool {
        ZipArchive.containsEncryptedPayload(in: archive, limits: limits)
    }

    static func legacyPrivacyWarning(for archive: Data, limits: BackupArchiveLimits = .default) -> String? {
        ZipArchive.containsEntry(named: "data.enc", in: archive, limits: limits) ? legacyWarning : nil
    }

    static func decode(_ archive: Data, password: String,
                       limits: BackupArchiveLimits = .default) throws -> Opened {
        do {
            var files = try ZipArchive.read(data: archive, limits: limits)
            try verifyChecksums(files)
            if let blob = files["payload.enc"] ?? files["data.enc"] {
                guard let raw = files["manifest.json"],
                      let manifest = try? JSONDecoder().decode(BackupManifest.self, from: raw),
                      let hex = manifest.saltHex, let salt = Data(backupHex: hex), salt.count == 16,
                      !password.isEmpty else { throw BackupError.wrongPassword }
                let clear: Data
                do {
                    clear = try AES.GCM.open(AES.GCM.SealedBox(combined: blob),
                                             using: deriveKey(password: password, salt: salt))
                } catch { throw BackupError.wrongPassword }
                if files["payload.enc"] != nil {
                    guard manifest.format == encryptedFormat else { throw BackupError.unsupportedFormat }
                    files = try ZipArchive.read(data: clear, limits: limits)
                    try verifyChecksums(files, required: true)
                } else {
                    files["data.json"] = clear
                }
            }
            guard let payload = files["data.json"] else { throw BackupError.missingPayload }
            return Opened(payload: payload, files: files)
        } catch let error as ZipArchiveError {
            throw mapZipError(error)
        }
    }

    private static func mapZipError(_ error: ZipArchiveError) -> BackupError {
        switch error {
        case .exceededLimit: .archiveTooLarge
        case .corruptedEntry: .checksumMismatch
        case .invalidArchive: .invalidBackupData("备份包格式无效或已损坏")
        }
    }

    private static func writeWithChecksums(_ files: [String: Data], limits: BackupArchiveLimits) throws -> Data {
        var entries = files.sorted { $0.key < $1.key }.map { (name: $0.key, data: $0.value) }
        let checksum = entries.map { "\(digest($0.data))  \($0.name)" }.joined(separator: "\n") + "\n"
        entries.append(("checksums.txt", Data(checksum.utf8)))
        return try ZipArchive.write(entries: entries, limits: limits)
    }

    private static func verifyChecksums(_ files: [String: Data], required: Bool = false) throws {
        guard let raw = files["checksums.txt"], let text = String(data: raw, encoding: .utf8) else {
            if required { throw BackupError.checksumMismatch }
            return
        }
        var names = Set<String>()
        for line in text.split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { throw BackupError.checksumMismatch }
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            guard names.insert(name).inserted, let content = files[name], digest(content) == parts[0] else {
                throw BackupError.checksumMismatch
            }
        }
        guard names == Set(files.keys).subtracting(["checksums.txt"]) else { throw BackupError.checksumMismatch }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        var material = SHA256.hash(data: Data(password.utf8))
        for _ in 0..<100_000 { material = SHA256.hash(data: Data(material) + salt) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(material)),
                                     salt: salt, info: Data("lma-backup-v1".utf8), outputByteCount: 32)
    }
}

private extension Data {
    init?(backupHex: String) {
        guard backupHex.count == 32 else { return nil }
        var data = Data()
        var i = backupHex.startIndex
        while i < backupHex.endIndex {
            let next = backupHex.index(i, offsetBy: 2)
            guard let byte = UInt8(backupHex[i..<next], radix: 16) else { return nil }
            data.append(byte)
            i = next
        }
        self = data
    }
}

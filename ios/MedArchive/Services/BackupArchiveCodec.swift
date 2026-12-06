import CryptoKit
import Foundation

enum BackupError: Error, LocalizedError {
    case wrongPassword
    case missingPayload
    case unsupportedFormat
    case missingOriginal
    case checksumMismatch
    case invalidMedicationData

    var errorDescription: String? {
        switch self {
        case .wrongPassword: "备份密码不正确或文件已损坏"
        case .missingPayload: "备份包中缺少档案数据文件"
        case .unsupportedFormat: "不支持的备份包版本"
        case .missingOriginal: "备份缺少原始单据，未生成或导入不完整档案"
        case .checksumMismatch: "备份包校验和不匹配,文件可能已损坏"
        case .invalidMedicationData: "备份包中的用药记录格式无效或与关联就诊、单据的成员不一致"
        }
    }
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
                       manifest input: BackupManifest) throws -> Data {
        var files = originals
        files["data.json"] = payload
        var manifest = input
        manifest.encrypted = !password.isEmpty
        if manifest.encrypted {
            let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            let inner = try writeWithChecksums(files)
            let sealed = try AES.GCM.seal(inner, using: deriveKey(password: password, salt: salt))
            guard let combined = sealed.combined else { throw BackupError.wrongPassword }
            files = ["payload.enc": combined]
            manifest.format = encryptedFormat
            manifest.kdf = "HKDF-SHA256-128bit-info-lma-backup-v1"
            manifest.saltHex = salt.map { String(format: "%02x", $0) }.joined()
        }
        files["manifest.json"] = try JSONEncoder().encode(manifest)
        return try writeWithChecksums(files)
    }

    static func needsPassword(_ archive: Data) -> Bool {
        guard let files = try? ZipArchive.read(data: archive) else { return false }
        return files["payload.enc"] != nil || files["data.enc"] != nil
    }

    static func legacyPrivacyWarning(for archive: Data) -> String? {
        guard let files = try? ZipArchive.read(data: archive), files["data.enc"] != nil else { return nil }
        return legacyWarning
    }

    static func decode(_ archive: Data, password: String) throws -> Opened {
        var files = try ZipArchive.read(data: archive)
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
                files = try ZipArchive.read(data: clear)
                try verifyChecksums(files, required: true)
            } else {
                files["data.json"] = clear
            }
        }
        guard let payload = files["data.json"] else { throw BackupError.missingPayload }
        return Opened(payload: payload, files: files)
    }

    private static func writeWithChecksums(_ files: [String: Data]) throws -> Data {
        var entries = files.sorted { $0.key < $1.key }.map { (name: $0.key, data: $0.value) }
        let checksum = entries.map { "\(digest($0.data))  \($0.name)" }.joined(separator: "\n") + "\n"
        entries.append(("checksums.txt", Data(checksum.utf8)))
        return try ZipArchive.write(entries: entries)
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

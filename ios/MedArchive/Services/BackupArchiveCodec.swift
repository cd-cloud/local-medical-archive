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
    var importedDocumentCount: Int = 0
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


/// 流式打开的备份会话：不可变 let 属性天然 Sendable，可安全跨 Task.detached 返回；
/// v2 加密包的解密内层 ZIP 落临时受保护文件并以 mmap 映射，原件按名单个切片读取，绝不把全部原件 Data 同时驻留内存。
final class StreamingBackupSession: Sendable {
    private final class CleanupBox: @unchecked Sendable {
        let lock = NSLock()
        var url: URL?
        func cleanup() {
            lock.lock()
            let u = url
            url = nil
            lock.unlock()
            if let u { try? FileManager.default.removeItem(at: u) }
        }
    }

    let payload: Data
    let innerData: Data
    let entryMap: [String: ZipArchive.EntryHeader]
    let checksums: [String: String]?
    let limits: BackupArchiveLimits
    let legacyFiles: [String: Data]?
    private let cleanupBox: CleanupBox

    init(payload: Data, innerData: Data, entryMap: [String: ZipArchive.EntryHeader],
         checksums: [String: String]?, limits: BackupArchiveLimits, legacyFiles: [String: Data]? = nil,
         cleanupURL: URL?) {
        self.payload = payload
        self.innerData = innerData
        self.entryMap = entryMap
        self.checksums = checksums
        self.limits = limits
        self.legacyFiles = legacyFiles
        let box = CleanupBox()
        box.url = cleanupURL
        self.cleanupBox = box
    }

    func cleanup() { cleanupBox.cleanup() }
    deinit { cleanupBox.cleanup() }

    func dataForEntry(named name: String) throws -> Data? {
        guard let entry = entryMap[name] else { return nil }
        let d = try ZipArchive.entryData(entry, in: innerData, limits: limits)
        if let expected = checksums?[name], BackupArchiveCodec.digestHex(d) != expected {
            throw BackupError.checksumMismatch
        }
        return d
    }

    func resolveOriginalData(archiveFile: String) throws -> (key: String, data: Data) {
        if let legacyFiles {
            return try BackupArchiveCodec.resolveOriginal(archiveFile: archiveFile, in: legacyFiles)
        }
        let candidates = try BackupArchiveCodec.originalCandidatePaths(for: archiveFile)
        var matchedKey: String?
        var matchedData: Data?
        for key in candidates {
            guard entryMap[key] != nil else { continue }
            guard let data = try dataForEntry(named: key) else { continue }
            if let existing = matchedData, existing != data { throw BackupError.ambiguousOriginal }
            if matchedData == nil { matchedKey = key; matchedData = data }
        }
        guard let key = matchedKey, let data = matchedData else { throw BackupError.missingOriginal }
        return (key, data)
    }
}

extension BackupArchiveCodec {
    /// 原件路径候选顺序（自包含于纯 Foundation 层，供核心脚本与流式/传统恢复共用）
    static func originalCandidatePaths(for archiveFile: String) throws -> [String] {
        guard !archiveFile.hasPrefix("/") else { throw BackupError.missingOriginal }
        let clean = archiveFile.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !clean.contains(".."), !clean.contains("\\"), !clean.hasPrefix("originals/documents/") else {
            throw BackupError.missingOriginal
        }
        var candidates: [String] = []
        func add(_ path: String) { if !candidates.contains(path) { candidates.append(path) } }
        if clean.hasPrefix("originals/") {
            let bare = String(clean.dropFirst("originals/".count))
            add(clean); add("documents/\(bare)"); if !bare.contains("/") { add(bare) }
        } else if clean.hasPrefix("documents/") {
            let bare = String(clean.dropFirst("documents/".count))
            add(clean); add("originals/\(bare)"); if !bare.contains("/") { add(bare) }
        } else if !clean.contains("/") {
            add("originals/\(clean)"); add("documents/\(clean)"); add(clean)
        } else {
            throw BackupError.missingOriginal
        }
        return candidates
    }

    static func resolveOriginal(archiveFile: String, in files: [String: Data]) throws -> (key: String, data: Data) {
        let candidates = try originalCandidatePaths(for: archiveFile)
        var matchedKey: String?
        var matchedData: Data?
        for key in candidates {
            guard let data = files[key] else { continue }
            if let existing = matchedData, existing != data { throw BackupError.ambiguousOriginal }
            if matchedData == nil { matchedKey = key; matchedData = data }
        }
        guard let key = matchedKey, let data = matchedData else { throw BackupError.missingOriginal }
        return (key, data)
    }

    static func digestHex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func shaHexOfStreamFile(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let chunk = try h.read(upToCount: 2 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 与 encode 完全同格式的流式 v2 加密包写出：先在临时磁盘文件拼内层 ZIP（逐件 2MB 分块读写，不驻留 originals 字典），
    /// AES-GCM 密文分块落临时文件（不调用 .combined 复制），外层 ZIP 再从临时文件流式写出，内存峰值为 O(单文件分块 + 1N 瞬时密文)。
    static func encodeStreaming(payload: Data, originals: [(name: String, fileURL: URL, sha256: String)],
                                outputURL: URL, password: String, manifest input: BackupManifest,
                                limits: BackupArchiveLimits = .default) throws -> URL {
        let fm = FileManager.default
        // 读盘前先用 fileSize 预检容量上限（超限直接报错，绝不先把超大原件全读进内存才检查）
        var totalOrigBytes = 0
        for item in originals {
            let attrs = try? fm.attributesOfItem(atPath: item.fileURL.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            guard size >= 0, size <= limits.entryLimit(for: item.name) else { throw BackupError.archiveTooLarge }
            totalOrigBytes += size
            guard totalOrigBytes <= limits.maxPayloadBytes - limits.overheadReserve else { throw BackupError.archiveTooLarge }
        }
        let checksumReserve = (originals.count + 4) * 160
        guard originals.count + 4 <= limits.maxEntries,
              totalOrigBytes + payload.count + checksumReserve <= limits.maxPayloadBytes - limits.overheadReserve,
              payload.count <= limits.maxMetadataBytes else {
            throw BackupError.archiveTooLarge
        }
        if fm.fileExists(atPath: outputURL.path) { try? fm.removeItem(at: outputURL) }

        var manifest = input
        manifest.encrypted = !password.isEmpty

        do {
            if !manifest.encrypted {
                // 未加密老格式明文包（保持 lma-portable-v1 原样兼容）：直接流式写外层 ZIP
                let writer = try ZipArchive.StreamingZipWriter(url: outputURL, limits: limits)
                do {
                    let sortedOrigs = originals.sorted { $0.name < $1.name }
                    for item in sortedOrigs {
                        let r = try writer.appendFile(name: item.name, fileURL: item.fileURL)
                        guard item.sha256.isEmpty || item.sha256.lowercased() == r.shaHex.lowercased() else {
                            throw BackupError.missingOriginal
                        }
                    }
                    let dRes = try writer.appendData(name: "data.json", data: payload)
                    _ = dRes
                    manifest.format = input.format
                    let mData = try JSONEncoder().encode(manifest)
                    let mRes = try writer.appendData(name: "manifest.json", data: mData)
                    let checksumText = (writer.shaLines).map { "\($0.shaHex)  \($0.name)" }.sorted().joined(separator: "\n") + "\n"
                    _ = mRes
                    _ = try writer.appendData(name: "checksums.txt", data: Data(checksumText.utf8))
                    let out = try writer.finish()
                    try ZipArchive.validateReadable(Data(contentsOf: out, options: [.mappedIfSafe]), limits: limits)
                    return out
                } catch {
                    writer.abortAndRemove()
                    throw error
                }
            }

            let innerTmp = fm.temporaryDirectory.appendingPathComponent("LMA-Inner-\(UUID().uuidString).zip")
            let payloadTmp = fm.temporaryDirectory.appendingPathComponent("LMA-PayloadEnc-\(UUID().uuidString).bin")
            defer {
                try? fm.removeItem(at: innerTmp)
                try? fm.removeItem(at: payloadTmp)
            }

            // 1) 内层 ZIP 流式写临时文件（originals 全部保持磁盘文件，不进内存字典）
            do {
                let innerWriter = try ZipArchive.StreamingZipWriter(url: innerTmp, limits: limits)
                do {
                    let sortedOrigs = originals.sorted { $0.name < $1.name }
                    for item in sortedOrigs {
                        try Task.checkCancellation()
                        let r = try innerWriter.appendFile(name: item.name, fileURL: item.fileURL)
                        guard item.sha256.isEmpty || item.sha256.lowercased() == r.shaHex.lowercased() else {
                            throw BackupError.missingOriginal
                        }
                    }
                    _ = try innerWriter.appendData(name: "data.json", data: payload)
                    let checksumText = (innerWriter.shaLines).map { "\($0.shaHex)  \($0.name)" }.joined(separator: "\n") + "\n"
                    _ = try innerWriter.appendData(name: "checksums.txt", data: Data(checksumText.utf8))
                    _ = try innerWriter.finish()
                } catch {
                    innerWriter.abortAndRemove()
                    throw error
                }
            }

            // 2) AES-GCM 加密内层临时 ZIP，分块把 nonce+ciphertext+tag 写临时密文文件，立即释放内存明文映射
            let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            let key = deriveKey(password: password, salt: salt)
            let saltHex = salt.map { String(format: "%02x", $0) }.joined()
            try {
                let innerMapped = try Data(contentsOf: innerTmp, options: [.mappedIfSafe])
                guard innerMapped.count <= limits.maxPayloadBytes - 28 else { throw BackupError.archiveTooLarge }
                let sealed = try AES.GCM.seal(innerMapped, using: key)
                guard fm.createFile(atPath: payloadTmp.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
                    throw BackupError.invalidBackupData("临时备份文件创建失败")
                }
                let outH = try FileHandle(forWritingTo: payloadTmp)
                defer { try? outH.close() }
                try outH.write(contentsOf: Data(sealed.nonce))
                let ct = sealed.ciphertext
                var pos = ct.startIndex
                while pos < ct.endIndex {
                    let end = ct.index(pos, offsetBy: 8 * 1024 * 1024, limitedBy: ct.endIndex) ?? ct.endIndex
                    try outH.write(contentsOf: ct[pos..<end])
                    pos = end
                }
                try outH.write(contentsOf: Data(sealed.tag))
            }()

            manifest.format = encryptedFormat
            manifest.kdf = "HKDF-SHA256-128bit-info-lma-backup-v1"
            manifest.saltHex = saltHex

            // 3) 外层 ZIP 流式从 payload.enc 临时文件读出分块写入，原件字节从未在堆里整包驻留
            let outerWriter = try ZipArchive.StreamingZipWriter(url: outputURL, limits: limits)
            do {
                let pRes = try outerWriter.appendFile(name: "payload.enc", fileURL: payloadTmp)
                let mData = try JSONEncoder().encode(manifest)
                let mRes = try outerWriter.appendData(name: "manifest.json", data: mData)
                let checksumText = "\(pRes.shaHex)  payload.enc\n\(mRes.shaHex)  manifest.json\n"
                _ = try outerWriter.appendData(name: "checksums.txt", data: Data(checksumText.utf8))
                let out = try outerWriter.finish()
                try ZipArchive.validateReadable(Data(contentsOf: out, options: [.mappedIfSafe]), limits: limits)
                return out
            } catch {
                outerWriter.abortAndRemove()
                throw error
            }
        } catch let error as ZipArchiveError {
            try? fm.removeItem(at: outputURL)
            throw mapZipError(error)
        } catch {
            try? fm.removeItem(at: outputURL)
            throw error
        }
    }

    private static func parseChecksumsText(_ raw: Data) throws -> [String: String] {
        guard let text = String(data: raw, encoding: .utf8) else { throw BackupError.checksumMismatch }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { throw BackupError.checksumMismatch }
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            guard out[name] == nil else { throw BackupError.checksumMismatch }
            out[name] = String(parts[0]).lowercased()
        }
        return out
    }

    private static func verifyStreamingChecksums(data: Data, entryMap: [String: ZipArchive.EntryHeader],
                                                rawChecksums: Data?, required: Bool,
                                                limits: BackupArchiveLimits) throws -> [String: String]? {
        guard let rawChecksums else {
            if required { throw BackupError.checksumMismatch }
            return nil
        }
        let parsed = try parseChecksumsText(rawChecksums)
        guard Set(parsed.keys) == Set(entryMap.keys).subtracting(["checksums.txt"]) else {
            throw BackupError.checksumMismatch
        }
        for (name, expected) in parsed {
            guard let entry = entryMap[name] else { throw BackupError.checksumMismatch }
            // Stored(0) 直接切片哈希，零内存拷贝
            let slice = try ZipArchive.entryData(entry, in: data, limits: limits)
            guard digestHex(slice) == expected else { throw BackupError.checksumMismatch }
        }
        return parsed
    }

    /// 流式打开备份（v2 加密与未加密包；v1 data.enc 由调用方回退旧 decode）：返回的 session 内部原件按需单件切片读取。
    static func openStreaming(archiveData: Data, password: String,
                              limits: BackupArchiveLimits = .default) throws -> StreamingBackupSession {
        do {
            let outerEntries = try ZipArchive.listEntries(in: archiveData, limits: limits)
            let outerMap = Dictionary(outerEntries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let outerChecksumRaw = outerMap["checksums.txt"].flatMap { try? ZipArchive.entryData($0, in: archiveData, limits: limits) }
            let outerChecksums = try verifyStreamingChecksums(
                data: archiveData, entryMap: outerMap, rawChecksums: outerChecksumRaw,
                required: false, limits: limits
            )
            _ = outerChecksums

            if let encEntry = outerMap["payload.enc"] {
                guard let rawManifest = outerMap["manifest.json"].flatMap({ try? ZipArchive.entryData($0, in: archiveData, limits: limits) }),
                      let manifest = try? JSONDecoder().decode(BackupManifest.self, from: rawManifest),
                      let hex = manifest.saltHex, let salt = Data(backupHex: hex), salt.count == 16,
                      !password.isEmpty else { throw BackupError.wrongPassword }
                let blob = try ZipArchive.entryData(encEntry, in: archiveData, limits: limits)
                let clear: Data
                do {
                    clear = try AES.GCM.open(AES.GCM.SealedBox(combined: blob),
                                             using: deriveKey(password: password, salt: salt))
                } catch { throw BackupError.wrongPassword }
                guard manifest.format == encryptedFormat else { throw BackupError.unsupportedFormat }

                // clear 立刻写入临时受保护文件并释放内存，后续原件全部通过 mmap 切片按需单件读取
                let innerURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("LMA-InnerRead-\(UUID().uuidString).zip")
                do {
                    try clear.write(to: innerURL, options: [.completeFileProtection])
                } catch {
                    throw BackupError.invalidBackupData("临时解压文件写入失败，请检查手机剩余空间")
                }
                do {
                    let innerMmap = try Data(contentsOf: innerURL, options: [.mappedIfSafe])
                    let innerEntries = try ZipArchive.listEntries(in: innerMmap, limits: limits)
                    let innerMap = Dictionary(innerEntries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                    let innerChecksumRaw = innerMap["checksums.txt"].flatMap { try? ZipArchive.entryData($0, in: innerMmap, limits: limits) }
                    let innerChecksums = try verifyStreamingChecksums(
                        data: innerMmap, entryMap: innerMap, rawChecksums: innerChecksumRaw,
                        required: true, limits: limits
                    )
                    guard let dataEntry = innerMap["data.json"] else { throw BackupError.missingPayload }
                    let payload = try ZipArchive.entryData(dataEntry, in: innerMmap, limits: limits)
                    return StreamingBackupSession(
                        payload: payload, innerData: innerMmap, entryMap: innerMap,
                        checksums: innerChecksums, limits: limits, legacyFiles: nil, cleanupURL: innerURL
                    )
                } catch {
                    try? FileManager.default.removeItem(at: innerURL)
                    throw error
                }
            }

            // 未加密包：内层即外层 mmap 数据，零复制
            guard let dataEntry = outerMap["data.json"] else { throw BackupError.missingPayload }
            let payload = try ZipArchive.entryData(dataEntry, in: archiveData, limits: limits)
            return StreamingBackupSession(
                payload: payload, innerData: archiveData, entryMap: outerMap,
                checksums: outerChecksums, limits: limits, legacyFiles: nil, cleanupURL: nil
            )
        } catch let error as ZipArchiveError {
            throw mapZipError(error)
        }
    }

    /// 供 v1 老包 data.enc 回退：把旧 decode 结果包成内存型 session（统一接口）
    static func sessionFromLegacyDecoded(_ opened: Opened, limits: BackupArchiveLimits = .default) throws -> StreamingBackupSession {
        let payload = opened.payload
        return StreamingBackupSession(
            payload: payload, innerData: Data(), entryMap: [:], checksums: nil,
            limits: limits, legacyFiles: opened.files, cleanupURL: nil
        )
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

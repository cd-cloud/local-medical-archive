import Compression
import CryptoKit
import Foundation

enum ZipArchiveError: Error, LocalizedError, Equatable {
    case invalidArchive
    case corruptedEntry
    case exceededLimit

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "备份包格式无效或已损坏"
        case .corruptedEntry: "备份包内文件校验失败"
        case .exceededLimit: "备份包超出可恢复容量上限，未覆盖上次备份；请移除过大的视频文件或分批导出"
        }
    }
}

/// 备份读写共用容量策略：写入与读取必须使用同一边界，并为 ZIP 目录、清单与 AES-GCM 开销预留余量。
/// v2 加密包将全部原件封装进单个 payload.enc，因此密文条目上限与整包容量对齐（2 GiB - 预留），而非普通单文件上限。
struct BackupArchiveLimits: Sendable, Equatable {
    let maxArchiveBytes: Int
    let maxPayloadBytes: Int
    let maxOriginalBytes: Int
    let maxMetadataBytes: Int
    let maxEntries: Int
    let maxCompressionRatio: Int
    let overheadReserve: Int

    init(
        maxArchiveBytes: Int = 2 * 1024 * 1024 * 1024,
        maxOriginalBytes: Int = 1024 * 1024 * 1024,
        maxMetadataBytes: Int = 64 * 1024 * 1024,
        maxEntries: Int = 5000,
        maxCompressionRatio: Int = 200,
        overheadReserve: Int = 4 * 1024 * 1024
    ) {
        let clampedArchive = max(4096, maxArchiveBytes)
        let reserve = min(max(256, overheadReserve), max(512, clampedArchive / 8))
        self.maxArchiveBytes = clampedArchive
        self.overheadReserve = reserve
        self.maxPayloadBytes = max(1024, clampedArchive - reserve)
        self.maxOriginalBytes = min(max(512, maxOriginalBytes), self.maxPayloadBytes)
        self.maxMetadataBytes = min(max(512, maxMetadataBytes), self.maxPayloadBytes)
        self.maxEntries = max(4, maxEntries)
        self.maxCompressionRatio = max(1, maxCompressionRatio)
    }

    static let `default` = BackupArchiveLimits()

    func entryLimit(for name: String) -> Int {
        if name == "payload.enc" || name == "data.enc" { return maxPayloadBytes }
        if name == "data.json" || name == "manifest.json" || name == "checksums.txt"
            || name.hasSuffix(".json") || name.hasSuffix(".txt") {
            return maxMetadataBytes
        }
        return maxOriginalBytes
    }

    /// 估算 ZIP 本地头 + 中央目录 + EOCD + 条目数据的字节数
    func estimatedZipBytes(entries: [(name: String, byteCount: Int)]) -> Int {
        entries.reduce(22) { acc, item in
            acc + 30 + 46 + (item.name.utf8.count * 2) + item.byteCount
        }
    }
}

/// 零依赖 ZIP 读写器(标准 PKZIP 格式):
/// - 写入:Stored(方法 0),原件已压缩(JPEG/PDF),无损且跨平台通用;
/// - 读取:同时支持 Stored(0) 与 Deflate(8,基于系统 Compression 框架),兼容系统工具重打包的 ZIP。
enum ZipArchive {
    private static let localHeaderSig: UInt32 = 0x04034b50
    private static let centralHeaderSig: UInt32 = 0x02014b50
    private static let endRecordSig: UInt32 = 0x06054b50

    // MARK: - CRC32 (IEEE 802.3)

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(of data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for byte in bytes {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Write

    static func write(entries: [(name: String, data: Data)], limits: BackupArchiveLimits = .default) throws -> Data {
        guard entries.count <= limits.maxEntries else { throw ZipArchiveError.exceededLimit }
        var total = 22
        var names = Set<String>()
        for entry in entries {
            guard entry.data.count <= limits.entryLimit(for: entry.name) else { throw ZipArchiveError.exceededLimit }
            guard !entry.name.isEmpty, !entry.name.hasPrefix("/"), !entry.name.contains(".."),
                  !entry.name.contains("\\"), names.insert(entry.name).inserted,
                  entry.name.utf8.count <= UInt16.max else { throw ZipArchiveError.invalidArchive }
            let entryOverhead = 76 + entry.name.utf8.count * 2
            guard entry.data.count <= limits.maxArchiveBytes - total,
                  entryOverhead <= limits.maxArchiveBytes - total - entry.data.count else {
                throw ZipArchiveError.exceededLimit
            }
            total += entryOverhead + entry.data.count
        }
        var out = Data()
        out.reserveCapacity(total)
        var central = Data()
        central.reserveCapacity(entries.count * 64)
        var count: UInt16 = 0

        for entry in entries {
            let safeName = entry.name.replacingOccurrences(of: "\\", with: "/")
            guard let nameData = safeName.data(using: .utf8), out.count <= limits.maxArchiveBytes,
                  central.count <= limits.maxArchiveBytes - out.count else { throw ZipArchiveError.exceededLimit }
            let offset = UInt32(out.count)
            let crc = crc32(of: entry.data)
            let size = UInt32(entry.data.count)

            out.appendLE(localHeaderSig)
            out.appendLE(UInt16(20))
            out.appendLE(UInt16(0x0800))
            out.appendLE(UInt16(0))
            out.appendLE(UInt16(0))
            out.appendLE(UInt16(0x21))
            out.appendLE(crc)
            out.appendLE(size)
            out.appendLE(size)
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))
            out.append(nameData)
            out.append(entry.data)

            central.appendLE(centralHeaderSig)
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(nameData)
            count += 1
        }

        let centralOffset = UInt32(out.count)
        let centralSize = UInt32(central.count)
        out.append(central)

        out.appendLE(endRecordSig)
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(count)
        out.appendLE(count)
        out.appendLE(centralSize)
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        guard out.count <= limits.maxArchiveBytes else { throw ZipArchiveError.exceededLimit }
        return out
    }

    // MARK: - Read

    struct EntryHeader: Sendable {
        let name: String
        let method: UInt16
        let crc: UInt32
        let compSize: Int
        let rawSize: Int
        let localOffset: Int
    }

    /// 仅解析 EOCD 与中央目录（不解压任何条目），校验单文件上限、总大小与压缩比，阻断 ZIP 炸弹预分配 OOM。
    /// `enforceEntryLimits = false` 仅用于加密识别等轻量探测，使历史超限包仍能正确提示输入密码并报告明确原因。
    private static func centralDirectoryHeaders(
        in data: Data, limits: BackupArchiveLimits, enforceEntryLimits: Bool
    ) throws -> [EntryHeader] {
        guard data.count >= 22 else { throw ZipArchiveError.invalidArchive }
        if enforceEntryLimits {
            guard data.count <= limits.maxArchiveBytes else { throw ZipArchiveError.exceededLimit }
        }
        let searchStart = max(0, data.count - 22 - 65535)
        var eocdOffset: Int?
        var idx = data.count - 22
        while idx >= searchStart {
            if data.readLE(UInt32.self, at: idx) == endRecordSig {
                eocdOffset = idx
                break
            }
            idx -= 1
        }
        guard let eocd = eocdOffset,
              let count: UInt16 = data.readLE(UInt16.self, at: eocd + 10),
              let centralOffset: UInt32 = data.readLE(UInt32.self, at: eocd + 16) else {
            throw ZipArchiveError.invalidArchive
        }
        guard Int(count) <= limits.maxEntries else { throw ZipArchiveError.exceededLimit }

        var headers: [EntryHeader] = []
        headers.reserveCapacity(Int(count))
        var seenNames = Set<String>()
        var totalRaw = 0
        var ptr = Int(centralOffset)
        for _ in 0..<count {
            guard ptr >= 0, ptr <= data.count - 46,
                  data.readLE(UInt32.self, at: ptr) == centralHeaderSig,
                  let method: UInt16 = data.readLE(UInt16.self, at: ptr + 10),
                  let crc: UInt32 = data.readLE(UInt32.self, at: ptr + 16),
                  let compSize32: UInt32 = data.readLE(UInt32.self, at: ptr + 20),
                  let rawSize32: UInt32 = data.readLE(UInt32.self, at: ptr + 24),
                  let nameLen: UInt16 = data.readLE(UInt16.self, at: ptr + 28),
                  let extraLen: UInt16 = data.readLE(UInt16.self, at: ptr + 30),
                  let commentLen: UInt16 = data.readLE(UInt16.self, at: ptr + 32),
                  let localOffset32: UInt32 = data.readLE(UInt32.self, at: ptr + 42),
                  method == 0 || method == 8 else {
                throw ZipArchiveError.invalidArchive
            }
            let compSize = Int(compSize32), rawSize = Int(rawSize32)
            if method == 0 && compSize != rawSize { throw ZipArchiveError.invalidArchive }
            let nameStart = ptr + 46
            let nameEnd = nameStart + Int(nameLen)
            guard nameEnd <= data.count,
                  let name = String(data: data[nameStart..<nameEnd], encoding: .utf8),
                  !name.isEmpty, !name.hasPrefix("/"), !name.contains(".."), !name.contains("\\"),
                  seenNames.insert(name).inserted else {
                throw ZipArchiveError.invalidArchive
            }
            if method == 8 {
                guard rawSize <= limits.entryLimit(for: name),
                      rawSize <= max(1_048_576, compSize * limits.maxCompressionRatio) else {
                    throw ZipArchiveError.exceededLimit
                }
            }
            if enforceEntryLimits {
                guard rawSize <= limits.entryLimit(for: name),
                      rawSize <= limits.maxArchiveBytes - totalRaw else {
                    throw ZipArchiveError.exceededLimit
                }
                totalRaw += rawSize
            }
            headers.append(EntryHeader(
                name: name, method: method, crc: crc,
                compSize: compSize, rawSize: rawSize, localOffset: Int(localOffset32)
            ))
            ptr = nameEnd + Int(extraLen) + Int(commentLen)
        }
        return headers
    }

    /// 导出后复核：用与读取完全相同的容量与目录规则校验生成包，不复制解压大文件，避免手机峰值内存翻倍。
    static func validateReadable(_ data: Data, limits: BackupArchiveLimits = .default) throws {
        _ = try centralDirectoryHeaders(in: data, limits: limits, enforceEntryLimits: true)
    }

    /// 仅检查中央目录中是否存在加密负载条目，不读取/解压原件，避免仅为判断是否加密而整包解压。
    static func containsEncryptedPayload(in data: Data, limits: BackupArchiveLimits = .default) -> Bool {
        guard let headers = try? centralDirectoryHeaders(in: data, limits: limits, enforceEntryLimits: false) else { return false }
        return headers.contains { $0.name == "payload.enc" || $0.name == "data.enc" }
    }

    /// 仅读取中央目录判断指定条目是否存在，不解压任何条目内容。
    static func containsEntry(named name: String, in data: Data, limits: BackupArchiveLimits = .default) -> Bool {
        guard let headers = try? centralDirectoryHeaders(in: data, limits: limits, enforceEntryLimits: false) else { return false }
        return headers.contains { $0.name == name }
    }

    static func read(data: Data, limits: BackupArchiveLimits = .default) throws -> [String: Data] {
        let headers = try centralDirectoryHeaders(in: data, limits: limits, enforceEntryLimits: true)
        var result: [String: Data] = [:]
        for entry in headers where !entry.name.hasSuffix("/") {
            let lp = entry.localOffset
            guard lp >= 0, lp <= data.count - 30,
                  data.readLE(UInt32.self, at: lp) == localHeaderSig,
                  let localNameLen: UInt16 = data.readLE(UInt16.self, at: lp + 26),
                  let localExtraLen: UInt16 = data.readLE(UInt16.self, at: lp + 28) else {
                throw ZipArchiveError.invalidArchive
            }
            let payloadStart = lp + 30 + Int(localNameLen) + Int(localExtraLen)
            let payloadEnd = payloadStart + entry.compSize
            guard payloadStart <= data.count, payloadEnd <= data.count else {
                throw ZipArchiveError.invalidArchive
            }
            // Stored(0) 直接复用原缓冲切片，避免大备份解密时整包二次拷贝导致峰值内存翻倍
            let compressedSlice = data[payloadStart..<payloadEnd]
            let payload: Data
            if entry.method == 0 {
                payload = compressedSlice
            } else {
                payload = try inflateRaw(compressedSlice, expectedSize: entry.rawSize, limit: limits.entryLimit(for: entry.name))
            }
            guard crc32(of: payload) == entry.crc else { throw ZipArchiveError.corruptedEntry }
            result[entry.name] = payload
        }
        return result
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int, limit: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard expectedSize <= limit else { throw ZipArchiveError.exceededLimit }
        var dst = Data(count: expectedSize)
        let decoded = dst.withUnsafeMutableBytes { dstPtr -> Int in
            compressed.withUnsafeBytes { srcPtr -> Int in
                guard let dstBase = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_decode_buffer(
                    dstBase, expectedSize,
                    srcBase, compressed.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard decoded == expectedSize else { throw ZipArchiveError.invalidArchive }
        return dst
    }
}


extension ZipArchive {
    /// 只解析中央目录列出条目（不复制原件内容）
    static func listEntries(in data: Data, limits: BackupArchiveLimits = .default) throws -> [EntryHeader] {
        try centralDirectoryHeaders(in: data, limits: limits, enforceEntryLimits: true)
    }

    /// 按单个条目读取数据：Stored(0) 直接返回切片（不复制内存），Deflate(8) 解压并校验 CRC32
    static func entryData(_ entry: EntryHeader, in data: Data, limits: BackupArchiveLimits = .default) throws -> Data {
        let lp = entry.localOffset
        guard lp >= 0, lp <= data.count - 30,
              data.readLE(UInt32.self, at: lp) == localHeaderSig,
              let localNameLen: UInt16 = data.readLE(UInt16.self, at: lp + 26),
              let localExtraLen: UInt16 = data.readLE(UInt16.self, at: lp + 28) else {
            throw ZipArchiveError.invalidArchive
        }
        let payloadStart = lp + 30 + Int(localNameLen) + Int(localExtraLen)
        let payloadEnd = payloadStart + entry.compSize
        guard payloadStart <= data.count, payloadEnd <= data.count else {
            throw ZipArchiveError.invalidArchive
        }
        let compressedSlice = data[payloadStart..<payloadEnd]
        let payload: Data
        if entry.method == 0 {
            payload = compressedSlice
        } else {
            payload = try inflateRaw(compressedSlice, expectedSize: entry.rawSize, limit: limits.entryLimit(for: entry.name))
        }
        guard crc32(of: payload) == entry.crc else { throw ZipArchiveError.corruptedEntry }
        return payload
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 流式 Stored(0) ZIP 写入器：逐条写入磁盘文件，不把整包拼成内存 Data；文件条目按块读写同时增量算 CRC32 与 SHA-256。
    final class StreamingZipWriter {
        let url: URL
        let limits: BackupArchiveLimits
        private let handle: FileHandle
        private var central = Data()
        private var count: UInt16 = 0
        private var offset: UInt64 = 0
        private var names = Set<String>()
        private(set) var shaLines: [(name: String, shaHex: String)] = []
        private var closed = false

        init(url: URL, limits: BackupArchiveLimits = .default) throws {
            self.url = url
            self.limits = limits
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
                throw ZipArchiveError.invalidArchive
            }
            handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
        }

        private static func leBytes<T: FixedWidthInteger>(_ value: T) -> Data {
            var v = value.littleEndian
            return Data(bytes: &v, count: MemoryLayout<T>.size)
        }

        private static let table: [UInt32] = (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }

        private func checkName(_ name: String, byteCount: Int) throws {
            guard byteCount <= limits.entryLimit(for: name),
                  !name.isEmpty, !name.hasPrefix("/"), !name.contains(".."), !name.contains("\\"),
                  names.insert(name).inserted, name.utf8.count <= Int(UInt16.max) else {
                throw ZipArchiveError.invalidArchive
            }
            guard Int(count) + 1 <= limits.maxEntries else {
                throw ZipArchiveError.exceededLimit
            }
            let entryOverhead: UInt64 = 76 + UInt64(name.utf8.count * 2)
            let sz = UInt64(byteCount)
            guard offset <= UInt64(limits.maxArchiveBytes),
                  sz <= UInt64(limits.maxArchiveBytes) - offset,
                  entryOverhead <= UInt64(limits.maxArchiveBytes) - offset - sz else {
                throw ZipArchiveError.exceededLimit
            }
        }

        @discardableResult
        func appendData(name: String, data: Data) throws -> (byteCount: Int, shaHex: String) {
            try checkName(name, byteCount: data.count)
            let nameData = Data(name.utf8)
            let headerOffset = offset
            let crc = ZipArchive.crc32(of: data)
            let size = UInt32(data.count)
            try writeLocalHeader(nameData: nameData, crc: crc, size: size)
            try writeRaw(nameData)
            try writeRaw(data)
            appendCentral(nameData: nameData, crc: crc, size: size, headerOffset: headerOffset)
            let sha = ZipArchive.sha256Hex(of: data)
            shaLines.append((name, sha))
            return (data.count, sha)
        }

        @discardableResult
        func appendFile(name: String, fileURL: URL, expectedSHA256: String? = nil) throws -> (byteCount: Int, shaHex: String) {
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            guard let num = attrs[.size] as? NSNumber else { throw ZipArchiveError.invalidArchive }
            let expectedSize = num.intValue
            try checkName(name, byteCount: expectedSize)
            guard expectedSize >= 0, UInt64(expectedSize) <= UInt64(UInt32.max) else { throw ZipArchiveError.exceededLimit }

            let nameData = Data(name.utf8)
            let headerOffset = offset
            try writeLocalHeader(nameData: nameData, crc: 0, size: 0)
            try writeRaw(nameData)

            let rHandle = try FileHandle(forReadingFrom: fileURL)
            defer { try? rHandle.close() }
            var rawCRC: UInt32 = 0xFFFFFFFF
            var hasher = SHA256()
            var streamed: UInt64 = 0
            while true {
                let chunk = try rHandle.read(upToCount: 2 * 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                rawCRC = Self.updateCRCValue(chunk, rawCRC)
                hasher.update(data: chunk)
                try writeRaw(chunk)
                streamed += UInt64(chunk.count)
                guard streamed <= UInt64(limits.entryLimit(for: name)), streamed <= UInt64(limits.maxArchiveBytes) else {
                    throw ZipArchiveError.exceededLimit
                }
            }
            guard streamed == UInt64(expectedSize) else { throw ZipArchiveError.invalidArchive }
            let finalCRC = rawCRC ^ 0xFFFFFFFF
            let shaDigest = hasher.finalize()
            let shaHex = shaDigest.map { String(format: "%02x", $0) }.joined()

            // 回补本地头 CRC 与 size（流式只读一遍原件，不回读两遍）
            try handle.seek(toOffset: headerOffset + 14)
            var patch = Data()
            patch.append(Self.leBytes(finalCRC))
            patch.append(Self.leBytes(UInt32(streamed)))
            patch.append(Self.leBytes(UInt32(streamed)))
            try handle.write(contentsOf: patch)
            try handle.seek(toOffset: offset)

            appendCentral(nameData: nameData, crc: finalCRC, size: UInt32(streamed), headerOffset: headerOffset)
            shaLines.append((name, shaHex))
            if let expectedSHA256, expectedSHA256.lowercased() != shaHex.lowercased() {
                throw ZipArchiveError.corruptedEntry
            }
            return (Int(streamed), shaHex)
        }

        private static func updateCRCValue(_ data: Data, _ rawStart: UInt32) -> UInt32 {
            var crc = rawStart
            data.withUnsafeBytes { rawBuf in
                let bytes = rawBuf.bindMemory(to: UInt8.self)
                for b in bytes { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
            }
            return crc
        }

        private func writeLocalHeader(nameData: Data, crc: UInt32, size: UInt32) throws {
            var h = Data()
            h.append(Self.leBytes(UInt32(0x04034b50)))
            h.append(Self.leBytes(UInt16(20)))
            h.append(Self.leBytes(UInt16(0x0800)))
            h.append(Self.leBytes(UInt16(0)))
            h.append(Self.leBytes(UInt16(0)))
            h.append(Self.leBytes(UInt16(0x21)))
            h.append(Self.leBytes(crc))
            h.append(Self.leBytes(size))
            h.append(Self.leBytes(size))
            h.append(Self.leBytes(UInt16(nameData.count)))
            h.append(Self.leBytes(UInt16(0)))
            try writeRaw(h)
        }

        private func writeRaw(_ data: Data) throws {
            try handle.write(contentsOf: data)
            offset += UInt64(data.count)
        }

        private func appendCentral(nameData: Data, crc: UInt32, size: UInt32, headerOffset: UInt64) {
            guard headerOffset <= UInt64(UInt32.max) else { return }
            central.append(Self.leBytes(UInt32(0x02014b50)))
            central.append(Self.leBytes(UInt16(20)))
            central.append(Self.leBytes(UInt16(20)))
            central.append(Self.leBytes(UInt16(0x0800)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt16(0x21)))
            central.append(Self.leBytes(crc))
            central.append(Self.leBytes(size))
            central.append(Self.leBytes(size))
            central.append(Self.leBytes(UInt16(nameData.count)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt16(0)))
            central.append(Self.leBytes(UInt32(0)))
            central.append(Self.leBytes(UInt32(headerOffset)))
            central.append(nameData)
            count &+= 1
        }

        func finish() throws -> URL {
            guard !closed else { throw ZipArchiveError.invalidArchive }
            guard offset <= UInt64(UInt32.max), central.count <= Int(UInt32.max) else { throw ZipArchiveError.exceededLimit }
            let centralOffset = UInt32(offset)
            let centralSize = UInt32(central.count)
            try writeRaw(central)
            var eocd = Data()
            eocd.append(Self.leBytes(UInt32(0x06054b50)))
            eocd.append(Self.leBytes(UInt16(0)))
            eocd.append(Self.leBytes(UInt16(0)))
            eocd.append(Self.leBytes(count))
            eocd.append(Self.leBytes(count))
            eocd.append(Self.leBytes(centralSize))
            eocd.append(Self.leBytes(centralOffset))
            eocd.append(Self.leBytes(UInt16(0)))
            try writeRaw(eocd)
            try handle.close()
            closed = true
            guard offset <= UInt64(limits.maxArchiveBytes) else { throw ZipArchiveError.exceededLimit }
            return url
        }

        func abortAndRemove() {
            if !closed {
                try? handle.close()
                closed = true
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

fileprivate extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= count else { return nil }
        let start = index(self.startIndex, offsetBy: offset)
        let slice = self[start..<index(start, offsetBy: size)]
        return slice.reversed().reduce(0) { ($0 << 8) | T($1) }
    }
}

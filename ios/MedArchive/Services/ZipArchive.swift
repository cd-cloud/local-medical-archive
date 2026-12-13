import Compression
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

    private struct EntryHeader {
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

private extension Data {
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

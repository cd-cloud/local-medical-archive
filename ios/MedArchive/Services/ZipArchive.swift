import Compression
import Foundation

enum ZipArchiveError: Error, LocalizedError {
    case invalidArchive
    case corruptedEntry

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "备份包格式无效或已损坏"
        case .corruptedEntry: "备份包内文件校验失败"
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
            for byte in raw {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Write

    static func write(entries: [(name: String, data: Data)]) throws -> Data {
        guard entries.count <= 5000 else { throw ZipArchiveError.invalidArchive }
        let maxBytes = 2 * 1024 * 1024 * 1024
        var total = 0
        var names = Set<String>()
        for entry in entries {
            guard entry.data.count <= maxBytes - total else { throw ZipArchiveError.invalidArchive }
            total += entry.data.count
            guard !entry.name.isEmpty, !entry.name.hasPrefix("/"), !entry.name.contains(".."),
                  !entry.name.contains("\\"), names.insert(entry.name).inserted,
                  entry.name.utf8.count <= UInt16.max else { throw ZipArchiveError.invalidArchive }
        }
        var out = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            let safeName = entry.name.replacingOccurrences(of: "\\", with: "/")
            guard let nameData = safeName.data(using: .utf8), out.count <= maxBytes,
                  central.count <= maxBytes - out.count else { throw ZipArchiveError.invalidArchive }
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
        guard out.count <= maxBytes else { throw ZipArchiveError.invalidArchive }
        return out
    }

    // MARK: - Read

    private static let maxEntries = 5000
    private static let maxArchiveBytes = 1024 * 1024 * 1024
    private static let maxEntryBytes = 256 * 1024 * 1024
    private static let maxCompressionRatio = 200

    private struct EntryHeader {
        let name: String
        let method: UInt16
        let crc: UInt32
        let compSize: Int
        let rawSize: Int
        let localOffset: Int
    }

    /// 仅解析 EOCD 与中央目录（不解压任何条目），校验单文件上限、总大小与压缩比，阻断 ZIP 炸弹预分配 OOM。
    private static func centralDirectoryHeaders(in data: Data) throws -> [EntryHeader] {
        guard data.count >= 22, data.count <= maxArchiveBytes else { throw ZipArchiveError.invalidArchive }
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
              let centralOffset: UInt32 = data.readLE(UInt32.self, at: eocd + 16),
              Int(count) <= maxEntries else {
            throw ZipArchiveError.invalidArchive
        }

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
            guard rawSize <= maxEntryBytes,
                  method == 0 || rawSize <= max(1_048_576, compSize * maxCompressionRatio),
                  rawSize <= maxArchiveBytes - totalRaw else {
                throw ZipArchiveError.invalidArchive
            }
            totalRaw += rawSize
            let nameStart = ptr + 46
            let nameEnd = nameStart + Int(nameLen)
            guard nameEnd <= data.count,
                  let name = String(data: data[nameStart..<nameEnd], encoding: .utf8),
                  !name.isEmpty, !name.hasPrefix("/"), !name.contains(".."), !name.contains("\\"),
                  seenNames.insert(name).inserted else {
                throw ZipArchiveError.invalidArchive
            }
            headers.append(EntryHeader(
                name: name, method: method, crc: crc,
                compSize: compSize, rawSize: rawSize, localOffset: Int(localOffset32)
            ))
            ptr = nameEnd + Int(extraLen) + Int(commentLen)
        }
        return headers
    }

    /// 仅检查中央目录中是否存在加密负载条目，不读取/解压原件，避免仅为判断是否加密而整包解压。
    static func containsEncryptedPayload(in data: Data) -> Bool {
        guard let headers = try? centralDirectoryHeaders(in: data) else { return false }
        return headers.contains { $0.name == "payload.enc" || $0.name == "data.enc" }
    }

    /// 仅读取中央目录判断指定条目是否存在，不解压任何条目内容。
    static func containsEntry(named name: String, in data: Data) -> Bool {
        guard let headers = try? centralDirectoryHeaders(in: data) else { return false }
        return headers.contains { $0.name == name }
    }

    static func read(data: Data) throws -> [String: Data] {
        let headers = try centralDirectoryHeaders(in: data)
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
            guard payloadStart <= data.count, entry.compSize <= data.count - payloadStart else {
                throw ZipArchiveError.invalidArchive
            }
            let compressedSlice = Data(data[payloadStart..<(payloadStart + entry.compSize)])
            let payload: Data
            if entry.method == 0 {
                payload = compressedSlice
            } else {
                payload = try inflateRaw(compressedSlice, expectedSize: entry.rawSize)
            }
            guard crc32(of: payload) == entry.crc else { throw ZipArchiveError.corruptedEntry }
            result[entry.name] = payload
        }
        return result
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard expectedSize <= maxEntryBytes else { throw ZipArchiveError.invalidArchive }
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

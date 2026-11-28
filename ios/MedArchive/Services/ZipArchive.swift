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

/// 零依赖 ZIP 读写器(Stored / 方法 0,标准 PKZIP 格式):
/// 用于 .lma-backup 可移植备份包,原件已压缩(JPEG/PDF),Stored 模式无损且跨平台通用。
enum ZipArchive {
    private static let localHeaderSig: UInt32 = 0x04034b50
    private static let centralHeaderSig: UInt32 = 0x02014b50
    private static let endRecordSig: UInt32 = 0x06054b50

    // MARK: - CRC32 (IEEE 802.3)

    static func crc32(of data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB88320 & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - Write

    static func write(entries: [(name: String, data: Data)]) throws -> Data {
        var out = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            // 防止路径穿越
            let safeName = entry.name.replacingOccurrences(of: "\\", with: "/")
            guard !safeName.hasPrefix("/"), !safeName.contains("..") else { continue }
            guard let nameData = safeName.data(using: .utf8), nameData.count <= UInt16.max else { continue }
            let offset = UInt32(out.count)
            let crc = crc32(of: entry.data)
            let size = UInt32(entry.data.count)

            // Local File Header (30 bytes + name)
            out.appendLE(localHeaderSig)
            out.appendLE(UInt16(20))      // version needed
            out.appendLE(UInt16(0x0800))  // UTF-8 flag
            out.appendLE(UInt16(0))       // method: stored
            out.appendLE(UInt16(0))       // mod time
            out.appendLE(UInt16(0x21))    // mod date (1980-01-01)
            out.appendLE(crc)
            out.appendLE(size)            // compressed size
            out.appendLE(size)            // uncompressed size
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))       // extra len
            out.append(nameData)
            out.append(entry.data)

            // Central Directory Header (46 bytes + name)
            central.appendLE(centralHeaderSig)
            central.appendLE(UInt16(20))  // version made by
            central.appendLE(UInt16(20))  // version needed
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0))   // extra
            central.appendLE(UInt16(0))   // comment
            central.appendLE(UInt16(0))   // disk number
            central.appendLE(UInt16(0))   // internal attrs
            central.appendLE(UInt32(0))   // external attrs
            central.appendLE(offset)
            central.append(nameData)
            count += 1
        }

        let centralOffset = UInt32(out.count)
        let centralSize = UInt32(central.count)
        out.append(central)

        // End of Central Directory (22 bytes)
        out.appendLE(endRecordSig)
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(count)
        out.appendLE(count)
        out.appendLE(centralSize)
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        return out
    }

    // MARK: - Read

    static func read(data: Data) throws -> [String: Data] {
        let maxEntries = 5000
        let maxTotalBytes = 2 * 1024 * 1024 * 1024
        guard data.count >= 22, data.count <= maxTotalBytes else { throw ZipArchiveError.invalidArchive }
        // 从尾部查找 EOCD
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

        var result: [String: Data] = [:]
        var totalRaw = 0
        var ptr = Int(centralOffset)
        for _ in 0..<count {
            guard data.readLE(UInt32.self, at: ptr) == centralHeaderSig,
                  let method: UInt16 = data.readLE(UInt16.self, at: ptr + 10),
                  let crc: UInt32 = data.readLE(UInt32.self, at: ptr + 16),
                  let compSize: UInt32 = data.readLE(UInt32.self, at: ptr + 20),
                  let rawSize: UInt32 = data.readLE(UInt32.self, at: ptr + 24),
                  let nameLen: UInt16 = data.readLE(UInt16.self, at: ptr + 28),
                  let extraLen: UInt16 = data.readLE(UInt16.self, at: ptr + 30),
                  let commentLen: UInt16 = data.readLE(UInt16.self, at: ptr + 32),
                  let localOffset: UInt32 = data.readLE(UInt32.self, at: ptr + 42),
                  method == 0, compSize == rawSize else {
                throw ZipArchiveError.invalidArchive
            }
            totalRaw += Int(rawSize)
            guard totalRaw <= maxTotalBytes else { throw ZipArchiveError.invalidArchive }
            let nameStart = ptr + 46
            let nameEnd = nameStart + Int(nameLen)
            guard nameEnd <= data.count,
                  let name = String(data: data[nameStart..<nameEnd], encoding: .utf8),
                  !name.hasPrefix("/"), !name.contains("..") else {
                throw ZipArchiveError.invalidArchive
            }

            let lp = Int(localOffset)
            guard data.readLE(UInt32.self, at: lp) == localHeaderSig,
                  let localNameLen: UInt16 = data.readLE(UInt16.self, at: lp + 26),
                  let localExtraLen: UInt16 = data.readLE(UInt16.self, at: lp + 28) else {
                throw ZipArchiveError.invalidArchive
            }
            let payloadStart = lp + 30 + Int(localNameLen) + Int(localExtraLen)
            let payloadEnd = payloadStart + Int(rawSize)
            guard payloadEnd <= data.count else { throw ZipArchiveError.invalidArchive }
            let payload = Data(data[payloadStart..<payloadEnd])
            guard crc32(of: payload) == crc else { throw ZipArchiveError.corruptedEntry }
            if !name.hasSuffix("/") {
                result[name] = payload
            }
            ptr = nameEnd + Int(extraLen) + Int(commentLen)
        }
        return result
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

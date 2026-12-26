import CryptoKit
import Foundation

enum DocumentStoreError: Error, LocalizedError {
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .writeFailed: "单据文件保存失败,请检查设备存储空间"
        }
    }
}

/// 沙盒原件存储:开启 iOS 完整数据保护(锁屏即加密),按 SHA-256 去重保证原件唯一。
struct DocumentStore: Sendable {
    private let customOriginalsDirectory: URL?

    init(originalsDirectory: URL? = nil) {
        self.customOriginalsDirectory = originalsDirectory
    }

    private var originalsDirectory: URL {
        if let customOriginalsDirectory { return customOriginalsDirectory }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Originals", isDirectory: true)
    }

    var directoryURL: URL { originalsDirectory }

    func ensureDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: originalsDirectory.path) {
            try fm.createDirectory(at: originalsDirectory, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.complete
            ])
        } else {
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: originalsDirectory.path)
        }
    }

    func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func save(data: Data, originalFileName: String) throws -> (storedFileName: String, sha256: String) {
        try ensureDirectory()
        let digest = sha256(of: data)
        let ext = (originalFileName as NSString).pathExtension.lowercased()
        let storedName = ext.isEmpty ? "\(digest).bin" : "\(digest).\(ext)"
        let dest = originalsDirectory.appendingPathComponent(storedName)
        if FileManager.default.fileExists(atPath: dest.path),
           let existing = try? Data(contentsOf: dest), sha256(of: existing) == digest {
            return (storedName, digest)
        }
        // 文件不存在，或历史遗留的同名异内容文件：原子覆盖并修复，避免绑定到错误原件导致后续导出校验失败
        try data.write(to: dest, options: [.atomic, .completeFileProtection])
        return (storedName, digest)
    }

    func url(for storedFileName: String) -> URL {
        originalsDirectory.appendingPathComponent(storedFileName)
    }

    func data(for storedFileName: String) -> Data? {
        try? Data(contentsOf: url(for: storedFileName))
    }

    func delete(storedFileName: String) {
        // 单一原件库:仅当无其他单据引用同一哈希时才由调用方决定是否清理文件
        try? FileManager.default.removeItem(at: url(for: storedFileName))
    }
}

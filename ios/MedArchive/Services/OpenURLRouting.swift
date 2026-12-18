import Foundation
import UniformTypeIdentifiers

enum OpenURLTarget: Equatable, Sendable {
    case backup
    case document
    case unsupported
}

/// 系统「用其他应用打开」URL 路由：按扩展名/UTI 区分加密备份包、PDF/图片原件与不支持的类型，避免把 PDF 误当备份报错
enum OpenURLRouting {
    static let backupUTI = "com.cdcloud.localmedicalarchive.backup"
    private static let documentExtensions: Set<String> = ["pdf", "jpg", "jpeg", "png", "heic", "heif"]

    nonisolated static func target(for url: URL) -> OpenURLTarget {
        let ext = url.pathExtension.lowercased()
        if ext == "lma-backup" { return .backup }
        if documentExtensions.contains(ext) { return .document }
        if let values = try? url.resourceValues(forKeys: [.contentTypeKey]), let type = values.contentType {
            if type.identifier == backupUTI { return .backup }
            if type.conforms(to: .pdf) || type.conforms(to: .image) { return .document }
        }
        return .unsupported
    }

    /// 系统「用其他应用打开」会把文件复制到 App 沙盒 Documents/Inbox/；导入后应只删除该临时副本，绝不触碰外部/iCloud 原文件。
    nonisolated static func isSandboxInboxCopy(_ url: URL, documentsDirectory: URL) -> Bool {
        let base = documentsDirectory.standardizedFileURL.path + "/Inbox/"
        let path = url.standardizedFileURL.path
        return url.isFileURL && path.hasPrefix(base) && path.count > base.count
    }

    static func removeSandboxInboxCopy(_ url: URL) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs, isSandboxInboxCopy(url, documentsDirectory: docs) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

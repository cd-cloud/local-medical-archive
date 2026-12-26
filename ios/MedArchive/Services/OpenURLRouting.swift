import Foundation
import UniformTypeIdentifiers

enum OpenURLTarget: Equatable, Sendable {
    case backup
    case document
    case inboxReview
    case unsupported
}

/// 系统「用其他应用打开」与 App 自定义 scheme 路由：区分直达待整理核对、加密备份包、PDF/图片原件与不支持类型
enum OpenURLRouting {
    static let backupUTI = "com.cdcloud.localmedicalarchive.backup"
    static let appURLScheme = "lmaarchive"
    private static let documentExtensions: Set<String> = ["pdf", "jpg", "jpeg", "png", "heic", "heif"]

    nonisolated static func target(for url: URL) -> OpenURLTarget {
        if url.scheme?.lowercased() == appURLScheme { return .inboxReview }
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

    /// 列出沙盒 Documents/Inbox 中尚未成功入库的残留外部文件副本（用于导入中断/杀进程后的冷启动恢复）
    nonisolated static func sandboxInboxDocumentURLs() -> [URL] {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return [] }
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        return urls.filter { url in
            guard documentExtensions.contains(url.pathExtension.lowercased()) else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func removeSandboxInboxCopy(_ url: URL) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs, isSandboxInboxCopy(url, documentsDirectory: docs) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

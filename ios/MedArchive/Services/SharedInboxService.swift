import Foundation
import SwiftData

struct SharedInboxItem: Codable, Sendable {
    var id: String
    var originalFileName: String
    var mimeType: String
    var createdAt: String
    var seq: Int? = nil
}

/// App Group 投递箱:Share Extension 仅秒存文件,主 App 前台激活时自动入库并触发本机 OCR。
/// 避免扩展与主进程同时打开 SQLite,也将扩展内存占用控制在最低。
@MainActor
enum SharedInboxService {
    static var appGroupID: String { AppConfig.appGroupID }

    static var defaultInboxDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }

    static var lastTargetMemberName: String?
    static var lastDuplicateCount: Int = 0
    /// 入库失败且原件仍保留在投递箱、可重试的数量
    static var lastFailureCount: Int = 0
    /// 元数据损坏或原件缺失、已直接清理且无法重试的数量
    static var lastDiscardedCount: Int = 0

    @discardableResult
    static func drain(inboxDirectory: URL?, into context: ModelContext,
                      ingest: ((Data, String, String, FamilyMember) throws -> MedicalDocument)? = nil) -> [MedicalDocument] {
        lastTargetMemberName = nil
        lastDuplicateCount = 0
        lastFailureCount = 0
        lastDiscardedCount = 0
        guard let dir = inboxDirectory else { return [] }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let repo = ArchiveRepository(context: context)
        let members = (try? context.fetch(FetchDescriptor<FamilyMember>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let selectedID = UserDefaults.standard.string(forKey: "lma_selected_member_id").flatMap(UUID.init(uuidString:))
        guard let defaultMember = members.first(where: { $0.id == selectedID }) ?? members.first else { return [] }
        lastTargetMemberName = defaultMember.displayName

        // 目录遍历顺序取决于随机 UUID 文件名，必须按 createdAt + seq 恢复用户在微信/相册中选择的页面顺序
        var validItems: [(metaURL: URL, item: SharedInboxItem)] = []
        for metaURL in files where metaURL.pathExtension == "json" {
            guard let metaData = try? Data(contentsOf: metaURL),
                  let item = try? JSONDecoder().decode(SharedInboxItem.self, from: metaData),
                  UUID(uuidString: item.id) != nil else {
                try? fm.removeItem(at: metaURL)
                lastDiscardedCount += 1
                continue
            }
            validItems.append((metaURL, item))
        }
        validItems.sort { lhs, rhs in
            if lhs.item.createdAt != rhs.item.createdAt { return lhs.item.createdAt < rhs.item.createdAt }
            if (lhs.item.seq ?? 0) != (rhs.item.seq ?? 0) { return (lhs.item.seq ?? 0) < (rhs.item.seq ?? 0) }
            return lhs.item.id < rhs.item.id
        }

        var imported: [MedicalDocument] = []
        for (metaURL, item) in validItems {
            let binURL = dir.appendingPathComponent("\(item.id).bin")
            guard let payload = try? Data(contentsOf: binURL) else {
                // .json 后于 .bin 写入，若有效 .json 缺少对应 .bin 说明原件已丢失，重试无意义，清理孤立元数据
                try? fm.removeItem(at: metaURL)
                lastDiscardedCount += 1
                continue
            }
            let guardState = ContextChangeGuard(context)
            do {
                let doc: MedicalDocument
                if let ingest {
                    doc = try ingest(payload, item.originalFileName, item.mimeType, defaultMember)
                } else {
                    doc = try repo.ingest(data: payload, originalFileName: item.originalFileName,
                                          mimeType: item.mimeType, member: defaultMember)
                }
                imported.append(doc)
            } catch RepositoryError.duplicateDocument {
                lastDuplicateCount += 1
            } catch {
                // Retain both files for the next foreground retry. Never acknowledge a failed write.
                guardState.undo(on: context)
                lastFailureCount += 1
                continue
            }
            // 先删 .json 再删 .bin：若中途被系统终止，最多留下无元数据的孤儿 .bin，不会误判为待重试失败
            try? fm.removeItem(at: metaURL)
            try? fm.removeItem(at: binURL)
        }
        // 清理超过 24 小时且无对应 .json 的孤儿 .bin（扩展被终止或上次清理中断的残留）
        let cutoff = Date().addingTimeInterval(-86400)
        for binURL in files where binURL.pathExtension == "bin" {
            let metaURL = binURL.deletingPathExtension().appendingPathExtension("json")
            guard !fm.fileExists(atPath: metaURL.path),
                  let attrs = try? fm.attributesOfItem(atPath: binURL.path),
                  let modified = attrs[.modificationDate] as? Date, modified < cutoff else { continue }
            try? fm.removeItem(at: binURL)
        }
        return imported
    }

    @discardableResult
    static func processPendingOnForeground(
        context: ModelContext,
        onBatch: (([MedicalDocument]) -> Void)? = nil
    ) -> Int {
        let docs = drain(inboxDirectory: defaultInboxDirectory, into: context)
        for doc in docs {
            DocumentIngestService.recognizeExisting(doc, context: context)
        }
        if !docs.isEmpty {
            onBatch?(docs)
        }
        return docs.count
    }
}

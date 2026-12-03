import Foundation
import SwiftData

struct SharedInboxItem: Codable, Sendable {
    var id: String
    var originalFileName: String
    var mimeType: String
    var createdAt: String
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
    static var lastFailureCount: Int = 0

    @discardableResult
    static func drain(inboxDirectory: URL?, into context: ModelContext,
                      ingest: ((Data, String, String, FamilyMember) throws -> MedicalDocument)? = nil) -> [MedicalDocument] {
        lastTargetMemberName = nil
        lastDuplicateCount = 0
        lastFailureCount = 0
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

        var imported: [MedicalDocument] = []
        for metaURL in files where metaURL.pathExtension == "json" {
            guard let metaData = try? Data(contentsOf: metaURL),
                  let item = try? JSONDecoder().decode(SharedInboxItem.self, from: metaData),
                  UUID(uuidString: item.id) != nil else { lastFailureCount += 1; continue }
            let binURL = dir.appendingPathComponent("\(item.id).bin")
            guard let payload = try? Data(contentsOf: binURL) else { lastFailureCount += 1; continue }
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
                context.rollback()
                lastFailureCount += 1
                continue
            }
            try? fm.removeItem(at: binURL)
            try? fm.removeItem(at: metaURL)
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

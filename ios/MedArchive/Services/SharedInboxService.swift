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
    static let appGroupID = "group.com.cdcloud.localmedicalarchive"

    static var defaultInboxDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }

    static var lastTargetMemberName: String?

    @discardableResult
    static func drain(inboxDirectory: URL?, into context: ModelContext) -> [MedicalDocument] {
        lastTargetMemberName = nil
        guard let dir = inboxDirectory else { return [] }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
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
                  let item = try? JSONDecoder().decode(SharedInboxItem.self, from: metaData) else { continue }
            let binURL = dir.appendingPathComponent("\(item.id).bin")
            guard let payload = try? Data(contentsOf: binURL) else { continue }
            if let doc = try? repo.ingest(
                data: payload, originalFileName: item.originalFileName,
                mimeType: item.mimeType, member: defaultMember
            ) {
                imported.append(doc)
            }
            try? fm.removeItem(at: binURL)
            try? fm.removeItem(at: metaURL)
        }
        return imported
    }

    @discardableResult
    static func processPendingOnForeground(context: ModelContext) -> Int {
        let docs = drain(inboxDirectory: defaultInboxDirectory, into: context)
        let repo = ArchiveRepository(context: context)
        for doc in docs {
            guard let payload = DocumentStore().data(for: doc.storedFileName) else { continue }
            let mime = doc.mimeType
            let service = OCRService()
            let parser = MedicalTextParser()
            Task {
                let result = await Task.detached { () -> (String, String, [ParsedCandidate]) in
                    if let (text, engine) = try? await service.recognize(data: payload, mimeType: mime) {
                        return (text, engine, parser.parse(text: text))
                    }
                    return ("", "failed", [])
                }.value
                await MainActor.run {
                    doc.ocrText = result.0
                    doc.ocrEngine = result.1
                    doc.isReady = true
                    repo.saveCandidates(result.2, on: doc)
                }
            }
        }
        return docs.count
    }
}

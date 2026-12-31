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
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestSeedSharedInbox") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("UITestSharedInbox", isDirectory: true)
        }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }

    static var lastTargetMemberID: UUID?
    static var lastTargetMemberName: String?
    static var lastDuplicateCount: Int = 0
    /// 入库失败且原件仍保留在投递箱、可重试的数量
    static var lastFailureCount: Int = 0
    /// 元数据损坏或原件缺失、已直接清理且无法重试的数量
    static var lastDiscardedCount: Int = 0
    /// 本次投递箱中因上下重叠被自动拼为长报告的截图总张数
    static var lastStitchedScreenshotCount: Int = 0
    static var lastSavedStitchedScreenshotCount: Int = 0
    static var lastDuplicates: [DuplicateDocumentInfo] = []
    static var lastFailures: [ImportFailureInfo] = []
    static var lastHasActivity: Bool = false

    static func currentOutcome(savedIDs: [UUID]) -> ImportOutcomeSummary {
        ImportOutcomeSummary(
            savedDocumentIDs: savedIDs,
            stitchedSourceCount: lastStitchedScreenshotCount,
            savedStitchedSourceCount: lastSavedStitchedScreenshotCount,
            duplicates: lastDuplicates,
            failures: lastFailures,
            retrySource: nil,
            retryHint: lastFailureCount > 0 ? "未入库的原件仍保留在投递箱，稍后回到 App 会自动重试" : nil
        )
    }

    static func currentBatch(savedDocs: [MedicalDocument], fallbackMember: FamilyMember?) -> PendingImportBatch {
        let owner = savedDocs.first?.member ?? fallbackMember
        return PendingImportBatch(
            memberID: owner?.id ?? lastTargetMemberID,
            memberName: owner?.displayName ?? lastTargetMemberName ?? "当前成员",
            documentIDs: savedDocs.map(\.id),
            outcome: currentOutcome(savedIDs: savedDocs.map(\.id))
        )
    }

    private struct PendingFile {
        let metaURL: URL
        let binURL: URL
        let item: SharedInboxItem
    }

    /// 清理中断/写元数据失败遗留的孤儿 `.bin`（无对应 `.json`）。带 5 分钟修改时间宽限期，保护扩展正在写入尚未落 `.json` 的新文件；
    /// 有配对 `.json` 的待重试原件一律不动，也不计入面向用户的丢弃计数。
    static func cleanupStaleOrphanBins(files: [URL], in dir: URL, fileManager fm: FileManager = .default, now: Date = Date()) {
        let metaPaths = Set(files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
        let cutoff = now.addingTimeInterval(-300)
        for binURL in files where binURL.pathExtension == "bin" {
            let stem = binURL.deletingPathExtension().lastPathComponent
            guard !metaPaths.contains(stem) else { continue }
            guard fm.fileExists(atPath: dir.appendingPathComponent(stem).appendingPathExtension("json").path) == false else { continue }
            let attrs = try? fm.attributesOfItem(atPath: binURL.path)
            let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast
            guard mtime < cutoff else { continue }
            try? fm.removeItem(at: binURL)
        }
    }

    @discardableResult
    static func drain(inboxDirectory: URL?, into context: ModelContext,
                      ingest: ((Data, String, String, FamilyMember) throws -> MedicalDocument)? = nil) -> [MedicalDocument] {
        lastTargetMemberID = nil
        lastTargetMemberName = nil
        lastDuplicateCount = 0
        lastFailureCount = 0
        lastDiscardedCount = 0
        lastStitchedScreenshotCount = 0
        lastSavedStitchedScreenshotCount = 0
        lastDuplicates = []
        lastFailures = []
        lastHasActivity = false
        guard let dir = inboxDirectory else { return [] }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        cleanupStaleOrphanBins(files: files, in: dir, fileManager: fm)
        let repo = ArchiveRepository(context: context)
        let members = (try? context.fetch(FetchDescriptor<FamilyMember>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let realMembers = members.filter { !ArchiveRepository.isDemoMember($0) }
        let selectedID = UserDefaults.standard.string(forKey: "lma_selected_member_id").flatMap(UUID.init(uuidString:))
        // 没有正式成员时绝不把真实分享文件导入演示档，原件完整保留在投递箱，待用户建档后再接收
        guard let defaultMember = realMembers.first(where: { $0.id == selectedID }) ?? realMembers.first else { return [] }
        lastTargetMemberID = defaultMember.id
        lastTargetMemberName = defaultMember.displayName

        // 目录遍历顺序取决于随机 UUID 文件名，必须按 createdAt + seq 恢复用户在微信/相册中选择的页面顺序
        var validItems: [(metaURL: URL, item: SharedInboxItem)] = []
        for metaURL in files where metaURL.pathExtension == "json" {
            guard let metaData = try? Data(contentsOf: metaURL),
                  let item = try? JSONDecoder().decode(SharedInboxItem.self, from: metaData),
                  UUID(uuidString: item.id) != nil else {
                try? fm.removeItem(at: metaURL)
                lastDiscardedCount += 1
                lastFailures.append(.init(itemLabel: "分享缓存", reason: "缓存不完整已清理，请从原 App 重新分享"))
                continue
            }
            validItems.append((metaURL, item))
        }
        validItems.sort { lhs, rhs in
            let lDate = parseCreatedAt(lhs.item.createdAt) ?? .distantPast
            let rDate = parseCreatedAt(rhs.item.createdAt) ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            if (lhs.item.seq ?? 0) != (rhs.item.seq ?? 0) { return (lhs.item.seq ?? 0) < (rhs.item.seq ?? 0) }
            return lhs.item.id < rhs.item.id
        }

        var pending: [PendingFile] = []
        for (metaURL, item) in validItems {
            let binURL = dir.appendingPathComponent("\(item.id).bin")
            guard fm.fileExists(atPath: binURL.path) else {
                // .json 后于 .bin 写入，若有效 .json 缺少对应 .bin 说明原件已丢失，重试无意义，清理孤立元数据
                try? fm.removeItem(at: metaURL)
                lastDiscardedCount += 1
                lastFailures.append(.init(itemLabel: item.originalFileName, reason: "原件缓存缺失，请从原 App 重新分享"))
                continue
            }
            pending.append(PendingFile(metaURL: metaURL, binURL: binURL, item: item))
        }

        var imported: [MedicalDocument] = []
        func removePair(_ file: PendingFile) {
            // 先删 .json 再删 .bin：若中途被系统终止，最多留下无元数据的孤儿 .bin，不会误判为待重试失败
            try? fm.removeItem(at: file.metaURL)
            try? fm.removeItem(at: file.binURL)
        }
        func recordDuplicate(payload: Data, fileName: String) {
            lastDuplicateCount += 1
            let info: DuplicateDocumentInfo
            if let existing = repo.findDocumentBySHA256(repo.store.sha256(of: payload)) {
                info = .init(existing: existing, targetMemberID: defaultMember.id, fileName: fileName)
            } else {
                info = .init(
                    documentID: UUID(), fileName: fileName,
                    ownerID: defaultMember.id, ownerName: defaultMember.displayName, targetMemberID: defaultMember.id
                )
            }
            if !lastDuplicates.contains(where: { $0.documentID == info.documentID }) {
                lastDuplicates.append(info)
            }
        }
        func ingestSingle(_ file: PendingFile) {
            guard let payload = try? Data(contentsOf: file.binURL) else {
                removePair(file)
                lastDiscardedCount += 1
                lastFailures.append(.init(itemLabel: file.item.originalFileName, reason: "文件读取失败，请从原 App 重新分享"))
                return
            }
            let guardState = ContextChangeGuard(context)
            do {
                let doc: MedicalDocument
                if let ingest {
                    doc = try ingest(payload, file.item.originalFileName, file.item.mimeType, defaultMember)
                } else {
                    doc = try repo.ingest(data: payload, originalFileName: file.item.originalFileName,
                                          mimeType: file.item.mimeType, member: defaultMember)
                }
                imported.append(doc)
            } catch RepositoryError.duplicateDocument {
                recordDuplicate(payload: payload, fileName: file.item.originalFileName)
            } catch {
                guardState.undo(on: context)
                lastFailureCount += 1
                lastFailures.append(.init(itemLabel: file.item.originalFileName, reason: "未能入库，原件仍保留在投递箱，可重试"))
                return
            }
            removePair(file)
        }

        var idx = 0
        while idx < pending.count {
            // 微信/相册连续分享的上下重叠截图：与 App 内选图一致，自动拼为长报告后再入库
            if ingest == nil, pending[idx].item.mimeType.hasPrefix("image/") {
                var runEnd = idx + 1
                while runEnd < pending.count, pending[runEnd].item.mimeType.hasPrefix("image/") {
                    runEnd += 1
                }
                if runEnd - idx >= 2 {
                    let run = Array(pending[idx..<runEnd])
                    let payloads = run.compactMap { try? Data(contentsOf: $0.binURL) }
                    if payloads.count == run.count {
                        let stitched = autoreleasepool {
                            ScreenshotStitcher.stitchSequentialImages(payloads)
                        }
                        if stitched.didStitch {
                            let guardState = ContextChangeGuard(context)
                            var createdDocs: [MedicalDocument] = []
                            var duplicateInStitch = false
                            var writeFailed = false
                            for (k, data) in stitched.images.enumerated() {
                                let name = stitched.images.count == 1 ? "拼接长报告.jpg" : "拼接长报告-\(k + 1).jpg"
                                do {
                                    let doc = try repo.ingest(data: data, originalFileName: name, mimeType: "image/jpeg", member: defaultMember)
                                    createdDocs.append(doc)
                                } catch RepositoryError.duplicateDocument {
                                    duplicateInStitch = true
                                    recordDuplicate(payload: data, fileName: name)
                                } catch {
                                    writeFailed = true
                                    break
                                }
                            }
                            if writeFailed {
                                guardState.undo(on: context)
                                lastFailureCount += 1
                                lastFailures.append(.init(itemLabel: "拼接长报告", reason: "保存失败，原件仍保留在投递箱，可重试"))
                            } else {
                                imported.append(contentsOf: createdDocs)
                                lastStitchedScreenshotCount += stitched.mergedScreenshotCount
                                if !duplicateInStitch {
                                    lastSavedStitchedScreenshotCount += stitched.mergedScreenshotCount
                                }
                                for f in run { removePair(f) }
                            }
                            idx = runEnd
                            continue
                        }
                    }
                }
                for k in idx..<runEnd { ingestSingle(pending[k]) }
                idx = runEnd
            } else {
                ingestSingle(pending[idx])
                idx += 1
            }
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
        lastHasActivity = !imported.isEmpty || lastDuplicateCount > 0 || lastFailureCount > 0 || lastDiscardedCount > 0
        return imported
    }

    nonisolated static func parseCreatedAt(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        return ISO8601DateFormatter().date(from: raw)
    }

    static func pendingItemCount(in inboxDirectory: URL? = defaultInboxDirectory) -> Int {
        guard let dir = inboxDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return 0 }
        return files.filter { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(SharedInboxItem.self, from: data) else { return false }
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(item.id).bin").path)
        }.count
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
        if lastHasActivity {
            onBatch?(docs)
        }
        return docs.count
    }
}

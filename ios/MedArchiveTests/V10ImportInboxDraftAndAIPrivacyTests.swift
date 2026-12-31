import Foundation
import SwiftData
import Testing
@testable import MedArchive

private enum V10InboxInjectedError: Error {
    case transientWrite
}

@MainActor
@Suite(.serialized)
struct V10ImportInboxDraftAndAIPrivacyTests {
    private func repoSource(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(rel)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func writeInboxPair(
        dir: URL, id: String = UUID().uuidString, data: Data,
        name: String, mime: String = "application/pdf", createdAt: String, seq: Int
    ) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta: [String: Any] = [
            "id": id, "originalFileName": name, "mimeType": mime,
            "createdAt": createdAt, "seq": seq,
        ]
        let binURL = dir.appendingPathComponent("\(id).bin")
        let metaURL = dir.appendingPathComponent("\(id).json")
        try data.write(to: binURL, options: [.atomic, .completeFileProtection])
        try JSONSerialization.data(withJSONObject: meta).write(to: metaURL, options: [.atomic, .completeFileProtection])
    }

    private func withSelectedMember<T>(_ id: UUID, _ body: () throws -> T) rethrows -> T {
        let key = "lma_selected_member_id"
        let old = UserDefaults.standard.string(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return try body()
    }

    @Test func t04MixedInbox6ItemsReconcilesFourBucketsAndRetryFixedAddsFourthOnly() throws {
        let root = try M20Fixtures.makeTempRoot("t04")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let jia = FamilyMember(displayName: "甲")
        let yi = FamilyMember(displayName: "乙")
        context.insert(jia)
        context.insert(yi)

        let oldJiaData = try M20Fixtures.pdfData(11)
        let oldJia = try repo.ingest(data: oldJiaData, originalFileName: "甲旧件.pdf", mimeType: "application/pdf", member: jia)
        let crossData = try M20Fixtures.pdfData(12)
        let crossYi = try repo.ingest(data: crossData, originalFileName: "乙已有同内容.pdf", mimeType: "application/pdf", member: yi)
        try context.save()

        // 6 个独立输入文件（关闭自动拼接干扰）：3 新 + 1 本人旧件同内容 + 1 他成员同内容 + 1 损坏 PDF
        let filesDir = root.appendingPathComponent("InputFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        func writeFile(_ name: String, _ data: Data) throws -> URL {
            let u = filesDir.appendingPathComponent(name)
            try data.write(to: u, options: .atomic)
            return u
        }
        let f1 = try writeFile("新件1.pdf", try M20Fixtures.pdfData(1))
        let f2 = try writeFile("新件2.pdf", try M20Fixtures.pdfData(2))
        let f3 = try writeFile("新件3.pdf", try M20Fixtures.pdfData(3))
        let f4 = try writeFile("同成员旧件.pdf", oldJiaData)
        let f5 = try writeFile("他成员同内容.pdf", crossData)
        let f6 = try writeFile("损坏件.pdf", Data("NOT-A-PDF-corrupt-file".utf8))
        let urls = [f1, f2, f3, f4, f5, f6]

        // 与 CaptureAndReviewModifier.handleImportedFiles 完全一致的边界准备 + importAndRecognize 结果分桶流程
        func runImport(_ inputURLs: [URL]) -> ImportOutcomeSummary {
            var outcome = ImportOutcomeSummary(retrySource: .files)
            for url in inputURLs {
                let output = CaptureAndReviewModifier.prepareSingleImportOutput(url: url)
                guard let data = output.data else {
                    outcome.failures.append(.init(itemLabel: output.name, reason: output.errorReason ?? "无法读取文件"))
                    continue
                }
                DocumentIngestService.importAndRecognize(
                    data: data, name: output.name, mime: output.mime,
                    member: jia, memberID: jia.id, store: store, context: context,
                    startRecognition: false,
                    onIngested: { doc in outcome.savedDocumentIDs.append(doc.id) },
                    onDuplicate: { existing in
                        outcome.recordDuplicate(.init(existing: existing, targetMemberID: jia.id, fileName: output.name))
                    },
                    onReady: { _ in },
                    onError: { reason in
                        outcome.failures.append(.init(itemLabel: output.name, reason: reason))
                    }
                )
            }
            return outcome
        }

        let first = runImport(urls)
        #expect(first.savedDocumentIDs.count == 3, "应 3 新存，实际 \(first.savedDocumentIDs.count)")
        #expect(first.sameMemberDuplicates.count == 1, "应 1 本成员重复")
        #expect(first.crossMemberDuplicates.count == 1, "应 1 跨成员冲突")
        #expect(first.failures.count == 1, "应 1 失败，实际 \(first.failures)")
        #expect(first.sameMemberDuplicates.first?.documentID == oldJia.id)
        #expect(first.crossMemberDuplicates.first?.documentID == crossYi.id)
        #expect(first.failures.first?.itemLabel == "损坏件.pdf")
        #expect(first.headline(memberName: "甲").contains("已保存 3 份") && first.headline(memberName: "甲").contains("另 1 份未保存"))
        // 沙盒源副本在失败时保留：外部源文件一个都没被删
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        // 只修复重试坏件：用户在原位修复 corrupt.pdf 内容后只重选该件重试
        try M20Fixtures.pdfData(7).write(to: f6, options: .atomic)
        let second = runImport([f6])
        #expect(second.savedDocumentIDs.count == 1 && second.failures.isEmpty)
        #expect(first.savedDocumentIDs.count + second.savedDocumentIDs.count == 4, "累计新增应为 4 份")
        let jiaDocs = try context.fetch(FetchDescriptor<MedicalDocument>()).filter { $0.member?.id == jia.id }
        #expect(jiaDocs.count == 5, "甲 = 原旧件 1 + 累计新增 4 = 5，实际 \(jiaDocs.count)")
        let crossYiID = crossYi.id
        let crossYiAfter = try #require(context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == crossYiID })).first)
        #expect(crossYiAfter.member?.id == yi.id, "跨成员已有件归属不能被改动")
    }

    @Test func t03SameSecondBatchesKeepOrderTransientFailureRetriedAloneAndNoRealMemberKeepsSource() throws {
        let root = try M20Fixtures.makeTempRoot("t03")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let inbox = root.appendingPathComponent("SharedInbox", isDirectory: true)

        // 未选正式成员（空库）：全部仅暂存不导入
        try writeInboxPair(dir: inbox, data: try M20Fixtures.pdfData(1), name: "batch1-p1.pdf", createdAt: "2026-12-31T10:00:00.000Z", seq: 0)
        try writeInboxPair(dir: inbox, data: try M20Fixtures.pdfData(2), name: "batch1-p2.pdf", createdAt: "2026-12-31T10:00:00.001Z", seq: 1)
        let drainedEmpty = SharedInboxService.drain(inboxDirectory: inbox, into: context)
        #expect(drainedEmpty.isEmpty)
        #expect(SharedInboxService.pendingItemCount(in: inbox) == 2, "无正式成员时 2 份源原件完整保留在投递箱")

        // 只有演示成员也绝不导入演示档
        let demo = FamilyMember(displayName: "演示")
        demo.isDemo = true
        demo.notes = "虚构演示数据"
        context.insert(demo)
        try context.save()
        _ = SharedInboxService.drain(inboxDirectory: inbox, into: context)
        #expect(SharedInboxService.pendingItemCount(in: inbox) == 2)
        #expect(try context.fetchCount(FetchDescriptor<MedicalDocument>()) == 0)

        // 补一个真实成员，第二批同秒内紧接着到达，乱序落盘但按时间戳+seq恢复顺序
        let jia = FamilyMember(displayName: "甲")
        context.insert(jia)
        try context.save()
        try writeInboxPair(dir: inbox, data: try M20Fixtures.pdfData(3), name: "batch2-p1.pdf", createdAt: "2026-12-31T10:00:00.002Z", seq: 0)
        try writeInboxPair(dir: inbox, data: try M20Fixtures.pdfData(4), name: "batch2-p2.pdf", createdAt: "2026-12-31T10:00:00.003Z", seq: 1)

        // 给第一份加一层注入瞬时写失败（仅首次）：重试只跑失败源、成功件不重复
        let failingName = "batch1-p2.pdf"
        var failedOnce = false
        let repo = ArchiveRepository(context: context, store: store)
        var ingestCalls: [String] = []
        let firstBatchDrained = withSelectedMember(jia.id) {
            SharedInboxService.drain(inboxDirectory: inbox, into: context) { data, name, mime, member in
                ingestCalls.append(name)
                if name == failingName && !failedOnce {
                    failedOnce = true
                    throw V10InboxInjectedError.transientWrite
                }
                return try repo.ingest(data: data, originalFileName: name, mimeType: mime, member: member)
            }
        }
        #expect(firstBatchDrained.map(\.originalFileName) == ["batch1-p1.pdf", "batch2-p1.pdf", "batch2-p2.pdf"], "按批次先后顺序入库，跳过暂留待重试项，实际 \(firstBatchDrained.map(\.originalFileName))")
        #expect(SharedInboxService.lastFailureCount == 1)
        #expect(SharedInboxService.pendingItemCount(in: inbox) == 1, "只有失败源仍留在投递箱")

        ingestCalls = []
        let retried = withSelectedMember(jia.id) {
            SharedInboxService.drain(inboxDirectory: inbox, into: context) { data, name, mime, member in
                ingestCalls.append(name)
                return try repo.ingest(data: data, originalFileName: name, mimeType: mime, member: member)
            }
        }
        #expect(retried.map(\.originalFileName) == [failingName])
        #expect(ingestCalls == [failingName], "重试绝不重复调用已成功件")
        #expect(SharedInboxService.pendingItemCount(in: inbox) == 0)
        #expect(SharedInboxService.lastFailureCount == 0)
        let allNames = firstBatchDrained.map(\.originalFileName) + retried.map(\.originalFileName)
        #expect(Set(allNames).count == 4, "首轮批次顺序不乱 + 失败源单独重试后共 4 份互不重复")

        #expect(SharedInboxService.parseCreatedAt("2026-12-31T10:00:00.123Z") != nil)
        #expect(SharedInboxService.parseCreatedAt("2026-12-31T10:00:00Z") != nil)
    }

    @Test func t07TargetDeletedTransferredMemberSwitchedOrDeletedNeverCrossesToYi() throws {
        let root = try M20Fixtures.makeTempRoot("t07")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let jia = FamilyMember(displayName: "甲")
        let yi = FamilyMember(displayName: "乙")
        context.insert(jia)
        context.insert(yi)
        let eJia = Encounter(member: jia, encounterDate: ArchiveRepository.parseISODate("2026-03-18"), hospital: "甲医院", kind: .outpatient)
        let eYi = Encounter(member: yi, encounterDate: ArchiveRepository.parseISODate("2026-03-18"), hospital: "乙医院", kind: .outpatient)
        context.insert(eJia)
        context.insert(eYi)
        try context.save()

        let pdf = try M20Fixtures.pdfData(1)

        // A. 目标 E1 转给乙：文件落到甲待整理，绝不挂到已转乙的原就诊
        let eMoved = Encounter(member: jia, encounterDate: ArchiveRepository.parseISODate("2026-03-20"), hospital: "待转移医院", kind: .outpatient)
        context.insert(eMoved)
        try context.save()
        eMoved.member = yi
        try context.save()
        var ingestedA: MedicalDocument?
        var noticeA: String?
        DocumentIngestService.importAndRecognize(
            data: pdf, name: "A.pdf", mime: "application/pdf", member: jia, memberID: jia.id,
            encounterID: eMoved.id, store: store, context: context, startRecognition: false,
            onIngested: { ingestedA = $0 }, onNotice: { noticeA = $0 }, onReady: { _ in }, onError: { Issue.record("A 不应入库失败：\($0)") }
        )
        #expect(ingestedA?.member?.id == jia.id)
        #expect(ingestedA?.encounter == nil, "目标归属乙后新文件只能留在甲待整理，不得进入乙的就诊")
        #expect(noticeA != nil)

        // B. 目标就诊在落库前被删除：退回甲待整理
        let eDeleted = Encounter(member: jia, encounterDate: ArchiveRepository.parseISODate("2026-03-21"), hospital: "将被删医院", kind: .outpatient)
        context.insert(eDeleted)
        try context.save()
        let eDeletedID = eDeleted.id
        context.delete(eDeleted)
        try context.save()
        var ingestedB: MedicalDocument?
        var noticeB: String?
        DocumentIngestService.importAndRecognize(
            data: try M20Fixtures.pdfData(2), name: "B.pdf", mime: "application/pdf", member: jia, memberID: jia.id,
            encounterID: eDeletedID, store: store, context: context, startRecognition: false,
            onIngested: { ingestedB = $0 }, onNotice: { noticeB = $0 }, onReady: { _ in }, onError: { Issue.record("B 不应入库失败：\($0)") }
        )
        #expect(ingestedB?.member?.id == jia.id)
        #expect(ingestedB?.encounter == nil)
        #expect(noticeB?.contains("待整理") == true)

        // C. 模拟已选定甲的文件被请求挂到乙就诊：仓储层拒绝跨成员/跨目标
        if let docA = ingestedA {
            #expect(throws: RepositoryError.self) {
                _ = try repo.attachDocuments(documentIDs: [docA.id], memberID: yi.id, toEncounterID: eYi.id)
            }
            #expect(throws: RepositoryError.self) {
                _ = try repo.attachDocuments(documentIDs: [docA.id], memberID: jia.id, toEncounterID: eYi.id)
            }
            #expect(docA.member?.id == jia.id && docA.encounter == nil)
        }

        // D. 甲成员已删除：阻止写入并保留磁盘可恢复源文件
        let srcPDFURL = root.appendingPathComponent("external-source.pdf")
        try pdf.write(to: srcPDFURL)
        let jiaID = jia.id
        context.delete(jia)
        try context.save()
        var errorD: String?
        var ingestedD = false
        DocumentIngestService.importAndRecognize(
            data: pdf, name: "D.pdf", mime: "application/pdf", member: jia, memberID: jiaID,
            store: store, context: context, startRecognition: false,
            onIngested: { _ in ingestedD = true }, onReady: { _ in }, onError: { errorD = $0 }
        )
        #expect(!ingestedD && errorD != nil)
        #expect(FileManager.default.fileExists(atPath: srcPDFURL.path), "甲已删除时源 PDF 文件仍保留在磁盘可恢复源")
        let remainingDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(remainingDocs.allSatisfy { $0.member?.id != jiaID })
    }

    @Test func i04CommitTitlesAtomicFailureRollsBackAllAndDoneGuardsCommit() throws {
        let root = try M20Fixtures.makeTempRoot("title")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let world = try M20Fixtures.populateM20(container: container, store: store, withBackground40: false, withPreLinkedInEye: false)
        let d1 = world.m20Docs[0]
        let d2 = world.m20Docs[1]
        let orig1 = d1.title
        let orig2 = d2.title

        Persistence.beforeSaveHookForTesting = { ctx in if ctx === context { throw V10InboxInjectedError.transientWrite } }
        defer { Persistence.beforeSaveHookForTesting = nil }
        #expect(throws: V10InboxInjectedError.self) {
            try Persistence.transaction(context) {
                try SavedFilesConfirmationSheet.commitTitles([(d1, "改名一"), (d2, "改名二")], context: context)
            }
        }
        Persistence.beforeSaveHookForTesting = nil
        #expect(d1.title == orig1 && d2.title == orig2, "任一失败整批回滚不留半截改名")
        #expect(!context.hasChanges)

        try Persistence.transaction(context) {
            try SavedFilesConfirmationSheet.commitTitles([(d1, "改名一"), (d2, "改名二")], context: context)
        }
        #expect(d1.title == "改名一" && d2.title == "改名二")

        let browserSrc = try repoSource("MedArchive/Views/Documents/DocumentBrowserViews.swift")
        #expect(browserSrc.contains("private func handleDoneWithCommit() {\n        guard commitTitleDrafts() else { return }\n        onDone()"))
    }

    @Test func i02ExternalAIFrozenAcrossLegacyDefaultsServiceBoundaryRoutesAndBridge() async throws {
        #expect(!LaunchCapabilities.externalAIEnabled)
        #expect(!LaunchCapabilities.cloudSyncEnabled && !LaunchCapabilities.familyCollaborationEnabled)
        #expect(!LaunchCapabilities.membershipEnabled && !LaunchCapabilities.adsEnabled)
        #expect(!AppConfig.externalAIEnabled)

        let s = AISettingsStore.shared
        let oldEnabled = s.enabled
        let oldAllow = s.allowRemote
        let oldAuto = s.autoExtractOnScan
        defer {
            s.enabled = oldEnabled
            s.allowRemote = oldAllow
            s.autoExtractOnScan = oldAuto
        }
        s.enabled = true
        s.allowRemote = true
        s.autoExtractOnScan = true
        #expect(!s.isAPIReady, "旧配置开启过 AI 升级后 isAPIReady 仍必须为 false")

        let defaultService = AIService()
        #expect(!defaultService.externalAIAllowed)
        await #expect(throws: AIConfigError.launchCapabilityDisabled) {
            _ = try await defaultService.extractDocument(ocrText: "虚构血常规 血糖 5.6")
        }
        await #expect(throws: AIConfigError.launchCapabilityDisabled) {
            _ = try await defaultService.organizeEncounter(ocrText: "虚构病历 门诊")
        }
        await #expect(throws: AIConfigError.launchCapabilityDisabled) {
            _ = try await defaultService.testConnection(baseURL: "http://127.0.0.1:9/v1", model: "m", apiKey: "", allowRemote: false)
        }

        // 对照组：显式注入允许后能进入真实网络层（打到本机关闭端口报 URLError，而不是能力关闭错误）
        let allowedService = AIService(externalAIAllowed: true)
        do {
            _ = try await allowedService.testConnection(baseURL: "http://127.0.0.1:9/v1", model: "m", apiKey: "", allowRemote: false)
            Issue.record("本机 9 号关闭端口不应测试连接成功")
        } catch let e as AIConfigError {
            Issue.record("显式允许后不应再抛能力关闭/配置错误，实际 \(e)")
        } catch {
            #expect(error is URLError, "预期连接本机关闭端口得到 URLError，实际 \(error)")
        }

        #expect(!ExternalAIBridgeService.isAvailable)
        #expect(ExternalAIBridgeService.installedApps().isEmpty)
        ExternalAIBridgeService.open(.init(id: "kimi", name: "Kimi", scheme: "kimi://"))

        // 本地规则候选合并不受影响（离线纯函数）
        let rule = [ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-03-18")]
        #expect(AIService.mergeCandidates(rule: rule, ai: []).count == 1)

        // 深链与路由层：任何 lmaarchive:// 都只去收件箱/待整理，没有 AI 路由
        for raw in ["lmaarchive://ai-settings", "lmaarchive://ai-organize", "lmaarchive://external-ai", "lmaarchive://shared-inbox"] {
            #expect(OpenURLRouting.target(for: URL(string: raw)!) == .inboxReview)
        }
        let rootSwift = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MedArchive")
        let rootSrc = try String(contentsOf: rootSwift.appendingPathComponent("Views/RootTabView.swift"), encoding: .utf8)
        #expect(rootSrc.contains("[.aiOrganize, .aiSettings, .externalAIHandoffGuide]"))
        #expect(rootSrc.contains("if LaunchCapabilities.externalAIEnabled"))
        let settingsSrc = try String(contentsOf: rootSwift.appendingPathComponent("Views/Settings/SettingsView.swift"), encoding: .utf8)
        #expect(settingsSrc.contains("if LaunchCapabilities.externalAIEnabled"))
        let vmSrc = try String(contentsOf: rootSwift.appendingPathComponent("Views/Review/DocumentReviewViewModel.swift"), encoding: .utf8)
        #expect(vmSrc.contains("func maybeAutoRunAI(context: ModelContext, onToast: @escaping (String) -> Void) {\n        guard LaunchCapabilities.externalAIEnabled else { return }"))

        // Info.plist 不再声明外部 AI App 查询 scheme
        let infoURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MedArchive/Info.plist")
        let plistData = try Data(contentsOf: infoURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        let schemes = plist["LSApplicationQueriesSchemes"] as? [String] ?? []
        for forbidden in ["kimi", "chatgpt", "doubao", "deepseek"] {
            #expect(!schemes.contains(forbidden))
        }

        // 网络调用面审计：App 内只有 AIService.swift 使用 URLSession（其它网络入口不存在）
        var urlSessionFiles: [String] = []
        var printLines: [(file: String, line: String)] = []
        for fileURL in v10SwiftFiles(under: rootSwift) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            if text.contains("URLSession") { urlSessionFiles.append(fileURL.lastPathComponent) }
            for line in text.components(separatedBy: .newlines) where line.contains("print(") {
                printLines.append((fileURL.lastPathComponent, line))
            }
        }
        #expect(urlSessionFiles.sorted() == ["AIService.swift"], "URLSession 仅允许存在于 AIService.swift，实际 \(urlSessionFiles)")

        let shareDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MedArchiveShare")
        for fileURL in v10SwiftFiles(under: shareDir) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            for line in text.components(separatedBy: .newlines) where line.contains("print(") {
                printLines.append((fileURL.lastPathComponent, line))
            }
        }
        let forbiddenLogTokens = ["displayName", "ocrText", "password", "apiKey", "originalFileName", ".path", "\\(error", "title", "hospital", "diagnosis", "content"]
        for item in printLines {
            for token in forbiddenLogTokens {
                #expect(!item.line.contains(token), "日志行疑似泄露敏感字段 \(token)：\(item.file): \(item.line)")
            }
        }
    }

    @Test func i09BackupTimestampTrackerOnlyAdvancesOnVerifiedShareCompletion() {
        #expect(BackupExportShareTracker.updatedTimestamp(previous: 0, completed: false, error: nil) == 0)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: 0, completed: true, error: NSError(domain: "x", code: 1)) == 0)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: 123, completed: false, error: nil) == 123)
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: 0, completed: true, error: nil, now: now) == now.timeIntervalSince1970)
    }
}


private func v10SwiftFiles(under dir: URL) -> [URL] {
    let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
    return (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
}

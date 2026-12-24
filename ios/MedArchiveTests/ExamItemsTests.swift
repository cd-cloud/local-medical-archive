import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct ExamItemsTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempStore() -> (DocumentStore, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-exam-store-\(UUID().uuidString)", isDirectory: true)
        return (DocumentStore(originalsDirectory: dir), { try? FileManager.default.removeItem(at: dir) })
    }

    @Test func examItemsPersistSearchAndMergeCarryAndSuggestionsWork() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let day = ArchiveRepository.parseISODate("2026-12-24")
        let e1 = Encounter(member: mom, encounterDate: day, hospital: "市第一医院", kind: .exam,
                           diagnosisText: "浅表性胃炎", examItemsText: "胃镜、碳13呼气")
        let e2 = Encounter(member: mom, encounterDate: day, hospital: "市第一医院", kind: .exam,
                           diagnosisText: nil, examItemsText: "腹部B超")
        ctx.insert(e1); ctx.insert(e2)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Encounter>()).sorted { $0.hospital ?? "" < $1.hospital ?? "" }
        #expect(fetched.count == 2)
        let snap = GlobalSearchSnapshot(
            encounters: fetched.map {
                .init(id: $0.id, hospital: $0.hospital, department: $0.department,
                      diagnosisText: $0.diagnosisText, summaryText: $0.summaryText,
                      examItemsText: $0.examItemsText)
            }
        )
        #expect(GlobalSearchEngine.search(snap, query: "胃镜").encounterIDs == [e1.id])
        #expect(GlobalSearchEngine.search(snap, query: "胃镜 胃炎").encounterIDs == [e1.id])
        #expect(GlobalSearchEngine.search(snap, query: "B超").encounterIDs == [e2.id])
        #expect(GlobalSearchEngine.search(snap, query: "胃镜 B超").encounterIDs.isEmpty)

        // 合并就诊时目标未填检查项目则承接源的
        let target = Encounter(member: mom, encounterDate: day, hospital: "另一院", kind: .exam)
        ctx.insert(target)
        try ArchiveRepository(context: ctx).mergeEncounter(source: e2, into: target)
        #expect(target.examItemsText == "腹部B超")

        // .examItem 本地词库支持拼音首字母、中文与空输入常用推荐
        let svc = SmartSuggestionService.shared
        #expect(svc.suggestions(for: .examItem, query: "wj", history: [:]).contains { $0.title == "胃镜" })
        #expect(svc.suggestions(for: .examItem, query: "胃镜", history: [:]).contains { $0.title == "胃镜" })
        #expect(!svc.suggestions(for: .examItem, query: "", history: [:]).isEmpty)
        #expect(!svc.suggestions(for: .examItem, query: "ct", history: [:]).isEmpty)
    }

    @Test func encryptedBackupRoundTripKeepsExamItemsAndLegacyPackageWithoutItImportsCleanly() async throws {
        let srcC = try makeContainer()
        let srcCtx = srcC.mainContext
        let (srcStore, clean1) = makeTempStore()
        defer { clean1() }
        let repo = ArchiveRepository(context: srcCtx, store: srcStore)
        let mom = FamilyMember(displayName: "妈妈")
        srcCtx.insert(mom)
        let e1 = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-20"), hospital: "慈铭体检中心",
                           kind: .checkup, diagnosisText: "未见异常", examItemsText: "验血、心电图")
        srcCtx.insert(e1)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.pngData()!
        let d1 = try repo.ingest(data: png, originalFileName: "report.png", mimeType: "image/png", member: mom)
        d1.encounter = e1
        d1.isReady = true
        try srcCtx.save()

        let expURL = try await BackupService(context: srcCtx, store: srcStore).exportBackup(password: "pw-exam")
        defer { try? FileManager.default.removeItem(at: expURL) }
        let archiveData = try Data(contentsOf: expURL)

        let dstC = try makeContainer()
        let dstCtx = dstC.mainContext
        let (dstStore, clean2) = makeTempStore()
        defer { clean2() }
        _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-exam")
        let restored = try #require(try dstCtx.fetch(FetchDescriptor<Encounter>()).first)
        #expect(restored.examItemsText == "验血、心电图" && restored.diagnosisText == "未见异常")

        // 非破坏合并：本地已改过的检查项目不被旧备份覆盖
        restored.examItemsText = "本地后来改的项目"
        try dstCtx.save()
        _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-exam")
        #expect(restored.examItemsText == "本地后来改的项目")

        // 老包无 examItemsText 字段也能解码恢复，且为 nil
        let opened = try BackupArchiveCodec.decode(archiveData, password: "pw-exam")
        var obj = try #require(try JSONSerialization.jsonObject(with: opened.payload) as? [String: Any])
        var encs = try #require(obj["encounters"] as? [[String: Any]])
        for i in encs.indices { encs[i].removeValue(forKey: "examItemsText") }
        obj["encounters"] = encs
        let legacyJSON = try JSONSerialization.data(withJSONObject: obj)
        let legacyDecoded = try JSONDecoder().decode(PortableBackup.self, from: legacyJSON)
        var originals: [String: Data] = [:]
        let srcDocs = try srcCtx.fetch(FetchDescriptor<MedicalDocument>())
        for dto in legacyDecoded.documents {
            if let stored = srcDocs.first(where: { $0.sha256 == dto.sha256 })?.storedFileName,
               let data = srcStore.data(for: stored) {
                originals[dto.archiveFile] = data
            }
        }
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat, createdAt: ISO8601DateFormatter().string(from: Date()),
            appVersion: "test-legacy-exam", encrypted: true, documentsCount: originals.count
        )
        let legacyArchive = try BackupArchiveCodec.encode(payload: legacyJSON, originals: originals, password: "pw-exam-old", manifest: manifest)
        let legacyDstC = try makeContainer()
        let legacyDstCtx = legacyDstC.mainContext
        let (legacyStore, clean3) = makeTempStore()
        defer { clean3() }
        _ = try await BackupService(context: legacyDstCtx, store: legacyStore).importBackup(archiveData: legacyArchive, password: "pw-exam-old")
        let legacyEnc = try #require(try legacyDstCtx.fetch(FetchDescriptor<Encounter>()).first)
        #expect(legacyEnc.examItemsText == nil && legacyEnc.diagnosisText == "未见异常")
    }
}

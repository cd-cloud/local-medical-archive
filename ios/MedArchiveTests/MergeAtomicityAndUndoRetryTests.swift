import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import MedArchive

private enum MergeAtomicityProbeError: Error, LocalizedError {
    case injected(String)

    var errorDescription: String? {
        switch self {
        case .injected(let detail): detail
        }
    }
}

private final class UndoWriteHookBox {
    var callCount = 0
    var failOnCalls: Set<Int> = []

    func shouldFailNextCall() -> Bool {
        callCount += 1
        return failOnCalls.contains(callCount)
    }
}

@MainActor
struct MergeAtomicityAndUndoRetryTests {
    private static func candidateFingerprints(_ data: Data?) -> [String] {
        guard let data, let list = try? JSONDecoder().decode([ParsedCandidate].self, from: data) else { return [] }
        return list.map(\.fingerprint)
    }

    private struct DocSnapshotFields {
        let id: UUID
        let title: String
        let storedFileName: String
        let originalFileName: String
        let mimeType: String
        let sha256: String
        let ocrText: String?
        let ocrEngine: String
        let isReady: Bool
        let kindRaw: String?
        let hospital: String?
        let memberID: UUID?
        let encounterID: UUID?
        let candidatesData: Data?
        let confirmedIndices: [Int]
        let rejectedIndices: [Int]
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        return container
    }

    private func makeTempStore() throws -> (DocumentStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-atomic-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (DocumentStore(originalsDirectory: dir), dir)
    }

    private func makeImageData(_ label: String, color: UIColor, jpeg: Bool = false) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 240)).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 12, y: 12, width: 336, height: 40))
            (label as NSString).draw(
                at: CGPoint(x: 20, y: 22),
                withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: UIColor.black]
            )
        }
        if jpeg {
            return try #require(image.jpegData(compressionQuality: 0.9))
        }
        return try #require(image.pngData())
    }

    private func directoryFiles(_ store: DocumentStore) -> [String] {
        let path = store.directoryURL.path
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    private func fields(of doc: MedicalDocument) -> DocSnapshotFields {
        DocSnapshotFields(
            id: doc.id,
            title: doc.title,
            storedFileName: doc.storedFileName,
            originalFileName: doc.originalFileName,
            mimeType: doc.mimeType,
            sha256: doc.sha256,
            ocrText: doc.ocrText,
            ocrEngine: doc.ocrEngine,
            isReady: doc.isReady,
            kindRaw: doc.kindRaw,
            hospital: doc.hospital,
            memberID: doc.member?.id,
            encounterID: doc.encounter?.id,
            candidatesData: doc.candidatesData,
            confirmedIndices: Array(doc.confirmedIndices),
            rejectedIndices: Array(doc.rejectedIndices)
        )
    }

    private func expectFieldsUnchanged(_ doc: MedicalDocument, equals snapshot: DocSnapshotFields) {
        #expect(doc.id == snapshot.id)
        #expect(doc.title == snapshot.title)
        #expect(doc.storedFileName == snapshot.storedFileName)
        #expect(doc.originalFileName == snapshot.originalFileName)
        #expect(doc.mimeType == snapshot.mimeType)
        #expect(doc.sha256 == snapshot.sha256)
        #expect(doc.ocrText == snapshot.ocrText)
        #expect(doc.ocrEngine == snapshot.ocrEngine)
        #expect(doc.isReady == snapshot.isReady)
        #expect(doc.kindRaw == snapshot.kindRaw)
        #expect(doc.hospital == snapshot.hospital)
        #expect(doc.member?.id == snapshot.memberID)
        #expect(doc.encounter?.id == snapshot.encounterID)
        #expect(Self.candidateFingerprints(doc.candidatesData) == Self.candidateFingerprints(snapshot.candidatesData))
        #expect(doc.confirmedIndices == snapshot.confirmedIndices)
        #expect(doc.rejectedIndices == snapshot.rejectedIndices)
    }

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let store: DocumentStore
        let tempDir: URL
        let repo: ArchiveRepository
        let member: FamilyMember
        let encounter: Encounter
    }

    private func makeFixture(label: String) throws -> Fixture {
        let container = try makeContainer()
        let context = container.mainContext
        let (store, tempDir) = try makeTempStore()
        let repo = ArchiveRepository(context: context, store: store)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let encounter = Encounter(member: member, encounterDate: Date(timeIntervalSince1970: 1_765_000_000), hospital: "市一医院")
        context.insert(encounter)
        return Fixture(
            container: container, context: context, store: store, tempDir: tempDir,
            repo: repo, member: member, encounter: encounter
        )
    }

    @discardableResult
    private func ingestReadyDoc(
        _ fixture: Fixture,
        label: String,
        color: UIColor,
        fileName: String,
        title: String,
        candidates: [ParsedCandidate] = []
    ) throws -> MedicalDocument {
        let data = try makeImageData(label, color: color)
        let doc = try fixture.repo.ingest(data: data, originalFileName: fileName, mimeType: "image/png", member: fixture.member)
        doc.encounter = fixture.encounter
        doc.isReady = true
        doc.title = title
        doc.ocrText = "OCR-\(title)"
        doc.ocrEngine = "vision"
        if !candidates.isEmpty {
            try fixture.repo.saveCandidates(candidates, on: doc)
        }
        try fixture.context.save()
        return doc
    }

    @Test func switchingAndMergingOtherPagesRespectCurrentDraft() throws {
        let f = try makeFixture(label: "unselected-draft")
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        let a = try ingestReadyDoc(f, label: "A", color: .systemBlue, fileName: "a.png", title: "甲",
                                   candidates: [ParsedCandidate(kind: .hospital, provider: "rules", hospital: "旧医院")])
        let b = try ingestReadyDoc(f, label: "B", color: .systemGreen, fileName: "b.png", title: "乙")
        let c = try ingestReadyDoc(f, label: "C", color: .systemRed, fileName: "c.png", title: "丙")
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.currentIndex = 0
        vm.loadCandidates(context: f.context)
        vm.updateDraftTitle(String(repeating: "名", count: 61))
        let advanced = vm.goToRelativeDoc(offset: 1, context: f.context)
        #expect(!advanced && vm.currentIndex == 0)
        #expect(vm.titleDirty && vm.draftTitle.count == 61)
        vm.updateDraftTitle("复诊单")
        vm.candidates[0].hospital = "新医院"
        let ids = [b.id, c.id]
        let blocked = vm.mergeSelectedDocuments(ids: ids, context: f.context, documentStore: f.store,
                                                draftSaveHook: { _ in false }, onToast: { _ in })
        #expect(!blocked && vm.currentIndex == 0 && vm.deletedIDs.isEmpty)
        #expect(vm.titleDirty && vm.candidates.first?.hospital == "新医院")
        let merged = vm.mergeSelectedDocuments(ids: ids, context: f.context, documentStore: f.store, onToast: { _ in })
        #expect(merged && vm.currentDoc.id == b.id)
        #expect(a.title == "复诊单")
        #expect(f.repo.candidates(of: a).first?.hospital == "新医院")
    }

    @Test func expenseChecksIncludeValuesAlreadyOnTheDocument() throws {
        let f = try makeFixture(label: "expense-merge")
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        let doc = try ingestReadyDoc(f, label: "费用", color: .systemBlue, fileName: "a.png", title: "费用", candidates: [
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "100", selfPayYuan: "60"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "100", insurancePaidYuan: "60")
        ])
        try f.repo.confirmCandidate(on: doc, at: 0)
        #expect(throws: RepositoryError.self) { try f.repo.confirmCandidate(on: doc, at: 1) }
        let records = try f.context.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(records.count == 1)
        #expect(records.first?.selfPayCents == 6000 && records.first?.insurancePaidCents == nil)
        #expect(doc.confirmedIndices == [0])
    }

    @Test func mergeSelectedThirdPageMissingFileKeepsAllRecordsFieldsAndDiskUnchanged() throws {
        let fixture = try makeFixture(label: "missing-c")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store
        let repo = fixture.repo
        PersistenceErrors.shared.message = nil

        let a = try ingestReadyDoc(fixture, label: "A", color: .systemTeal, fileName: "a.png", title: "第1页", candidates: [
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.4, unit: "mmol/L")
        ])
        let b = try ingestReadyDoc(fixture, label: "B", color: .systemBlue, fileName: "b.png", title: "第2页", candidates: [
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70, unit: "umol/L")
        ])
        let c = try ingestReadyDoc(fixture, label: "C", color: .systemOrange, fileName: "c.png", title: "第3页", candidates: [
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "45.00")
        ])
        #expect(repo.confirmAll(on: a).isEmpty)
        #expect(repo.confirmAll(on: b).isEmpty)
        #expect(repo.confirmAll(on: c).isEmpty)
        let tag = ConditionTag(name: "复查随访")
        tag.documentIDs = [a.id, b.id, c.id]
        context.insert(tag)
        try context.save()

        let snapA = fields(of: a)
        let snapB = fields(of: b)
        let snapC = fields(of: c)
        let bytesA = try #require(store.data(for: a.storedFileName))
        let bytesB = try #require(store.data(for: b.storedFileName))
        let tagIDsBefore = tag.documentIDs
        let obsBefore = try context.fetch(FetchDescriptor<ObservationRecord>()).map { ($0.id, $0.document?.id) }

        store.delete(storedFileName: c.storedFileName)
        #expect(store.data(for: c.storedFileName) == nil)
        let filesBeforeMerge = directoryFiles(store)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.currentIndex = 1
        vm.loadCandidates(context: context)
        let priorPersistenceError = PersistenceErrors.shared.message
        var undoCalled = false
        var toasts: [String] = []

        let ok = vm.mergeSelectedDocuments(
            ids: [c.id, a.id, b.id],
            context: context,
            documentStore: store,
            onUndoableMerge: { _, _ in undoCalled = true },
            onToast: { toasts.append($0) }
        )

        #expect(!ok)
        #expect(!undoCalled, "失败时不应回调 onUndoableMerge")
        #expect(toasts.count == 1)
        #expect(toasts.first?.contains("合并未完成") == true)
        #expect(toasts.first?.contains("原有单据均未改动") == true)
        #expect(toasts.first?.contains("后续页未完成") == false)
        #expect(toasts.first?.contains("已将") == false)
        #expect(PersistenceErrors.shared.message == priorPersistenceError, "不得触发全局错误弹窗")

        let allDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(allDocs.count == 3)
        #expect(Set(allDocs.map(\.id)) == Set([a.id, b.id, c.id]))
        #expect(allDocs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
        expectFieldsUnchanged(a, equals: snapA)
        expectFieldsUnchanged(b, equals: snapB)
        expectFieldsUnchanged(c, equals: snapC)
        #expect(a.mimeType == "image/png" && b.mimeType == "image/png" && c.mimeType == "image/png")
        #expect(a.encounter?.id == fixture.encounter.id && b.encounter?.id == fixture.encounter.id && c.encounter?.id == fixture.encounter.id)
        #expect(store.data(for: a.storedFileName) == bytesA)
        #expect(store.data(for: b.storedFileName) == bytesB)
        #expect(store.data(for: c.storedFileName) == nil)
        #expect(directoryFiles(store) == filesBeforeMerge, "Originals 目录不得残留任何新合并 PDF")

        let obsAfter = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obsAfter.count == obsBefore.count)
        for (oid, did) in obsBefore {
            #expect(obsAfter.first(where: { $0.id == oid })?.document?.id == did)
        }
        #expect(tag.documentIDs == tagIDsBefore)
        #expect(!context.hasChanges)
        #expect(vm.deletedIDs.isEmpty)
        #expect(vm.currentIndex == 1)
        #expect(vm.currentDoc.id == b.id)
    }

    @Test func mergeSelectedSnapshotHookFailureOnSecondSourceLeavesZeroChanges() throws {
        let fixture = try makeFixture(label: "snapshot-fail")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store

        let a = try ingestReadyDoc(fixture, label: "snap-A", color: .systemPink, fileName: "sa.png", title: "甲")
        let b = try ingestReadyDoc(fixture, label: "snap-B", color: .systemPurple, fileName: "sb.png", title: "乙")
        let c = try ingestReadyDoc(fixture, label: "snap-C", color: .systemBrown, fileName: "sc.png", title: "丙")
        let snapA = fields(of: a), snapB = fields(of: b), snapC = fields(of: c)
        let filesBefore = directoryFiles(store)
        let priorPersistenceError = PersistenceErrors.shared.message

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.loadCandidates(context: context)
        var undoCalled = false
        var toast = ""
        let ok = vm.mergeSelectedDocuments(
            ids: [a.id, b.id, c.id],
            context: context,
            documentStore: store,
            onUndoableMerge: { _, _ in undoCalled = true },
            beforeCaptureSourceHook: { index in
                if index == 1 {
                    throw MergeAtomicityProbeError.injected("模拟第 3 页关联查询/快照失败")
                }
            },
            onToast: { toast = $0 }
        )

        #expect(!ok)
        #expect(!undoCalled)
        #expect(toast.contains("模拟第 3 页关联查询/快照失败"))
        #expect(toast.hasPrefix("合并未完成："))
        #expect(toast.hasSuffix("，原有单据均未改动"))
        #expect(PersistenceErrors.shared.message == priorPersistenceError)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        expectFieldsUnchanged(a, equals: snapA)
        expectFieldsUnchanged(b, equals: snapB)
        expectFieldsUnchanged(c, equals: snapC)
        #expect(directoryFiles(store) == filesBefore, "快照失败时零写入，目录文件列表完全不变")
        #expect(store.data(for: a.storedFileName) != nil)
        #expect(store.data(for: b.storedFileName) != nil)
        #expect(store.data(for: c.storedFileName) != nil)
        #expect(!context.hasChanges)
        #expect(vm.deletedIDs.isEmpty)
    }

    @Test func mergeSelectedDraftSaveFailureAndOverlongTitleBlockBeforeAnyWrite() throws {
        let fixture = try makeFixture(label: "draft-block")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store

        let a = try ingestReadyDoc(fixture, label: "draft-A", color: .systemGreen, fileName: "da.png", title: "原甲名")
        let b = try ingestReadyDoc(fixture, label: "draft-B", color: .systemIndigo, fileName: "db.png", title: "原乙名")
        let c = try ingestReadyDoc(fixture, label: "draft-C", color: .systemMint, fileName: "dc.png", title: "原丙名")
        let snapA = fields(of: a), snapB = fields(of: b), snapC = fields(of: c)
        let filesBefore = directoryFiles(store)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.currentIndex = 0
        vm.loadCandidates(context: context)

        let editedName = "用户未落库的手改名称"
        vm.updateDraftTitle(editedName)
        var toast1 = ""
        let priorPersistenceError = PersistenceErrors.shared.message
        let okDraft = vm.mergeSelectedDocuments(
            ids: [a.id, b.id, c.id],
            context: context,
            documentStore: store,
            draftSaveHook: { _ in false },
            onToast: { toast1 = $0 }
        )
        #expect(!okDraft)
        #expect(toast1 == "草稿保存失败，未执行合并，请重试")
        #expect(vm.draftTitle == editedName, "草稿保存失败时输入框草稿必须保留")
        #expect(vm.titleDirty)
        #expect(PersistenceErrors.shared.message == priorPersistenceError)
        expectFieldsUnchanged(a, equals: snapA)
        expectFieldsUnchanged(b, equals: snapB)
        expectFieldsUnchanged(c, equals: snapC)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        #expect(directoryFiles(store) == filesBefore)

        let overlong = String(repeating: "长", count: 65)
        vm.updateDraftTitle(overlong)
        var toast2 = ""
        let okTitle = vm.mergeSelectedDocuments(
            ids: [a.id, b.id, c.id],
            context: context,
            documentStore: store,
            onToast: { toast2 = $0 }
        )
        #expect(!okTitle)
        #expect(toast2 == "名称超过 60 字，请先修改后再合并")
        #expect(vm.draftTitle.count == 65)
        #expect(vm.draftTitle == overlong, "超长名称不得静默截断或丢弃")
        #expect(vm.confirmError == "单据名称请控制在 60 字以内")
        expectFieldsUnchanged(a, equals: snapA)
        expectFieldsUnchanged(b, equals: snapB)
        expectFieldsUnchanged(c, equals: snapC)
        #expect(a.title == snapA.title, "库内标题未被截断或覆盖")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        #expect(directoryFiles(store) == filesBefore)
        #expect(PersistenceErrors.shared.message == priorPersistenceError)
    }

    @Test func mergeSelectedDirtyContextAndBeforeCommitHookFailureRollsBackEverything() throws {
        let fixture = try makeFixture(label: "tx-rollback")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store
        let repo = fixture.repo

        let a = try ingestReadyDoc(fixture, label: "rb-A", color: .systemTeal, fileName: "ra.png", title: "目标页", candidates: [
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.4, unit: "mmol/L")
        ])
        let b = try ingestReadyDoc(fixture, label: "rb-B", color: .systemBlue, fileName: "rb.png", title: "源页1", candidates: [
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70, unit: "umol/L")
        ])
        let c = try ingestReadyDoc(fixture, label: "rb-C", color: .systemRed, fileName: "rc.png", title: "源页2", candidates: [
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ])
        #expect(repo.confirmAll(on: a).isEmpty)
        #expect(repo.confirmAll(on: b).isEmpty)
        #expect(repo.confirmAll(on: c).isEmpty)
        let tag = ConditionTag(name: "糖尿病随访")
        tag.documentIDs = [b.id, c.id]
        context.insert(tag)
        try context.save()

        let bytesA = try #require(store.data(for: a.storedFileName))
        let bytesB = try #require(store.data(for: b.storedFileName))
        let bytesC = try #require(store.data(for: c.storedFileName))
        let originalStoredA = a.storedFileName
        let originalStoredB = b.storedFileName
        let originalStoredC = c.storedFileName
        let filesBefore = directoryFiles(store)

        // 制造进入合并前 context 有未保存修改：前置草稿保存阶段会一并落库，进入原子合并事务前 hasChanges 必须为 false
        a.hospital = "事务前未落库医院"
        #expect(context.hasChanges)
        let expectedTitleA = a.title
        let expectedConfirmedA = a.confirmedIndices
        let expectedCandidatesA = a.candidatesData

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.loadCandidates(context: context)
        var hookCallCount = 0
        var toast = ""
        var undoCalled = false

        let ok = vm.mergeSelectedDocuments(
            ids: [a.id, b.id, c.id],
            context: context,
            documentStore: store,
            onUndoableMerge: { _, _ in undoCalled = true },
            beforeCommitHook: { index in
                hookCallCount += 1
                if index == 1 {
                    #expect(a.storedFileName != originalStoredA, "第 2 个源应用后目标已指向合并 PDF，事务确已执行写入")
                    throw MergeAtomicityProbeError.injected("第 2 个源应用后注入事务失败")
                }
            },
            onToast: { toast = $0 }
        )

        #expect(!ok)
        #expect(hookCallCount == 2, "应在第 2 个源（索引 1）应用后中止，第 3 个源未执行")
        #expect(!undoCalled)
        #expect(toast.contains("第 2 个源应用后注入事务失败"))
        #expect(toast.hasSuffix("，原有单据均未改动"))
        #expect(!context.hasChanges, "失败回滚后 context.hasChanges 必须为 false")
        #expect(context.insertedModelsArray.isEmpty && context.deletedModelsArray.isEmpty)

        let docs = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(docs.count == 3, "回滚后不得有任何源单据被删除")
        #expect(Set(docs.map(\.id)) == Set([a.id, b.id, c.id]))
        #expect(docs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
        #expect(a.storedFileName == originalStoredA)
        #expect(a.sha256 == store.sha256(of: bytesA))
        #expect(a.mimeType == "image/png")
        #expect(a.title == expectedTitleA)
        #expect(a.hospital == "事务前未落库医院", "回滚应恢复到合并事务开始前已落库的状态")
        #expect(a.confirmedIndices == expectedConfirmedA)
        #expect(Self.candidateFingerprints(a.candidatesData) == Self.candidateFingerprints(expectedCandidatesA))
        #expect(b.encounter?.id == fixture.encounter.id && c.encounter?.id == fixture.encounter.id)
        #expect(tag.documentIDs == [b.id, c.id])

        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(allObs.count == 2)
        #expect(allObs.first(where: { $0.valueNumeric == 5.4 })?.document?.id == a.id)
        #expect(allObs.first(where: { $0.valueNumeric == 70 })?.document?.id == b.id)
        #expect(try context.fetch(FetchDescriptor<MedicationRecord>()).first?.document?.id == c.id)

        #expect(store.data(for: originalStoredA) == bytesA)
        #expect(store.data(for: originalStoredB) == bytesB)
        #expect(store.data(for: originalStoredC) == bytesC)
        #expect(directoryFiles(store) == filesBefore, "合并 PDF 补偿清理后目录与合并前完全一致")
    }

    @Test func mergeSelectedUnsavedValidTitleSurvivesMissingFileFailure() throws {
        let fixture = try makeFixture(label: "title-survive")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store

        let a = try ingestReadyDoc(fixture, label: "ts-A", color: .systemTeal, fileName: "ta.png", title: "第1页")
        let b = try ingestReadyDoc(fixture, label: "ts-B", color: .systemBlue, fileName: "tb.png", title: "第2页")
        let c = try ingestReadyDoc(fixture, label: "ts-C", color: .systemRed, fileName: "tc.png", title: "第3页")
        store.delete(storedFileName: c.storedFileName)
        let filesBefore = directoryFiles(store)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b, c], isBatchImport: true))
        vm.currentIndex = 1
        vm.loadCandidates(context: context)
        let newTitle = "用户手改的第2页名称"
        vm.updateDraftTitle(newTitle)
        #expect(vm.titleDirty)

        var toast = ""
        let ok = vm.mergeSelectedDocuments(
            ids: [a.id, b.id, c.id],
            context: context,
            documentStore: store,
            onToast: { toast = $0 }
        )
        #expect(!ok)
        #expect(toast.contains("合并未完成"))
        #expect(b.title == newTitle, "合并失败不得把已落库的新名称回滚掉")
        #expect(vm.draftTitle == newTitle, "合并失败不得清空输入框中的用户新名称")
        let bID = b.id
        let fetchedB = try #require(context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == bID })).first)
        #expect(fetchedB.title == newTitle)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        #expect(directoryFiles(store) == filesBefore)
        #expect(!context.hasChanges)
    }

    @Test func mergeWithPreviousFailureAndSuccessBothAtomic() throws {
        let fixture = try makeFixture(label: "merge-prev")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store

        let a = try ingestReadyDoc(fixture, label: "mp-A", color: .systemTeal, fileName: "ma.png", title: "上一张")
        let b = try ingestReadyDoc(fixture, label: "mp-B", color: .systemBlue, fileName: "mb.png", title: "当前张")
        let bID = b.id
        let aStored = a.storedFileName, bStored = b.storedFileName
        let bytesA = try #require(store.data(for: aStored))
        let bytesB = try #require(store.data(for: bStored))
        let filesBefore = directoryFiles(store)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b], isBatchImport: true))
        vm.currentIndex = 1
        vm.loadCandidates(context: context)
        store.delete(storedFileName: bStored)

        var toastFail = ""
        var undoCalled = false
        vm.mergeWithPrevious(
            context: context,
            documentStore: store,
            onUndoableMerge: { _, _ in undoCalled = true },
            onToast: { toastFail = $0 }
        )
        #expect(!undoCalled)
        #expect(toastFail.contains("合并未完成") && toastFail.contains("原有单据均未改动"))
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
        #expect(a.storedFileName == aStored && b.storedFileName == bStored)
        #expect(a.mimeType == "image/png")
        #expect(store.data(for: aStored) == bytesA)
        #expect(directoryFiles(store) == filesBefore.filter { $0 != bStored }, "合并失败不产生任何 PDF 残留")
        #expect(vm.deletedIDs.isEmpty && vm.currentIndex == 1)

        let restoredB = try store.save(data: bytesB, originalFileName: b.originalFileName)
        #expect(restoredB.storedFileName == bStored)
        #expect(filesBefore.contains(bStored))

        vm.mergeWithPrevious(
            context: context,
            documentStore: store,
            onUndoableMerge: { _, message in undoCalled = true; toastFail = message },
            onToast: { toastFail = $0 }
        )
        #expect(undoCalled)
        #expect(toastFail == "已与上一张合并为同一份单据")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(PDFDocument(data: store.data(for: a.storedFileName) ?? Data())?.pageCount == 2)
        #expect(vm.deletedIDs.contains(bID) && vm.currentIndex == 0)
        #expect(store.data(for: aStored) == nil && store.data(for: bStored) == nil)
    }

    @Test func atomicMergeMatchesSequentialMergeDocumentCandidatesAndUndo() throws {
        let fSeq = try makeFixture(label: "seq")
        defer { try? FileManager.default.removeItem(at: fSeq.tempDir) }
        let fAtom = try makeFixture(label: "atom")
        defer { try? FileManager.default.removeItem(at: fAtom.tempDir) }

        func buildTriple(_ f: Fixture, prefix: String) throws -> (MedicalDocument, MedicalDocument, MedicalDocument) {
            let a = try ingestReadyDoc(f, label: "\(prefix)-1", color: .systemRed, fileName: "\(prefix)-1.png", title: "\(prefix)-甲", candidates: [
                ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
                ParsedCandidate(kind: .hospital, provider: "rules", hospital: "市一医院"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L", referenceLow: 3.9)
            ])
            let b = try ingestReadyDoc(f, label: "\(prefix)-2", color: .systemBlue, fileName: "\(prefix)-2.png", title: "\(prefix)-乙", candidates: [
                ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70.5, unit: "umol/L"),
                ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "45.00")
            ])
            let c = try ingestReadyDoc(f, label: "\(prefix)-3", color: .systemGreen, fileName: "\(prefix)-3.png", title: "\(prefix)-丙", candidates: [
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1, flag: "↑"),
                ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍"),
                ParsedCandidate(kind: .hospital, provider: "rules", hospital: "市一医院")
            ])
            a.confirmedIndices = [0, 2]
            a.rejectedIndices = []
            b.confirmedIndices = [1, 2]
            b.rejectedIndices = []
            c.confirmedIndices = [0]
            c.rejectedIndices = [1]
            a.ocrText = "共同第一页文本"
            b.ocrText = "共同第二页文本"
            c.ocrText = "共同第三页文本"
            try f.context.save()
            return (a, b, c)
        }

        let (sa, sb, sc) = try buildTriple(fSeq, prefix: "seq")
        try fSeq.repo.mergeDocument(sb, into: sa)
        try fSeq.repo.mergeDocument(sc, into: sa)

        let (aa, ab, ac) = try buildTriple(fAtom, prefix: "atom")
        let abID = ab.id, acID = ac.id
        let abOrigStored = ab.storedFileName
        let acOrigStored = ac.storedFileName
        let (mergedName, snapshot) = try fAtom.repo.mergeDocumentsAtomically(sources: [ab, ac], into: aa)

        #expect(aa.confirmedIndices == sa.confirmedIndices)
        #expect(aa.rejectedIndices == sa.rejectedIndices)
        #expect(aa.ocrText == sa.ocrText)
        #expect(aa.ocrText?.contains("共同第三页文本") == true, "原子多源合并不得丢失最后一源 OCR 文本")
        #expect(fAtom.repo.candidates(of: aa).map(\.fingerprint) == fSeq.repo.candidates(of: sa).map(\.fingerprint))
        #expect(fAtom.repo.candidates(of: aa).map(\.referenceLow) == fSeq.repo.candidates(of: sa).map(\.referenceLow))
        #expect(fAtom.repo.candidates(of: aa).map(\.referenceHigh) == fSeq.repo.candidates(of: sa).map(\.referenceHigh))
        #expect(fAtom.repo.candidates(of: aa).map(\.flag) == fSeq.repo.candidates(of: sa).map(\.flag))
        #expect(PDFDocument(data: fAtom.store.data(for: mergedName) ?? Data())?.pageCount == 3)
        #expect(fAtom.store.data(for: abOrigStored) == nil)
        #expect(fAtom.store.data(for: acOrigStored) == nil)
        #expect(try fAtom.context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(snapshot.sourceIDs == [abID, acID])

        #expect(fAtom.repo.undoDocumentMerge(snapshot))
        #expect(try fAtom.context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        #expect(!fAtom.repo.undoDocumentMerge(snapshot))
        #expect(fAtom.store.data(for: abOrigStored) != nil && fAtom.store.data(for: acOrigStored) != nil)
    }

    @Test func undoSecondFileWriteFailureCompensatesDiskAndRetrySucceedsOnlyOnce() throws {
        let fixture = try makeFixture(label: "undo-retry")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store
        let repo = fixture.repo
        PersistenceErrors.shared.message = nil

        let a = try ingestReadyDoc(fixture, label: "ur-A", color: .systemTeal, fileName: "ura.png", title: "原件A", candidates: [
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L")
        ])
        let bData = try makeImageData("ur-B-jpg", color: .systemIndigo, jpeg: true)
        let b = try repo.ingest(data: bData, originalFileName: "urb.jpg", mimeType: "image/jpeg", member: fixture.member)
        b.encounter = fixture.encounter
        b.isReady = true
        b.title = "原件B"
        try repo.saveCandidates([ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "66.00")], on: b)
        #expect(repo.confirmAll(on: a).isEmpty)
        #expect(repo.confirmAll(on: b).isEmpty)
        let tag = ConditionTag(name: "恢复标签")
        tag.documentIDs = [b.id]
        context.insert(tag)
        try context.save()

        let aID = a.id, bID = b.id
        let aOrigStored = a.storedFileName, bOrigStored = b.storedFileName
        let bytesA = try #require(store.data(for: aOrigStored))

        let (mergedName, snapshot) = try repo.mergeDocumentsAtomically(sources: [b], into: a)
        #expect(mergedName == a.storedFileName)
        #expect(PDFDocument(data: store.data(for: mergedName) ?? Data())?.pageCount == 2)
        let dirAfterMerge = directoryFiles(store)
        #expect(dirAfterMerge == [mergedName].sorted(), "合并后无其它共享引用时目录只剩合并 PDF")

        let priorPersistenceError = PersistenceErrors.shared.message
        let box = UndoWriteHookBox()
        box.failOnCalls = [2] // 第 1 个目标文件写成功，第 2 个源文件写入时抛错
        let failHook: (Data, String) throws -> (storedFileName: String, sha256: String) = { data, name in
            if box.shouldFailNextCall() {
                throw MergeAtomicityProbeError.injected("模拟第 2 次写盘空间不足")
            }
            return try store.save(data: data, originalFileName: name)
        }

        let failedResult = repo.undoDocumentMergeDetailed(snapshot, fileSaveHook: failHook)
        #expect(failedResult == .retryableFailure)
        #expect(!snapshot.consumed, "写盘失败快照不得消费，必须可重试")
        #expect(PersistenceErrors.shared.message == priorPersistenceError, "撤销失败不得弹 PersistenceErrors 全局弹窗挡住重试按钮")
        #expect(!context.hasChanges)

        // 库内仍只有合并后的 A，B 未重复插入；合并 PDF 完好可打开
        let liveIDs = try context.fetch(FetchDescriptor<MedicalDocument>()).map(\.id)
        #expect(liveIDs == [aID])
        #expect(a.storedFileName == mergedName)
        #expect(PDFDocument(data: store.data(for: mergedName) ?? Data())?.pageCount == 2)
        #expect(directoryFiles(store) == dirAfterMerge, "第 1 次已写回的文件必须被补偿清理，不得留下孤儿文件")

        // 恢复空间后重试：成功且只恢复一次
        let retryResult = repo.undoDocumentMergeDetailed(snapshot)
        #expect(retryResult == .success)
        #expect(snapshot.consumed)

        let restoredAll = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(restoredAll.count == 2)
        #expect(Set(restoredAll.map(\.id)) == Set([aID, bID]))
        let restoredA = try #require(restoredAll.first(where: { $0.id == aID }))
        let restoredB = try #require(restoredAll.first(where: { $0.id == bID }))
        #expect(restoredA.storedFileName == aOrigStored)
        #expect(restoredB.storedFileName == bOrigStored)
        #expect(store.data(for: aOrigStored) == bytesA)
        #expect(store.data(for: bOrigStored) == bData)
        #expect(store.data(for: mergedName) == nil, "撤销成功后合并 PDF 应清理")
        #expect(tag.documentIDs == [bID])
        #expect(try context.fetch(FetchDescriptor<ExpenseRecord>()).first?.document?.id == bID)
        #expect(try context.fetch(FetchDescriptor<ObservationRecord>()).first?.document?.id == aID)

        // 再次撤销：Detailed 返回 invalidState，Bool 包装返回 false，绝不重复插入 B
        #expect(repo.undoDocumentMergeDetailed(snapshot) == .invalidState)
        #expect(!repo.undoDocumentMerge(snapshot))
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
    }

    @Test func undoFailureCompensationNeverDeletesPreexistingSharedFile() throws {
        let fixture = try makeFixture(label: "undo-shared")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store
        let repo = fixture.repo

        let a = try ingestReadyDoc(fixture, label: "sh-A", color: .systemTeal, fileName: "sha.png", title: "共享目标")
        let b = try ingestReadyDoc(fixture, label: "sh-B", color: .systemBlue, fileName: "shb.png", title: "共享源B")
        let c = try ingestReadyDoc(fixture, label: "sh-C", color: .systemOrange, fileName: "shc.png", title: "普通源C")

        let bOrigStored = b.storedFileName
        let bOrigData = try #require(store.data(for: bOrigStored))
        // 模拟库内另一存活单据引用 B 的同一物理文件，使合并后 B 原文件仍保留在磁盘上
        let alias = MedicalDocument(
            member: fixture.member, title: "共享引用单据", storedFileName: bOrigStored,
            originalFileName: "shb.png", mimeType: "image/png", sha256: "alias-sha-\(UUID().uuidString)"
        )
        context.insert(alias)
        try context.save()

        let aID = a.id, bID = b.id, cID = c.id
        let (mergedName, snapshot) = try repo.mergeDocumentsAtomically(sources: [b, c], into: a)
        #expect(store.data(for: bOrigStored) != nil, "被 alias 引用的 B 原文件合并后仍保留在磁盘")
        #expect(store.data(for: mergedName) != nil)

        let aOrigStored = snapshot.targetFields.storedFileName
        let filesBeforeFail = directoryFiles(store)

        let box = UndoWriteHookBox()
        box.failOnCalls = [3] // 目标写成功、源 B 命中已存在文件返回、写源 C 时抛错
        let hook: (Data, String) throws -> (storedFileName: String, sha256: String) = { data, name in
            if box.shouldFailNextCall() {
                throw MergeAtomicityProbeError.injected("第 3 个文件写入失败")
            }
            return try store.save(data: data, originalFileName: name)
        }

        let result = repo.undoDocumentMergeDetailed(snapshot, fileSaveHook: hook)
        #expect(result == .retryableFailure)
        #expect(!snapshot.consumed)
        // 本次新写的目标文件被补偿删除；原本已存在且被 alias 共享的 B 原文件绝不能被删
        #expect(store.data(for: aOrigStored) == nil, "本次新写回且无其它引用的目标文件应补偿删除")
        #expect(store.data(for: bOrigStored) == bOrigData, "原本已存在的共享文件绝不能按 saved 返回名删除")
        #expect(!alias.isDeleted && alias.modelContext != nil)
        #expect(alias.storedFileName == bOrigStored)
        #expect(store.data(for: mergedName) != nil, "合并 PDF 在失败期间从未被动，仍可读取")
        #expect(PDFDocument(data: store.data(for: mergedName) ?? Data())?.pageCount == 3)

        let trackedIDs = [aID, bID, cID]
        let remainingTracked = try context.fetch(FetchDescriptor<MedicalDocument>()).filter { trackedIDs.contains($0.id) }
        #expect(remainingTracked.map(\.id) == [aID], "失败的撤销不得把 B/C 部分插回库里")
        #expect(directoryFiles(store) == filesBeforeFail, "补偿后目录文件列表必须与撤销尝试前一致")

        // 恢复正常后重试成功：三份原记录与文件完整恢复，共享文件保留，合并 PDF 清理
        #expect(repo.undoDocumentMergeDetailed(snapshot) == .success)
        #expect(snapshot.consumed)
        #expect(store.data(for: bOrigStored) == bOrigData)
        #expect(store.data(for: aOrigStored) != nil)
        #expect(store.data(for: mergedName) == nil)
        let finalTracked = try context.fetch(FetchDescriptor<MedicalDocument>()).filter { trackedIDs.contains($0.id) }
        #expect(Set(finalTracked.map(\.id)) == Set(trackedIDs))
        #expect(!alias.isDeleted && alias.modelContext != nil)
        #expect(repo.undoDocumentMergeDetailed(snapshot) == .invalidState)
    }

    @Test func mergeUndoActionsShowsRetryButtonAndRetryRestoresOnce() throws {
        let fixture = try makeFixture(label: "ui-retry")
        defer { try? FileManager.default.removeItem(at: fixture.tempDir) }
        let context = fixture.context
        let store = fixture.store

        let a = try ingestReadyDoc(fixture, label: "ui-A", color: .systemTeal, fileName: "uia.png", title: "第一张")
        let b = try ingestReadyDoc(fixture, label: "ui-B", color: .systemBlue, fileName: "uib.png", title: "第二张")
        let aID = a.id, bID = b.id

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a, b], isBatchImport: true))
        vm.currentIndex = 1
        vm.loadCandidates(context: context)

        var capturedSnapshot: MergeUndoSnapshot?
        vm.mergeWithPrevious(
            context: context,
            documentStore: store,
            onUndoableMerge: { snap, _ in capturedSnapshot = snap },
            onToast: { _ in }
        )
        let snapshot = try #require(capturedSnapshot)
        let mergedName = a.storedFileName
        #expect(vm.deletedIDs.contains(bID))

        let state = AppState()
        let box = UndoWriteHookBox()
        box.failOnCalls = [2]
        let hook: (Data, String) throws -> (storedFileName: String, sha256: String) = { data, name in
            if box.shouldFailNextCall() {
                throw MergeAtomicityProbeError.injected("模拟空间不足")
            }
            return try store.save(data: data, originalFileName: name)
        }

        MergeUndoActions.runUndo(snapshot: snapshot, vm: vm, context: context, state: state, fileSaveHook: hook)
        #expect(state.toastMessage == "撤销未完成，原件与合并件均已保留，可重试")
        #expect(state.toastUndoAction != nil)
        #expect(state.toastUndoAction?.label == "重试")
        #expect(!snapshot.consumed)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)

        // 模拟用户点击 toast 上的「重试」按钮（视图先关旧 toast 再执行 perform）
        box.failOnCalls = []
        let action = try #require(state.toastUndoAction)
        state.toastMessage = nil
        action.perform()

        #expect(state.toastMessage == "已撤销合并")
        #expect(state.toastUndoAction == nil, "撤销成功后不得残留重试按钮")
        #expect(snapshot.consumed)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
        #expect(Set(try context.fetch(FetchDescriptor<MedicalDocument>()).map(\.id)) == Set([aID, bID]))
        #expect(vm.deletedIDs.isEmpty)
        #expect(vm.session.docs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
        #expect(store.data(for: mergedName) == nil)

        // 对已消费快照再次撤销：给不可重试提示且不带重试按钮；vm 传 nil 也安全
        MergeUndoActions.runUndo(snapshot: snapshot, vm: nil, context: context, state: state)
        #expect(state.toastMessage == "该合并已无法撤销（单据已变动或已恢复）")
        #expect(state.toastUndoAction == nil)
    }
}

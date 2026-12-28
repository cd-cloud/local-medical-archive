import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct MergeUndoTests {
    private static func candidateFingerprints(_ data: Data?) -> [String] {
        guard let data, let list = try? JSONDecoder().decode([ParsedCandidate].self, from: data) else { return [] }
        return list.map(\.fingerprint)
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

    @Test func mergeTwoViaViewModelThenUndoRestoresEverything() throws {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        let context = container.mainContext
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-undo-two-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DocumentStore(originalsDirectory: tempDir)
        let repo = ArchiveRepository(context: context, store: store)
        try repo.ensureSeedIndicators()

        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let png1 = try makeImageData("page-1-glucose", color: .systemTeal)
        let jpg2 = try makeImageData("page-2-creatinine", color: .systemIndigo, jpeg: true)

        let doc1 = try repo.ingest(data: png1, originalFileName: "检验单-1.png", mimeType: "image/png", member: member)
        let doc2 = try repo.ingest(data: jpg2, originalFileName: "检验单-2.jpg", mimeType: "image/jpeg", member: member)
        doc1.isReady = true
        doc2.isReady = true
        doc1.title = "甲功五项第1页"
        doc2.title = "肾功能第2页"
        doc1.kind = .labReport
        doc2.kind = .labReport
        doc1.hospital = "市一医院"
        doc2.hospital = "市一医院"
        doc1.documentDate = Date(timeIntervalSince1970: 1_700_000_000)
        doc2.documentDate = Date(timeIntervalSince1970: 1_700_000_100)
        doc1.ocrText = "空腹血糖 5.42 mmol/L"
        doc2.ocrText = "肌酐 70.5 umol/L"
        doc1.ocrEngine = "vision"
        doc2.ocrEngine = "manual"
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.42, unit: "mmol/L")
        ], on: doc1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70.5, unit: "umol/L"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "45.00"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ], on: doc2)
        #expect(repo.confirmAll(on: doc1).isEmpty)
        #expect(repo.confirmAll(on: doc2).isEmpty)

        let tag = ConditionTag(name: "代谢随访")
        tag.documentIDs = [doc2.id]
        context.insert(tag)
        try context.save()

        let doc1ID = doc1.id
        let doc2ID = doc2.id
        let oldStored1 = doc1.storedFileName
        let oldStored2 = doc2.storedFileName
        let oldSHA1 = doc1.sha256
        let oldSHA2 = doc2.sha256
        let origTitle1 = doc1.title
        let origTitle2 = doc2.title
        let origOCR1 = doc1.ocrText
        let origOCR2 = doc2.ocrText
        let origMime2 = doc2.mimeType
        let origCand1 = doc1.candidatesData
        let origCand2 = doc2.candidatesData
        let origConfirmed1 = doc1.confirmedIndices
        let origConfirmed2 = doc2.confirmedIndices
        let origCreated2 = doc2.createdAt
        let origDate1 = try #require(doc1.documentDate)
        let origDate2 = try #require(doc2.documentDate)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc1, doc2], isBatchImport: true))
        vm.currentIndex = 1
        vm.loadCandidates(context: context)
        #expect(vm.canMergeWithPrevious)

        var snapshot: MergeUndoSnapshot?
        var undoToast: String?
        var plainToast: String?
        vm.mergeWithPrevious(
            context: context,
            documentStore: store,
            onUndoableMerge: { snap, message in
                snapshot = snap
                undoToast = message
            },
            onToast: { message in
                plainToast = message
            }
        )

        let undoSnapshot = try #require(snapshot)
        #expect(undoToast == "已与上一张合并为同一份单据")
        #expect(plainToast == nil)
        #expect(undoSnapshot.sourceIDs == [doc2ID])
        #expect(doc1.storedFileName != oldStored1)
        let mergedStored = doc1.storedFileName
        let mergedData = try #require(store.data(for: mergedStored))
        #expect(PDFDocument(data: mergedData)?.pageCount == 2)
        #expect(store.data(for: oldStored1) == nil)
        #expect(store.data(for: oldStored2) == nil)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(vm.deletedIDs.contains(doc2ID))
        #expect(try context.fetch(FetchDescriptor<ObservationRecord>()).allSatisfy { $0.document?.id == doc1ID })

        // 不指定 store 构造仓库撤销，验证快照自带 DocumentStore 正确还原物理文件
        let undoRepo = ArchiveRepository(context: context)
        #expect(undoRepo.undoDocumentMerge(undoSnapshot))
        #expect(undoSnapshot.consumed)

        let allDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(allDocs.count == 2)
        #expect(Set(allDocs.map(\.id)) == Set([doc1ID, doc2ID]))

        let restoredTarget = try #require(allDocs.first(where: { $0.id == doc1ID }))
        let restoredSource = try #require(allDocs.first(where: { $0.id == doc2ID }))
        #expect(restoredTarget === doc1)
        #expect(restoredTarget.storedFileName == oldStored1)
        #expect(restoredTarget.sha256 == oldSHA1)
        #expect(restoredTarget.mimeType == "image/png")
        #expect(restoredTarget.originalFileName == "检验单-1.png")
        #expect(restoredTarget.title == origTitle1)
        #expect(restoredTarget.ocrText == origOCR1)
        #expect(restoredTarget.kind == .labReport)
        #expect(Self.candidateFingerprints(restoredTarget.candidatesData) == Self.candidateFingerprints(origCand1))
        #expect(restoredTarget.confirmedIndices == origConfirmed1)
        #expect(abs((restoredTarget.documentDate ?? .distantPast).timeIntervalSince(origDate1)) < 0.001)

        #expect(restoredSource.storedFileName == oldStored2)
        #expect(restoredSource.sha256 == oldSHA2)
        #expect(restoredSource.mimeType == origMime2)
        #expect(restoredSource.originalFileName == "检验单-2.jpg")
        #expect(restoredSource.title == origTitle2)
        #expect(restoredSource.ocrText == origOCR2)
        #expect(Self.candidateFingerprints(restoredSource.candidatesData) == Self.candidateFingerprints(origCand2))
        #expect(restoredSource.confirmedIndices == origConfirmed2)
        #expect(restoredSource.isReady)
        #expect(restoredSource.ocrEngine == "manual")
        #expect(restoredSource.member?.id == member.id)
        #expect(restoredSource.modelContext != nil && !restoredSource.isDeleted)
        #expect(abs(restoredSource.createdAt.timeIntervalSince(origCreated2)) < 0.001)
        #expect(abs((restoredSource.documentDate ?? .distantPast).timeIntervalSince(origDate2)) < 0.001)

        let disk1 = try #require(store.data(for: oldStored1))
        let disk2 = try #require(store.data(for: oldStored2))
        #expect(disk1 == png1)
        #expect(disk2 == jpg2)
        #expect(store.sha256(of: disk1) == oldSHA1)
        #expect(store.sha256(of: disk2) == oldSHA2)
        #expect(store.data(for: mergedStored) == nil, "撤销提交后无引用的合并 PDF 应被清理")

        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(allObs.count == 2)
        #expect(allObs.first(where: { $0.valueNumeric == 5.42 })?.document?.id == doc1ID)
        #expect(allObs.first(where: { $0.valueNumeric == 70.5 })?.document?.id == doc2ID)
        #expect(try context.fetch(FetchDescriptor<ExpenseRecord>()).allSatisfy { $0.document?.id == doc2ID })
        #expect(try context.fetch(FetchDescriptor<MedicationRecord>()).allSatisfy { $0.document?.id == doc2ID })
        #expect(tag.documentIDs == [doc2ID])

        vm.restoreSessionAfterUndoMerge(targetID: doc1ID, sourceIDs: [doc2ID], context: context)
        #expect(!vm.deletedIDs.contains(doc2ID))
        #expect(vm.currentIndex == 0)
        #expect(vm.currentDoc.id == doc1ID)
        #expect(vm.batchDocs.count == 2)
        #expect(vm.batchDocs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
        #expect(vm.session.docs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
        #expect(vm.candidates.count == ArchiveRepository.decodeSnapshot(of: restoredTarget).items.count)
    }

    @Test func mergeThreeViaBatchSelectionThenUndoRestoresThreeOriginals() throws {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        let context = container.mainContext
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-undo-three-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DocumentStore(originalsDirectory: tempDir)
        let repo = ArchiveRepository(context: context, store: store)
        try repo.ensureSeedIndicators()

        let member = FamilyMember(displayName: "妈妈")
        context.insert(member)

        struct Original {
            let id: UUID
            let data: Data
            let stored: String
            let sha: String
            let title: String
            let ocr: String?
        }
        var originals: [Original] = []
        let colors: [UIColor] = [.systemRed, .systemBlue, .systemGreen]
        for (idx, color) in colors.enumerated() {
            let data = try makeImageData("batch-page-\(idx + 1)", color: color)
            let doc = try repo.ingest(
                data: data, originalFileName: "报告第\(idx + 1)页.png", mimeType: "image/png", member: member
            )
            doc.isReady = true
            doc.title = "胸部CT第\(idx + 1)页"
            doc.ocrText = "第\(idx + 1)页检查所见"
            doc.hospital = "中心医院"
            try repo.saveCandidates([
                ParsedCandidate(kind: .observation, provider: "rules", name: "指标\(idx + 1)", valueNumeric: Double(idx + 1), unit: "U/L")
            ], on: doc)
            #expect(repo.confirmAll(on: doc).isEmpty)
            originals.append(Original(id: doc.id, data: data, stored: doc.storedFileName, sha: doc.sha256, title: doc.title, ocr: doc.ocrText))
        }
        try context.save()

        let tag = ConditionTag(name: "肺部随访")
        tag.documentIDs = originals.map(\.id)
        context.insert(tag)
        try context.save()

        var docs: [MedicalDocument] = []
        for orig in originals {
            let oid = orig.id
            let found = try context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == oid }))
            if let first = found.first { docs.append(first) }
        }
        #expect(docs.count == 3)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: docs, isBatchImport: true))
        vm.loadCandidates(context: context)

        var snapshot: MergeUndoSnapshot?
        var toastMessage = ""
        let ok = vm.mergeSelectedDocuments(
            ids: [originals[2].id, originals[0].id, originals[1].id],
            context: context,
            documentStore: store,
            onUndoableMerge: { snap, message in
                snapshot = snap
                toastMessage = message
            },
            onToast: { message in
                toastMessage = message
            }
        )
        #expect(ok)
        let undoSnapshot = try #require(snapshot)
        #expect(undoSnapshot.targetID == originals[0].id)
        #expect(undoSnapshot.sourceIDs == [originals[1].id, originals[2].id])
        #expect(toastMessage == "已将 3 页合并为一份单据")
        #expect(undoSnapshot.mergedStoredNames.count == 1, "原子合并一次生成最终合并 PDF，仅记录一个合并文件名快照")

        let targetAfterMerge = try #require(context.fetch(FetchDescriptor<MedicalDocument>()).first)
        let finalMergedStored = targetAfterMerge.storedFileName
        let mergedData = try #require(store.data(for: finalMergedStored))
        #expect(PDFDocument(data: mergedData)?.pageCount == 3)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        for orig in originals.dropFirst() {
            #expect(store.data(for: orig.stored) == nil)
        }

        #expect(repo.undoDocumentMerge(undoSnapshot))

        let restoredDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(restoredDocs.count == 3)
        for orig in originals {
            let doc = try #require(restoredDocs.first(where: { $0.id == orig.id }))
            #expect(doc.storedFileName == orig.stored)
            #expect(doc.sha256 == orig.sha)
            #expect(doc.title == orig.title)
            #expect(doc.ocrText == orig.ocr)
            let bytes = try #require(store.data(for: orig.stored))
            #expect(bytes == orig.data)
            #expect(store.sha256(of: bytes) == orig.sha)
        }
        for name in undoSnapshot.mergedStoredNames {
            #expect(!repo.referencesStoredFile(name))
            #expect(store.data(for: name) == nil, "合并中间/最终 PDF 均无引用被清理: \(name)")
        }

        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(allObs.count == 3)
        for (idx, orig) in originals.enumerated() {
            let obs = try #require(allObs.first(where: { $0.valueNumeric == Double(idx + 1) }))
            #expect(obs.document?.id == orig.id)
        }
        #expect(tag.documentIDs == originals.map(\.id))

        vm.restoreSessionAfterUndoMerge(
            targetID: originals[0].id,
            sourceIDs: [originals[1].id, originals[2].id],
            context: context
        )
        #expect(vm.deletedIDs.isEmpty)
        #expect(vm.currentIndex == 0)
        #expect(vm.batchDocs.count == 3)
        #expect(vm.batchDocs.allSatisfy { !$0.isDeleted && $0.modelContext != nil })
    }

    @Test func undoDocumentMergeIsIdempotentAndRejectsDeletedTarget() throws {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        let context = container.mainContext
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-undo-idem-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DocumentStore(originalsDirectory: tempDir)
        let repo = ArchiveRepository(context: context, store: store)
        try repo.ensureSeedIndicators()

        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let d1 = try repo.ingest(
            data: makeImageData("idem-1", color: .darkGray), originalFileName: "a.png", mimeType: "image/png", member: member
        )
        let d2 = try repo.ingest(
            data: makeImageData("idem-2", color: .lightGray), originalFileName: "b.png", mimeType: "image/png", member: member
        )
        d1.isReady = true
        d2.isReady = true
        try context.save()

        let snap1 = try #require(MergeUndoSnapshot(target: d1, store: store))
        let src1 = try snap1.captureSource(d2, context: context)
        try repo.mergeDocument(d2, into: d1)
        snap1.addMergedSource(src1)
        snap1.recordMergedFile(d1.storedFileName)

        #expect(repo.undoDocumentMerge(snap1))
        #expect(snap1.consumed)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
        #expect(!repo.undoDocumentMerge(snap1), "第二次撤销同一快照应直接拒绝")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 2, "重复撤销不得复制出重复单据")

        // 另一份合并快照在目标已被删除后撤销：安全返回 false 且不崩溃、不写入半截数据
        let d3 = try repo.ingest(
            data: makeImageData("idem-3", color: .orange), originalFileName: "c.png", mimeType: "image/png", member: member
        )
        d3.isReady = true
        try context.save()
        let snap2 = try #require(MergeUndoSnapshot(target: d1, store: store))
        let src2 = try snap2.captureSource(d3, context: context)
        try repo.mergeDocument(d3, into: d1)
        snap2.addMergedSource(src2)
        snap2.recordMergedFile(d1.storedFileName)
        let mergedStored2 = d1.storedFileName

        try repo.deleteDocument(d1)
        #expect(!repo.undoDocumentMerge(snap2))
        #expect(!snap2.consumed)
        let remainingIDs = try context.fetch(FetchDescriptor<MedicalDocument>()).map(\.id)
        #expect(remainingIDs.count == 1)
        #expect(store.data(for: mergedStored2) == nil)
    }

    @Test func undoRespectsReferenceCountForSharedPhysicalFiles() throws {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        let context = container.mainContext
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-undo-ref-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DocumentStore(originalsDirectory: tempDir)
        let repo = ArchiveRepository(context: context, store: store)

        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let png1 = try makeImageData("shared-target", color: .purple)
        let d1 = try repo.ingest(data: png1, originalFileName: "orig.png", mimeType: "image/png", member: member)
        let d2 = try repo.ingest(
            data: makeImageData("source-b", color: .brown), originalFileName: "b.png", mimeType: "image/png", member: member
        )
        let oldStored1 = d1.storedFileName
        let oldStored2 = d2.storedFileName

        // 模拟同库另一单据引用同一物理文件名：mergeDocument 的 afterCommit 不得删仍被引用的 target 原文件
        let aliasDoc = MedicalDocument(
            member: member, title: "引用同一原件的另一条记录", storedFileName: oldStored1,
            originalFileName: "orig.png", mimeType: "image/png", sha256: "alias-\(UUID().uuidString)"
        )
        context.insert(aliasDoc)
        try context.save()

        let snap = try #require(MergeUndoSnapshot(target: d1, store: store))
        let src = try snap.captureSource(d2, context: context)
        try repo.mergeDocument(d2, into: d1)
        snap.addMergedSource(src)
        snap.recordMergedFile(d1.storedFileName)
        let mergedStored = d1.storedFileName

        #expect(store.data(for: oldStored1) != nil, "仍被 aliasDoc 引用的旧目标文件在合并后应保留")
        #expect(store.data(for: oldStored2) == nil)

        #expect(repo.undoDocumentMerge(snap))
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 3)
        #expect(store.data(for: oldStored1) != nil)
        #expect(store.data(for: oldStored2) != nil)
        #expect(store.data(for: mergedStored) == nil)
        #expect(store.data(for: oldStored1) == png1)
    }

    @Test func toastTimingAndAppStateUndoLifecycle() {
        #expect(ToastTiming.undoDuration == 6.0)
        #expect(ToastTiming.duration(for: String(repeating: "短", count: 16)) == 2.0)
        #expect(ToastTiming.duration(for: String(repeating: "中", count: 17)) == 3.0)
        #expect(ToastTiming.duration(for: String(repeating: "中", count: 40)) == 3.0)
        #expect(ToastTiming.duration(for: String(repeating: "长", count: 41)) == 4.0)

        let state = AppState()
        var undoRan = false
        state.presentToast("已与上一张合并为同一份单据", undo: ToastUndoAction(label: "撤销") {
            undoRan = true
        })
        #expect(state.toastMessage == "已与上一张合并为同一份单据")
        #expect(state.toastUndoAction != nil)
        #expect(state.toastUndoAction?.label == "撤销")

        state.toastMessage = "普通新提示"
        #expect(state.toastUndoAction == nil, "直接赋新普通 toast 时不得残留上一提示的撤销按钮")

        state.presentToast("带撤销提示", undo: ToastUndoAction { undoRan = true })
        #expect(state.toastUndoAction != nil)
        state.toastMessage = nil
        #expect(state.toastUndoAction == nil, "关闭 toast 后撤销动作必须清空")

        state.presentToast("再合并一次", undo: ToastUndoAction {
            undoRan = true
            state.presentToast("已撤销合并", undo: nil)
        })
        let action = state.toastUndoAction
        #expect(action != nil)
        if let action {
            let op = action.perform
            state.toastMessage = nil
            op()
            #expect(undoRan)
            #expect(state.toastMessage == "已撤销合并", "先关旧 toast 再执行撤销闭包，闭包内新提示不被误清")
            #expect(state.toastUndoAction == nil)
        }
    }
}

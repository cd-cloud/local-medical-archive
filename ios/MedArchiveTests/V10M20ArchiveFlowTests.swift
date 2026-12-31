import Foundation
import PDFKit
import SwiftData
import Testing
@testable import MedArchive

private enum V10TestInjectedError: Error {
    case boom
}

@MainActor
@Suite(.serialized)
struct V10M20ArchiveFlowTests {
    private func makeWorld(
        rootLabel: String = "m20",
        background40: Bool = true,
        preLinked: Bool = true
    ) throws -> (ModelContainer, ModelContext, DocumentStore, M20Fixtures.World, URL) {
        let root = try M20Fixtures.makeTempRoot(rootLabel)
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let world = try M20Fixtures.populateM20(
            container: container, store: store,
            withBackground40: background40, withPreLinkedInEye: preLinked
        )
        return (container, container.mainContext, store, world, root)
    }

    @Test func c02ManifestByteCountSHA256PDFPagesAndTextParserAllMatch() throws {
        let rows = M20Fixtures.rows
        #expect(rows.count == 20)
        #expect(rows.map(\.index) == Array(1...20))
        let store = DocumentStore(originalsDirectory: try M20Fixtures.makeTempRoot("sha").appendingPathComponent("o"))
        for row in rows {
            let data = try M20Fixtures.pdfData(row.index)
            #expect(data.count == row.byteCount, "\(row.fileName) 字节数应与 expected.csv 一致")
            #expect(store.sha256(of: data) == row.sha256, "\(row.fileName) SHA-256 应与 expected.csv 一致")
            #expect(ImportPayloadValidator.pdfFailureReason(data) == nil)
            let pdf = PDFDocument(data: data)
            #expect(pdf?.pageCount == 1)
            #expect(pdf?.isLocked == false)
            let text = M20Fixtures.pdfText(row.index)
            #expect(text.contains(row.marker), "\(row.fileName) PDF 文本应含内容标记 \(row.marker)")
            #expect(text.contains("样本编号 M20-\(String(format: "%02d", row.index))"))
            #expect(text.contains(row.rawHospital))
            #expect(text.contains(row.rawDateText))
            let parsed = MedicalTextParser().parse(text: text)
            if let iso = row.dateISO {
                let dateStrings = parsed.filter { $0.kind == .date }.compactMap(\.dateString)
                #expect(dateStrings.contains(iso), "\(row.fileName) 规则解析应识别报告日期 \(iso)，实际 \(dateStrings)")
            }
            if let hosp = row.hospital {
                let hospitals = parsed.filter { $0.kind == .hospital }.compactMap(\.hospital)
                #expect(hospitals.contains(hosp), "\(row.fileName) 规则解析应识别医院 \(hosp)，实际 \(hospitals)")
            }
            let suggest = DocumentTitleIndex.suggest(ocrText: text)
            if let t = suggest.title {
                #expect(!t.isEmpty && t.count <= 60)
            }
            if row.marker == "血常规" {
                #expect(suggest.title?.contains("血常规") == true, "血常规 PDF 文本应由文件名索引库识别出血常规标题（如血常规化验），实际 \(suggest.title ?? "nil")")
            }
        }
        // M20 与 B20 归属规则核对
        for row in rows {
            #expect(row.m20Member == "甲")
            if row.index <= 8 {
                #expect(row.m20Destination == "已有就诊 3月18日")
                #expect(row.b20Destination == "已有就诊 3月18日")
            } else if row.index <= 15 {
                #expect(row.m20Destination == "新建就诊 4月22日")
                #expect(row.b20Destination == "新建就诊 4月22日")
            } else {
                #expect(row.m20Destination == "保留待整理")
                #expect(row.b20Destination == "保留待整理")
            }
            #expect(row.b20Member == (row.index <= 18 ? "甲" : "乙"))
        }
    }

    @Test func t08PreviewAndAbandonWriteNothingThenConfirmWrites15Keeps5AndDoubleConfirmIdempotent() throws {
        let (_, context, _, world, _) = try makeWorld()
        defer { _ = world.container }
        let encCountBefore = try context.fetchCount(FetchDescriptor<Encounter>())
        let totalDocsBefore = try context.fetchCount(FetchDescriptor<MedicalDocument>())
        #expect(world.m20Docs.count == 20)
        #expect(world.background40.count == 40)
        #expect(world.m20Docs.allSatisfy { $0.encounter == nil })

        let confirmedBefore = world.m20Docs.map(\.confirmedIndices)
        let rejectedBefore = world.m20Docs.map(\.rejectedIndices)
        let candItemsBefore = world.m20Docs.map { ArchiveRepository.decodeSnapshot(of: $0).items }
        let bgEncBefore = world.background40.map { $0.encounter?.id }

        // 1) 只预览后放弃：零归档
        do {
            let previewVM = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
            previewVM.loadCandidates(context: context)
            let encounters = previewVM.fetchLiveEncounters(context: context, memberID: world.memberJia.id)
            let plan = previewVM.buildClusterPlan(encounters: encounters)
            #expect(plan.count == 3, "默认计划应为已有眼科 8 + 新建 4/22 7 + 待整理 5，实际 \(plan.map { ($0.title, $0.docIDs.count) })")
            #expect(plan.first { !$0.isInbox && $0.existingEncounterID != nil }?.docIDs.count == 8)
            #expect(plan.first { $0.kind == .newGroup }?.docIDs.count == 7)
            #expect(plan.first { $0.isInbox }?.docIDs.count == 5)
        }
        #expect(world.m20Docs.allSatisfy { $0.encounter == nil })
        #expect(try context.fetchCount(FetchDescriptor<Encounter>()) == encCountBefore)
        #expect(!context.hasChanges, "纯预览不应给上下文留下未保存写入")

        // 2) 显式选择已有眼科与新建 4/22、5 份留待整理，双击确认只执行一次
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
        vm.loadCandidates(context: context)
        for d in world.m20Docs[0..<8] { vm.setChoice(.existingEncounter(world.eyeEncounter.id), forDocID: d.id) }
        for d in world.m20Docs[8..<15] { vm.setChoice(.newEncounter, forDocID: d.id) }
        for d in world.m20Docs[15..<20] { vm.setChoice(.leaveInInbox, forDocID: d.id) }

        var messages: [String] = []
        vm.isArchivingBatch = true
        #expect(vm.confirmAndArchiveByClusters(context: context, onMessage: { messages.append($0) }) == nil, "归档进行中重入必须被拒绝")
        vm.isArchivingBatch = false
        #expect(world.m20Docs.allSatisfy { $0.encounter == nil })

        let completion = vm.confirmAndArchiveByClusters(context: context, onMessage: { messages.append($0) })
        #expect(completion != nil)
        #expect(completion?.archivedCount == 15)
        #expect(completion?.keptInInboxCount == 5)
        #expect(completion?.blockedInInboxCount == 0)
        #expect(completion?.hasCreatedEncounter == true)
        #expect(completion?.allUndoReceipts.count == 2, "两次就诊各一份回执，实际 \(completion?.allUndoReceipts.count ?? -1)")

        let allEncounters = try context.fetch(FetchDescriptor<Encounter>()).filter { !$0.isDeleted }
        #expect(allEncounters.count == encCountBefore + 1, "应只新建 1 次就诊")
        let newEnc = try #require(allEncounters.first { $0.id != world.eyeEncounter.id })
        #expect(newEnc.encounterDate?.medicalDateString == "2026-04-22")
        #expect(newEnc.hospital == "云杉示例医院")
        #expect(world.eyeEncounter.documents.count == 9, "已有眼科 = 1 份预先关联 + 8 份本批，实际 \(world.eyeEncounter.documents.count)")
        #expect(newEnc.documents.count == 7)
        #expect(world.m20Docs[15...].allSatisfy { $0.encounter == nil })
        #expect(world.m20Docs.allSatisfy { $0.member?.id == world.memberJia.id })

        // 指标确认状态与候选内容完全不变，原件份数与 40 旧件不动
        #expect(world.m20Docs.map(\.confirmedIndices) == confirmedBefore)
        #expect(world.m20Docs.map(\.rejectedIndices) == rejectedBefore)
        #expect(world.m20Docs.map { ArchiveRepository.decodeSnapshot(of: $0).items } == candItemsBefore)
        #expect(try context.fetchCount(FetchDescriptor<MedicalDocument>()) == totalDocsBefore)
        #expect(try context.fetchCount(FetchDescriptor<ObservationRecord>()) == 0, "分组添加不确认指标、不生成指标记录")
        #expect(world.background40.map { $0.encounter?.id } == bgEncBefore)
        #expect(world.background40.allSatisfy { $0.encounter == nil })

        // 完成后即使再次调用也不重复建就诊、不改动已有归属
        let encAssignmentsBefore2 = world.m20Docs.map { $0.encounter?.id }
        _ = vm.confirmAndArchiveByClusters(context: context, onMessage: { messages.append($0) })
        #expect(world.m20Docs.map { $0.encounter?.id } == encAssignmentsBefore2, "重复确认不得改动已归档归属")
        #expect(try context.fetchCount(FetchDescriptor<Encounter>()) == encCountBefore + 1)
    }

    @Test func t09SubsetSelectionLateOCRAmbiguityAndUnselectedStayUntouched() throws {
        let (_, context, _, world, _) = try makeWorld()
        defer { _ = world.container }
        let repo = ArchiveRepository(context: context)
        let three = [world.m20Docs[0], world.m20Docs[8], world.m20Docs[15]]
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: three, isBatchImport: true))
        vm.loadCandidates(context: context)

        // 只勾 3 份：分组计划只含这 3 份，不碰其余 17 份与 40 旧件
        let encounters = vm.fetchLiveEncounters(context: context, memberID: world.memberJia.id)
        let plan = vm.buildClusterPlan(encounters: encounters)
        let plannedIDs = Set(plan.flatMap(\.docIDs))
        #expect(plannedIDs.isSubset(of: Set(three.map(\.id))))
        #expect(plannedIDs.count == 3)

        // 手改去向后再来晚到 OCR：用户显式选择不被重置
        let firstID = three[0].id
        vm.setChoice(.leaveInInbox, forDocID: firstID)
        try repo.applyOCRWritebackCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-05-09"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "晚到识别医院"),
        ], on: three[0])
        #expect(vm.choice(for: three[0], encounters: encounters) == .leaveInInbox)
        #expect(vm.isChoiceExplicitlySet(for: three[0]))

        // 同日同院两个科室：未显式选择的单据默认留待整理并给出 2 个候选，不自动乱归
        let d3 = ArchiveRepository.parseISODate("2026-03-18")!
        let nephro = Encounter(member: world.memberJia, encounterDate: d3, hospital: "示例医院", department: "内科", kind: .outpatient)
        context.insert(nephro)
        try context.save()
        let freshAmbDoc = world.m20Docs[1] // 02 默认未被 setChoice
        #expect(!vm.isChoiceExplicitlySet(for: freshAmbDoc))
        let allMemberEnc = try context.fetch(FetchDescriptor<Encounter>()).filter { $0.member?.id == world.memberJia.id && !$0.isDeleted }
        let freshVM = DocumentReviewViewModel(session: ReviewSession(docs: [freshAmbDoc], isBatchImport: true))
        freshVM.loadCandidates(context: context)
        #expect(freshVM.choice(for: freshAmbDoc, encounters: allMemberEnc) == .leaveInInbox)
        #expect(freshVM.ambiguousCandidates(for: freshAmbDoc, encounters: allMemberEnc).count == 2)
        #expect(freshVM.archiveHintText(summary: repo.summarizeBatch([freshAmbDoc]), encounters: allMemberEnc)?.contains("暂不替你选") == true)

        // 执行只含 3 份的 VM 分组提交：只处理这 3 份中未留待整理的 2 份，其余 17 + 40 原封不动
        let completion = vm.confirmAndArchiveByClusters(context: context, onMessage: { _ in })
        #expect(completion != nil)
        #expect(three[0].encounter == nil, "显式留待整理的张不被归档")
        #expect(three[1].encounter != nil, "09 属于 4/22 新建分组被归档")
        #expect(three[2].encounter == nil, "16 无日期留在待整理")
        let threeIDs = Set(three.map(\.id))
        for d in world.m20Docs where !threeIDs.contains(d.id) {
            #expect(d.encounter == nil, "未勾选的 \(d.originalFileName) 绝不被处理")
        }
        #expect(world.background40.allSatisfy { $0.encounter == nil })
        #expect(throws: RepositoryError.self) {
            _ = try repo.attachDocuments(documentIDs: [], memberID: world.memberJia.id, toEncounterID: world.eyeEncounter.id)
        }
    }

    @Test func t10SecondGroupWriteFailureAndPreCommitMoveRollbackAndRetry() throws {
        // 场景 A：第二组写入时注入失败 → 第一组已做的内存修改与新就诊一并回滚，重试成功
        let (_, context, store, world, _) = try makeWorld(background40: false)
        defer { _ = world.container }
        let repo = ArchiveRepository(context: context)
        let g1 = ClusterAttachItem(documentIDs: world.m20Docs[0...2].map(\.id), existingEncounterID: world.eyeEncounter.id, date: nil, hospital: nil, diagnosis: nil)
        let g2 = ClusterAttachItem(documentIDs: world.m20Docs[8...10].map(\.id), existingEncounterID: nil, date: ArchiveRepository.parseISODate("2026-04-22"), hospital: "云杉示例医院", diagnosis: nil)
        let encBefore = try context.fetchCount(FetchDescriptor<Encounter>())
        #expect(!context.hasChanges)

        #expect(throws: V10TestInjectedError.self) {
            _ = try repo.attachGroupsAtomically(groups: [g1, g2], memberID: world.memberJia.id, beforeGroupWrite: { idx in
                if idx == 1 { throw V10TestInjectedError.boom }
            })
        }
        #expect(!context.hasChanges, "事务失败后回滚干净不残留脏修改")
        #expect(try context.fetchCount(FetchDescriptor<Encounter>()) == encBefore)
        #expect(world.m20Docs.allSatisfy { $0.encounter == nil })
        for d in world.m20Docs[0...2] { #expect(store.data(for: d.storedFileName) != nil) }

        let receipts = try repo.attachGroupsAtomically(groups: [g1, g2], memberID: world.memberJia.id)
        #expect(receipts.count == 2)
        #expect(receipts.reduce(0) { $0 + $1.addedDocumentIDs.count } == 6)
        #expect(try context.fetchCount(FetchDescriptor<Encounter>()) == encBefore + 1)

        // 场景 B：提交前单份已被移到其它就诊（并发修改已提交）→ 整批回滚、不新建就诊、并发修改保留，修正清单后可重试
        let (_, context2, store2, world2, _) = try makeWorld(background40: false)
        defer { _ = world2.container }
        let repo2 = ArchiveRepository(context: context2)
        let otherDate = ArchiveRepository.parseISODate("2026-02-01")!
        let otherEnc = Encounter(member: world2.memberJia, encounterDate: otherDate, hospital: "另一科室医院", department: "内科", kind: .outpatient)
        context2.insert(otherEnc)
        let movedDoc = world2.m20Docs[9]
        movedDoc.encounter = otherEnc
        try context2.save()

        let g1b = ClusterAttachItem(documentIDs: world2.m20Docs[0...2].map(\.id), existingEncounterID: world2.eyeEncounter.id, date: nil, hospital: nil, diagnosis: nil)
        let g2b = ClusterAttachItem(documentIDs: world2.m20Docs[8...10].map(\.id), existingEncounterID: nil, date: ArchiveRepository.parseISODate("2026-04-22"), hospital: "云杉示例医院", diagnosis: nil)
        let encBefore2 = try context2.fetchCount(FetchDescriptor<Encounter>())
        #expect(throws: RepositoryError.self) {
            _ = try repo2.attachGroupsAtomically(groups: [g1b, g2b], memberID: world2.memberJia.id)
        }
        #expect(movedDoc.encounter?.id == otherEnc.id, "并发移到其它就诊的结果必须保留，不被回滚误杀")
        #expect(world2.m20Docs[0...2].allSatisfy { $0.encounter == nil }, "第一组内存暂存归属随整批回滚")
        #expect(try context2.fetchCount(FetchDescriptor<Encounter>()) == encBefore2, "新建就诊不得残留")
        #expect(!context2.hasChanges)

        let retryG2 = ClusterAttachItem(documentIDs: g2b.documentIDs.filter { $0 != movedDoc.id }, existingEncounterID: nil, date: g2.date, hospital: g2.hospital, diagnosis: nil)
        let retryReceipts = try repo2.attachGroupsAtomically(groups: [g1b, retryG2], memberID: world2.memberJia.id)
        #expect(retryReceipts.reduce(0) { $0 + $1.addedDocumentIDs.count } == 5)
        #expect(movedDoc.encounter?.id == otherEnc.id)
        #expect(world2.m20Docs.allSatisfy { store2.data(for: $0.storedFileName) != nil })

        // 场景 C：最外层 context.save() 提交阶段失败钩子 → 同样整批回滚不留新就诊
        let (_, context3, _, world3, _) = try makeWorld(background40: false, preLinked: false)
        defer { _ = world3.container }
        let repo3 = ArchiveRepository(context: context3)
        let g1c = ClusterAttachItem(documentIDs: world3.m20Docs[0...2].map(\.id), existingEncounterID: world3.eyeEncounter.id, date: nil, hospital: nil, diagnosis: nil)
        let g2c = ClusterAttachItem(documentIDs: world3.m20Docs[8...10].map(\.id), existingEncounterID: nil, date: ArchiveRepository.parseISODate("2026-04-22"), hospital: "云杉示例医院", diagnosis: nil)
        Persistence.beforeSaveHookForTesting = { ctx in if ctx === context3 { throw V10TestInjectedError.boom } }
        defer { Persistence.beforeSaveHookForTesting = nil }
        #expect(throws: V10TestInjectedError.self) {
            _ = try repo3.attachGroupsAtomically(groups: [g1c, g2c], memberID: world3.memberJia.id)
        }
        Persistence.beforeSaveHookForTesting = nil
        #expect(!context3.hasChanges)
        #expect(try context3.fetchCount(FetchDescriptor<Encounter>()) == 1, "只有预置眼科 1 次就诊，新建的不残留")
        #expect(world3.m20Docs.allSatisfy { $0.encounter == nil })
    }

    @Test func t11Undo15Undo14WhenMovedAwayUndoFailureRollbackAndDetailDetach() throws {
        // A. 正常整体撤销 15 份，预先关联不动、新建空就诊保留、指标确认不变、原件可读
        do {
            let (_, context, store, world, _) = try makeWorld()
            defer { _ = world.container }
            let state = AppState()
            state.selectedMemberID = world.memberJia.id
            let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
            vm.loadCandidates(context: context)
            let completion = try #require(vm.confirmAndArchiveByClusters(context: context, onMessage: { _ in }))
            #expect(completion.archivedCount == 15)
            let prompt = UndoAttachmentPrompt(
                message: "", receipt: completion.undoReceipt!, extraReceipts: completion.extraUndoReceipts, generation: 1
            )
            let n = AttachmentActions.undo(prompt, context: context, state: state)
            #expect(n == 15)
            #expect(world.m20Docs.allSatisfy { $0.encounter == nil }, "撤销后 15 份全部退回待整理")
            #expect(world.preLinkedDoc?.encounter?.id == world.eyeEncounter.id, "预先关联的文件不被撤销")
            let liveEncAfterUndo = try context.fetch(FetchDescriptor<Encounter>()).filter { !$0.isDeleted }.count
            #expect(liveEncAfterUndo == 2, "新建的空就诊保留")
            #expect(world.m20Docs[0].confirmedIndices == [ArchiveRepository.decodeSnapshot(of: world.m20Docs[0]).items.count - 1])
            #expect(world.m20Docs[1].rejectedIndices == [ArchiveRepository.decodeSnapshot(of: world.m20Docs[1]).items.count - 1])
            for d in world.m20Docs { #expect(store.data(for: d.storedFileName) != nil) }
        }

        // B. 撤销前手动转走 1 份到其它就诊 → 只撤 14 份并提示 1 份未撤回
        do {
            let (_, context, _, world, _) = try makeWorld()
            defer { _ = world.container }
            let state = AppState()
            state.selectedMemberID = world.memberJia.id
            let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
            vm.loadCandidates(context: context)
            let completion = try #require(vm.confirmAndArchiveByClusters(context: context, onMessage: { _ in }))
            let moved = world.m20Docs[0]
            let otherEnc = Encounter(member: world.memberJia, encounterDate: ArchiveRepository.parseISODate("2026-03-19"), hospital: "另一个医院", kind: .outpatient)
            context.insert(otherEnc)
            try context.save()
            try Persistence.transaction(context) { moved.encounter = otherEnc }

            let prompt = UndoAttachmentPrompt(
                message: "", receipt: completion.undoReceipt!, extraReceipts: completion.extraUndoReceipts, generation: 1
            )
            let n = AttachmentActions.undo(prompt, context: context, state: state)
            #expect(n == 14)
            #expect(moved.encounter?.id == otherEnc.id)
            #expect(world.m20Docs.dropFirst().allSatisfy { $0.encounter == nil })
            #expect(state.toastMessage?.contains("14") == true && state.toastMessage?.contains("1 份已变动未撤回") == true, "实际 toast：\(state.toastMessage ?? "nil")")
        }

        // C. 撤销提交时写失败 → 单事务整笔回滚 15 份仍全部在原就诊，清掉故障重试一次成功
        do {
            let (_, context, _, world, _) = try makeWorld()
            defer { _ = world.container }
            let state = AppState()
            state.selectedMemberID = world.memberJia.id
            let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
            vm.loadCandidates(context: context)
            let completion = try #require(vm.confirmAndArchiveByClusters(context: context, onMessage: { _ in }))
            let prompt = UndoAttachmentPrompt(
                message: "", receipt: completion.undoReceipt!, extraReceipts: completion.extraUndoReceipts, generation: 1
            )
            Persistence.beforeSaveHookForTesting = { ctx in if ctx === context { throw V10TestInjectedError.boom } }
            defer { Persistence.beforeSaveHookForTesting = nil }
            let nFail = AttachmentActions.undo(prompt, context: context, state: state)
            Persistence.beforeSaveHookForTesting = nil
            #expect(nFail == 0)
            #expect(world.m20Docs.prefix(15).allSatisfy { $0.encounter != nil }, "撤销中途失败必须整体回滚，15 份归属不变")
            #expect(!context.hasChanges)
            let nRetry = AttachmentActions.undo(prompt, context: context, state: state)
            #expect(nRetry == 15)
            #expect(world.m20Docs.allSatisfy { $0.encounter == nil })
        }

        // D. 撤销入口消失后仍可从仓储/详情移出，成员切换拒绝跨成员撤销
        do {
            let (_, context, store, world, _) = try makeWorld()
            defer { _ = world.container }
            let state = AppState()
            state.selectedMemberID = world.memberJia.id
            let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
            vm.loadCandidates(context: context)
            let completion = try #require(vm.confirmAndArchiveByClusters(context: context, onMessage: { _ in }))
            let prompt = UndoAttachmentPrompt(
                message: "", receipt: completion.undoReceipt!, extraReceipts: completion.extraUndoReceipts, generation: 1
            )
            let otherMember = FamilyMember(displayName: "丙")
            context.insert(otherMember)
            state.selectedMemberID = otherMember.id
            #expect(AttachmentActions.undo(prompt, context: context, state: state) == 0)
            #expect(world.m20Docs.prefix(15).allSatisfy { $0.encounter != nil })

            state.selectedMemberID = world.memberJia.id
            let d0 = world.m20Docs[0]
            try ArchiveRepository(context: context).detachDocumentFromEncounter(d0)
            #expect(d0.encounter == nil)
            #expect(store.data(for: d0.storedFileName) != nil)
        }
    }

    @Test func t12LockScreenDraftFlushSurvivesLateOCRAndFailedFlushKeepsMemory() throws {
        let (_, context, _, world, _) = try makeWorld(background40: false)
        defer { _ = world.container }
        let doc = world.m20Docs[4]
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: true))
        vm.loadCandidates(context: context)
        let idx = try #require(vm.candidates.firstIndex { $0.kind == .observation })
        let rowID = vm.candidates[idx].id
        vm.candidates[idx].valueNumeric = 9.9
        vm.candidates[idx].provider = "user_picked"
        vm.editingCandidateID = rowID
        vm.updateDraftTitle("锁屏前未保存的血常规命名")

        #expect(vm.hasUnsavedUserCandidateDrafts)
        #expect(vm.saveDraftsOnBackground(context: context))
        #expect(vm.editingCandidateID == rowID, "后台落草稿不应关闭用户正在编辑的行")
        #expect(!vm.hasUnsavedUserCandidateDrafts)
        #expect(!vm.titleDirty)

        // 模拟锁屏期间后台 OCR 完成替换规则项：user_picked 手改不被冲掉
        let repo = ArchiveRepository(context: context)
        try repo.applyOCRWritebackCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-03-18"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "示例医院"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "参考读数5", valueNumeric: 77.7),
            ParsedCandidate(kind: .observation, provider: "rules", name: "新识别指标", valueNumeric: 3.3),
        ], on: doc)
        vm.loadCandidates(context: context)
        let userRow = vm.candidates.first { $0.id == rowID }
        #expect(userRow?.valueNumeric == 9.9, "锁屏落库后的手改值不被 OCR 重排/替换覆盖")
        #expect(userRow?.provider == "user_picked")
        #expect(DocumentDisplayNaming.title(for: doc) == "锁屏前未保存的血常规命名")
        #expect(vm.candidates.contains { $0.name == "新识别指标" })

        // 后台落草稿写失败：内存手改保留、不写全局弹窗错误、hasUnsaved 仍为 true，恢复后重试成功
        let idx2 = try #require(vm.candidates.firstIndex { $0.id == rowID })
        vm.candidates[idx2].valueNumeric = 12.3
        PersistenceErrors.shared.message = nil
        Persistence.beforeSaveHookForTesting = { ctx in if ctx === context { throw V10TestInjectedError.boom } }
        defer { Persistence.beforeSaveHookForTesting = nil; PersistenceErrors.shared.message = nil }
        let okFail = vm.saveDraftsOnBackground(context: context)
        Persistence.beforeSaveHookForTesting = nil
        #expect(!okFail)
        #expect(vm.candidates[idx2].valueNumeric == 12.3)
        #expect(vm.hasUnsavedUserCandidateDrafts)
        #expect(PersistenceErrors.shared.message == nil, "后台静默落草稿失败不得弹全局模态框")
        #expect(vm.confirmError != nil)
        #expect(vm.saveDraftsOnBackground(context: context))
        #expect(!vm.hasUnsavedUserCandidateDrafts)
        #expect(ArchiveRepository.decodeSnapshot(of: doc).items.first { $0.id == rowID }?.valueNumeric == 12.3)
    }

    @Test func t10StaticGuardSaveBeforeLeavingDocumentBlocksPageTurnAndMergeOnBadTitle() throws {
        let (_, context, _, world, _) = try makeWorld(background40: false, preLinked: false)
        defer { _ = world.container }
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: world.m20Docs, isBatchImport: true))
        vm.loadCandidates(context: context)
        vm.updateDraftTitle(String(repeating: "长", count: 61))
        #expect(!vm.saveBeforeLeavingDocument(context: context))
        #expect(!vm.goToRelativeDoc(offset: 1, context: context), "名称超 60 字翻页应被拦截")
    }
}

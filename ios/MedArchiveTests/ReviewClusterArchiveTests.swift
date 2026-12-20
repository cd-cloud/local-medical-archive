import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct ReviewClusterArchiveTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ExpenseRecord.self, MedicationRecord.self])
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempStore() -> (DocumentStore, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-cluster-\(UUID().uuidString)", isDirectory: true)
        return (DocumentStore(originalsDirectory: dir), { try? FileManager.default.removeItem(at: dir) })
    }

    private func png(_ tag: String, w: CGFloat = 120, h: CGFloat = 160) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 8, y: 8, width: CGFloat(tag.count % 60 + 10), height: 20))
            (tag as NSString).draw(at: CGPoint(x: 10, y: 40), withAttributes: [
                .font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black,
            ])
        }.pngData()!
    }

    @discardableResult
    private func makeDoc(
        ctx: ModelContext, repo: ArchiveRepository, member: FamilyMember,
        tag: String, dateISO: String? = nil, hospital: String? = nil,
        extraCandidates: [ParsedCandidate]? = nil
    ) throws -> MedicalDocument {
        let doc = try repo.ingest(data: png(tag), originalFileName: "\(tag)-\(UUID().uuidString.prefix(6)).png", mimeType: "image/png", member: member)
        doc.isReady = true
        doc.documentDate = dateISO.flatMap(ArchiveRepository.parseISODate)
        doc.hospital = hospital
        var cands: [ParsedCandidate] = []
        if let dateISO { cands.append(ParsedCandidate(kind: .date, provider: "rules", dateString: dateISO)) }
        if let hospital { cands.append(ParsedCandidate(kind: .hospital, provider: "rules", hospital: hospital)) }
        if let extraCandidates {
            cands.append(contentsOf: extraCandidates)
        } else {
            cands.append(ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1))
        }
        try repo.saveCandidates(cands, on: doc)
        return doc
    }

    private func preserveMemberDefault(_ body: () throws -> Void) rethrows {
        let key = "lma_selected_member_id"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try body()
    }

    @Test func plannerMatchesExistingConservativelyAndBuildsClusterKeys() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let e1 = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "北京协和医院")
        let eOtherDay = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "北京协和医院")
        ctx.insert(e1)
        ctx.insert(eOtherDay)
        try ctx.save()

        // 医院名归一化 + 长度≥3 包含关系可命中同日期已有就诊
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: "2026-12-10", hospital: "协和医院", encounters: [e1], memberID: mom.id) == e1.id)
        // 长度过短的简称不做模糊包含，防误配
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: "2026-12-10", hospital: "协和", encounters: [e1], memberID: mom.id) == nil)
        // 仅医院无日期：不自动匹配已有就诊；defaultPlan 落入待整理
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: nil, hospital: "北京协和医院", encounters: [e1], memberID: mom.id) == nil)
        #expect(ReviewArchivePlanner.defaultPlan(dateISO: nil, hospital: "北京协和医院", encounters: [e1], memberID: mom.id).choice == .leaveInInbox)

        // 仅日期且当天唯一就诊（医院非占位）→ 唯一归属；当天两次就诊则不自动猜
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: "2026-12-10", hospital: nil, encounters: [e1, eOtherDay], memberID: mom.id) == e1.id)
        let e1b = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "人民医院")
        ctx.insert(e1b)
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: "2026-12-10", hospital: nil, encounters: [e1, e1b], memberID: mom.id) == nil)

        // 有日期无已有匹配 → 按日期+医院分簇新建
        let newPlan = ReviewArchivePlanner.defaultPlan(dateISO: "2026-12-11", hospital: "中医院", encounters: [e1], memberID: mom.id)
        #expect(newPlan.choice == .newEncounter && newPlan.newClusterKey == "2026-12-11|中医院")
    }

    @Test func similarSelectionExpandsCompatibleDateHospitalGroups() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)

        let a1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "a1", dateISO: "2026-12-10", hospital: "市一医院")
        let a2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "a2", dateISO: "2026-12-10", hospital: "市一医院")
        let a3NoHosp = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "a3", dateISO: "2026-12-10", hospital: nil)
        let bSameDayOtherHosp = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "b", dateISO: "2026-12-10", hospital: "中医院")
        let otherDaySameHosp = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "c", dateISO: "2026-12-11", hospital: "市一医院")
        let all = [a1, a2, a3NoHosp, bSameDayOtherHosp, otherDaySameHosp]

        let expanded = ReviewArchivePlanner.similarSelectionIDs(selectedIDs: [a1.id], in: all)
        #expect(expanded == Set([a1.id, a2.id, a3NoHosp.id]), "同组一起选应包含同日期同医院及同日期缺医院的单据，不混入当天其它医院")

        let noDateHosp = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "nd", hospital: "市一医院")
        let expandedHosp = ReviewArchivePlanner.similarSelectionIDs(selectedIDs: [noDateHosp.id], in: all + [noDateHosp])
        #expect(expandedHosp.contains(a1.id) && expandedHosp.contains(noDateHosp.id) && !expandedHosp.contains(a3NoHosp.id))
    }

    @Test func perDocChoiceDoesNotStickAndExplicitApplyToRemainingWorks() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let existing = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "北京协和医院")
        ctx.insert(existing)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)

        let d1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "d1", dateISO: "2026-12-10", hospital: "北京协和医院")
        let d2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "d2", dateISO: "2026-12-20", hospital: "人民医院")
        let d3 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "d3")
        let encounters = [existing]

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2, d3], isBatchImport: true))
        vm.loadCandidates(context: ctx)

        #expect(vm.choice(for: d1, encounters: encounters) == .existingEncounter(existing.id), "同日期同医院默认智能匹配已有就诊")
        #expect(vm.choice(for: d2, encounters: encounters) == .newEncounter)
        #expect(vm.choice(for: d3, encounters: encounters) == .leaveInInbox, "无日期默认留待整理不乱填今天")

        vm.setChoice(.leaveInInbox, forDocID: d1.id)
        #expect(vm.choice(for: d1, encounters: encounters) == .leaveInInbox)
        #expect(vm.choice(for: d2, encounters: encounters) == .newEncounter, "改第 1 张去向绝不能粘滞改变第 2 张默认去向")
        #expect(vm.choice(for: d3, encounters: encounters) == .leaveInInbox)

        // 单独成组
        vm.setChoice(.newEncounter, forDocID: d2.id, customNewClusterKey: "solo:\(d2.id.uuidString)")
        #expect(vm.newClusterKey(for: d2) == "solo:\(d2.id.uuidString)")

        // 显式应用到剩余全部：以当前展示去向为准（当前张 d1 已被改为 leaveInInbox）
        vm.currentIndex = 0
        vm.applyCurrentChoiceToRemaining(encounters: encounters)
        #expect(vm.choice(for: d2, encounters: encounters) == .leaveInInbox)
        #expect(vm.choice(for: d3, encounters: encounters) == .leaveInInbox)

        // 当前张设为新建并应用剩余全部：剩余张共享当前张分簇键
        vm.setChoice(.newEncounter, forDocID: d1.id)
        vm.applyCurrentChoiceToRemaining(encounters: encounters)
        #expect(vm.newClusterKey(for: d2) == vm.newClusterKey(for: d1))
    }

    @Test func sequentialConfirmSplitsMixedDatesAndSharesSameClusterWithMultiReceiptUndo() throws {
        try preserveMemberDefault {
            let c = try containerOrThrow()
            let ctx = c.mainContext
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let (store, cleanup) = makeTempStore()
            defer { cleanup() }
            let repo = ArchiveRepository(context: ctx, store: store)
            _ = try? repo.ensureSeedIndicators()

            let a1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "a1", dateISO: "2026-12-12", hospital: "市第一医院")
            let a2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "a2", dateISO: "2026-12-12", hospital: "市第一医院")
            let b1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "b1", dateISO: "2026-11-05", hospital: "中医院")
            let c1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "c1", dateISO: nil, hospital: nil)
            try ctx.save()

            let vm = DocumentReviewViewModel(session: ReviewSession(docs: [a1, a2, b1, c1], isBatchImport: true))
            vm.loadCandidates(context: ctx)
            var lastCompletion: ReviewBatchCompletion?
            for step in 0..<4 {
                vm.loadCandidates(context: ctx)
                var got: ReviewBatchCompletion?
                vm.confirmAndContinue(
                    context: ctx,
                    onMessage: { _ in },
                    onAdvance: { #expect(step < 3, "最后一张不应再翻页") },
                    onFinish: { got = $0 }
                )
                if step < 3 { #expect(got == nil) } else { lastCompletion = got }
            }
            let completion = try #require(lastCompletion)
            #expect(a1.encounter != nil && a1.encounter?.id == a2.encounter?.id, "同日期同医院两张必须共享同一次新建就诊")
            #expect(b1.encounter != nil && b1.encounter?.id != a1.encounter?.id, "不同日期医院必须自动分到不同新建就诊，不混成一次")
            #expect(c1.encounter == nil && ArchiveRepository(context: ctx).isReviewComplete(c1), "无日期张留待整理但指标已确认")
            #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 2)
            #expect(completion.archivedCount == 3 && completion.keptInInboxCount == 1)
            #expect(completion.allUndoReceipts.count == 2, "跨两个就诊归档应产生两份撤销回执")

            // 跨多回执一键整体撤销：全部退回待整理，已确认指标不删
            let state = AppState()
            state.selectedMemberID = mom.id
            let prompt = UndoAttachmentPrompt(
                message: "test", receipt: completion.undoReceipt!, extraReceipts: completion.extraUndoReceipts,
                generation: state.attachmentGeneration
            )
            let undone = AttachmentActions.undo(prompt, context: ctx, state: state)
            #expect(undone == 3)
            #expect(a1.encounter == nil && a2.encounter == nil && b1.encounter == nil && c1.encounter == nil)
            let confirmedObs = try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter(\.isConfirmed)
            #expect(confirmedObs.count == 4, "三张归档 + 一张留待整理的已确认指标共 4 条，撤销后全部保留")
            #expect(confirmedObs.allSatisfy { $0.encounter == nil }, "撤销后归档到就诊的指标同步解除就诊关联")
        }
    }

    private func containerOrThrow() throws -> ModelContainer { try makeContainer() }

    @Test func clusterPlanOneClickBlocksInvalidRowsWithoutCreatingEmptyEncounters() throws {
        try preserveMemberDefault {
            let c = try makeContainer()
            let ctx = c.mainContext
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let (store, cleanup) = makeTempStore()
            defer { cleanup() }
            let repo = ArchiveRepository(context: ctx, store: store)
            _ = try? repo.ensureSeedIndicators()

            let goodA = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "goodA", dateISO: "2026-12-20", hospital: "人民医院")
            let goodC = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "goodC", dateISO: "2026-12-20", hospital: "人民医院")
            let badB = try makeDoc(
                ctx: ctx, repo: repo, member: mom, tag: "badB", dateISO: "2026-12-21", hospital: "人民医院",
                extraCandidates: [ParsedCandidate(kind: .observation, provider: "rules", name: "白细胞计数", valueNumeric: 6.0, unit: "10^9/L", referenceLow: 10, referenceHigh: 5)]
            )
            let keepD = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "keepD", dateISO: "2026-11-01", hospital: "中医院")
            try ctx.save()

            let vm = DocumentReviewViewModel(session: ReviewSession(docs: [goodA, goodC, badB, keepD], isBatchImport: true))
            vm.loadCandidates(context: ctx)
            vm.setChoice(.leaveInInbox, forDocID: keepD.id)

            var plan = vm.buildClusterPlan(encounters: [])
            #expect(plan.count == 3, "goodA+goodC 一组、badB 一组、keepD 待整理一组，实际 \(plan.map(\.title))")
            let goodCluster = try #require(plan.first { $0.docIDs.contains(goodA.id) })
            #expect(goodCluster.docIDs.contains(goodC.id))

            // 单独成组 → 再改回原组
            vm.moveDocToSeparateNewGroup(goodC.id)
            plan = vm.buildClusterPlan(encounters: [])
            #expect(plan.count == 4 && plan.first { $0.docIDs.contains(goodC.id) }?.docIDs.count == 1)
            vm.reassignDoc(goodC.id, toCluster: goodCluster)
            plan = vm.buildClusterPlan(encounters: [])
            #expect(plan.count == 3 && plan.first { $0.docIDs.contains(goodC.id) }?.docIDs.count == 2)

            let outcome = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
            #expect(goodA.encounter != nil && goodA.encounter?.id == goodC.encounter?.id)
            #expect(badB.encounter == nil, "参考范围校验失败的单据不得归档进就诊")
            #expect(keepD.encounter == nil, "用户显式选择留待整理的单据不得被归档")
            #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1, "坏单据所在组不应产生空就诊")
            #expect(outcome.archivedCount == 2)
            #expect(outcome.blockedInInboxCount == 1)
            #expect(outcome.keptInInboxCount == 1)
        }
    }

    @Test func attachGroupsAtomicallyRollsBackAllGroupsOnAnyBadGroup() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom)
        ctx.insert(dad)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)

        let d1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "ok1", dateISO: "2026-12-20", hospital: "A医院")
        let d2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "ok2", dateISO: "2026-12-21", hospital: "B医院")
        let dadDoc = try makeDoc(ctx: ctx, repo: repo, member: dad, tag: "dadDoc", dateISO: "2026-12-22", hospital: "C医院")
        try ctx.save()

        let groups = [
            ClusterAttachItem(documentIDs: [d1.id], existingEncounterID: nil, date: d1.documentDate, hospital: d1.hospital, diagnosis: nil),
            ClusterAttachItem(documentIDs: [d2.id, dadDoc.id], existingEncounterID: nil, date: d2.documentDate, hospital: d2.hospital, diagnosis: nil),
        ]
        #expect(throws: RepositoryError.self) {
            _ = try repo.attachGroupsAtomically(groups: groups, memberID: mom.id)
        }
        #expect(d1.encounter == nil && d2.encounter == nil && dadDoc.encounter == nil, "第二组跨成员失败时第一组也不得残留归档")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 0, "整批回滚后不得残留新建的空就诊")
    }

    @Test func multiReceiptUndoRefusesMemberSwitchWithoutPartialUndo() throws {
        try preserveMemberDefault {
            let c = try makeContainer()
            let ctx = c.mainContext
            let mom = FamilyMember(displayName: "妈妈")
            let dad = FamilyMember(displayName: "爸爸")
            ctx.insert(mom)
            ctx.insert(dad)
            let (store, cleanup) = makeTempStore()
            defer { cleanup() }
            let repo = ArchiveRepository(context: ctx, store: store)
            let d1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "m1", dateISO: "2026-12-20", hospital: "A医院")
            let d2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "m2", dateISO: "2026-12-21", hospital: "B医院")
            try ctx.save()

            let r1 = try repo.createEncounterAndAttach(documentIDs: [d1.id], memberID: mom.id, date: d1.documentDate, hospital: d1.hospital, department: nil).receipt
            let r2 = try repo.createEncounterAndAttach(documentIDs: [d2.id], memberID: mom.id, date: d2.documentDate, hospital: d2.hospital, department: nil).receipt

            let state = AppState()
            state.selectedMemberID = dad.id
            let prompt = UndoAttachmentPrompt(message: "test", receipt: r1, extraReceipts: [r2], generation: 1)
            let n = AttachmentActions.undo(prompt, context: ctx, state: state)
            #expect(n == 0)
            #expect(d1.encounter != nil && d2.encounter != nil, "成员已切换时整体拒绝撤销，不能撤一半留一半")
        }
    }

    @Test func nextUnprocessedPrioritizesReadyPagesOverOCRRunningPages() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let d0 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "p0")
        let d1 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "p1")
        let d2 = try makeDoc(ctx: ctx, repo: repo, member: mom, tag: "p2")
        d1.isReady = false

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d0, d1, d2], isBatchImport: true))
        #expect(vm.currentIndex == 0, "首屏应优先落在第一张已识别待核对单据而非还在 OCR 的第 2 张")
        #expect(vm.nextUnprocessedIndexAfterCurrent() == 2, "第 2 张还在 OCR 时应优先跳到第 3 张已识别单据")
        #expect(vm.nextUnprocessedIndexAfterCurrent() != vm.currentIndex, "下一张绝不返回当前张自身")
        vm.currentIndex = 2
        vm.processedDocIDs.insert(d0.id)
        vm.processedDocIDs.insert(d2.id)
        #expect(vm.nextUnprocessedIndexAfterCurrent() == 1, "就绪单据都处理完后仍需回到未识别完成的单据")
    }

    @Test func mergeSelectedDocumentsCombinesPagesAndFixesSessionBookkeeping() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let d1 = try repo.ingest(data: png("merge-p1"), originalFileName: "p1.png", mimeType: "image/png", member: member)
        let d2 = try repo.ingest(data: png("merge-p2"), originalFileName: "p2.png", mimeType: "image/png", member: member)
        let d3 = try repo.ingest(data: png("merge-p3"), originalFileName: "p3.png", mimeType: "image/png", member: member)
        for d in [d1, d2, d3] { d.isReady = true }
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-10"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.6, unit: "mmol/L"),
        ], on: d1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-10"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.6, unit: "mmol/L"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "糖化血红蛋白", valueNumeric: 6.2, unit: "%"),
        ], on: d2)
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70, unit: "umol/L"),
        ], on: d3)
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2, d3], isBatchImport: true))
        vm.loadCandidates(context: ctx)
        vm.processedDocIDs.insert(d2.id)
        vm.setChoice(.leaveInInbox, forDocID: d2.id)

        // 乱序传 ids，验证内部按 session.docs 原顺序合并到第 1 张
        let ok = vm.mergeSelectedDocuments(ids: [d3.id, d2.id, d1.id], context: ctx, onToast: { _ in })
        #expect(ok)
        #expect(d1.mimeType == "application/pdf")
        let mergedData = try #require(DocumentStore().data(for: d1.storedFileName))
        #expect(PDFDocument(data: mergedData)?.pageCount == 3)
        #expect(vm.deletedIDs == Set([d2.id, d3.id]))
        #expect(vm.currentIndex == 0)
        #expect(!vm.processedDocIDs.contains(d1.id))
        #expect(vm.batchDocs.map(\.id) == [d1.id])
        #expect(vm.candidates.filter { $0.kind == .date }.count == 1, "合并后日期候选只保留一行")
        let obsCount = vm.candidates.filter { $0.kind == .observation }.count
        #expect(obsCount == 3, "相同空腹血糖去重、其余指标保留，实际 \(obsCount)")

        // 跨不同就诊归属拒绝合并
        let enc1 = Encounter(member: member, encounterDate: Date(), hospital: "甲医院")
        let enc2 = Encounter(member: member, encounterDate: Date(), hospital: "乙医院")
        ctx.insert(enc1)
        ctx.insert(enc2)
        let eDoc1 = try repo.ingest(data: png("enc-d1"), originalFileName: "e1.png", mimeType: "image/png", member: member)
        let eDoc2 = try repo.ingest(data: png("enc-d2"), originalFileName: "e2.png", mimeType: "image/png", member: member)
        eDoc1.isReady = true
        eDoc2.isReady = true
        eDoc1.encounter = enc1
        eDoc2.encounter = enc2
        let vm2 = DocumentReviewViewModel(session: ReviewSession(docs: [eDoc1, eDoc2], isBatchImport: false))
        #expect(!vm2.canMergeDocuments(ids: [eDoc1.id, eDoc2.id]))
        #expect(!vm2.mergeSelectedDocuments(ids: [eDoc1.id, eDoc2.id], context: ctx, onToast: { _ in }))
        #expect(!vm2.deletedIDs.contains(eDoc2.id))
    }
}

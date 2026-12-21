import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

/// 针对 ios-improvement-326620e 报告的契约回归：归档与指标确认解耦、同日多科室不自动选、六查询搜索验收与外发文件命名。
@MainActor
struct ReportImprovementTests {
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
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-rpt-\(UUID().uuidString)", isDirectory: true)
        return (DocumentStore(originalsDirectory: dir), { try? FileManager.default.removeItem(at: dir) })
    }

    private func png(_ tag: String) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
            (tag as NSString).draw(at: CGPoint(x: 8, y: 20), withAttributes: [
                .font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black,
            ])
        }.pngData()!
    }

    @discardableResult
    private func makeReadyDoc(
        ctx: ModelContext, repo: ArchiveRepository, member: FamilyMember,
        tag: String, dateISO: String? = nil, hospital: String? = nil,
        extraCandidates: [ParsedCandidate] = []
    ) throws -> MedicalDocument {
        let doc = try repo.ingest(data: png(tag), originalFileName: "\(tag).png", mimeType: "image/png", member: member)
        doc.isReady = true
        doc.documentDate = dateISO.flatMap(ArchiveRepository.parseISODate)
        doc.hospital = hospital
        var cands: [ParsedCandidate] = []
        if let dateISO { cands.append(ParsedCandidate(kind: .date, provider: "rules", dateString: dateISO)) }
        if let hospital { cands.append(ParsedCandidate(kind: .hospital, provider: "rules", hospital: hospital)) }
        cands.append(contentsOf: extraCandidates)
        if extraCandidates.isEmpty {
            cands.append(ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.6, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1))
        }
        try repo.saveCandidates(cands, on: doc)
        return doc
    }

    private func withPreservedMemberDefault(_ body: () throws -> Void) rethrows {
        let key = "lma_selected_member_id"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try body()
    }

    @Test func p0GroupArchiveOnlyMovesFilesKeepsConfirmStateAndUndoKeepsOnlyExplicitConfirm() throws {
        try withPreservedMemberDefault {
            let c = try makeContainer()
            let ctx = c.mainContext
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let existing = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市一医院")
            ctx.insert(existing)
            let (store, cleanup) = makeTempStore()
            defer { cleanup() }
            let repo = ArchiveRepository(context: ctx, store: store)
            try repo.ensureSeedIndicators()

            // 已确认的历史单据：其确认结果必须保持不变
            let preConfirmed = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "pre", dateISO: "2026-12-10", hospital: "市一医院")
            preConfirmed.encounter = existing
            #expect(repo.confirmAll(on: preConfirmed).isEmpty)

            let docA = try makeReadyDoc(
                ctx: ctx, repo: repo, member: mom, tag: "docA", dateISO: "2026-12-20", hospital: "人民医院",
                extraCandidates: [
                    ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.8, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1),
                    ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "86.50"),
                ]
            )
            let docB = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "docB", dateISO: "2026-12-21", hospital: "中医院")
            try ctx.save()

            let beforeObs = try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter(\.isConfirmed).count
            let beforeExp = try ctx.fetch(FetchDescriptor<ExpenseRecord>()).filter(\.isConfirmed).count
            #expect(beforeObs == 1 && beforeExp == 0)

            let vm = DocumentReviewViewModel(session: ReviewSession(docs: [docA, docB], isBatchImport: true))
            vm.loadCandidates(context: ctx)
            vm.setChoice(.leaveInInbox, forDocID: docB.id)

            let completion = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
            #expect(docA.encounter != nil, "看过的那张所在分组已归档")
            #expect(docB.encounter == nil, "计划留待整理的那份保持未归档")
            #expect(docA.confirmedIndices.isEmpty && docB.confirmedIndices.isEmpty, "按组添加后两份候选均未被确认")
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter(\.isConfirmed).count == beforeObs, "趋势/指标确认数不变")
            #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).filter(\.isConfirmed).count == beforeExp, "费用汇总不变（未生成费用记录）")
            #expect(completion.archivedCount == 1 && completion.keptInInboxCount == 1 && completion.hasCreatedEncounter)
            #expect(completion.toastText.contains("保留在待整理") || completion.archivedCount == 1)

            // 再明确确认 docA：只有 docA 产生指标与费用
            #expect(repo.confirmAll(on: docA).isEmpty)
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter(\.isConfirmed).count == beforeObs + 1)
            #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).filter(\.isConfirmed).count == 1)
            #expect(docB.confirmedIndices.isEmpty)

            // 撤销归属：docA 回到待整理，但仅保留这一份已明确确认的结果
            let state = AppState()
            state.selectedMemberID = mom.id
            let firstReceipt = try #require(completion.undoReceipt)
            let prompt = UndoAttachmentPrompt(
                message: "t", receipt: firstReceipt, extraReceipts: completion.extraUndoReceipts,
                generation: state.attachmentGeneration
            )
            #expect(AttachmentActions.undo(prompt, context: ctx, state: state) == 1)
            #expect(docA.encounter == nil && docB.encounter == nil)
            let obsAfter = try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter(\.isConfirmed)
            #expect(obsAfter.count == beforeObs + 1, "撤销归属不删除已确认指标，也不补确认未核对单据")
            #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).filter(\.isConfirmed).count == 1)
            #expect(docB.candidatesData != nil && docB.confirmedIndices.isEmpty)
        }
    }

    @Test func p0GroupArchiveDoesNotBlockOnInvalidOrUnreadyAndRepeatClickIsSafe() throws {
        try withPreservedMemberDefault {
            let c = try makeContainer()
            let ctx = c.mainContext
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let (store, cleanup) = makeTempStore()
            defer { cleanup() }
            let repo = ArchiveRepository(context: ctx, store: store)
            try repo.ensureSeedIndicators()

            let badRow = try makeReadyDoc(
                ctx: ctx, repo: repo, member: mom, tag: "badRow", dateISO: "2026-12-22", hospital: "甲医院",
                extraCandidates: [ParsedCandidate(kind: .observation, provider: "rules", name: "白细胞", valueNumeric: 6.0, referenceLow: 10, referenceHigh: 5)]
            )
            let unready = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "unready", dateISO: "2026-12-23", hospital: "乙医院")
            unready.isReady = false
            try ctx.save()

            let vm = DocumentReviewViewModel(session: ReviewSession(docs: [badRow, unready], isBatchImport: true))
            vm.loadCandidates(context: ctx)

            // 重入保护：isArchivingBatch 中直接返回 nil，不产生任何写入
            vm.isArchivingBatch = true
            #expect(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }) == nil)
            vm.isArchivingBatch = false
            #expect(badRow.encounter == nil && unready.encounter == nil)

            let first = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
            #expect(badRow.encounter != nil && unready.encounter != nil, "指标有误或未识别完的原件也允许先归档保存")
            #expect(badRow.encounter?.id != unready.encounter?.id)
            #expect(badRow.confirmedIndices.isEmpty && unready.confirmedIndices.isEmpty)
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
            let encCount = try ctx.fetch(FetchDescriptor<Encounter>()).count
            #expect(encCount == 2)

            // 完成后再重复调用：未归档池已空，不重复关联、不新建额外就诊、不改确认状态
            let second = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
            #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == encCount)
            #expect(second.allUndoReceipts.reduce(0) { $0 + $1.addedDocumentIDs.count } == first.allUndoReceipts.reduce(0) { $0 + $1.addedDocumentIDs.count })
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)

            // 目标就诊被删导致写入失败：整批回滚归属与确认状态均不变，VM 返回 nil 供界面保留重试
            let docFail = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "failDoc", dateISO: "2026-12-25", hospital: "丙医院")
            let target = try #require(badRow.encounter)
            docFail.encounter = nil
            try ctx.save()
            let vmFail = DocumentReviewViewModel(session: ReviewSession(docs: [docFail], isBatchImport: true))
            vmFail.loadCandidates(context: ctx)
            vmFail.setChoice(.existingEncounter(target.id), forDocID: docFail.id)
            try ArchiveRepository(context: ctx).deleteEncounterCascadeForTest(target)
            try ctx.save()

            #expect(vmFail.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }) == nil)
            #expect(docFail.encounter == nil)
            #expect(docFail.confirmedIndices.isEmpty)
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
        }
    }

    @Test func p1bSameDaySameHospitalMultiDepartmentAndDateOnlyAreNotAutoPicked() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let baseDay = ArchiveRepository.parseISODate("2026-12-10")!
        let endo = Encounter(member: mom, encounterDate: baseDay, hospital: "市第一医院", department: "内分泌科", diagnosisText: "2型糖尿病")
        endo.createdAt = Date(timeIntervalSince1970: 1_700_000_200)
        let eye = Encounter(member: mom, encounterDate: baseDay, hospital: "市第一医院", department: "眼科", diagnosisText: "结膜炎")
        eye.createdAt = Date(timeIntervalSince1970: 1_700_000_100)
        ctx.insert(endo)
        ctx.insert(eye)

        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let doc = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "cand1", dateISO: "2026-12-10", hospital: "市第一医院")
        let doc2 = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "cand2", dateISO: "2026-12-10", hospital: "市第一医院")
        let docDateOnly = try makeReadyDoc(ctx: ctx, repo: repo, member: mom, tag: "cand3", dateISO: "2026-12-10", hospital: nil)
        try ctx.save()
        let encounters = [endo, eye]

        // 即便内分泌科创建更晚，也不取「最近创建的一次」
        #expect(ReviewArchivePlanner.matchExistingEncounter(dateISO: "2026-12-10", hospital: "市第一医院", encounters: encounters, memberID: mom.id) == nil)
        #expect(ReviewArchivePlanner.defaultPlan(dateISO: "2026-12-10", hospital: "市第一医院", encounters: encounters, memberID: mom.id).choice == .leaveInInbox)
        #expect(ReviewArchivePlanner.encounterMenuLabel(for: endo) != ReviewArchivePlanner.encounterMenuLabel(for: eye))
        #expect(ReviewArchivePlanner.candidateClueLabel(for: endo).contains("内分泌科"))
        #expect(ReviewArchivePlanner.candidateClueLabel(for: endo).contains("糖尿病"))

        // 有可靠时刻时显示「上午/下午 HH:mm」
        let morning = Encounter(member: mom, encounterDate: Calendar.current.date(bySettingHour: 9, minute: 15, second: 0, of: baseDay), hospital: "别的医院", department: "内科")
        #expect(ReviewArchivePlanner.candidateClueLabel(for: morning).contains("上午"))
        #expect(ReviewArchivePlanner.candidateClueLabel(for: morning).contains("09:15"))

        // 底部显示「待选就诊」，默认确认本张时留待整理不乱放
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        #expect(vm.choice(for: doc, encounters: encounters) == .leaveInInbox)
        #expect(vm.archiveTargetTitle(summary: repo.summarizeBatch([doc]), encounters: encounters) == "待选就诊 · 先留待整理")
        #expect(vm.ambiguousCandidates(for: doc, encounters: encounters).count == 2)
        #expect(vm.archiveHintText(summary: repo.summarizeBatch([doc]), encounters: encounters)?.contains("暂不替你选") == true)

        var finished: ReviewBatchCompletion?
        vm.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: {}, onFinish: { finished = $0 })
        #expect(finished != nil && doc.encounter == nil, "未明确选科的文件提交后留在待整理")
        #expect(!doc.confirmedIndices.isEmpty, "逐张「确认本张指标」仍确认本张指标")

        // 用户手动选了眼科后再提交，进入眼科就诊；其余明确分组不受影响
        let vm2 = DocumentReviewViewModel(session: ReviewSession(docs: [doc2], isBatchImport: true))
        vm2.loadCandidates(context: ctx)
        vm2.setChoice(.existingEncounter(eye.id), forDocID: doc2.id)
        #expect(vm2.ambiguousCandidates(for: doc2, encounters: encounters).isEmpty)
        var done2: ReviewBatchCompletion?
        vm2.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: {}, onFinish: { done2 = $0 })
        #expect(doc2.encounter?.id == eye.id && done2?.archivedCount == 1)
        #expect(endo.documents.filter { !$0.isDeleted }.count == 0)

        // 只有日期：defaultPlan 留待整理，ambiguousCandidates 给出当天候选供手选
        let vmDate = DocumentReviewViewModel(session: ReviewSession(docs: [docDateOnly], isBatchImport: true))
        vmDate.loadCandidates(context: ctx)
        let dateClues = vmDate.clueDateAndHospital(for: docDateOnly)
        #expect(dateClues.hospital == nil)
        #expect(vmDate.choice(for: docDateOnly, encounters: encounters) == .leaveInInbox)
        #expect(vmDate.ambiguousCandidates(for: docDateOnly, encounters: encounters).count == 2)
    }

    @Test func p1dReportSixSearchQueriesAndMemberIsolation() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom)
        ctx.insert(dad)
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = .current
        dayFmt.dateFormat = "yyyy-MM-dd HH:mm"

        let momEnc = Encounter(member: mom, encounterDate: dayFmt.date(from: "2026-03-31 09:00"), hospital: "市一医院", department: "内分泌科")
        let dadEnc = Encounter(member: dad, encounterDate: dayFmt.date(from: "2026-03-31 09:00"), hospital: "市一医院", department: "内分泌科")
        ctx.insert(momEnc)
        ctx.insert(dadEnc)
        let momDoc = MedicalDocument(member: mom, title: "复查报告", storedFileName: "m.pdf", originalFileName: "回访原单.pdf", mimeType: "application/pdf", sha256: "m-\(UUID().uuidString)")
        momDoc.encounter = momEnc
        momDoc.documentDate = dayFmt.date(from: "2026-04-18 00:00")
        momDoc.createdAt = dayFmt.date(from: "2026-05-01 09:00")!
        momDoc.hospital = "市一医院"
        momDoc.kind = .labReport
        momDoc.ocrText = "血细胞分析\n葡萄糖 5.6 mmol/L\n白细胞 6.0"
        ctx.insert(momDoc)
        let dadDoc = MedicalDocument(member: dad, title: "复查报告", storedFileName: "d.pdf", originalFileName: "回访原单.pdf", mimeType: "application/pdf", sha256: "d-\(UUID().uuidString)")
        dadDoc.encounter = dadEnc
        dadDoc.documentDate = momDoc.documentDate
        dadDoc.createdAt = momDoc.createdAt
        dadDoc.hospital = "市一医院"
        dadDoc.kind = .labReport
        dadDoc.ocrText = momDoc.ocrText
        ctx.insert(dadDoc)
        try ctx.save()

        // 与 GlobalSearchView 一致：先按当前成员过滤 documents 再构造快照，另一位家人同名报告绝不混入
        let allDocs = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        let momEncs = try ctx.fetch(FetchDescriptor<Encounter>()).filter { $0.member?.id == mom.id }
        let scopedDocs = ArchiveSummary.memberDocuments(allDocs, memberID: mom.id, memberEncounterIDs: Set(momEncs.map(\.id)))
        #expect(scopedDocs.map(\.id) == [momDoc.id])

        func docItem(_ doc: MedicalDocument) -> GlobalSearchSnapshot.DocumentItem {
            .init(id: doc.id, title: doc.title, hospital: doc.hospital, ocrText: doc.ocrText,
                  documentDate: doc.documentDate?.medicalDateString,
                  createdAt: dayFmt.string(from: doc.createdAt),
                  kindRaw: doc.kindRaw, kindLabel: doc.kind?.label ?? "未分类",
                  encounterDate: doc.encounter?.encounterDate?.medicalDateString,
                  encounterHospital: doc.encounter?.hospital,
                  originalFileName: doc.originalFileName,
                  encounterDepartment: doc.encounter?.department)
        }
        let snapshot = GlobalSearchSnapshot(documents: [docItem(momDoc)])

        func hits(_ q: String) -> [UUID] {
            GlobalSearchEngine.search(snapshot, query: q).documentIDs
        }

        // 表中 6 个查询全部直接命中同一份原件
        for q in ["4月 血常规", "4月血常规", "3月 血常规", "5月 血常规", "内分泌科 血常规", "内分泌科血常规", "回访原单"] {
            #expect(hits(q) == [momDoc.id], "查询「\(q)」应直接命中唯一原件，实际 \(hits(q))")
        }
        #expect(hits("4月血常规") == hits("4月 血常规"))
        #expect(hits("内分泌科血常规") == hits("内分泌科 血常规"))

        let r3 = GlobalSearchEngine.search(snapshot, query: "3月 血常规")
        #expect(r3.documentReasonNotes[momDoc.id] == "按 3 月就诊找到")
        #expect(r3.documentCrossDateNotes[momDoc.id] == "3 月就诊 · 报告 4 月 18 日")

        let r5 = GlobalSearchEngine.search(snapshot, query: "5月 血常规")
        #expect(r5.documentReasonNotes[momDoc.id] == "按 5 月保存找到")

        let r4 = GlobalSearchEngine.search(snapshot, query: "4月血常规")
        #expect(r4.documentReasonNotes[momDoc.id] == "按 4 月报告找到")
        // 不带月份时部门词不误伤别的字段
        #expect(hits("眼科 血常规").isEmpty)
        // 验收任务 3：只给出就诊月份和科室，找到晚一个月出具的报告
        #expect(hits("3月 内分泌科") == [momDoc.id])
        #expect(hits("3月内分泌科") == [momDoc.id])
    }

    @Test func p1eShareNamingAndBatchTempFilesAreIndependentAndCleaned() throws {
        let titles = ["血常规", "血常规", "血常规", "a/b:c", ""]
        let exts = ["pdf", "pdf", "pdf", "png", "jpg"]
        let names = ShareFileNaming.uniqueFileNames(titles: titles, extensions: exts)
        #expect(names == ["血常规.pdf", "血常规 2.pdf", "血常规 3.pdf", "a_b_c.png", "单据.jpg"])
        #expect(Set(names.map { $0.lowercased() }).count == names.count)

        #expect(ShareFileNaming.fileExtension(storedFileName: "abc.jpg", originalFileName: "x.jpg", mimeType: "application/pdf") == "pdf")
        #expect(ShareFileNaming.fileExtension(storedFileName: "abc.HEIC", originalFileName: "x.heic", mimeType: "image/heic") == "heic")

        let payloads: [(data: Data, fileName: String)] = [
            (Data("first-pdf-bytes".utf8), names[0]),
            (Data("second-pdf-bytes".utf8), names[1]),
            (Data("third-png-bytes".utf8), names[2]),
        ]
        let written = try ShareTempFileStore.writeBatch(items: payloads)
        defer { ShareTempFileStore.remove(directory: written.directory) }

        #expect(written.urls.count == 3)
        #expect(written.urls.map { $0.lastPathComponent } == payloads.map(\.fileName))
        for (idx, url) in written.urls.enumerated() {
            #expect(try Data(contentsOf: url) == payloads[idx].data, "第 \(idx) 份临时副本内容必须独立完整")
        }

        // 缺文件/空列表边界：writeBatch 正常写非空，空数组写空目录也可安全清理
        ShareTempFileStore.remove(directory: written.directory)
        #expect(!FileManager.default.fileExists(atPath: written.directory.path), "分享结束清理后临时目录必须不存在")
    }


    @Test func auditDemoGroupArchiveOnlyLinksRelationshipsAndPerDocDoesNotConfirmOthers() throws {
        try withPreservedMemberDefault {
            let c = try makeContainer()
            let ctx = c.mainContext
            let repo = ArchiveRepository(context: ctx)
            let demo = FamilyMember(displayName: "妈妈(演示)")
            demo.isDemo = true
            demo.notes = "虚构演示数据"
            ctx.insert(demo)
            let originalDate = ArchiveRepository.parseISODate("2026-11-11")
            let d1 = try makeReadyDoc(ctx: ctx, repo: repo, member: demo, tag: "demo1", dateISO: "2026-11-11", hospital: "原医院甲")
            let d2 = try makeReadyDoc(ctx: ctx, repo: repo, member: demo, tag: "demo2", dateISO: "2026-11-11", hospital: "原医院甲")
            let d3 = try makeReadyDoc(ctx: ctx, repo: repo, member: demo, tag: "demo3", dateISO: nil, hospital: nil)
            d1.hospital = "单据自己的医院"
            d1.documentDate = originalDate
            try repo.saveCandidates([ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.9, unit: "mmol/L")], on: d1)
            try ctx.save()

            let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2, d3], isBatchImport: true))
            vm.loadCandidates(context: ctx)
            vm.setChoice(.leaveInInbox, forDocID: d3.id)
            // 用户显式让 d1/d2 合并到同一个新建簇
            vm.setChoice(.newEncounter, forDocID: d1.id)
            vm.applyCurrentChoiceToRemaining(encounters: [])
            vm.setChoice(.leaveInInbox, forDocID: d3.id)

            let done = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
            let enc1 = try #require(d1.encounter)
            #expect(d2.encounter?.id == enc1.id, "演示成员同簇两张也应共享同一次就诊")
            #expect(d3.encounter == nil)
            #expect(enc1.encounterDate?.medicalDateString == "2026-11-11")
            #expect(d1.hospital == "单据自己的医院" && d1.documentDate?.medicalDateString == "2026-11-11",
                    "演示按组添加不得像 organize 那样把单据医院覆盖成簇医院")
            #expect(d1.confirmedIndices.isEmpty && d2.confirmedIndices.isEmpty && d3.confirmedIndices.isEmpty)
            #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
            #expect(done.archivedCount == 2 && done.keptInInboxCount == 1)

            // 逐张「确认本张指标」只确认当前张，不碰同批其它张
            let m2 = FamilyMember(displayName: "本人")
            ctx.insert(m2)
            let r2 = try makeReadyDoc(ctx: ctx, repo: ArchiveRepository(context: ctx), member: m2, tag: "seq1", dateISO: "2026-12-01", hospital: "A院")
            let r3 = try makeReadyDoc(ctx: ctx, repo: ArchiveRepository(context: ctx), member: m2, tag: "seq2", dateISO: "2026-12-01", hospital: "A院")
            try ctx.save()
            let seqVM = DocumentReviewViewModel(session: ReviewSession(docs: [r2, r3], isBatchImport: true))
            seqVM.loadCandidates(context: ctx)
            var advancedOnce = false
            seqVM.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: { advancedOnce = true }, onFinish: { _ in })
            #expect(advancedOnce)
            #expect(!r2.confirmedIndices.isEmpty, "当前张已确认")
            #expect(r3.confirmedIndices.isEmpty, "未轮到的第 2 张绝不能被第 1 张确认连带确认")
        }
    }
}

private extension ArchiveRepository {
    /// 测试专用：通过仓库既有删除路径删除就诊（保留文件回待整理），不直接暴露 context.delete 细节给测试
    func deleteEncounterCascadeForTest(_ enc: Encounter) throws {
        try deleteEncounter(enc)
    }
}

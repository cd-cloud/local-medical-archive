import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct ArchitectureBaselineTests {
    private func makeMemoryContainer() throws -> ModelContainer {
        let schema = Schema(versionedSchema: MedArchiveSchemaV1.self)
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        return container
    }

    @Test func schemaV1OnDiskStoreReopensThroughMigrationPlanWithoutDataLoss() throws {
        #expect(MedArchiveSchemaV1.models.count == 8, "新增或修改 @Model 时必须同步评估 Schema 版本与迁移计划")
        #expect(MedArchiveMigrationPlan.schemas.count == 1)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lma-schema-v1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("default.store")
        let schema = Schema(versionedSchema: MedArchiveSchemaV1.self)

        let memberID = UUID()
        let encounterID = UUID()
        let docID = UUID()
        let obsID = UUID()
        let expID = UUID()
        let medID = UUID()

        do {
            let container = try ModelContainer(
                for: schema, migrationPlan: MedArchiveMigrationPlan.self,
                configurations: [ModelConfiguration(schema: schema, url: storeURL)]
            )
            let ctx = container.mainContext
            ctx.autosaveEnabled = false
            let repo = ArchiveRepository(context: ctx)
            try repo.ensureSeedIndicators()
            let member = FamilyMember(displayName: "迁移测试成员", birthYear: 1965, notes: "青霉素过敏")
            member.id = memberID
            ctx.insert(member)
            let enc = Encounter(
                member: member, encounterDate: ArchiveRepository.parseISODate("2026-10-01"),
                hospital: "迁移测试医院", department: "心内科", kind: .outpatient,
                diagnosisText: "高血压", summaryText: "定期复查"
            )
            enc.id = encounterID
            ctx.insert(enc)
            let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
                UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 40))
            }.pngData()!
            let doc = try repo.ingest(data: png, originalFileName: "baseline.png", mimeType: "image/png", member: member)
            doc.id = docID
            doc.encounter = enc
            doc.isReady = true
            doc.recognitionError = nil
            try repo.saveCandidates([
                ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-10-01"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L")
            ], on: doc)
            #expect(repo.confirmAll(on: doc).isEmpty)
            let obs = try #require(ctx.fetch(FetchDescriptor<ObservationRecord>()).first)
            obs.id = obsID
            let exp = ExpenseRecord(encounter: enc, expenseDate: enc.encounterDate, totalCents: 12345, selfPayCents: 2345, insurancePaidCents: 10000, reimbursedCents: 500, status: .reimbursed, document: doc)
            exp.id = expID
            ctx.insert(exp)
            let med = MedicationRecord(member: member, drugName: "苯磺酸氨氯地平片", dosage: "5mg", frequency: "每日1次", durationText: "长期", startDate: enc.encounterDate, isActive: true, notes: "晨起服用", document: doc, encounter: enc)
            med.id = medID
            ctx.insert(med)
            let tag = try repo.findOrCreateCondition(name: "高血压")
            tag.encounterIDs = [encounterID]
            tag.documentIDs = [docID]
            try Persistence.transaction(ctx) {}
        }

        // 从同一磁盘文件重新打开容器，验证全部 8 类实体、关系与标量字段完整无损，且重开后可继续正常事务写入
        let reopened = try ModelContainer(
            for: schema, migrationPlan: MedArchiveMigrationPlan.self,
            configurations: [ModelConfiguration(schema: schema, url: storeURL)]
        )
        let ctx = reopened.mainContext
        let member = try #require(ctx.fetch(FetchDescriptor<FamilyMember>()).first)
        #expect(member.id == memberID && member.birthYear == 1965 && member.notes == "青霉素过敏")
        let enc = try #require(ctx.fetch(FetchDescriptor<Encounter>()).first)
        #expect(enc.id == encounterID && enc.hospital == "迁移测试医院" && enc.kind == .outpatient)
        let doc = try #require(ctx.fetch(FetchDescriptor<MedicalDocument>()).first)
        #expect(doc.id == docID && doc.encounter?.id == encounterID && doc.isReady)
        let obs = try #require(ctx.fetch(FetchDescriptor<ObservationRecord>()).first)
        #expect(obs.id == obsID && obs.valueNumeric == 5.5 && obs.indicator?.canonicalName == "空腹血糖")
        let exp = try #require(ctx.fetch(FetchDescriptor<ExpenseRecord>()).first)
        #expect(exp.id == expID && exp.totalCents == 12345 && exp.status == .reimbursed)
        let med = try #require(ctx.fetch(FetchDescriptor<MedicationRecord>()).first)
        #expect(med.id == medID && med.drugName == "苯磺酸氨氯地平片" && med.notes == "晨起服用")
        let tag = try #require(ctx.fetch(FetchDescriptor<ConditionTag>()).first { $0.name == "高血压" })
        #expect(tag.encounterIDs == [encounterID] && tag.documentIDs == [docID])

        #expect(Persistence.update(ctx, { member.notes = "更新后的备注" }))
        #expect(member.notes == "更新后的备注")
        try? ArchiveRepository(context: ctx).deleteMember(member)
        try? ctx.save()
    }

    @Test func reviewViewModelDrivesBatchConfirmMergeAndArchiveFlow() throws {
        let container = try makeMemoryContainer()
        let ctx = container.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let png1 = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { _ in
            UIColor.red.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }.pngData()!
        let png2 = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { _ in
            UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }.pngData()!
        let d1 = try repo.ingest(data: png1, originalFileName: "p1.png", mimeType: "image/png", member: member)
        let d2 = try repo.ingest(data: png2, originalFileName: "p2.png", mimeType: "image/png", member: member)
        for d in [d1, d2] {
            d.isReady = true
            try repo.saveCandidates([
                ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-08"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1, flag: "↑")
            ], on: d)
        }

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        #expect(vm.currentIndex == 0)
        vm.loadCandidates(context: ctx)
        #expect(vm.prioritizedIndices.count == 2, "异常指标应与日期一起置顶，不进折叠区")
        #expect(vm.normalObservationIndices.isEmpty)

        var advanced = false
        vm.confirmAll(context: ctx) { advanced = true }
        #expect(advanced)
        vm.handleCurrentDocCompleted(context: ctx, onToast: { _ in }, onDismiss: {}, onSingleFinished: nil)
        #expect(vm.currentIndex == 1, "确认完第 1 张应自动切到第 2 张")
        #expect(vm.canMergeWithPrevious)

        vm.mergeWithPrevious(context: ctx) { _ in }
        #expect(vm.currentIndex == 0, "合并后应回到第 1 张")
        #expect(vm.deletedIDs.contains(d2.id))
        #expect(vm.candidates.count == 2, "同指纹候选合并去重")

        var dismissed = false
        vm.handleCurrentDocCompleted(context: ctx, onToast: { _ in }, onDismiss: { dismissed = true }, onSingleFinished: nil)
        #expect(dismissed)
        let encounters = try ctx.fetch(FetchDescriptor<Encounter>())
        #expect(encounters.count == 1)
        #expect(encounters[0].documents.count == 1 && encounters[0].documents[0].id == d1.id)
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 1)
    }

    @Test func reviewViewModelSkipsRetiredCandidateKindsWithoutShiftingConfirmedIndices() throws {
        let container = try makeMemoryContainer()
        let ctx = container.mainContext
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
            UIColor.gray.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.pngData()!
        let doc = try ArchiveRepository(context: ctx).ingest(data: png, originalFileName: "legacy.png", mimeType: "image/png", member: member)
        doc.isReady = true
        let legacyJSON = """
        [
          {"kind":"action_item","provider":"legacy","name":"3个月后复查"},
          {"kind":"observation","provider":"rules","name":"肌酐","valueNumeric":70,"unit":"umol/L"},
          {"kind":"date","provider":"rules","dateString":"2026-09-01"}
        ]
        """
        doc.candidatesData = Data(legacyJSON.utf8)
        doc.confirmedIndices = [1]
        try ctx.save()

        // 只读路径（init / isReviewComplete / candidates / summarizeBatch）必须零副作用，绝不在渲染期修改模型
        let idx = DocumentReviewViewModel.initialIndex(for: [doc])
        #expect(idx == 0)
        let repo = ArchiveRepository(context: ctx)
        #expect(repo.candidates(of: doc).count == 2)
        #expect(!repo.isReviewComplete(doc))
        _ = repo.summarizeBatch([doc])
        #expect(doc.confirmedIndices == [1], "纯读取不得改写模型下标")
        #expect(doc.candidatesData == Data(legacyJSON.utf8), "纯读取不得改写原始 candidatesData")
        #expect(!ctx.hasChanges, "纯读取不得弄脏 ModelContext")

        // 核对页显式加载时才在事务中持久化修复
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        #expect(vm.candidates.count == 2, "已下线候选类型应被容错跳过")
        #expect(doc.confirmedIndices == [0], "显式加载后原确认下标准确重映射并落盘")
        #expect(vm.pendingIndices == [1])
    }

    @Test func backupRoundTripWithRetiredCandidateKindPreservesReviewStateAndDates() async throws {
        let src = try makeMemoryContainer()
        let srcCtx = src.mainContext
        let repo = ArchiveRepository(context: srcCtx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        srcCtx.insert(member)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
            UIColor.systemTeal.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 30, height: 30))
        }.pngData()!
        let doc = try repo.ingest(data: png, originalFileName: "legacy-backup.png", mimeType: "image/png", member: member)
        doc.isReady = true
        doc.ocrText = "某医院检验报告单\n肌酐 68.5 umol/L"
        doc.documentDate = ArchiveRepository.parseISODate("2026-11-20")
        let legacyJSON = """
        [
          {"kind":"action_item","provider":"legacy","name":"3个月后复查"},
          {"kind":"observation","provider":"rules","name":"肌酐","valueNumeric":68.5,"unit":"umol/L"},
          {"kind":"date","provider":"rules","dateString":"2026-11-20"}
        ]
        """
        doc.candidatesData = Data(legacyJSON.utf8)
        doc.confirmedIndices = [1, 2]
        let ind = try repo.findOrCreateIndicator(name: "肌酐")
        let obsDate = try #require(ArchiveRepository.parseISODate("2026-11-20"))
        srcCtx.insert(ObservationRecord(member: member, indicator: ind, observedAt: obsDate, valueNumeric: 68.5, unit: "umol/L", document: doc))
        try srcCtx.save()

        let url = try await BackupService(context: srcCtx).exportBackup(password: "pw-legacy")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)

        let dst = try makeMemoryContainer()
        let dstCtx = dst.mainContext
        _ = try await BackupService(context: dstCtx).importBackup(archiveData: data, password: "pw-legacy")
        let restoredDoc = try #require(dstCtx.fetch(FetchDescriptor<MedicalDocument>()).first)
        let dstRepo = ArchiveRepository(context: dstCtx)
        #expect(dstRepo.candidates(of: restoredDoc).count == 2, "备份导出不得因旧字段丢弃整张单据候选")
        #expect(restoredDoc.confirmedIndices == [0, 1], "恢复后已确认下标必须完整保留")
        #expect(dstRepo.isReviewComplete(restoredDoc), "恢复后已核对单据不得退回待核对")
        let restoredObs = try #require(dstCtx.fetch(FetchDescriptor<ObservationRecord>()).first)
        #expect(restoredObs.observedAt.medicalDateString == "2026-11-20", "指标检测日期往返后必须保持不变")
        try? dstRepo.deleteMember(dstCtx.fetch(FetchDescriptor<FamilyMember>()).first!)
        try? dstCtx.save()
    }

    @Test func searchSnippetKeepsWholeMatchingLineAndChartDomainTightens() throws {
        let ocr = """
        糖化血红蛋白 7.8 ↑ % 4.0-6.0
        空腹血糖 8.72 ↑ mmol/L 3.9-6.1
        肌酐 68.5 umol/L 41-81
        """
        let snip = try #require(GlobalSearchEngine.snippet(for: ocr, matching: "血糖"))
        #expect(snip == "空腹血糖 8.72 ↑ mmol/L 3.9-6.1", "摘要应保留完整命中行，不得把上一行的 7.8 截断拼进来")
        #expect("2型糖尿病; 高血压2级".medicalDiagnosisDisplay == "2型糖尿病 · 高血压2级")

        let longLine = String(repeating: "门诊病历主诉内容", count: 10)
            + "空腹血糖 7.2 mmol/L"
            + String(repeating: "后续随访记录内容", count: 20)
        let longOCR = "第一行：一般检查未见明显异常\n" + longLine
        let longSnip = try #require(GlobalSearchEngine.snippet(for: longOCR, matching: "血糖"))
        #expect(longSnip.hasPrefix("…") && longSnip.hasSuffix("…"))
        #expect(longSnip.contains("空腹血糖 7.2 mmol/L"))
        #expect(!longSnip.contains("第一行"), "超长单行截取不得跨行混入上一行，也不得因跨字符串索引崩溃")

        let domain = try #require(IndicatorUnitChart.yAxisDomain(
            values: [9.6, 9.1, 8.72], reference: (3.9, 6.1)
        ))
        #expect(domain.lowerBound > 2.5 && domain.lowerBound < 3.9, "Y 轴下限应贴近参考范围而非留大片空白")
        #expect(domain.upperBound > 9.6 && domain.upperBound < 10.8)
    }

    @Test func demoArchiveProvidesRichTimelineAndCheckupComparison() throws {
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let demo = try repo.loadDemoIfNeeded()
        let encounters = try ctx.fetch(FetchDescriptor<Encounter>()).filter { $0.member?.id == demo.id }
        #expect(encounters.count == 5, "演示档案应包含 3 次门诊 + 2 次体检，时间线更丰满")
        let checkups = encounters.filter { $0.kind == .checkup }.sorted { ($0.encounterDate ?? .distantPast) < ($1.encounterDate ?? .distantPast) }
        #expect(checkups.count == 2)
        let obs = try ctx.fetch(FetchDescriptor<ObservationRecord>())
        func snapshot(_ enc: Encounter) -> CheckupSideSnapshot {
            let items = obs.filter { $0.encounter?.id == enc.id }.map {
                CheckupSideSnapshot.Item(
                    indicatorID: $0.indicator!.id, indicatorName: $0.indicator!.canonicalName,
                    valueNumeric: $0.valueNumeric, valueText: $0.valueText, unit: $0.unit,
                    referenceLow: $0.referenceLow, referenceHigh: $0.referenceHigh,
                    referenceText: $0.referenceText, observedAt: $0.observedAt
                )
            }
            return CheckupSideSnapshot(encounterID: enc.id, date: enc.encounterDate, hospital: enc.hospital,
                                       diagnosisText: enc.diagnosisText, summaryText: enc.summaryText, items: items)
        }
        let result = CheckupComparisonEngine.compare(previous: snapshot(checkups[0]), current: snapshot(checkups[1]))
        #expect(result.highlighted.contains { $0.changeKind == .resolvedAbnormal }, "演示体检对比应包含已恢复正常项")
        #expect(result.highlighted.contains { $0.changeKind == .newlyAbnormal }, "演示体检对比应包含新出现异常项")
        #expect(!result.stable.isEmpty, "演示体检对比应包含稳定项")
        try? repo.deleteMember(demo)
    }

    @Test func bundledIndicatorCatalogMatchesGeneratedFallback() throws {
        let url = try #require(Bundle.main.url(forResource: "indicators", withExtension: "json"))
        let bundled = try JSONDecoder().decode([IndicatorSeed].self, from: Data(contentsOf: url))
        #expect(bundled.count == indicatorCatalogFallback.count)
        #expect(bundled.map(\.canonical) == indicatorCatalogFallback.map(\.canonical))
    }

    @Test func archiveSummaryUnifiesExpenseDedupAbnormalCountsAndDocumentGroups() throws {
        let container = try makeMemoryContainer()
        let ctx = container.mainContext
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let enc = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-11-01"), hospital: "某医院")
        ctx.insert(enc)
        let ind = IndicatorDefinition(categoryName: "尿常规", canonicalName: "尿蛋白")
        ctx.insert(ind)
        let normalInd = IndicatorDefinition(categoryName: "尿常规", canonicalName: "尿潜血")
        ctx.insert(normalInd)

        // 同一费用同时出现在就诊与单据两路查询中时必须只计一次
        let e1 = ExpenseRecord(encounter: enc, expenseDate: enc.encounterDate, totalCents: 10000, selfPayCents: 3000, insurancePaidCents: 7000, reimbursedCents: 1000)
        let e2 = ExpenseRecord(encounter: enc, expenseDate: ArchiveRepository.parseISODate("2025-06-01"), totalCents: 5000)
        ctx.insert(e1); ctx.insert(e2)
        let dedup = ArchiveSummary.uniqueByID([e1, e2], [e1], id: \.id)
        #expect(dedup.count == 2)
        let totals = ArchiveSummary.expenseTotals(dedup)
        #expect(totals.total == 15000 && totals.selfPay == 3000 && totals.insurancePaid == 7000 && totals.reimbursed == 1000)
        #expect(ArchiveSummary.yearExpenseTotal(dedup, year: 2026) == 10000)
        #expect(ArchiveSummary.availableExpenseYears(dedup) == [2026, 2025])

        // 定性 ++ 计入异常，(-) 不计入
        let abnObs = ObservationRecord(member: member, indicator: ind, observedAt: Date(), valueText: "++", encounter: enc)
        let normObs = ObservationRecord(member: member, indicator: normalInd, observedAt: Date(), valueText: "(-)", encounter: enc)
        ctx.insert(abnObs); ctx.insert(normObs)
        #expect(ArchiveSummary.abnormalCountsByEncounter([abnObs, normObs]) == [enc.id: 1])

        // 附件分类统计与分组阈值
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        let repo = ArchiveRepository(context: ctx)
        let d1 = try repo.ingest(data: png, originalFileName: "a.png", mimeType: "image/png", member: member)
        d1.kind = .labReport
        let d2 = try repo.ingest(data: png + Data([0x01]), originalFileName: "b.png", mimeType: "image/png", member: member)
        d2.kind = .invoice
        let d3 = try repo.ingest(data: png + Data([0x02]), originalFileName: "c.png", mimeType: "image/png", member: member)
        d3.kind = .prescription
        let small = ArchiveSummary.documentGroups([d1, d2, d3])
        #expect(!small.shouldGroupByCategory, "不超过 3 份单据时不强制分组")
        #expect(small.kindCounts.map(\.count) == [1, 1, 1])
        let d4 = try repo.ingest(data: png + Data([0x03]), originalFileName: "d.png", mimeType: "image/png", member: member)
        d4.kind = .labReport
        let grouped = ArchiveSummary.documentGroups([d1, d2, d3, d4])
        #expect(grouped.shouldGroupByCategory, "超过 3 份且跨大类时自动分组")
        #expect(grouped.kindCounts.first { $0.kind == .labReport }?.count == 2)
        try? repo.deleteMember(member)
    }

    @Test func memberScopedSummaryFiltersPreserveCrossMemberIsolation() throws {
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let m1 = FamilyMember(displayName: "本人")
        let m2 = FamilyMember(displayName: "家人")
        ctx.insert(m1); ctx.insert(m2)
        let enc1 = Encounter(member: m1, encounterDate: ArchiveRepository.parseISODate("2026-11-01"), hospital: "甲医院")
        let enc2 = Encounter(member: m2, encounterDate: ArchiveRepository.parseISODate("2026-11-02"), hospital: "乙医院")
        ctx.insert(enc1); ctx.insert(enc2)

        let png = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }.pngData()!
        let repo = ArchiveRepository(context: ctx)
        let inboxDoc1 = try repo.ingest(data: png, originalFileName: "m1.png", mimeType: "image/png", member: m1)
        let legacyDoc1 = try repo.ingest(data: png + Data([1]), originalFileName: "m1-legacy.png", mimeType: "image/png", member: m1)
        legacyDoc1.member = nil
        legacyDoc1.encounter = enc1
        let doc2 = try repo.ingest(data: png + Data([2]), originalFileName: "m2.png", mimeType: "image/png", member: m2)

        let expEnc1 = ExpenseRecord(encounter: enc1, expenseDate: enc1.encounterDate, totalCents: 12000)
        let expDoc1 = ExpenseRecord(encounter: nil, expenseDate: enc1.encounterDate, totalCents: 3000, document: inboxDoc1)
        let expBoth1 = ExpenseRecord(encounter: enc1, expenseDate: enc1.encounterDate, totalCents: 5000, document: legacyDoc1)
        let expOther = ExpenseRecord(encounter: enc2, expenseDate: enc2.encounterDate, totalCents: 99000, document: doc2)
        ctx.insert(expEnc1); ctx.insert(expDoc1); ctx.insert(expBoth1); ctx.insert(expOther)

        let encIDs1 = Set([enc1.id])
        let scopedExp = ArchiveSummary.memberExpenses([expEnc1, expDoc1, expBoth1, expOther], memberID: m1.id, memberEncounterIDs: encIDs1)
        #expect(Set(scopedExp.map { $0.id }) == Set([expEnc1.id, expDoc1.id, expBoth1.id]), "就诊费用与待整理发票费用都应归入本人，且排除其他成员")
        #expect(ArchiveSummary.memberExpenses([expEnc1], memberID: nil, memberEncounterIDs: []).isEmpty)

        let scopedDocs = ArchiveSummary.memberDocuments([inboxDoc1, legacyDoc1, doc2], memberID: m1.id, memberEncounterIDs: encIDs1)
        #expect(Set(scopedDocs.map { $0.id }) == Set([inboxDoc1.id, legacyDoc1.id]), "直接归属成员或挂在成员就诊下的单据都应可见")
        #expect(ArchiveSummary.memberDocuments([inboxDoc1], memberID: nil, memberEncounterIDs: []).isEmpty)
        try? repo.deleteMember(m1)
        try? repo.deleteMember(m2)
    }
}

import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct ArchitectureBaselineTests {
    private func makeMemoryContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        return container
    }

    @Test func currentSchemaOnDiskStoreReopensWithoutDataLossAndSupportsCollections() throws {
        #expect(MedArchiveSchema.models.count == 9, "新增或修改 @Model 时必须同步评估 Schema 与轻量迁移测试")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lma-schema-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("default.store")
        let schema = MedArchiveSchema.make()

        let memberID = UUID()
        let encounterID = UUID()
        let docID = UUID()
        let obsID = UUID()
        let expID = UUID()
        let medID = UUID()

        do {
            let container = try ModelContainer(
                for: schema,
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

        do {
            let reopened = try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, url: storeURL)]
            )
            let ctx = reopened.mainContext
            let member = try #require(ctx.fetch(FetchDescriptor<FamilyMember>()).first)
            #expect(member.id == memberID && member.birthYear == 1965 && member.notes == "青霉素过敏")
            let enc = try #require(ctx.fetch(FetchDescriptor<Encounter>()).first)
            #expect(enc.id == encounterID && enc.hospital == "迁移测试医院" && enc.kind == .outpatient)
            #expect(enc.collection == nil)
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

            let repo = ArchiveRepository(context: ctx)
            let coll = try repo.createCollection(name: "心内科复查", member: member)
            try repo.assignEncounterToCollection(enc, to: coll)
            try ctx.save()
            #expect(enc.collection?.id == coll.id)
        }

        // 第二次重开验证事项关系已真实落盘，且删除成员时级联清理事项而不残留孤儿分组
        do {
            let reopened2 = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: storeURL)])
            let ctx2 = reopened2.mainContext
            let coll = try #require(ctx2.fetch(FetchDescriptor<CareCollection>()).first)
            #expect(coll.name == "心内科复查" && coll.orderedLiveEncounters.count == 1)
            let member = try #require(ctx2.fetch(FetchDescriptor<FamilyMember>()).first)
            try ArchiveRepository(context: ctx2).deleteMember(member)
            #expect(try ctx2.fetch(FetchDescriptor<CareCollection>()).isEmpty)
            #expect(try ctx2.fetch(FetchDescriptor<Encounter>()).isEmpty)
        }
    }

    @Test func productionBuildV1StoreFixtureLightweightMigratesWithoutDataLoss() throws {
        let bundle = Bundle(for: BundleFixtureToken.self)
        let fixtureURL = try #require(
            bundle.url(forResource: "schema_v1_baseline", withExtension: "sqlite")
                ?? bundle.url(forResource: "schema_v1_baseline", withExtension: "sqlite", subdirectory: "Fixtures"),
            "缺少真实 V1 迁移基线库 Fixtures/schema_v1_baseline.sqlite"
        )
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lma-v1-migrate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("default.store")
        try FileManager.default.copyItem(at: fixtureURL, to: storeURL)

        let schema = MedArchiveSchema.make()
        do {
            // 不传自定义 migrationPlan：走 SwiftData 自动轻量迁移，为新增 CareCollection 表与 Encounter.collection 可空外键建列
            let migrated = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: storeURL)])
            let ctx = migrated.mainContext
            ctx.autosaveEnabled = false

            let member = try #require(try ctx.fetch(FetchDescriptor<FamilyMember>()).first { $0.displayName == "迁移样本妈妈" })
            #expect(member.birthYear == 1968)
            let encs = try ctx.fetch(FetchDescriptor<Encounter>())
            #expect(encs.count == 2, "V1 老库两次就诊必须完整保留，实际 \(encs.count)")
            #expect(encs.allSatisfy { $0.collection == nil && $0.hospital == "样本市第一医院" })
            let doc = try #require(try ctx.fetch(FetchDescriptor<MedicalDocument>()).first { $0.title == "术前血常规" })
            #expect(doc.encounter != nil && doc.isReady)
            let obs = try #require(try ctx.fetch(FetchDescriptor<ObservationRecord>()).first)
            #expect(obs.valueNumeric == 6.2 && obs.isConfirmed && obs.encounter != nil)

            let repo = ArchiveRepository(context: ctx)
            let coll = try repo.createCollection(name: "智齿治疗", note: "拔牙到拆线", member: member)
            try repo.setCollectionMembership(collection: coll, selectedEncounterIDs: encs.map(\.id))
            try ctx.save()
            #expect(coll.orderedLiveEncounters.count == 2)
            #expect(encs.allSatisfy { $0.collection?.id == coll.id })
        }

        // 迁移后再重开，确认新表与关系在迁移后的磁盘库上稳定持久化
        let reopened = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: storeURL)])
        let ctx2 = reopened.mainContext
        let colls = try ctx2.fetch(FetchDescriptor<CareCollection>())
        #expect(colls.count == 1 && colls.first?.name == "智齿治疗")
        #expect(colls.first?.orderedLiveEncounters.count == 2)
        #expect(try ctx2.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(try ctx2.fetch(FetchDescriptor<ObservationRecord>()).count == 1)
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
        var lastToast = ""
        vm.handleCurrentDocCompleted(context: ctx, onToast: { lastToast = $0 }, onDismiss: { dismissed = true }, onSingleFinished: nil)
        #expect(dismissed, "核对完最后一张应结束核对，不卡在弹窗")
        #expect(!lastToast.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 0, "核对完成不得自动创建就诊")
        #expect(d1.encounter == nil, "核对完成不得自动归档未归档单据")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 1, "指标仅在确认后生效")

        // 用户主动选择归档时才写入就诊关系
        vm.finishBatchArchive(unfiled: vm.unfiledSessionDocs, deletedLastDoc: false, context: ctx, onToast: { _ in }, onDismiss: {})
        let encounters = try ctx.fetch(FetchDescriptor<Encounter>())
        #expect(encounters.count == 1)
        #expect(encounters[0].documents.count == 1 && encounters[0].documents[0].id == d1.id)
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
        let repo = ArchiveRepository(
            context: ctx,
            store: DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-demo-\(UUID().uuidString)", isDirectory: true))
        )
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

    @Test func drugBoxOverlapDedupAndMergePreserveRichReference() throws {
        let parser = MedicalTextParser()
        let boxText = """
        苯磺酸氨氯地平片 5mg*7片
        国药准字H20000000
        【适应症】高血压、冠心病
        【用法用量】口服，成人一次1片，一日1次。
        """
        let boxCands = parser.parse(text: boxText)
        let med = try #require(boxCands.first { $0.kind == .medication })
        #expect(med.name == "苯磺酸氨氯地平片")
        #expect(med.dosage == "1片")
        #expect(med.frequency?.contains("每日1次") == true && med.frequency?.contains("口服") == true)

        // 同一行印着「药品名称：... 规格：... 数量：...」时应在栏位前截断，不得吞并规格导致漏识
        let inlineBox = """
        药品名称：阿莫西林胶囊 规格：0.25g*24粒 数量：2盒
        国药准字H19999999
        【用法用量】口服，成人一次2粒，一日3次。
        """
        let inlineMed = try #require(parser.parse(text: inlineBox).first { $0.kind == .medication })
        #expect(inlineMed.name == "阿莫西林胶囊")
        #expect(inlineMed.dosage == "2粒")
        #expect(inlineMed.frequency?.contains("每日3次") == true)

        // 连续截图重叠：同一指标出现两次，一条缺参考范围、一条有参考范围，只留一条且保留完整参考范围
        let overlapText = """
        某市第一医院 检验报告单
        报告日期：2026-09-07
        空腹血糖 6.80 mmol/L
        肌酐 68.5 umol/L 41-81
        空腹血糖 6.80 mmol/L 3.9-6.1
        """
        let obs = parser.parse(text: overlapText).filter { $0.kind == .observation && $0.name == "空腹血糖" }
        #expect(obs.count == 1)
        #expect(obs.first?.referenceLow == 3.9 && obs.first?.referenceHigh == 6.1)

        // 手动「与上一张合并」两张重叠截图：同样按语义键去重并补齐参考范围
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        let d1 = try repo.ingest(data: png, originalFileName: "p1.png", mimeType: "image/png", member: m)
        let d2 = try repo.ingest(data: png + Data([1]), originalFileName: "p2.png", mimeType: "image/png", member: m)
        d1.isReady = true; d2.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L")
        ], on: d1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1)
        ], on: d2)
        try repo.mergeDocument(d2, into: d1)
        let mergedObs = repo.candidates(of: d1).filter { $0.kind == .observation }
        #expect(mergedObs.count == 1)
        #expect(mergedObs.first?.referenceLow == 3.9 && mergedObs.first?.referenceHigh == 6.1)
        try? repo.deleteMember(m)
    }

    @Test func screenshotStitcherStitchesOnlyTrueOverlapsAndPreviewDownsamples() throws {
        func renderReport(seed: Int, width: Int = 390, height: Int = 1800) -> UIImage {
            let names = ["白细胞计数", "红细胞计数", "血红蛋白", "血小板计数", "中性粒细胞%", "淋巴细胞%", "单核细胞%", "嗜酸粒细胞%", "空腹血糖", "糖化血红蛋白", "总胆固醇", "甘油三酯", "肌酐", "尿素氮", "尿酸", "丙氨酸转氨酶", "总蛋白", "白蛋白"]
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            let font = UIFont.systemFont(ofSize: 15, weight: .medium)
            let numFont = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: fmt).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                for row in 0..<18 {
                    let y = 60 + row * 95
                    let idx = (row + seed) % names.count
                    let val = String(format: "%.2f", Double(((row + 1) * (seed + 3)) % 89) + 0.35)
                    let line = "\(names[idx])   \(val)   mmol/L   \(row).5-\(row + 6).0"
                    NSAttributedString(string: line, attributes: [
                        .font: row % 2 == 0 ? font : numFont,
                        .foregroundColor: UIColor.black
                    ]).draw(at: CGPoint(x: 20, y: y))
                    UIColor(white: 0.88, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 16, y: y + 42, width: width - 32, height: 1))
                }
            }
        }
        func cropJPEG(_ img: UIImage, y: Int, height: Int) -> Data {
            let cg = img.cgImage!.cropping(to: CGRect(x: 0, y: y, width: Int(img.size.width), height: height))!
            return UIImage(cgImage: cg).jpegData(compressionQuality: 0.92)!
        }

        let full = renderReport(seed: 42)
        let s1 = cropJPEG(full, y: 0, height: 800)
        let s2 = cropJPEG(full, y: 560, height: 800)
        let s3 = cropJPEG(full, y: 1000, height: 800)
        let stitched = ScreenshotStitcher.stitchSequentialImages([s1, s2, s3])
        #expect(stitched.mergedScreenshotCount == 3, "3 张连续重叠截图应拼成 1 张长报告，计合并 3 张")
        #expect(stitched.images.count == 1)
        let stitchedImg = try #require(UIImage(data: stitched.images[0]))
        // 不相关的两张竖图绝不能误拼
        let other = renderReport(seed: 999, height: 800)
        let otherData = other.jpegData(compressionQuality: 0.92)!
        let unstitched = ScreenshotStitcher.stitchSequentialImages([s1, otherData])
        #expect(abs(Int(stitchedImg.size.height) - 1800) <= 24, "拼接后高度应还原完整长报告，实测 \(stitchedImg.size.height)")
        #expect(unstitched.mergedScreenshotCount == 0 && unstitched.images.count == 2)

        // 两组各自拼接（A1+A2、B1+B2）：总数应计 4 张而非 3 张
        let t1 = cropJPEG(other, y: 0, height: 500)
        let t2 = cropJPEG(other, y: 300, height: 500)
        let twoGroups = ScreenshotStitcher.stitchSequentialImages([s1, s2, t1, t2])
        #expect(twoGroups.mergedScreenshotCount == 4 && twoGroups.images.count == 2)

        // 原图预览必须降采样，防止连翻多张千万像素照片 OOM 闪退
        let huge = renderReport(seed: 7, width: 2400, height: 3600).jpegData(compressionQuality: 0.9)!
        let preview = try #require(DocumentPreview.decodePreviewImage(from: huge, maxPixelSize: 1600))
        #expect(max(preview.size.width, preview.size.height) <= 1600.5)

        // 微信分享投递箱：3 张连续重叠截图自动拼为 1 份长报告并清理全部缓存文件
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        try ctx.save()
        UserDefaults.standard.set(m.id.uuidString, forKey: "lma_selected_member_id")
        defer { UserDefaults.standard.removeObject(forKey: "lma_selected_member_id") }
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("lma-inbox-stitch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }
        for (seq, data) in [s1, s2, s3].enumerated() {
            let id = UUID().uuidString
            let meta = SharedInboxItem(id: id, originalFileName: "分享照片.jpg", mimeType: "image/jpeg",
                                       createdAt: "2026-12-13T10:00:00Z", seq: seq)
            try JSONEncoder().encode(meta).write(to: inbox.appendingPathComponent("\(id).json"))
            try data.write(to: inbox.appendingPathComponent("\(id).bin"))
        }
        let sharedDocs = SharedInboxService.drain(inboxDirectory: inbox, into: ctx)
        #expect(sharedDocs.count == 1)
        #expect(sharedDocs.first?.originalFileName == "拼接长报告.jpg")
        #expect(SharedInboxService.lastStitchedScreenshotCount == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).isEmpty)
        try? repo.deleteMember(m)
    }

    @Test func reviewViewModelAccordionEditingAndErrorLocator() throws {
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        let doc = try repo.ingest(data: png, originalFileName: "review.png", mimeType: "image/png", member: m)
        doc.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "白细胞计数", valueNumeric: 6.3, unit: "10^9/L", referenceLow: 3.5, referenceHigh: 9.5),
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 68, unit: "umol/L", referenceLow: 41, referenceHigh: 81)
        ], on: doc)
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        let id0 = vm.candidates[0].id, id1 = vm.candidates[1].id
        vm.toggleEditing(id0, context: ctx)
        #expect(vm.editingCandidateID == id0 && !ctx.hasChanges, "展开行不应写库触发刷新抖动")
        vm.toggleEditing(id1, context: ctx)
        #expect(vm.editingCandidateID == id1, "手风琴模式同一时间只展开一行")
        vm.collapseEditing(context: ctx)
        #expect(vm.editingCandidateID == nil)

        // 构造上下限反了的候选：点确认后应给出可定位索引，点定位直接展开该项
        vm.candidates[0].referenceLow = 10
        vm.candidates[0].referenceHigh = 9
        var advanced = false
        vm.confirmAll(context: ctx) { advanced = true }
        #expect(!advanced)
        #expect(vm.confirmErrorIndex == 0)
        #expect(vm.confirmError?.contains("参考范围反了") == true)
        vm.revealErrorCandidate()
        #expect(vm.editingCandidateID == id0)
        try? repo.deleteMember(m)
    }

    @Test func realWorldPrescriptionLatinAbbreviationsAndFindingsAutoSummary() throws {
        let parser = MedicalTextParser()
        let rxText = """
        某大学附属医院门诊处方笺
        开具日期：2026-12-05
        Rp.
        1. 阿莫西林胶囊 0.25g×24粒×2盒
           Sig. 0.5g p.o. b.i.d.
        2. 维生素C片 0.1g×30片
           用法：0.1g t.i.d. p.c.
        """
        let meds = parser.parse(text: rxText).filter { $0.kind == .medication }
        #expect(meds.count == 2)
        #expect(meds[0].name == "阿莫西林胶囊" && meds[0].dosage == "0.5g")
        #expect(meds[0].frequency?.contains("每日2次") == true && meds[0].frequency?.contains("口服") == true)
        #expect(meds[1].name == "维生素C片" && meds[1].dosage == "0.1g")
        #expect(meds[1].frequency?.contains("每日3次") == true && meds[1].frequency?.contains("餐后") == true)

        // 超声报告「所见 → 就诊摘要、诊断意见 → 诊断」归档自动填写
        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        let doc = try repo.ingest(data: png, originalFileName: "us.png", mimeType: "image/png", member: m)
        doc.isReady = true
        doc.ocrText = """
        某市中心医院 彩色多普勒超声检查报告
        检查日期：2026-11-10
        超声所见：甲状腺大小形态正常，右叶内可见6×5mm低回声结节，边界清晰。
        诊断意见：甲状腺右叶结节（TI-RADS 3类）。
        """
        let cands = parser.parse(text: doc.ocrText!)
        try repo.saveCandidates(cands, on: doc)
        #expect(repo.confirmAll(on: doc).isEmpty)
        let enc = try repo.organize(documents: [doc], member: m, draft: OrganizeDraft())
        #expect(enc.diagnosisText?.contains("甲状腺右叶结节") == true)
        #expect(enc.summaryText?.hasPrefix("超声所见：甲状腺大小形态正常") == true, "实际摘要：\(enc.summaryText ?? "nil")")
        try? repo.deleteMember(m)
    }

    @Test func quantitativeIndicatorsRejectProseGarbageAcrossAIAndConfirm() throws {
        #expect(!ObservationValueParser.isPlausibleLabResult(numeric: nil, text: "额外 可以的", indicatorName: "25-羟维生素D"))
        #expect(!ObservationValueParser.isPlausibleLabResult(numeric: nil, text: "色的 额", indicatorName: "B型钠尿肽"))
        #expect(ObservationValueParser.isPlausibleLabResult(numeric: 25.4, text: nil, indicatorName: "25-羟维生素D"))
        #expect(ObservationValueParser.isPlausibleLabResult(numeric: 0.02, text: "<0.02", indicatorName: "降钙素原"))
        #expect(ObservationValueParser.isPlausibleLabResult(numeric: nil, text: "阴性", indicatorName: "尿蛋白"))
        #expect(ObservationValueParser.isPlausibleLabResult(numeric: nil, text: "++", indicatorName: "尿蛋白"))

        let badAI = AIDocumentExtraction.Obs(name: "25-羟维生素D", value_text: "额外 可以的")
        #expect(AIService.observationCandidate(badAI, provider: "ai:test") == nil, "定量指标的对话残片必须在 AI 提取入口拦截")
        let goodAI = AIDocumentExtraction.Obs(name: "25-羟维生素D", value_numeric: 31.2, unit: "ng/mL")
        #expect(AIService.observationCandidate(goodAI, provider: "ai:test")?.valueNumeric == 31.2)

        let c = try makeMemoryContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()!
        let doc = try repo.ingest(data: png, originalFileName: "bad.png", mimeType: "image/png", member: m)
        doc.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "ai:test", name: "B型钠尿肽", valueText: "色的 额")
        ], on: doc)
        let errors = repo.confirmAll(on: doc)
        #expect(!errors.isEmpty, "入库确认必须拦住定量指标的无效文本结果")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
        try? repo.deleteMember(m)
    }

    @Test func appSourceNeverReintroducesBubbleMenuOrMenuPicker() throws {
        let iosRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let dir = iosRoot.appendingPathComponent("MedArchive")
        let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)!
        let menuRegex = try NSRegularExpression(pattern: #"\bMenu\s*\{"#)
        let pickerMenuRegex = try NSRegularExpression(pattern: #"\.pickerStyle\(\s*\.menu\s*\)"#)
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            let raw = try String(contentsOf: url, encoding: .utf8)
            let source = raw
                .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
            let range = NSRange(source.startIndex..., in: source)
            if menuRegex.firstMatch(in: source, range: range) != nil
                || pickerMenuRegex.firstMatch(in: source, range: range) != nil {
                Issue.record("\(url.lastPathComponent) 引入了气泡 Menu 或 .pickerStyle(.menu)，应改用 OptionListSheet 或推页列表")
            }

            // Form/List/VStack 中未显式声明 .pickerStyle 的 Picker 在 iOS 26/27 默认就是 ↕ 气泡菜单，必须显式指定非 menu 样式
            let lines = source.components(separatedBy: "\n")
            let pickerLineRegex = try NSRegularExpression(pattern: #"(?<![A-Za-z.])Picker\s*\("#)
            for (idx, line) in lines.enumerated() {
                let lr = NSRange(line.startIndex..., in: line)
                guard pickerLineRegex.firstMatch(in: line, range: lr) != nil else { continue }
                let windowEnd = min(lines.count, idx + 40)
                let window = lines[idx..<windowEnd].joined(separator: "\n")
                if !window.contains(".pickerStyle(") {
                    Issue.record("\(url.lastPathComponent) 第 \(idx + 1) 行 Picker 未显式指定非气泡 .pickerStyle（默认 ↕ 菜单气泡）")
                }
                let labelWindow = lines[idx..<min(lines.count, idx + 25)].joined(separator: "\n")
                if labelWindow.contains(".labelsHidden()") && !window.contains(".pickerStyle(.segmented)") {
                    Issue.record("\(url.lastPathComponent) 第 \(idx + 1) 行 Picker 使用 labelsHidden 会退化为气泡按钮")
                }
            }
        }
        #expect(scanned > 40, "源码扫描必须覆盖 MedArchive 目录文件（实际 \(scanned)）")
    }

    @Test func swiftDataPredicatesNeverUseDoubleHopOptionalChainsThatCrashIOS26() throws {
        // iOS ≤ 26 CoreData 对 #Predicate 中的双跳可选链(如 encounter?.member?.id)生成 TERNARY SQL 会抛 NSInvalidArgumentException 崩溃
        let iosRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let regex = try NSRegularExpression(pattern: #"\?\.[A-Za-z_]+\?\."#)
        let predicateRegex = try NSRegularExpression(pattern: #"#Predicate[^\n]*(?:\n[^\n]*?\}\))?[^\n]*"#)
        for subdir in ["MedArchive", "MedArchiveTests"] {
            let dir = iosRoot.appendingPathComponent(subdir)
            let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)!
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let rawSource = try String(contentsOf: url, encoding: .utf8)
                let source = rawSource
                    .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
                let fullRange = NSRange(source.startIndex..., in: source)
                // 抽取每处 #Predicate 起至闭合括号/换行段检查双跳链
                var searchOffset = 0
                while let match = predicateRegex.firstMatch(in: source, range: NSRange(location: searchOffset, length: fullRange.length - searchOffset)) {
                    let chunk = String(source[Range(match.range, in: source)!])
                    if regex.firstMatch(in: chunk, range: NSRange(chunk.startIndex..., in: chunk)) != nil {
                        Issue.record("\(url.lastPathComponent) 中存在 iOS ≤ 26 不支持的双跳可选 #Predicate: \(chunk)")
                    }
                    searchOffset = max(searchOffset + 1, NSMaxRange(match.range))
                    if searchOffset >= fullRange.length { break }
                }
            }
        }
    }
}

private final class BundleFixtureToken {}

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

    @Test func reviewViewModelStripsLegacyActionItemsWithoutShiftingConfirmedIndices() throws {
        let container = try makeMemoryContainer()
        let ctx = container.mainContext
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
            UIColor.gray.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.pngData()!
        let doc = try ArchiveRepository(context: ctx).ingest(data: png, originalFileName: "legacy.png", mimeType: "image/png", member: member)
        doc.isReady = true
        let legacy: [ParsedCandidate] = [
            ParsedCandidate(kind: .actionItem, provider: "legacy", name: "3个月后复查"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70, unit: "umol/L"),
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-09-01")
        ]
        doc.candidatesData = try JSONEncoder().encode(legacy)
        doc.confirmedIndices = [1]
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        #expect(vm.currentIndex == 0)
        vm.loadCandidates(context: ctx)
        #expect(vm.candidates.count == 2, "旧版待办候选应被统一网关剥离")
        #expect(doc.confirmedIndices == [0], "剥离待办后原确认下标必须准确重映射，不得错位")
        #expect(vm.pendingIndices == [1])
    }

    @Test func bundledIndicatorCatalogMatchesGeneratedFallback() throws {
        let url = try #require(Bundle.main.url(forResource: "indicators", withExtension: "json"))
        let bundled = try JSONDecoder().decode([IndicatorSeed].self, from: Data(contentsOf: url))
        #expect(bundled.count == indicatorCatalogFallback.count)
        #expect(bundled.map(\.canonical) == indicatorCatalogFallback.map(\.canonical))
    }
}

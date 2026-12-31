import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// 当前统一数据库 Schema（唯一模型清单来源）。
/// 新增可选字段或新表属于轻量变更，由 SwiftData 自动轻量迁移打开旧磁盘库（须用 Fixtures 中的真实老库夹具实测）；
/// 只有改列类型、拆表等无法轻量推断的变更才引入 VersionedSchema + 显式 MigrationPlan 与冻结旧模型。
enum MedArchiveSchema {
    static let models: [any PersistentModel.Type] = [
        FamilyMember.self, Encounter.self, MedicalDocument.self,
        ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
        ExpenseRecord.self, MedicationRecord.self, CareCollection.self,
    ]

    static func make() -> Schema { Schema(models) }
}

@main
struct MedArchiveApp: App {
    @State private var lockService = AppLockService()
    @State private var appState = AppState()
    @State private var isLaunching = true
    @State private var isSeedReady = false
    @State private var isInMemoryFallback: Bool
    @Environment(\.scenePhase) private var scenePhase

    let container: ModelContainer

    init() {
        let (container, isFallback) = Self.makeContainer()
        self.container = container
        _isInMemoryFallback = State(initialValue: isFallback)
        let initialState = AppState()
        initialState.isInMemoryFallback = isFallback
        _appState = State(initialValue: initialState)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestDisableAnimations") {
            UIView.setAnimationsEnabled(false)
        }
        if ProcessInfo.processInfo.arguments.contains("-UITestSeedSharedInbox") {
            Self.seedTestSharedInboxFileIfNeeded()
        }
        if ProcessInfo.processInfo.arguments.contains("-UITestSeedTwoYearArchive") {
            if let seededMemberID = UITestScaleSeeder.seedTwoYearArchiveIfNeeded(context: container.mainContext) {
                initialState.selectedMemberID = seededMemberID
            }
        }
        Self.seedUITestScenarioIfNeeded(container: container, appState: initialState)
        #endif
    }

    private var launchMinimumDuration: TimeInterval {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-LaunchOverlayDemo") { return 1.2 }
        if args.contains("-InMemoryStore") || args.contains("-DisableAppLock") { return 0 }
        #endif
        return 1.0
    }

    /// 单元测试以 MedArchive.app 为 TEST_HOST 运行：使用内存容器并跳过完整 UI 场景，
    /// 避免宿主磁盘库、锁屏窗口与后台恢复任务和并发单测互相干扰；XCUITest 独立启动 App 时不命中此分支。
    static var isUnitTestHost: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static func makeContainer() -> (ModelContainer, isFallback: Bool) {
        let schema = MedArchiveSchema.make()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-SimulateMemoryFallback") {
            let fallback = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
            Task { @MainActor in
                PersistenceErrors.shared.message = "本地数据库打开失败，已进入临时模式（本次修改不会被保存）。请重启 App 后重试。"
            }
            return (fallback, true)
        }
        let inMemory = isUnitTestHost || ProcessInfo.processInfo.arguments.contains("-InMemoryStore")
        #else
        let inMemory = false
        #endif
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            let container = try ModelContainer(
                for: schema, configurations: [config]
            )
            if !inMemory {
                applyDatabaseFileProtection()
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                Task { @MainActor in
                    Persistence.update(container.mainContext) { try ArchiveRepository(context: container.mainContext).loadDemoIfNeeded() }
                    applyDatabaseFileProtection()
                }
            }
            #endif
            return (container, false)
        } catch {
            // 数据库损坏或迁移失败时不再 fatalError 闪退：降级为内存容器并明确告知用户本次修改不会被保存
            let fallbackSchema = MedArchiveSchema.make()
            let fallback = try! ModelContainer(
                for: fallbackSchema,
                configurations: [ModelConfiguration(schema: fallbackSchema, isStoredInMemoryOnly: true)]
            )
            let reason = error.localizedDescription
            Task { @MainActor in
                PersistenceErrors.shared.message = "本地数据库打开失败，已进入临时模式（本次修改不会被保存）。请重启 App 后重试。\n\(reason)"
            }
            return (fallback, true)
        }
    }

    #if DEBUG
    /// 为 UI 测试构造确定性业务场景：只在显式 DEBUG 启动参数下触发，Release 不参与编译。
    @MainActor
    private static func seedUITestScenarioIfNeeded(container: ModelContainer, appState: AppState) {
        let args = ProcessInfo.processInfo.arguments
        let ctx = container.mainContext
        let repo = ArchiveRepository(context: ctx)
        func tinyImageData(_ tag: String) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120)).image { renderCtx in
                UIColor.white.setFill()
                renderCtx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                (tag as NSString).draw(at: CGPoint(x: 6, y: 6), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black,
                ])
            }.pngData() ?? Data()
        }

        if args.contains("-UITestSeedCrossMemberDuplicate") {
            let dad = FamilyMember(displayName: "爸爸")
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(dad); ctx.insert(mom)
            let day = ArchiveRepository.parseISODate("2026-12-10")
            let enc = Encounter(member: dad, encounterDate: day, hospital: "某医院")
            ctx.insert(enc)
            _ = try? repo.ensureSeedIndicators()
            guard let doc = try? repo.ingest(data: tinyImageData("共同化验单"), originalFileName: "共同化验单.png", mimeType: "image/png", member: dad) else { return }
            doc.encounter = enc
            doc.isReady = true
            if let ind = try? ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first {
                ctx.insert(ObservationRecord(member: dad, indicator: ind, observedAt: day ?? Date(), valueNumeric: 6.2, unit: "mmol/L", document: doc, encounter: enc))
            }
            ctx.insert(MedicationRecord(member: dad, drugName: "二甲双胍", dosage: "0.5g", frequency: "每日2次", document: doc, encounter: enc))
            ctx.insert(ExpenseRecord(encounter: enc, expenseDate: day, totalCents: 1200, document: doc))
            try? ctx.save()
            appState.selectedMemberID = mom.id
            appState.pendingSharedBatches = [
                PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [], outcome: ImportOutcomeSummary(
                    duplicates: [DuplicateDocumentInfo(existing: doc, targetMemberID: mom.id)]
                ))
            ]
        } else if args.contains("-UITestSeedMixedOutcome") {
            let dad = FamilyMember(displayName: "爸爸")
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(dad); ctx.insert(mom)
            guard let savedDoc = try? repo.ingest(data: tinyImageData("新增化验单"), originalFileName: "新增化验单.png", mimeType: "image/png", member: mom),
                  let dupDoc = try? repo.ingest(data: tinyImageData("重复单据"), originalFileName: "重复单据.png", mimeType: "image/png", member: dad) else { return }
            savedDoc.isReady = true
            dupDoc.isReady = true
            try? ctx.save()
            appState.selectedMemberID = mom.id
            appState.pendingSharedBatches = [
                PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [savedDoc.id], outcome: ImportOutcomeSummary(
                    savedDocumentIDs: [savedDoc.id],
                    duplicates: [DuplicateDocumentInfo(existing: dupDoc, targetMemberID: mom.id)],
                    failures: [ImportFailureInfo(itemLabel: "第 2 张照片", reason: "读取失败（若存于 iCloud 请检查网络后重选）")],
                    retrySource: .photos
                ))
            ]
        } else if args.contains("-UITestSeedStitchedOutcome") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            guard let savedDoc = try? repo.ingest(data: tinyImageData("拼接长报告"), originalFileName: "拼接长报告.png", mimeType: "image/png", member: mom) else { return }
            savedDoc.isReady = true
            try? ctx.save()
            appState.selectedMemberID = mom.id
            appState.pendingSharedBatches = [
                PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [savedDoc.id], outcome: ImportOutcomeSummary(
                    savedDocumentIDs: [savedDoc.id],
                    stitchedSourceCount: 3,
                    savedStitchedSourceCount: 3
                ))
            ]
        } else if args.contains("-UITestSeedQueuedShareBatches") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            guard let firstDoc = try? repo.ingest(data: tinyImageData("第一批单据"), originalFileName: "第一批单据.png", mimeType: "image/png", member: mom),
                  let sameDupDoc = try? repo.ingest(data: tinyImageData("已在妈妈档案"), originalFileName: "已在妈妈档案.png", mimeType: "image/png", member: mom) else { return }
            firstDoc.isReady = true
            sameDupDoc.isReady = true
            try? ctx.save()
            appState.selectedMemberID = mom.id
            let batch1 = PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [firstDoc.id], outcome: ImportOutcomeSummary(
                savedDocumentIDs: [firstDoc.id]
            ))
            let batch2 = PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [], outcome: ImportOutcomeSummary(
                duplicates: [DuplicateDocumentInfo(existing: sameDupDoc, targetMemberID: mom.id)],
                failures: [ImportFailureInfo(itemLabel: "第 2 张照片", reason: "读取失败（若存于 iCloud 请检查网络后重选）")],
                retrySource: .photos
            ))
            appState.pendingSharedBatches = [batch1, batch2]
        } else if args.contains("-UITestSeedBatchReview4") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let day = ArchiveRepository.parseISODate("2026-12-01")
            var ids: [UUID] = []
            for idx in 1...4 {
                guard let doc = try? repo.ingest(data: tinyImageData("批量单据\(idx)"), originalFileName: "批量单据\(idx).png", mimeType: "image/png", member: mom) else { continue }
                doc.documentDate = day
                doc.hospital = "某医院"
                doc.isReady = true
                let cands = [
                    ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
                    ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.1, unit: "mmol/L"),
                ]
                doc.candidatesData = try? JSONEncoder().encode(cands)
                doc.confirmedIndices = []
                doc.rejectedIndices = []
                ids.append(doc.id)
            }
            try? ctx.save()
            guard !ids.isEmpty else { return }
            appState.selectedMemberID = mom.id
            appState.pendingReviewBatchIDs = ids
            appState.autoReviewDocID = ids[0]
        } else if args.contains("-UITestSeedConflictReview2") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            var ids: [UUID] = []
            let inputs = [
                ("12月市一化验单", "2026-12-12", "市第一医院"),
                ("11月中医院处方", "2026-11-05", "中医院"),
            ]
            for (title, day, hospital) in inputs {
                guard let doc = try? repo.ingest(data: tinyImageData(title), originalFileName: "\(title).png", mimeType: "image/png", member: mom) else { continue }
                doc.documentDate = ArchiveRepository.parseISODate(day)
                doc.hospital = hospital
                doc.isReady = true
                doc.candidatesData = try? JSONEncoder().encode([
                    ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.6, unit: "mmol/L")
                ])
                doc.confirmedIndices = []
                doc.rejectedIndices = []
                ids.append(doc.id)
            }
            try? ctx.save()
            appState.selectedMemberID = mom.id
            appState.pendingReviewBatchIDs = ids
            appState.autoReviewDocID = ids.first
        } else if args.contains("-UITestSeedVisitAttachBase") {
            seedVisitAttachBase(ctx: ctx, repo: repo, appState: appState, tinyImageData: tinyImageData)
        } else if args.contains("-UITestSeedSavedMultiConflict") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            let endo = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市第一医院", department: "内分泌科")
            endo.id = UUID(uuidString: "A0000001-0000-0000-0000-000000000001")!
            ctx.insert(endo)
            guard let d1 = try? repo.ingest(data: tinyImageData("冲突批次血糖单12月"), originalFileName: "12月血糖单.png", mimeType: "image/png", member: mom),
                  let d2 = try? repo.ingest(data: tinyImageData("冲突批次处方11月"), originalFileName: "11月处方单.png", mimeType: "image/png", member: mom) else { return }
            d1.id = UUID(uuidString: "A0000001-0000-0000-0000-000000000031")!
            d2.id = UUID(uuidString: "A0000001-0000-0000-0000-000000000032")!
            d1.documentDate = ArchiveRepository.parseISODate("2026-12-12"); d1.hospital = "市第一医院"; d1.isReady = true
            d2.documentDate = ArchiveRepository.parseISODate("2026-11-05"); d2.hospital = "中医院"; d2.isReady = true
            try? ctx.save()
            appState.selectedMemberID = mom.id
            appState.pendingSharedBatches = [
                PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: [d1.id, d2.id], outcome: ImportOutcomeSummary(savedDocumentIDs: [d1.id, d2.id]))
            ]
        } else if args.contains("-UITestSeedPrefillAttach") {
            seedPrefillAttach(
                ctx: ctx, repo: repo, appState: appState, tinyImageData: tinyImageData,
                dateISOs: ["2026-12-12", "2026-12-12"], hospitals: ["市第一医院", "市第一医院"], kindRaw: "lab_report"
            )
        } else if args.contains("-UITestSeedPrefillUnknown") {
            seedPrefillAttach(
                ctx: ctx, repo: repo, appState: appState, tinyImageData: tinyImageData,
                dateISOs: ["2026-12-12", "2026-11-05"], hospitals: ["结果", "不详"], kindRaw: "invoice"
            )
        } else if args.contains("-UITestSeedInboxManage") {
            seedInboxManage(ctx: ctx, repo: repo, appState: appState, tinyImageData: tinyImageData)
        } else if args.contains("-UITestSeedMixedBatch20") {
            seedMixedBatch20(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedEncounterWithUnreviewed") {
            seedEncounterWithUnreviewed(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedShareMultiDocs") {
            seedShareMultiDocs(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedSearchReportCase") {
            seedSearchReportCase(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedSameDayTwoDepts") {
            seedSameDayTwoDepts(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedCollectionsBase") {
            seedCollectionsBase(ctx: ctx, repo: repo, appState: appState, tinyImageData: tinyImageData)
        } else if args.contains("-UITestSeedViewerPdfLong") {
            seedViewerPdfLong(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSimulateWeChatShareDrop") {
            let mom = FamilyMember(displayName: "妈妈")
            ctx.insert(mom)
            try? ctx.save()
            appState.selectedMemberID = mom.id
            let pdfData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 480)).pdfData { _ in
                UIColor.white.setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: 320, height: 480))
                ("传染四项检验报告" as NSString).draw(at: CGPoint(x: 24, y: 32), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 20), .foregroundColor: UIColor.black])
                ("北京大学人民医院  2026-12-20" as NSString).draw(at: CGPoint(x: 24, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black])
            }
            if let inboxDir = SharedInboxService.defaultInboxDirectory {
                let uid = UUID().uuidString
                let meta: [String: Any] = [
                    "id": uid, "originalFileName": "微信分享传染四项.pdf", "mimeType": "application/pdf",
                    "createdAt": ISO8601DateFormatter().string(from: Date()), "seq": 0,
                ]
                if let metaData = try? JSONSerialization.data(withJSONObject: meta) {
                    try? FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
                    try? pdfData.write(to: inboxDir.appendingPathComponent("\(uid).bin"), options: [.atomic])
                    try? metaData.write(to: inboxDir.appendingPathComponent("\(uid).json"), options: [.atomic])
                }
            }
            SharedInboxService.processPendingOnForeground(context: ctx) { docs in
                let batch = SharedInboxService.currentBatch(savedDocs: docs, fallbackMember: mom)
                appState.pendingSharedBatches.append(batch)
            }
            appState.reviewInboxOpenToken &+= 1
        } else if args.contains("-UITestSeedV10Walkthrough") {
            UITestV10ScenarioSeeds.seedWalkthrough(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedV10B20CrossDevice") {
            UITestV10ScenarioSeeds.seedB20CrossDevice(ctx: ctx, repo: repo, appState: appState)
        } else if args.contains("-UITestSeedV10T23Retained") {
            UITestV10ScenarioSeeds.seedT23Retained(ctx: ctx, repo: repo, appState: appState)
        }
    }

    @MainActor
    private static func seedCollectionsBase(
        ctx: ModelContext, repo: ArchiveRepository, appState: AppState,
        tinyImageData: (String) -> Data
    ) {
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)

        var firstEncID: UUID?
        let specs: [(String, String, String?, EncounterKind, String, String)] = [
            ("2026-12-10", "市第一医院", "口腔科", .outpatient, "智齿发炎", "初诊口腔检查"),
            ("2026-12-17", "市第一医院", "口腔科", .outpatient, "拔牙后拆线", "复查拆线"),
            ("2026-12-12", "慈铭体检中心", nil, .checkup, "", "年度体检"),
        ]
        for (dayStr, hosp, dept, kind, diag, title) in specs {
            let enc = Encounter(
                member: mom, encounterDate: ArchiveRepository.parseISODate(dayStr),
                hospital: hosp, department: dept, kind: kind,
                diagnosisText: diag.isEmpty ? nil : diag
            )
            if firstEncID == nil { firstEncID = enc.id }
            ctx.insert(enc)
            if let doc = try? repo.ingest(data: tinyImageData(title), originalFileName: "\(title).png", mimeType: "image/png", member: mom) {
                doc.title = title
                doc.encounter = enc
                doc.documentDate = ArchiveRepository.parseISODate(dayStr)
                doc.hospital = hosp
                doc.kindRaw = DocumentKind.labReport.rawValue
                doc.isReady = true
            }
        }
        if let tag = try? repo.findOrCreateCondition(name: "高血压"), let fid = firstEncID {
            tag.encounterIDs = [fid]
        }

        let dadEnc = Encounter(member: dad, encounterDate: ArchiveRepository.parseISODate("2026-12-11"), hospital: "爸爸医院", department: "内科", diagnosisText: "爸爸专属病")
        ctx.insert(dadEnc)
        if let dadDoc = try? repo.ingest(data: tinyImageData("爸爸化验单"), originalFileName: "爸爸化验单.png", mimeType: "image/png", member: dad) {
            dadDoc.title = "爸爸化验单"
            dadDoc.encounter = dadEnc
            dadDoc.documentDate = ArchiveRepository.parseISODate("2026-12-11")
            dadDoc.hospital = "爸爸医院"
            dadDoc.kindRaw = DocumentKind.labReport.rawValue
            dadDoc.isReady = true
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsPath = []
    }

    @MainActor
    private static func seedMixedBatch20(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        _ = try? repo.ensureSeedIndicators()

        let baseDay = ArchiveRepository.parseISODate("2026-12-05")
        let e0 = Encounter(member: mom, encounterDate: baseDay, hospital: "北京大学人民医院", department: "内科", kind: .outpatient)
        e0.id = UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!
        ctx.insert(e0)
        if let origData = smallSeedImage(tag: "E0原有单据", w: 400, h: 500),
           let orig = try? repo.ingest(data: origData, originalFileName: "E0原有单据.png", mimeType: "image/png", member: mom) {
            orig.id = UUID(uuidString: "A1000000-0000-0000-0000-000000000002")!
            orig.documentDate = baseDay
            orig.hospital = "北京大学人民医院"
            orig.kindRaw = "lab_report"
            orig.title = "E0原有单据"
            orig.isReady = true
            orig.encounter = e0
            orig.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
                ParsedCandidate(kind: .hospital, provider: "rules", hospital: "北京大学人民医院"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.2, unit: "mmol/L"),
            ])
            orig.confirmedIndices = [0, 1, 2]
            orig.rejectedIndices = []
        }

        var specs: [(title: String, dateISO: String?, hospital: String?, kindRaw: String)] = []
        let kindsA = ["lab_report", "imaging_report", "lab_report", "invoice", "lab_report", "imaging_report"]
        for (i, k) in kindsA.enumerated() {
            specs.append(("市一单据\(i + 1)", "2026-12-10", "市第一医院", k))
        }
        let kindsB = ["prescription", "outpatient_record", "invoice", "lab_report"]
        for (i, k) in kindsB.enumerated() {
            specs.append(("中医院单据\(i + 1)", "2026-11-05", "中医院", k))
        }
        let kindsC = ["lab_report", "imaging_report", "lab_report"]
        for (i, k) in kindsC.enumerated() {
            specs.append(("北大人民复查\(i + 1)", "2026-12-05", "北京大学人民医院", k))
        }
        let kindsD = ["lab_report", "invoice", "other", "prescription", "lab_report"]
        for (i, k) in kindsD.enumerated() {
            specs.append(("无线索单据\(i + 1)", nil, nil, k))
        }
        specs.append(("体检长图一", "2026-12-12", "慈铭体检中心", "lab_report"))
        specs.append(("体检长图二", "2026-12-12", "慈铭体检中心", "imaging_report"))

        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(8 * 3600)
        var ids: [UUID] = []
        for (idx0, spec) in specs.enumerated() {
            let idx = idx0 + 1
            let size: CGSize = idx >= 19 ? CGSize(width: 700, height: 2000) : (idx % 3 == 0 ? CGSize(width: 400, height: 500) : CGSize(width: 900, height: 1200))
            guard let data = smallSeedImage(tag: spec.title, w: size.width, h: size.height),
                  let doc = try? repo.ingest(data: data, originalFileName: "\(spec.title).png", mimeType: "image/png", member: mom) else { continue }
            doc.id = UUID(uuidString: String(format: "D1000000-0000-0000-0000-%012d", idx))!
            doc.title = spec.title
            doc.documentDate = spec.dateISO.flatMap(ArchiveRepository.parseISODate)
            doc.hospital = spec.hospital
            doc.kindRaw = spec.kindRaw
            doc.createdAt = base.addingTimeInterval(Double(idx) * 60)
            doc.isReady = true
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: spec.kindRaw),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5 + Double(idx) * 0.01, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1),
            ])
            doc.confirmedIndices = []
            doc.rejectedIndices = []
            ctx.insert(doc)
            ids.append(doc.id)
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.pendingReviewBatchIDs = ids
        appState.autoReviewDocID = ids.first
    }

    @MainActor
    private static func seedEncounterWithUnreviewed(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        _ = try? repo.ensureSeedIndicators()
        let day = ArchiveRepository.parseISODate("2026-12-10")
        let enc = Encounter(member: mom, encounterDate: day, hospital: "市第一医院", department: "内科", kind: .outpatient)
        enc.id = UUID(uuidString: "C2000000-0000-0000-0000-000000000099")!
        ctx.insert(enc)

        for idx in 1...3 {
            guard let data = smallSeedImage(tag: "就诊单据\(idx)", w: 800, h: 1000),
                  let doc = try? repo.ingest(data: data, originalFileName: "就诊单据\(idx).png", mimeType: "image/png", member: mom) else { continue }
            doc.id = UUID(uuidString: String(format: "C2000000-0000-0000-0000-%012d", idx))!
            doc.title = idx < 3 ? "未核对单据\(idx)" : "已核对单据3"
            doc.documentDate = day
            doc.hospital = "市第一医院"
            doc.kindRaw = "lab_report"
            doc.isReady = true
            doc.encounter = enc
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.4 + Double(idx) * 0.1, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1),
            ])
            doc.confirmedIndices = idx < 3 ? [] : [0, 1]
            doc.rejectedIndices = []
            ctx.insert(doc)
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsPath = [.encounter(enc.id)]
    }

    private static func smallSeedImage(tag: String, w: CGFloat, h: CGFloat? = nil) -> Data? {
        let height = h ?? 500
        let size = CGSize(width: w, height: height)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            for line in 0..<Int(max(3, height / 90)) {
                let y = 40 + CGFloat(line) * 70
                guard y < height - 40 else { break }
                ctx.fill(CGRect(x: 30, y: y, width: min(w - 60, CGFloat(200 + (line % 5) * 70)), height: 10))
            }
            (tag as NSString).draw(at: CGPoint(x: 30, y: 14), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.black,
            ])
        }.pngData()
    }

    @MainActor
    private static func seedShareMultiDocs(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let day = ArchiveRepository.parseISODate("2026-12-10")
        let enc = Encounter(member: mom, encounterDate: day, hospital: "市第一医院", department: "内科", kind: .outpatient)
        enc.id = UUID(uuidString: "F1000000-0000-0000-0000-000000000099")!
        ctx.insert(enc)

        let specs: [(title: String, kindRaw: String)] = [
            ("血常规", "lab_report"), ("血常规", "lab_report"), ("肝功能", "lab_report"), ("发票", "invoice"),
        ]
        let base = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600)
        for (idx0, spec) in specs.enumerated() {
            let idx = idx0 + 1
            guard let data = smallSeedImage(tag: "\(spec.title)-\(idx)", w: 600, h: 800),
                  let doc = try? repo.ingest(data: data, originalFileName: "\(spec.title)原图\(idx).png", mimeType: "image/png", member: mom) else { continue }
            doc.id = UUID(uuidString: String(format: "F1000000-0000-0000-0000-%012d", idx))!
            doc.title = spec.title
            doc.kindRaw = spec.kindRaw
            doc.documentDate = day
            doc.hospital = "市第一医院"
            doc.createdAt = base.addingTimeInterval(Double(idx) * 60)
            doc.isReady = true
            doc.encounter = enc
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: spec.kindRaw)
            ])
            doc.confirmedIndices = []
            doc.rejectedIndices = []
        }
        // 第 5 份故意指向不存在的物理原件，用于验证「不可读先说明、不静默少发」
        let broken = MedicalDocument(
            member: mom, title: "损坏原件", storedFileName: "missing-share-file-\(UUID().uuidString).png",
            originalFileName: "损坏原件.png", mimeType: "image/png", sha256: UUID().uuidString
        )
        broken.id = UUID(uuidString: "F1000000-0000-0000-0000-000000000005")!
        broken.kindRaw = "lab_report"
        broken.documentDate = day
        broken.hospital = "市第一医院"
        broken.createdAt = base.addingTimeInterval(400)
        broken.isReady = true
        broken.encounter = enc
        ctx.insert(broken)

        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsPath = [.encounter(enc.id)]
    }

    @MainActor
    private static func seedViewerPdfLong(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "慈铭体检中心", department: "呼吸科", kind: .exam)
        ctx.insert(enc)

        let pdfBounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let pdfData = UIGraphicsPDFRenderer(bounds: pdfBounds).pdfData { rendererCtx in
            for page in 1...3 {
                rendererCtx.beginPage()
                UIColor.white.setFill()
                UIRectFill(pdfBounds)
                ("第 \(page) 页 · 血常规报告" as NSString).draw(at: CGPoint(x: 30, y: 80), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.black,
                ])
                for row in 0..<12 {
                    ("指标 \(row + 1)   数值 5.\(row)   参考 4.0-10.0" as NSString).draw(
                        at: CGPoint(x: 30, y: 150 + CGFloat(row) * 32),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.darkGray]
                    )
                }
            }
        }
        if let pdfDoc = try? repo.ingest(data: pdfData, originalFileName: "三页检验报告.pdf", mimeType: "application/pdf", member: mom) {
            pdfDoc.title = "三页检验报告"
            pdfDoc.kind = .labReport
            pdfDoc.isReady = true
            pdfDoc.createdAt = Date().addingTimeInterval(-120)
            pdfDoc.encounter = enc
        }

        let longSize = CGSize(width: 600, height: 2400)
        let longData = UIGraphicsImageRenderer(size: longSize).pngData { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: longSize))
            for i in 0..<12 {
                let y = CGFloat(i) * 200 + 30
                UIColor(red: 0.18, green: 0.48, blue: 0.78, alpha: 1).setFill()
                UIRectFill(CGRect(x: 40, y: y, width: 520, height: 60))
                ("长图段落 \(i + 1)" as NSString).draw(at: CGPoint(x: 56, y: y + 14), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.white,
                ])
            }
        }
        if let longDoc = try? repo.ingest(data: longData, originalFileName: "超长截图报告.png", mimeType: "image/png", member: mom) {
            longDoc.title = "超长截图报告"
            longDoc.kind = .labReport
            longDoc.isReady = true
            longDoc.createdAt = Date()
            longDoc.encounter = enc
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsPath = []
    }

    @MainActor
    private static func seedSearchReportCase(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom)
        ctx.insert(dad)
        let encDay = ArchiveRepository.parseISODate("2026-03-31")
        let repDay = ArchiveRepository.parseISODate("2026-04-18")
        let savedDay = ArchiveRepository.parseISODate("2026-05-01")

        let momEnc = Encounter(member: mom, encounterDate: encDay, hospital: "市一医院", department: "内分泌科", kind: .outpatient)
        let dadEnc = Encounter(member: dad, encounterDate: encDay, hospital: "市一医院", department: "内分泌科", kind: .outpatient)
        ctx.insert(momEnc)
        ctx.insert(dadEnc)

        func pdfData(_ text: String) -> Data {
            UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 420)).pdfData { ctx in
                ctx.beginPage()
                (text as NSString).draw(at: CGPoint(x: 20, y: 30), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black,
                ])
            }
        }

        if let momDoc = try? repo.ingest(data: pdfData("血细胞分析 葡萄糖 5.6"), originalFileName: "回访原单.pdf", mimeType: "application/pdf", member: mom) {
            momDoc.id = UUID(uuidString: "B1000000-0000-0000-0000-000000000001")!
            momDoc.title = "复查报告"
            momDoc.documentDate = repDay
            momDoc.createdAt = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: savedDay ?? Date()) ?? Date()
            momDoc.hospital = "市一医院"
            momDoc.kind = .labReport
            momDoc.ocrText = "血细胞分析\n葡萄糖 5.6 mmol/L\n白细胞 6.0"
            momDoc.isReady = true
            momDoc.encounter = momEnc
            momDoc.candidatesData = try? JSONEncoder().encode([ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report")])
            momDoc.confirmedIndices = [0]
            momDoc.rejectedIndices = []
        }
        if let dadDoc = try? repo.ingest(data: pdfData("爸爸 血细胞分析 葡萄糖 6.1"), originalFileName: "回访原单.pdf", mimeType: "application/pdf", member: dad) {
            dadDoc.id = UUID(uuidString: "B1000000-0000-0000-0000-000000000002")!
            dadDoc.title = "复查报告"
            dadDoc.documentDate = repDay
            dadDoc.createdAt = Calendar.current.date(bySettingHour: 9, minute: 5, second: 0, of: savedDay ?? Date()) ?? Date()
            dadDoc.hospital = "市一医院"
            dadDoc.kind = .labReport
            dadDoc.ocrText = "血细胞分析\n葡萄糖 6.1 mmol/L"
            dadDoc.isReady = true
            dadDoc.encounter = dadEnc
            dadDoc.candidatesData = try? JSONEncoder().encode([ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report")])
            dadDoc.confirmedIndices = [0]
            dadDoc.rejectedIndices = []
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsPath = [.search]
    }

    @MainActor
    private static func seedSameDayTwoDepts(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        _ = try? repo.ensureSeedIndicators()
        let day = ArchiveRepository.parseISODate("2026-12-10")!
        let cal = Calendar.current
        let e1 = Encounter(
            member: mom, encounterDate: cal.date(bySettingHour: 9, minute: 0, second: 0, of: day),
            hospital: "市第一医院", department: "内分泌科", kind: .outpatient, diagnosisText: "2型糖尿病"
        )
        e1.id = UUID(uuidString: "E2000000-0000-0000-0000-0000000000E1")!
        let e2 = Encounter(
            member: mom, encounterDate: cal.date(bySettingHour: 14, minute: 0, second: 0, of: day),
            hospital: "市第一医院", department: "眼科", kind: .outpatient, diagnosisText: "结膜炎"
        )
        e2.id = UUID(uuidString: "E2000000-0000-0000-0000-0000000000E2")!
        ctx.insert(e1)
        ctx.insert(e2)

        var specs: [(title: String, dateISO: String, hospital: String, kindRaw: String)] = []
        for idx in 1...4 {
            specs.append(("待选单据\(idx)", "2026-12-10", "市第一医院", idx % 2 == 1 ? "lab_report" : "imaging_report"))
        }
        for idx in 1...3 {
            specs.append(("中医院单据\(idx)", "2026-11-05", "中医院", idx == 1 ? "prescription" : "lab_report"))
        }
        let base = cal.startOfDay(for: Date()).addingTimeInterval(8 * 3600)
        var ids: [UUID] = []
        for (idx0, spec) in specs.enumerated() {
            let idx = idx0 + 1
            guard let data = smallSeedImage(tag: spec.title, w: 600, h: 800),
                  let doc = try? repo.ingest(data: data, originalFileName: "\(spec.title).png", mimeType: "image/png", member: mom) else { continue }
            doc.id = UUID(uuidString: String(format: "E2000000-0000-0000-0000-%012d", idx))!
            doc.title = spec.title
            doc.documentDate = ArchiveRepository.parseISODate(spec.dateISO)
            doc.hospital = spec.hospital
            doc.kindRaw = spec.kindRaw
            doc.createdAt = base.addingTimeInterval(Double(idx) * 60)
            doc.isReady = true
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: spec.kindRaw),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.3 + Double(idx) * 0.1, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1),
            ])
            doc.confirmedIndices = []
            doc.rejectedIndices = []
            ctx.insert(doc)
            ids.append(doc.id)
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.pendingReviewBatchIDs = ids
        appState.autoReviewDocID = ids.first
    }

    @MainActor
    private static func seedInboxManage(
        ctx: ModelContext, repo: ArchiveRepository, appState: AppState,
        tinyImageData: (String) -> Data
    ) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let cal = Calendar.current
        let now = Date()
        let todayStart = cal.startOfDay(for: now)
        let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
        let createdAts = [now, todayStart, yesterdayStart.addingTimeInterval(19 * 3600), yesterdayStart.addingTimeInterval(18 * 3600)]
        for idx in 0..<4 {
            let title = "医院单据"
            guard let doc = try? repo.ingest(data: tinyImageData("InboxManage-\(idx)"), originalFileName: "医院单据\(idx + 1).png", mimeType: "image/png", member: mom) else { continue }
            doc.id = UUID(uuidString: String(format: "C0000000-0000-0000-0000-%012d", idx + 1))!
            doc.title = title
            doc.createdAt = createdAts[idx]
            doc.documentDate = nil
            doc.hospital = nil
            doc.kindRaw = nil
            doc.isReady = true
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5 + Double(idx) * 0.1, unit: "mmol/L"),
            ])
            doc.confirmedIndices = []
            doc.rejectedIndices = []
            ctx.insert(doc)
        }
        try? ctx.save()
        appState.selectedMemberID = mom.id
    }

    @MainActor
    private static func seedPrefillAttach(
        ctx: ModelContext, repo: ArchiveRepository, appState: AppState,
        tinyImageData: (String) -> Data,
        dateISOs: [String], hospitals: [String], kindRaw: String
    ) {
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        var ids: [UUID] = []
        for idx in 0..<2 {
            let title = "预填测试单据\(idx + 1)"
            guard let doc = try? repo.ingest(data: tinyImageData(title), originalFileName: "\(title).png", mimeType: "image/png", member: mom) else { continue }
            doc.isReady = true
            doc.documentDate = nil
            doc.hospital = nil
            doc.kindRaw = nil
            doc.ocrText = "检验报告单\n日期与医院见候选"
            doc.candidatesData = try? JSONEncoder().encode([
                ParsedCandidate(kind: .date, provider: "rules", dateString: dateISOs[idx]),
                ParsedCandidate(kind: .hospital, provider: "rules", hospital: hospitals[idx]),
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: kindRaw),
            ])
            doc.confirmedIndices = []
            doc.rejectedIndices = []
            ctx.insert(doc)
            ids.append(doc.id)
        }
        try? ctx.save()
        guard ids.count == 2 else { return }
        appState.selectedMemberID = mom.id
        appState.pendingSharedBatches = [
            PendingImportBatch(memberID: mom.id, memberName: "妈妈", documentIDs: ids, outcome: ImportOutcomeSummary(savedDocumentIDs: ids))
        ]
    }

    @MainActor
    private static func seedVisitAttachBase(
        ctx: ModelContext, repo: ArchiveRepository, appState: AppState,
        tinyImageData: (String) -> Data
    ) {
        func fixedID(_ suffix: String) -> UUID { UUID(uuidString: "B0000000-0000-0000-0000-00000000\(suffix)")! }
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)

        let endo = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市第一医院", department: "内分泌科", diagnosisText: "2型糖尿病")
        endo.id = fixedID("0001")
        let eye = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市第一医院", department: "眼科", diagnosisText: "干眼症")
        eye.id = fixedID("0002")
        let older = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-11-01"), hospital: "人民医院", department: "心内科")
        older.id = fixedID("0003")
        ctx.insert(endo); ctx.insert(eye); ctx.insert(older)

        func makeDoc(_ id: UUID, _ title: String, _ owner: FamilyMember, _ enc: Encounter?, date: String?, hospital: String?, ready: Bool, error: String?, candidates: [ParsedCandidate]) -> MedicalDocument {
            let doc = try! repo.ingest(data: tinyImageData(title), originalFileName: "\(title).png", mimeType: "image/png", member: owner)
            doc.id = id
            doc.title = title
            doc.encounter = enc
            doc.documentDate = date.flatMap { ArchiveRepository.parseISODate($0) }
            doc.hospital = hospital
            doc.isReady = ready
            doc.recognitionError = error
            if !candidates.isEmpty {
                doc.candidatesData = try? JSONEncoder().encode(candidates)
            }
            ctx.insert(doc)
            return doc
        }

        _ = makeDoc(fixedID("0011"), "眼科眼底照相单", mom, eye, date: "2026-12-10", hospital: "市第一医院", ready: true, error: nil, candidates: [
            ParsedCandidate(kind: .documentType, provider: "rules", documentType: "exam_report")
        ])
        _ = makeDoc(fixedID("0021"), "已存血糖报告A", mom, nil, date: "2026-12-12", hospital: "市第一医院", ready: true, error: nil, candidates: [
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.7, unit: "mmol/L")
        ])
        _ = makeDoc(fixedID("0022"), "识别失败原件B", mom, nil, date: nil, hospital: nil, ready: false, error: "识别未完成（模拟）：可查看原件后直接添加", candidates: [])
        _ = makeDoc(fixedID("0023"), "中医院处方单C", mom, nil, date: "2026-11-20", hospital: "中医院", ready: true, error: nil, candidates: [
            ParsedCandidate(kind: .documentType, provider: "rules", documentType: "prescription")
        ])
        _ = makeDoc(fixedID("0024"), "爸爸专属病历", dad, nil, date: nil, hospital: nil, ready: false, error: "模拟识别失败", candidates: [])

        try? ctx.save()
        appState.selectedMemberID = mom.id
    }

    @MainActor
    private static func seedTestSharedInboxFileIfNeeded() {
        guard let dir = SharedInboxService.defaultInboxDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        let id = "11111111-2222-3333-4444-555555555555"
        let item = SharedInboxItem(id: id, originalFileName: "微信分享真实化验单.pdf", mimeType: "application/pdf", createdAt: "2026-12-15T08:00:00Z", seq: 0)
        guard let meta = try? JSONEncoder().encode(item) else { return }
        let pdf = Data("%PDF-1.4\n% UI test shared report\n%%EOF".utf8)
        try? pdf.write(to: dir.appendingPathComponent("\(id).bin"), options: .completeFileProtection)
        try? meta.write(to: dir.appendingPathComponent("\(id).json"), options: .completeFileProtection)
    }
    #endif

    /// 为 SwiftData 结构化数据库主文件与 WAL/SHM 启用锁屏即加密(NSFileProtectionComplete),与原件保护级别一致。
    private static func applyDatabaseFileProtection() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        for name in ["default.store", "default.store-wal", "default.store-shm"] {
            let url = appSupport.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            if Self.isUnitTestHost {
                EmptyView()
            } else {
                appSceneContent
            }
        }
    }

    private var forcedColorSchemeForUITest: ColorScheme? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-UITestDarkMode") { return .dark }
        if args.contains("-UITestLightMode") { return .light }
        #endif
        return nil
    }

    private static let dynamicTypeSizesByName: [String: DynamicTypeSize] = [
        "xSmall": .xSmall, "small": .small, "medium": .medium, "large": .large,
        "xLarge": .xLarge, "xxLarge": .xxLarge, "xxxLarge": .xxxLarge,
        "accessibility1": .accessibility1, "accessibility2": .accessibility2, "accessibility3": .accessibility3,
        "accessibility4": .accessibility4, "accessibility5": .accessibility5,
    ]

    private var forcedDynamicTypeSizeForUITest: DynamicTypeSize? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-UITestAccessibilityM") { return DynamicTypeSize.accessibility1 }
        if let idx = args.firstIndex(of: "-UITestDynamicTypeRaw"), args.indices.contains(idx + 1),
           let size = Self.dynamicTypeSizesByName[args[idx + 1]] {
            return size
        }
        if let inline = args.first(where: { $0.hasPrefix("-UITestDynamicTypeRaw=") }) {
            let key = String(inline.dropFirst("-UITestDynamicTypeRaw=".count))
            return Self.dynamicTypeSizesByName[key]
        }
        #endif
        return nil
    }

    private var appSceneContent: some View {
        sceneContentBase.preferredColorScheme(forcedColorSchemeForUITest)
    }

    @ViewBuilder
    private var rootTabContentWithForcedTypeSize: some View {
        if let size = forcedDynamicTypeSizeForUITest {
            RootTabView().dynamicTypeSize(size)
        } else {
            RootTabView()
        }
    }

    @ViewBuilder
    private var launchOverlayContent: some View {
        let view = LaunchLoadingView(isReady: isSeedReady, minimumDuration: launchMinimumDuration) {
            withAnimation(.easeOut(duration: 0.3)) { isLaunching = false }
        }
        if let size = forcedDynamicTypeSizeForUITest {
            view.dynamicTypeSize(size)
        } else {
            view
        }
    }

    private var sceneContentBase: some View {
        rootTabContentWithForcedTypeSize
                .modelContainer(container)
                .environment(lockService)
                .environment(appState)
                .tint(AppTheme.primary)
                .task { @MainActor in
                    Persistence.update(container.mainContext) { try ArchiveRepository(context: container.mainContext).ensureSeedIndicators() }
                    Self.applyDatabaseFileProtection()
                    if !lockService.isLocked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                    isSeedReady = true
                }
                .alert("提示", isPresented: Binding(
                    get: { PersistenceErrors.shared.message != nil },
                    set: { if !$0 { PersistenceErrors.shared.message = nil } }
                )) {
                    Button("知道了", role: .cancel) { PersistenceErrors.shared.message = nil }
                } message: { Text(PersistenceErrors.shared.message ?? "") }
                .onChange(of: lockService.isLocked) { _, locked in
                    if !locked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                }
                .onChange(of: lockService.noticeMessage) { _, notice in
                    if let notice {
                        appState.toastMessage = notice
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    if !lockService.isLocked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                }
                .onOpenURL { url in
                    switch OpenURLRouting.target(for: url) {
                    case .backup:
                        guard AppConfig.isLocalBackupEnabled else { return }
                        appState.pendingBackupURL = url
                    case .document:
                        appState.pendingOpenDocumentURL = url
                    case .inboxReview:
                        appState.selectedTab = .records
                        appState.recordsSubTab = .encounters
                        appState.recordsPath = url.host?.lowercased() == "shared-inbox" ? [] : [.inbox]
                        appState.reviewInboxOpenToken &+= 1
                        if !lockService.isLocked { processSharedInboxIfUnlocked() }
                    case .unsupported:
                        appState.toastMessage = "暂不支持打开该格式，请使用 PDF 或图片文件"
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        // 无论相机是否打开,只要离开前台即锁定,防止从扫描页切走再回来绕过面容验证
                        lockService.lock()
                    } else if newPhase == .active {
                        if !lockService.isLocked {
                            DocumentIngestService.resumePending(context: container.mainContext)
                            processSharedInboxIfUnlocked()
                        }
                    }
                }
                .background(
                    // 独立高层级 UIWindow:锁屏页与后台遮罩覆盖所有已打开的 .sheet,并进入多任务快照
                    PrivacyOverlayHost(
                        isLocked: lockService.isLocked && !isLaunching,
                        showShield: shouldShowPrivacyShield,
                        isSceneActive: scenePhase == .active,
                        lockService: lockService,
                        forcedColorScheme: forcedColorSchemeForUITest,
                        forcedDynamicTypeSize: forcedDynamicTypeSizeForUITest
                    )
                )
                .overlay {
                    if isLaunching {
                        launchOverlayContent
                            .transition(.opacity)
                    }
                }
    }

    /// 扫描页仅在系统相机权限弹窗（.notDetermined 触发的 .inactive）期间豁免遮罩；
    /// 权限已决定后，上滑进入多任务切换器（.inactive）或退后台（.background）一律盖遮罩，防止快照泄露单据。
    private var shouldShowPrivacyShield: Bool {
        if scenePhase == .background { return true }
        if scenePhase == .inactive {
            let awaitingCameraPermission = appState.isScannerActive
                && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
            return !awaitingCameraPermission
        }
        return false
    }

    /// 仅在已通过面容/密码解锁且数据库未降级为内存模式时处理微信等分享投递箱：
    /// 内存模式下重启即丢数据，绝不能读取并删除投递箱里的真实原件。
    @MainActor
    private func processSharedInboxIfUnlocked() {
        guard !lockService.isLocked, !isInMemoryFallback, UIApplication.shared.isProtectedDataAvailable else { return }
        let current = try? container.mainContext.fetch(FetchDescriptor<FamilyMember>()).first(where: { $0.id == appState.selectedMemberID })
        SharedInboxService.processPendingOnForeground(context: container.mainContext) { docs in
            let batch = SharedInboxService.currentBatch(savedDocs: docs, fallbackMember: current)
            appState.pendingSharedBatches.append(batch)
            appState.selectedTab = .records
        }
    }
}

import Foundation
import SwiftData
import Testing
@testable import MedArchive

struct MedicalTextParserTests {
    let parser = MedicalTextParser()

    @Test func parsesMultiColumnLabReportWithAliasesAndFlags() {
        let text = """
        虚构市协和第一医院 检验报告单
        报告日期:2026-11-20
        序号 英文名称 中文名称 结果 提示 单位 参考范围
        1 GLU 空腹血糖 8.72 ↑ mmol/L 3.9-6.1
        2 HbA1c 糖化血红蛋白 7.8 ↑ % 4.0-6.0
        9 Cr 肌酐 68.5 umol/L 41-81
        14 Na 钠 140.2 mmol/L 137-147
        """
        let cands = parser.parse(text: text)
        #expect(cands.contains { $0.kind == .documentType && $0.documentType == "lab_report" })
        #expect(cands.contains { $0.kind == .date && $0.dateString == "2026-11-20" })
        #expect(cands.contains { $0.kind == .hospital && $0.hospital == "虚构市协和第一医院" })

        let obs = cands.filter { $0.kind == .observation }
        let glu = obs.first { $0.name == "空腹血糖" }
        #expect(glu?.valueNumeric == 8.72)
        #expect(glu?.unit == "mmol/L")
        #expect(glu?.referenceLow == 3.9)
        #expect(glu?.referenceHigh == 6.1)
        #expect(glu?.flag == "↑")

        let hba1c = obs.first { $0.name == "糖化血红蛋白" }
        #expect(hba1c?.valueNumeric == 7.8)
        #expect(hba1c?.loinc == "4548-4")

        let na = obs.first { $0.name == "钠" }
        #expect(na?.valueNumeric == 140.2)
        #expect(na?.unit == "mmol/L")
    }

    @Test func preservesInequalityAndNormalizesOCRUnits() {
        let text = """
        检验报告
        白细胞计数 WBC 6.82 10°9/L 3.5-9.5
        促甲状腺激素 TSH <0.01 mIU/L (0.27-4.20)
        红细胞计数 RBC 4.32 LE 3.8-5.1
        肌酐 Cr 87 umolML (57-97)
        """
        let obs = parser.parse(text: text).filter { $0.kind == .observation }
        #expect(obs.first { $0.name == "白细胞计数" }?.unit == "10^9/L")
        #expect(obs.first { $0.name == "促甲状腺激素" }?.valueText == "<0.01")
        #expect(obs.first { $0.name == "红细胞计数" }?.unit == "10^12/L")
        #expect(obs.first { $0.name == "肌酐" }?.unit == "umol/L")
    }

    @Test func inpatientInvoiceClassifiedFirstAndMergesAmounts() {
        let text = "某某医院 住院收费票据\n开票日期:2026-11-21\n总费用:1200.00 元\n医保统筹支付:900.00 元\n个人自付:300.00 元"
        let cands = parser.parse(text: text)
        #expect(cands.first { $0.kind == .documentType }?.documentType == "invoice")
        let expenses = cands.filter { $0.kind == .expense }
        #expect(expenses.count == 1)
        #expect(expenses[0].amountYuan == "1200.00")
        #expect(expenses[0].selfPayYuan == "300.00")
        #expect(expenses[0].insurancePaidYuan == "900.00")
    }

    @Test func excludesBloodPressureRatiosAndExtractsDiagnoses() {
        let text = "门诊病历\n体格检查: BP 138/84mmHg, 血压 138/84mmHg\n初步诊断: 1. 2型糖尿病; 2. 高血压2级"
        let cands = parser.parse(text: text)
        #expect(cands.filter { $0.kind == .observation }.isEmpty)
        let conds = cands.filter { $0.kind == .conditionLink }.compactMap(\.name)
        #expect(conds.contains("2型糖尿病"))
        #expect(conds.contains("高血压2级"))
    }

    @Test func paymentReceiptWithPrescriptionNumberClassifiedAsInvoiceNotPrescription() {
        let text = """
        虚构市协和第一医院 门诊缴费凭条
        处方号:2603118921 医嘱执行
        实收金额:128.50 元
        个人账户支付:100.00 元
        医保基金支付:28.50 元
        """
        let cands = parser.parse(text: text)
        #expect(cands.first { $0.kind == .documentType }?.documentType == "invoice")
        let exp = cands.first { $0.kind == .expense }
        #expect(exp?.amountYuan == "128.50")
        #expect(exp?.selfPayYuan == "100.00")
        #expect(exp?.insurancePaidYuan == "28.50")
    }

    @Test func parsesQualitativeLabsThousandsMoneyChildBirthDateAndTitlePriority() {
        let lab = """
        爱康国宾体检中心 检验报告单
        出生日期:2018-05-01
        采样日期:2026-11-22
        尿蛋白 阴性(-) 阴性
        乙肝表面抗原 阴性 阴性
        """
        let c1 = parser.parse(text: lab)
        #expect(c1.first { $0.kind == .documentType }?.documentType == "lab_report")
        #expect(c1.first { $0.kind == .date }?.dateString == "2026-11-22")
        #expect(c1.first { $0.kind == .hospital }?.hospital == "爱康国宾体检中心")
        let obs = c1.filter { $0.kind == .observation }
        #expect(obs.contains { $0.name == "尿蛋白" && $0.valueText == "阴性(-)" && $0.valueNumeric == nil })
        #expect(obs.contains { $0.name == "乙肝表面抗原" && $0.valueText == "阴性" })

        let invoice = """
        北京协和医院(东院) 医疗住院收费电子票据
        开票日期:2026-11-25
        金额合计(小写) ¥12,480.50 元
        医保统筹基金支付:9,200.00 元
        个人现金支付:3,280.50 元
        """
        let c2 = parser.parse(text: invoice)
        #expect(c2.first { $0.kind == .documentType }?.documentType == "invoice")
        #expect(c2.first { $0.kind == .hospital }?.hospital == "北京协和医院(东院)")
        let exp = c2.first { $0.kind == .expense }
        #expect(exp?.amountYuan == "12480.50")
        #expect(exp?.insurancePaidYuan == "9200.00")
        #expect(exp?.selfPayYuan == "3280.50")

        // 门诊病历正文提到“费用清单”,标题区优先仍归类为门诊病历
        let note = """
        上海瑞金医院 门诊病历
        就诊日期:2026-11-26
        处理:已开具处方,费用清单见附页。
        """
        let c3 = parser.parse(text: note)
        #expect(c3.first { $0.kind == .documentType }?.documentType == "outpatient_record")

        // 导引单含“超声检查”字样应识别为导引/申请单,且医保患者/血凝管/药品剂量不误抓为指标
        let guidance = """
        北京协和医院 门诊检验检查导引单
        姓名:测试甲 北京医保患者 01012345 号
        采血管:血凝管 2.0 ml
        检查项目:心脏彩色多普勒超声检查
        地点:门诊楼 3 层
        """
        let c4 = parser.parse(text: guidance)
        #expect(c4.first { $0.kind == .documentType }?.documentType == "guidance")
        #expect(c4.filter { $0.kind == .observation }.isEmpty)

        let rx = """
        北京协和医院 门诊处方笺
        阿司匹林肠溶片 100 mg × 30片
        阿托伐他汀钙片 20 mg 每晚一次
        """
        let c5 = parser.parse(text: rx)
        #expect(c5.filter { $0.kind == .observation }.isEmpty)
    }
}

@MainActor
struct AppStateTests {
    @Test func screenshotSenseTracksSeenIDsWithoutRepeatNagging() {
        let key = "lma_screenshot_seen_ids"
        let enabledKey = "lma_screenshot_sense_enabled"
        let savedIDs = UserDefaults.standard.stringArray(forKey: key)
        let savedEnabled = UserDefaults.standard.object(forKey: enabledKey)
        defer {
            if let savedIDs { UserDefaults.standard.set(savedIDs, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
            if let savedEnabled { UserDefaults.standard.set(savedEnabled, forKey: enabledKey) }
            else { UserDefaults.standard.removeObject(forKey: enabledKey) }
        }

        UserDefaults.standard.removeObject(forKey: key)
        #expect(ScreenshotSenseService.isEnabled)
        let batch = ["shot-1", "shot-2"]
        #expect(ScreenshotSenseService.unseenIDs(among: batch) == batch)
        ScreenshotSenseService.markSeen(batch)
        #expect(ScreenshotSenseService.unseenIDs(among: ["shot-1", "shot-2", "shot-3"]) == ["shot-3"])
        ScreenshotSenseService.isEnabled = false
        #expect(!ScreenshotSenseService.isEnabled)
    }

    @Test func selectedMemberPersistsAndFallsBackWhenDeleted() {
        let key = "lma_selected_member_id"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let m1 = FamilyMember(displayName: "妈妈")
        let m2 = FamilyMember(displayName: "爸爸")
        let s1 = AppState()
        s1.selectMember(from: [m1, m2])
        #expect(s1.selectedMemberID == m1.id)
        s1.selectedMemberID = m2.id

        let s2 = AppState()
        #expect(s2.selectedMemberID == m2.id)
        s2.selectMember(from: [m1, m2])
        #expect(s2.selectedMemberID == m2.id)
        // 成员被删除后自动回退到第一位
        s2.selectMember(from: [m1])
        #expect(s2.selectedMemberID == m1.id)
    }
}

struct OCRReconstructionTests {
    @Test func reconstructsTableRowByRowFromVisionCoordinates() {
        // Vision 输出顺序可能是按列的,坐标左下角为原点(midY 越大越靠上)
        let blocks = [
            OCRTextBlock(text: "3.9-6.1", minX: 0.80, midY: 0.70, height: 0.02),
            OCRTextBlock(text: "mmol/L", minX: 0.60, midY: 0.701, height: 0.02),
            OCRTextBlock(text: "8.72", minX: 0.42, midY: 0.699, height: 0.02),
            OCRTextBlock(text: "空腹血糖", minX: 0.20, midY: 0.70, height: 0.02),
            OCRTextBlock(text: "糖化血红蛋白", minX: 0.20, midY: 0.60, height: 0.02),
            OCRTextBlock(text: "7.8", minX: 0.42, midY: 0.60, height: 0.02),
            OCRTextBlock(text: "%", minX: 0.60, midY: 0.60, height: 0.02),
            OCRTextBlock(text: "4.0-6.0", minX: 0.80, midY: 0.60, height: 0.02),
        ]
        let text = OCRService.reconstructLines(from: blocks)
        let lines = text.components(separatedBy: .newlines)
        #expect(lines.count == 2)
        #expect(lines[0] == "空腹血糖 8.72 mmol/L 3.9-6.1")
        #expect(lines[1] == "糖化血红蛋白 7.8 % 4.0-6.0")
    }

    @Test func reconstructsSkewedPhotoRowsWithoutSplittingRightColumns() {
        // 模拟 -3.2° 斜拍:右侧列的 midY 比左侧高约 0.04(超过单行高度 0.02)
        let slope: CGFloat = 0.055
        let blocks = [
            OCRTextBlock(text: "血红蛋白 Hb", minX: 0.10, midY: 0.70 + slope * 0.10, height: 0.018),
            OCRTextBlock(text: "128", minX: 0.45, midY: 0.70 + slope * 0.45, height: 0.018),
            OCRTextBlock(text: "g/L", minX: 0.65, midY: 0.70 + slope * 0.65, height: 0.018),
            OCRTextBlock(text: "115-150", minX: 0.82, midY: 0.70 + slope * 0.82, height: 0.018),
            OCRTextBlock(text: "血小板计数 PLT", minX: 0.10, midY: 0.65 + slope * 0.10, height: 0.018),
            OCRTextBlock(text: "216", minX: 0.45, midY: 0.65 + slope * 0.45, height: 0.018),
            OCRTextBlock(text: "1029/L", minX: 0.65, midY: 0.65 + slope * 0.65, height: 0.018),
            OCRTextBlock(text: "125-350", minX: 0.82, midY: 0.65 + slope * 0.82, height: 0.018),
        ]
        let lines = OCRService.reconstructLines(from: blocks).components(separatedBy: .newlines)
        #expect(lines.count == 2)
        #expect(lines[0] == "血红蛋白 Hb 128 g/L 115-150")
        #expect(lines[1] == "血小板计数 PLT 216 1029/L 125-350")
        #expect(MedicalTextParser.normalizeUnit("1029/L", name: "血小板计数") == "10^9/L")
    }

    @Test func detectsGarbledNativePDFAndRotated90DegreeBlocks() {
        // 含大量替换字符/私用区字符的坏字体 PDF 文本应判为不可用,回退 Vision OCR
        let garbled = String(repeating: "\u{FFFD}\u{E001}?", count: 60) + "\nline2\nline3"
        #expect(!OCRService.isUsableNativePDFText(garbled))
        let good = """
        北京协和医院 检验报告单
        报告日期:2026-11-20 姓名:演示成员 科室:内分泌科
        白细胞计数 WBC 6.82 10^9/L 参考范围 3.5-9.5
        血红蛋白 Hb 128 g/L 参考范围 115-150
        空腹血糖 GLU 5.42 mmol/L 参考范围 3.9-6.1
        """
        #expect(OCRService.isUsableNativePDFText(good))

        // 90° 竖排块(高显著大于宽)应触发自动旋转坐标重排
        let rotatedBlocks = [
            OCRTextBlock(text: "空腹血糖", minX: 0.20, midY: 0.20, height: 0.14, width: 0.02),
            OCRTextBlock(text: "5.42", minX: 0.20, midY: 0.50, height: 0.08, width: 0.02),
            OCRTextBlock(text: "mmol/L", minX: 0.20, midY: 0.72, height: 0.12, width: 0.02),
            OCRTextBlock(text: "血红蛋白", minX: 0.35, midY: 0.20, height: 0.14, width: 0.02),
            OCRTextBlock(text: "128", minX: 0.35, midY: 0.50, height: 0.07, width: 0.02),
        ]
        #expect(OCRService.appearsRotated90Degrees(rotatedBlocks))
        let rebuilt = OCRService.reconstructLines(from: rotatedBlocks).components(separatedBy: .newlines)
        #expect(rebuilt.count == 2)
        #expect(rebuilt[0] == "空腹血糖 5.42 mmol/L")
        #expect(rebuilt[1] == "血红蛋白 128")
    }
}

struct MoneyParserTests {
    @Test func exactCentsConversion() {
        #expect(MoneyParser.toCents("486.50") == 48650)
        #expect(MoneyParser.toCents("12,480.50") == 1248050)
        #expect(MoneyParser.toCents("0.1") == 10)
        #expect(MoneyParser.toCents("¥12.345") == 1235)
        #expect(MoneyParser.toCents("48,6") == nil)
        #expect(MoneyParser.toCents("") == nil)
    }
}

@MainActor
struct ArchiveRepositoryTests {
    private func makeRepo() throws -> (ModelContainer, ArchiveRepository) {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let repo = ArchiveRepository(context: container.mainContext)
        repo.ensureSeedIndicators()
        return (container, repo)
    }

    @Test func confirmAllIsIdempotentAcrossReanalysis() throws {
        // ModelContext 对 ModelContainer 为弱引用,必须持有 container 直至测试结束
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let doc = MedicalDocument(
            member: m, title: "化验单", storedFileName: "t.pdf",
            originalFileName: "t.pdf", mimeType: "application/pdf", sha256: "hash-1"
        )
        doc.documentDate = ArchiveRepository.parseISODate("2026-11-20")
        repo.context.insert(doc)

        let candidates = [
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "lab_report"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "肌酐", valueNumeric: 68.5, unit: "umol/L"),
            ParsedCandidate(kind: .expense, provider: "swift_rules", amountYuan: "100.00", selfPayYuan: "30.00"),
        ]
        for _ in 0..<2 {
            repo.saveCandidates(candidates, on: doc)
            let errors = repo.confirmAll(on: doc)
            #expect(errors.isEmpty)
        }
        let obs = try repo.context.fetch(FetchDescriptor<ObservationRecord>())
        let exp = try repo.context.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(obs.count == 1)
        #expect(obs[0].indicator?.canonicalName == "肌酐")
        #expect(exp.count == 1)
        #expect(exp[0].totalCents == 10000)
        #expect(exp[0].selfPayCents == 3000)
    }

    @Test func oneClickOrganizeInfersMetadataAndMigratesDerivedRecords() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let d1 = MedicalDocument(member: m, title: "生化", storedFileName: "a.pdf",
                                 originalFileName: "a.pdf", mimeType: "application/pdf", sha256: "h-a")
        let d2 = MedicalDocument(member: m, title: "血常规", storedFileName: "b.jpg",
                                 originalFileName: "b.jpg", mimeType: "image/jpeg", sha256: "h-b")
        d1.documentDate = ArchiveRepository.parseISODate("2026-11-20")
        d1.hospital = "虚构市协和第一医院"
        repo.context.insert(d1)
        repo.context.insert(d2)
        let ind = repo.findOrCreateIndicator(name: "糖化血红蛋白")
        repo.context.insert(ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 7.8, document: d2))
        try repo.context.save()

        let enc = try repo.organize(documents: [d1, d2], member: m, draft: OrganizeDraft(department: "内分泌科"))
        #expect(enc.encounterDate?.medicalDateString == "2026-11-20")
        #expect(enc.hospital == "虚构市协和第一医院")
        #expect(enc.documents.count == 2)
        let obs = try repo.context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obs[0].encounter?.id == enc.id)

        // 疾病同名去重
        let c1 = repo.findOrCreateCondition(name: "高血压")
        let c2 = repo.findOrCreateCondition(name: " 高血压 ")
        #expect(c1.id == c2.id)
    }

    @Test func demoDataCoexistsWithUserMembersAndClearsSelectively() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let mine = FamilyMember(displayName: "本人", birthYear: 1990, notes: "青霉素过敏")
        repo.context.insert(mine)
        try repo.context.save()

        repo.loadDemoIfNeeded()
        var members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 2)
        #expect(members.contains { $0.displayName == "妈妈(演示)" })

        // 重复载入幂等
        repo.loadDemoIfNeeded()
        members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 2)

        repo.clearDemoData()
        members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 1)
        #expect(members.first?.displayName == "本人")
        #expect(members.first?.notes == "青霉素过敏")
        let encounters = try repo.context.fetch(FetchDescriptor<Encounter>())
        #expect(encounters.isEmpty)
    }

    @Test func reanalysisPreservesConfirmedAndIgnoredCandidatesWithoutDuplicates() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let doc = MedicalDocument(member: m, title: "化验单", storedFileName: "r.pdf",
                                  originalFileName: "r.pdf", mimeType: "application/pdf", sha256: "hash-re")
        repo.context.insert(doc)
        doc.isReady = true

        let c0 = ParsedCandidate(kind: .observation, provider: "swift_rules", name: "肌酐", valueNumeric: 68.5, unit: "umol/L")
        let c1 = ParsedCandidate(kind: .observation, provider: "swift_rules", name: "误识别项", valueNumeric: 999, unit: "x")
        repo.saveCandidates([c0, c1], on: doc)
        try repo.confirmCandidate(on: doc, at: 0)
        doc.rejectedIndices = [1]
        try repo.context.save()
        #expect(repo.isReviewComplete(doc))

        // 重新识别:顺序颠倒,已忽略项不应复活,已确认项保持已确认
        repo.saveCandidates([c1, c0], on: doc)
        #expect(doc.rejectedIndices == [0])
        #expect(doc.confirmedIndices == [1])
        #expect(repo.isReviewComplete(doc))

        let errors = repo.confirmAll(on: doc)
        #expect(errors.isEmpty)
        let obs = try repo.context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obs.count == 1)
        #expect(obs.first?.valueNumeric == 68.5)

        // 手动修改草稿保存后不丢失
        var drafts = repo.candidates(of: doc)
        drafts[1].valueNumeric = 69.0
        repo.saveCandidateDrafts(drafts, on: doc)
        #expect(repo.candidates(of: doc)[1].valueNumeric == 69.0)
    }

    @Test func deleteMemberCascadesRecordsAndCleansConditionLinks() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        let other = FamilyMember(displayName: "爸爸")
        repo.context.insert(m)
        repo.context.insert(other)
        let doc = MedicalDocument(member: m, title: "化验单", storedFileName: "del.pdf",
                                  originalFileName: "del.pdf", mimeType: "application/pdf", sha256: "hash-del")
        repo.context.insert(doc)
        let enc = Encounter(member: m, encounterDate: Date(), hospital: "市一医院")
        repo.context.insert(enc)
        doc.encounter = enc
        let ind = repo.findOrCreateIndicator(name: "肌酐")
        repo.context.insert(ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 80, encounter: enc))
        repo.context.insert(ExpenseRecord(encounter: enc, totalCents: 1000))
        repo.context.insert(ActionItemRecord(member: m, title: "复查", encounter: enc))
        let tag = repo.findOrCreateCondition(name: "高血压")
        tag.encounterIDs.append(enc.id)
        tag.documentIDs.append(doc.id)
        // 其他成员的独立记录应保留
        let otherInd = repo.findOrCreateIndicator(name: "血糖")
        repo.context.insert(ObservationRecord(member: other, indicator: otherInd, observedAt: Date(), valueNumeric: 5.5))
        try repo.context.save()

        repo.deleteMember(m)
        #expect(try repo.context.fetch(FetchDescriptor<FamilyMember>()).map(\.displayName) == ["爸爸"])
        #expect(try repo.context.fetch(FetchDescriptor<Encounter>()).isEmpty)
        #expect(try repo.context.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(try repo.context.fetch(FetchDescriptor<ExpenseRecord>()).isEmpty)
        #expect(try repo.context.fetch(FetchDescriptor<ActionItemRecord>()).isEmpty)
        let remainingObs = try repo.context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(remainingObs.count == 1 && remainingObs[0].member?.id == other.id)
        #expect(tag.encounterIDs.isEmpty && tag.documentIDs.isEmpty)
    }

    @Test func mergeEncounterMovesAllDerivedRecordsAndUpdatesAutoTitle() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let e1 = Encounter(member: m, encounterDate: ArchiveRepository.parseISODate("2026-11-20"), hospital: "甲医院")
        let e2 = Encounter(member: m, encounterDate: ArchiveRepository.parseISODate("2026-11-20"), hospital: "甲医院")
        repo.context.insert(e1)
        repo.context.insert(e2)
        let doc = MedicalDocument(member: m, title: "扫描单据-1", storedFileName: "m.jpg",
                                  originalFileName: "m.jpg", mimeType: "image/jpeg", sha256: "hash-merge")
        doc.encounter = e2
        repo.context.insert(doc)
        repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-11-20"),
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "lab_report"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "甲医院"),
        ], on: doc)
        _ = repo.confirmAll(on: doc)
        #expect(doc.title == "2026-11-20 · 检验报告 · 甲医院")

        let exp = ExpenseRecord(encounter: e2, totalCents: 2500)
        repo.context.insert(exp)
        let tag = repo.findOrCreateCondition(name: "糖尿病")
        tag.encounterIDs.append(e2.id)
        try repo.context.save()

        try repo.mergeEncounter(source: e2, into: e1)
        #expect(try repo.context.fetch(FetchDescriptor<Encounter>()).map(\.id) == [e1.id])
        #expect(doc.encounter?.id == e1.id)
        #expect(exp.encounter?.id == e1.id)
        #expect(tag.encounterIDs == [e1.id])
    }

    @Test func detachDocumentClearsDerivedEncounterLinksAndParsesInequalityValues() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let enc = Encounter(member: m, encounterDate: Date(), hospital: "市一医院")
        repo.context.insert(enc)
        let doc = MedicalDocument(member: m, title: "化验单", storedFileName: "det.pdf",
                                  originalFileName: "det.pdf", mimeType: "application/pdf", sha256: "hash-det")
        doc.encounter = enc
        repo.context.insert(doc)
        let ind = repo.findOrCreateIndicator(name: "促甲状腺激素")
        let obs = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 0.01,
                                    valueText: "<0.01", unit: "mIU/L", document: doc, encounter: enc)
        let exp = ExpenseRecord(encounter: enc, totalCents: 1200, document: doc)
        let todo = ActionItemRecord(member: m, title: "复查甲功", encounter: enc, sourceDocument: doc)
        repo.context.insert(obs)
        repo.context.insert(exp)
        repo.context.insert(todo)
        try repo.context.save()

        repo.detachDocumentFromEncounter(doc)
        #expect(doc.encounter == nil)
        #expect(obs.encounter == nil)
        #expect(exp.encounter == nil)
        #expect(todo.encounter == nil)

        // 不等号数值编辑解析保留数值与阈值文本
        let parsedIneq = ObservationValueParser.parse("<0.01")
        #expect(parsedIneq.numeric == 0.01)
        #expect(parsedIneq.text == "<0.01")
        let parsedPlain = ObservationValueParser.parse("7.8")
        #expect(parsedPlain.numeric == 7.8 && parsedPlain.text == nil)
        let parsedText = ObservationValueParser.parse("阴性")
        #expect(parsedText.numeric == nil && parsedText.text == "阴性")

        // 手动补充的空费用候选确认时应被拦截,不写入空金额费用
        let emptyExpDoc = MedicalDocument(member: m, title: "手动发票", storedFileName: "me.pdf",
                                          originalFileName: "me.pdf", mimeType: "application/pdf", sha256: "hash-me")
        repo.context.insert(emptyExpDoc)
        repo.saveCandidates([ParsedCandidate(kind: .expense, provider: "manual_add", amountYuan: "")], on: emptyExpDoc)
        #expect(throws: RepositoryError.self) {
            try repo.confirmCandidate(on: emptyExpDoc, at: 0)
        }
    }
}

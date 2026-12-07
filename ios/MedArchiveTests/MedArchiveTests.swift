import Foundation
import LocalAuthentication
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
        let obs = cands.filter { $0.kind == .observation }
        #expect(obs.count == 2)
        #expect(obs.contains { $0.name == "收缩压" && $0.valueNumeric == 138.0 && $0.unit == "mmHg" })
        #expect(obs.contains { $0.name == "舒张压" && $0.valueNumeric == 84.0 && $0.unit == "mmHg" })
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

    @Test func parsesRealScreenshotCBCWithoutUnitColumnAndAsteriskNames() {
        let ocr = """
        北京大学医院检验科报告单
        姓名：吴奇 门诊/住院号：2101211393 科室：内科 病区： 床号：
        项目 结果 参考值 项目 结果 参考值
        WBC *白细胞数 6.35 4.00~9.20 PCT 血小板比积
        RBC *红细胞数 6.99 14.09~5.74
        HGB *血红蛋白测定 137.0 131.0~172.0
        HCT *红细胞比积 46.5 38.0~50.8
        MCV *平均红细胞体积 66.5 + 82.6~99.1
        MCH *平均红细胞血红蛋白量 19.6 •26.9~33.8 PLT
        MCHC *平均红细胞血红蛋白浓度295 1 320～362
        PLT# *血小板数 271 100~320
        LYMPH%Y 淋巴细胞比值 45.8 120.0~40.0
        MONO% 单核细胞比值 6.6 3.0~10.0
        NEUT% 中性粒细胞比值 43.4 150.0~70.0
        EO% 嗜酸性粒细胞比值 3.60 0.50～5.00
        BASO% 嗜碱性粒细胞比值 0.60 0.00～1.00
        LYMPH# 淋巴细胞数 2.9 0.8~4.0
        MO# 单核细胞数 0.42 0.12~1.01
        NEUT# 中性粒细胞数 2.8 2.0~7.0 RBC
        EO# 嗜酸性粒细胞数 0.23 0.02~0.50 DIFF
        BASO# 嗜碱性粒细胞数 0.04 0.00~1.00
        RDW-CV 红细胞体积分布宽度 18.6 1 11.5~14.5
        RDW-SD 红细胞体积分布宽度 38.8 37.0～54.0
        MPV 平均血小板体积 9.4~12.5
        P-LCR 血小板大细胞率 13.0~43.0
        标本接收时间：2023-03-20 9:26 报告时间：2023-03-20 9:30
        """
        let cands = parser.parse(text: ocr)
        #expect(cands.first { $0.kind == .documentType }?.documentType == "lab_report")
        #expect(cands.first { $0.kind == .date }?.dateString == "2023-03-20")
        let obs = cands.filter { $0.kind == .observation }
        #expect(obs.count >= 19)
        #expect(obs.first { $0.name == "白细胞计数" }?.valueNumeric == 6.35)
        #expect(obs.first { $0.name == "白细胞计数" }?.unit == "10^9/L")
        #expect(obs.first { $0.name == "平均红细胞体积" }?.flag == "↓")
        #expect(obs.first { $0.name == "平均红细胞血红蛋白浓度" }?.valueNumeric == 295)
        #expect(obs.first { $0.name == "红细胞体积分布宽度CV" }?.unit == "%")
        #expect(obs.first { $0.name == "红细胞体积分布宽度SD" }?.unit == "fL")
        #expect(!obs.contains { $0.name == "平均血小板体积" })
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
        UserDefaults.standard.removeObject(forKey: enabledKey)
        #expect(ScreenshotSenseService.isEnabled == ScreenshotSenseService.isPhotoAccessGranted(),
                "未显式设置时,仅已授权照片访问的老用户默认开启,新用户默认关闭")
        ScreenshotSenseService.isEnabled = true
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

    @MainActor
    @Test func notificationBodyHidesSensitiveDetailByDefaultAndRestoresWhenDisabled() {
        let key = "medarchive.notifications.hideDetail"
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        UserDefaults.standard.removeObject(forKey: key)
        #expect(NotificationService.hideSensitiveDetail)
        let hidden = NotificationService.notificationBody(member: "妈妈", title: "复查甲状腺")
        #expect(!hidden.contains("妈妈"))
        #expect(!hidden.contains("甲状腺"))

        NotificationService.hideSensitiveDetail = false
        #expect(NotificationService.notificationBody(member: "妈妈", title: "复查甲状腺") == "妈妈：复查甲状腺")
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

    @Test func estimatesSkewByConsensusOnDenseTiltedMultiColumnTable() {
        // 6 列密集表格(行距 0.032)斜拍约 3.1°(斜率 0.055):跨行相邻列高度差也小于单行高,不能被跨行块对拉偏
        let slope: CGFloat = 0.055
        let pitch: CGFloat = 0.032
        let xs: [CGFloat] = [0.08, 0.24, 0.42, 0.56, 0.68, 0.84]
        var blocks: [OCRTextBlock] = []
        for row in 0..<5 {
            let baseY = 0.80 - CGFloat(row) * pitch
            for (col, x) in xs.enumerated() {
                blocks.append(OCRTextBlock(text: "r\(row)c\(col)", minX: x, midY: baseY + slope * x, height: 0.016))
            }
        }
        let estimated = OCRService.estimateSkewSlope(of: blocks)
        #expect(abs(estimated - slope) < 0.005)
        let lines = OCRService.reconstructLines(from: blocks).components(separatedBy: .newlines)
        #expect(lines.count == 5)
        #expect(lines[0] == "r0c0 r0c1 r0c2 r0c3 r0c4 r0c5")
        #expect(lines[4] == "r4c0 r4c1 r4c2 r4c3 r4c4 r4c5")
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
            ActionItemRecord.self, ExpenseRecord.self, MedicationRecord.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let repo = ArchiveRepository(context: container.mainContext)
        try repo.ensureSeedIndicators()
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
            try repo.saveCandidates(candidates, on: doc)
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
        let ind = try repo.findOrCreateIndicator(name: "糖化血红蛋白")
        repo.context.insert(ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 7.8, document: d2))
        try repo.context.save()

        let enc = try repo.organize(documents: [d1, d2], member: m, draft: OrganizeDraft(department: "内分泌科"))
        #expect(enc.encounterDate?.medicalDateString == "2026-11-20")
        #expect(enc.hospital == "虚构市协和第一医院")
        #expect(enc.documents.count == 2)
        let obs = try repo.context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obs[0].encounter?.id == enc.id)

        // 疾病同名去重
        let c1 = try repo.findOrCreateCondition(name: "高血压")
        let c2 = try repo.findOrCreateCondition(name: " 高血压 ")
        #expect(c1.id == c2.id)
    }

    @Test func demoDataCoexistsWithUserMembersAndClearsSelectively() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let mine = FamilyMember(displayName: "本人", birthYear: 1990, notes: "青霉素过敏")
        repo.context.insert(mine)
        try repo.context.save()

        try repo.loadDemoIfNeeded()
        var members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 2)
        #expect(members.contains { $0.displayName == "妈妈(演示)" })

        // 重复载入幂等
        try repo.loadDemoIfNeeded()
        members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 2)

        // 演示数据包含 1 份已归档原件(全部候选已确认)与 1 份待整理原件(未确认)
        let demoDocs = try repo.context.fetch(FetchDescriptor<MedicalDocument>())
        #expect(demoDocs.count == 2)
        let archived = demoDocs.first { $0.encounter != nil }
        let pending = demoDocs.first { $0.encounter == nil }
        #expect(archived != nil && archived?.isReady == true)
        #expect(pending != nil && pending?.isReady == true)
        #expect(archived.map { repo.isReviewComplete($0) } == true)
        #expect(pending.map { repo.isReviewComplete($0) } == false)
        let store = DocumentStore()
        #expect(archived.flatMap { store.data(for: $0.storedFileName) } != nil)
        #expect(pending.flatMap { store.data(for: $0.storedFileName) } != nil)

        try repo.clearDemoData()
        members = try repo.context.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 1)
        #expect(members.first?.displayName == "本人")
        #expect(members.first?.notes == "青霉素过敏")
        let encounters = try repo.context.fetch(FetchDescriptor<Encounter>())
        #expect(encounters.isEmpty)
        #expect(try repo.context.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(archived.flatMap { store.data(for: $0.storedFileName) } == nil)
        #expect(pending.flatMap { store.data(for: $0.storedFileName) } == nil)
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
        try repo.saveCandidates([c0, c1], on: doc)
        try repo.confirmCandidate(on: doc, at: 0)
        doc.rejectedIndices = [1]
        try repo.context.save()
        #expect(repo.isReviewComplete(doc))

        // 重新识别:顺序颠倒,已忽略项不应复活,已确认项保持已确认
        try repo.saveCandidates([c1, c0], on: doc)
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
        try repo.saveCandidateDrafts(drafts, on: doc)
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
        let ind = try repo.findOrCreateIndicator(name: "肌酐")
        repo.context.insert(ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 80, encounter: enc))
        repo.context.insert(ExpenseRecord(encounter: enc, totalCents: 1000))
        repo.context.insert(ActionItemRecord(member: m, title: "复查", encounter: enc))
        let tag = try repo.findOrCreateCondition(name: "高血压")
        tag.encounterIDs.append(enc.id)
        tag.documentIDs.append(doc.id)
        // 其他成员的独立记录应保留
        let otherInd = try repo.findOrCreateIndicator(name: "血糖")
        repo.context.insert(ObservationRecord(member: other, indicator: otherInd, observedAt: Date(), valueNumeric: 5.5))
        try repo.context.save()

        try repo.deleteMember(m)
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
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-11-20"),
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "lab_report"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "甲医院"),
        ], on: doc)
        _ = repo.confirmAll(on: doc)
        #expect(doc.title == "2026-11-20 · 检验报告 · 甲医院")

        let exp = ExpenseRecord(encounter: e2, totalCents: 2500)
        repo.context.insert(exp)
        let tag = try repo.findOrCreateCondition(name: "糖尿病")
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
        let ind = try repo.findOrCreateIndicator(name: "促甲状腺激素")
        let obs = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 0.01,
                                    valueText: "<0.01", unit: "mIU/L", document: doc, encounter: enc)
        let exp = ExpenseRecord(encounter: enc, totalCents: 1200, document: doc)
        let todo = ActionItemRecord(member: m, title: "复查甲功", encounter: enc, sourceDocument: doc)
        repo.context.insert(obs)
        repo.context.insert(exp)
        repo.context.insert(todo)
        try repo.context.save()

        try repo.detachDocumentFromEncounter(doc)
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
        try repo.saveCandidates([ParsedCandidate(kind: .expense, provider: "manual_add", amountYuan: "")], on: emptyExpDoc)
        #expect(throws: RepositoryError.self) {
            try repo.confirmCandidate(on: emptyExpDoc, at: 0)
        }
    }

    @Test func aiCandidatesMergeAndEncounterDraftApplyIdempotently() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let enc = Encounter(member: m, encounterDate: ArchiveRepository.parseISODate("2026-11-20"))
        repo.context.insert(enc)
        try repo.context.save()

        let extraction = AIDocumentExtraction(
            document_type: "lab_report",
            document_date: "2026-11-20",
            hospital: "北京大学医院",
            department: "内科",
            diagnoses: ["高脂血症"],
            observations: [
                .init(name: "白细胞计数", value_numeric: 6.35, value_text: nil, unit: nil, reference_low: 4.0, reference_high: 9.2, flag: nil),
                .init(name: "尿蛋白", value_numeric: nil, value_text: "阴性", unit: nil, reference_low: nil, reference_high: nil, flag: nil),
            ],
            expense: .init(total_yuan: "120.00", self_pay_yuan: "40.00", insurance_paid_yuan: "80.00"),
            action_items: [.init(title: "1个月后复查", action_type: "exam", due_date: "2026-12-20")]
        )
        let aiCands = AIService.candidates(from: extraction, provider: "ai:stub")
        #expect(aiCands.filter { $0.kind == .observation }.count == 2)
        #expect(aiCands.first { $0.name == "白细胞计数" }?.unit == "10^9/L")
        #expect(aiCands.filter { $0.kind == .actionItem }.count == 1)

        let ruleCands = [
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "other"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "白细胞计数", valueNumeric: 6.35, unit: "10^9/L"),
        ]
        let merged = AIService.mergeCandidates(rule: ruleCands, ai: aiCands)
        #expect(Set(merged.map(\.fingerprint)).count == merged.count)
        #expect(merged.first { $0.kind == .documentType }?.documentType == "lab_report")

        let draft = AIEncounterDraft(
            encounter_date: "2026-11-20",
            hospital: "北京大学医院",
            department: "内科",
            diagnosis_text: "高脂血症",
            summary_text: "定期复查。",
            conditions: ["高脂血症"],
            observations: extraction.observations,
            expenses: [extraction.expense!],
            action_items: extraction.action_items
        )
        let first = try repo.applyEncounterDraft(draft, to: enc)
        #expect(first >= 4)
        let second = try repo.applyEncounterDraft(draft, to: enc)
        #expect(second == 0)
        #expect(enc.diagnosisText == "高脂血症")
        #expect(try repo.context.fetch(FetchDescriptor<ExpenseRecord>()).count == 1)
        #expect(try repo.context.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
        #expect(try repo.context.fetch(FetchDescriptor<ActionItemRecord>()).count == 1)
        #expect(AIService.stripCodeFences("```json\n{\"a\":1}\n```") == "{\"a\":1}")
    }

    @Test func externalAIBridgeDeidentifiesPIIAndParsesChattyReplies() throws {
        let raw = """
        北京大学医院检验科报告单
        姓名：吴奇 患者：李明 门诊/住院号：2101211393 电话：13812345678 身份证：110101200305201234
        报告日期：20230320 WBC *白细胞数 6.35 4.00~9.20
        标本接收时间：2023-03-20 9:26
        """
        let masked = ExternalAIBridgeService.deidentify(raw)
        #expect(!masked.contains("吴奇"))
        #expect(!masked.contains("李明"))
        #expect(!masked.contains("2101211393"))
        #expect(!masked.contains("13812345678"))
        #expect(!masked.contains("110101200305201234"))
        #expect(masked.contains("20230320"))
        #expect(masked.contains("6.35"))
        #expect(masked.contains("2023-03-20"))
        #expect(masked.contains("北京大学医院"))

        // 正文带 {示例} 干扰花括号 + 数值/金额类型混写(字符串/数字)均应稳健解析
        let chattyReply = """
        好的，说明：格式参考 {示例}，以下是为您提取的结构化结果：
        ```json
        {"document_type":"lab_report","document_date":"2023-03-20","hospital":"北京大学医院","observations":[{"name":"白细胞计数","value_numeric":"6.35","unit":"10^9/L","reference_low":"4.0","reference_high":9.2}],"expense":{"total_yuan":128.5,"self_pay_yuan":40,"insurance_paid_yuan":"88.50"}}
        ```
        请核对后使用（如有疑问可回复 {重跑}）。
        """
        let cands = try ExternalAIBridgeService.parseDocumentReply(chattyReply)
        #expect(cands.count == 5)
        #expect(cands.contains { $0.name == "白细胞计数" && $0.valueNumeric == 6.35 })
        #expect(cands.contains { $0.kind == .expense && $0.amountYuan == "128.5" })

        let encReply = """
        整理结果如下（模板 {略}）：
        {"diagnosis_text":"高脂血症","summary_text":"定期复查","conditions":["高脂血症"],"observations":[{"name":"白细胞计数","value_numeric":6.35},{"name":"白细胞计数","value_numeric":6.35}],"expenses":[{"total_yuan":120},{"total_yuan":"120.00"}],"action_items":[{"title":"复查","action_type":"exam","due_date":"2026-12-20"},{"title":"复查","action_type":"exam","due_date":"2026-12-20"}]}
        """
        let draft = try ExternalAIBridgeService.parseEncounterReply(encReply)
        #expect(draft.diagnosis_text == "高脂血症")

        // 同一份草稿内含重复指标/费用/待办时,applyEncounterDraft 应去重只写一次
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let member = FamilyMember(displayName: "测试成员")
        repo.context.insert(member)
        let enc = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-11-20"))
        repo.context.insert(enc)
        try repo.context.save()
        let inserted = try repo.applyEncounterDraft(draft, to: enc)
        #expect(inserted == 4)
        #expect(try repo.context.fetch(FetchDescriptor<ObservationRecord>()).count == 1)
        #expect(try repo.context.fetch(FetchDescriptor<ExpenseRecord>()).count == 1)
        #expect(try repo.context.fetch(FetchDescriptor<ActionItemRecord>()).count == 1)

        #expect(throws: AIConfigError.self) {
            _ = try ExternalAIBridgeService.parseDocumentReply("这不是有效的 JSON 回复")
        }
    }

    @Test func expandedOCRParserHandlesComplexLabsOneSidedRefsBPExpensesTodosAndTiledMerge() {
        let parser = MedicalTextParser()
        let labOCR = """
        北京协和医院临床检验报告单
        报告日期：20261110
        γ-谷氨酰转肽酶 68.0 U/L ↑ 7~45
        总胆固醇(TC) 5.82 mmol/L 偏高 <5.20
        低密度脂蛋白胆固醇 3.85 mmol/L <3.40
        高密度脂蛋白胆固醇 0.95 mmol/L ≥1.04
        C反应蛋白 14.2 mq/L <10.0
        25-羟维生素D 18.5 ng/mL 30.0~100.0
        D-二聚体 0.62 mg/L <0.50
        癌胚抗原(CEA) 6.4 ng/mL <=5.0
        PT 凝血酶原时间 12.4 s 9.8~12.1
        血压：146/92 mmHg
        """
        let cands = parser.parse(text: labOCR)
        #expect(cands.first { $0.kind == .date }?.dateString == "2026-11-10")
        let obs = Dictionary(uniqueKeysWithValues: cands.filter { $0.kind == .observation }.compactMap { c in
            c.name.map { ($0, c) }
        })
        #expect(obs["γ-谷氨酰转肽酶"]?.valueNumeric == 68.0 && obs["γ-谷氨酰转肽酶"]?.flag == "↑")
        #expect(obs["总胆固醇"]?.flag == "↑")
        #expect(obs["低密度脂蛋白胆固醇"]?.referenceHigh == 3.4 && obs["低密度脂蛋白胆固醇"]?.flag == "↑")
        #expect(obs["高密度脂蛋白胆固醇"]?.referenceLow == 1.04 && obs["高密度脂蛋白胆固醇"]?.flag == "↓")
        #expect(obs["C反应蛋白"]?.unit == "mg/L" && obs["C反应蛋白"]?.flag == "↑")
        #expect(obs["25-羟维生素D"]?.flag == "↓")
        #expect(obs["D-二聚体"]?.flag == "↑")
        #expect(obs["癌胚抗原"]?.flag == "↑")
        #expect(obs["凝血酶原时间"]?.unit == "s" && obs["凝血酶原时间"]?.flag == "↑")
        #expect(obs["收缩压"]?.valueNumeric == 146.0 && obs["舒张压"]?.valueNumeric == 92.0)

        let usOCR = """
        北京天坛医院超声检查报告
        检查日期：2026-11-01
        超声提示：1. 甲状腺右叶结节(TI-RADS 3类)；2. 轻度脂肪肝。
        建议3个月后复查甲状腺彩超，2027-01-15门诊复诊。
        """
        let usCands = parser.parse(text: usOCR)
        #expect(usCands.contains { $0.kind == .conditionLink && ($0.name ?? "").contains("甲状腺右叶结节") })
        #expect(usCands.contains { $0.kind == .conditionLink && ($0.name ?? "").contains("脂肪肝") })
        #expect(usCands.contains { $0.kind == .actionItem && $0.dateString == "2027-01-30" })
        #expect(usCands.contains { $0.kind == .actionItem && $0.dateString == "2027-01-15" })

        let inferOCR = """
        医保结算单
        医保统筹支付：210.50元
        个人现金支付：89.50元
        """
        let exp = parser.parse(text: inferOCR).first { $0.kind == .expense }
        #expect(exp?.amountYuan == "300")
        #expect(exp?.insurancePaidYuan == "210.50")
        #expect(exp?.selfPayYuan == "89.50")

        // 长截图分片合并去重重叠行
        let merged = OCRService.mergeTiledTexts([
            "项目 结果 参考值\n白细胞 6.35 4.0~9.2\n红细胞 4.80 4.0~5.5",
            "红细胞 4.80 4.0~5.5\n血红蛋白 137 131~172",
        ])
        #expect(merged.components(separatedBy: "红细胞 4.80").count - 1 == 1)
        #expect(merged.contains("血红蛋白 137"))
        #expect(OCRService.medicalCustomWords.contains("HbA1c"))
        #expect(IndicatorCatalog.defaults.count >= 130)

        // 多义缩写(PCT/Tg)消歧 + 页脚免责声明不误抓待办
        let disambigOCR = """
        北京大学医院检验科报告单
        标本接收时间：2023-03-20
        PCT 降钙素原 0.85 ng/mL <0.5
        Tg 甲状腺球蛋白 12.5 ng/mL 1.4~78
        PCT 0.90 ng/mL <0.5
        TG 2.40 mmol/L <1.7
        此结果只对本标本负责 如有疑问请两日内复查
        """
        let disCands = parser.parse(text: disambigOCR)
        #expect(disCands.contains { $0.kind == .observation && $0.name == "降钙素原" && $0.valueNumeric == 0.85 })
        #expect(disCands.contains { $0.kind == .observation && $0.name == "降钙素原" && $0.valueNumeric == 0.90 })
        #expect(disCands.contains { $0.kind == .observation && $0.name == "甲状腺球蛋白" && $0.valueNumeric == 12.5 })
        #expect(disCands.contains { $0.kind == .observation && $0.name == "甘油三酯" && $0.valueNumeric == 2.40 })
        #expect(disCands.filter { $0.kind == .actionItem }.isEmpty)
    }

    @Test func seedIndicatorsUpgradeAddsMissingAndMergesAliasesIdempotently() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        // 模拟老版本已有一条无新别名的旧指标:清空后仅插入一条再触发升级
        let existing = try repo.context.fetch(FetchDescriptor<IndicatorDefinition>())
        for item in existing { repo.context.delete(item) }
        let legacy = IndicatorDefinition(categoryName: "炎症指标", canonicalName: "降钙素原", aliases: [], commonUnits: [])
        repo.context.insert(legacy)
        try repo.context.save()

        try repo.ensureSeedIndicators()
        try repo.ensureSeedIndicators()

        let all = try repo.context.fetch(FetchDescriptor<IndicatorDefinition>())
        #expect(all.count == IndicatorCatalog.defaults.count)
        #expect(all.filter { $0.canonicalName == "降钙素原" }.count == 1)
        #expect(legacy.aliases.contains("PCT"))
        #expect(legacy.commonUnits.contains("ng/mL"))
    }

    @Test func sameDayDifferentEncountersKeepIdenticalValuedObservations() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "妈妈")
        repo.context.insert(m)
        let day = ArchiveRepository.parseISODate("2026-11-22")
        let e1 = Encounter(member: m, encounterDate: day, hospital: "医院A")
        let e2 = Encounter(member: m, encounterDate: day, hospital: "医院B")
        repo.context.insert(e1)
        repo.context.insert(e2)
        try repo.context.save()

        let draft = AIEncounterDraft(
            encounter_date: "2026-11-22", hospital: nil, department: nil,
            diagnosis_text: nil, summary_text: nil, conditions: nil,
            observations: [.init(name: "白细胞计数", value_numeric: 6.35, value_text: nil, unit: "10^9/L", reference_low: nil, reference_high: nil, flag: nil)],
            expenses: nil, action_items: nil
        )
        #expect(try repo.applyEncounterDraft(draft, to: e1) == 1)
        #expect(try repo.applyEncounterDraft(draft, to: e2) == 1)
        #expect(try repo.applyEncounterDraft(draft, to: e2) == 0)
        #expect(try repo.context.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
    }

    @Test func reconstructsWideColumnLabTableFromRealVisionBlocksAndPairsOrphanLines() {
        // 真实 Apple Vision 坐标(修复前被错误斜率 -0.091 拆成错行,5 项指标漏抓 4 项)
        let blocks: [OCRTextBlock] = [
            .init(text: "检验报告单（虚构演示）", minX: 0.366, midY: 0.9310, height: 0.0216, width: 0.262),
            .init(text: "报告日期：2026年11月1日", minX: 0.095, midY: 0.7985, height: 0.0151, width: 0.207),
            .init(text: "项目", minX: 0.091, midY: 0.7435, height: 0.0172, width: 0.040),
            .init(text: "肌酐Cr", minX: 0.094, midY: 0.7184, height: 0.0146, width: 0.068),
            .init(text: "结果", minX: 0.204, midY: 0.7435, height: 0.0172, width: 0.040),
            .init(text: "单位 参考区间", minX: 0.253, midY: 0.7457, height: 0.0129, width: 0.165),
            .init(text: "87", minX: 0.220, midY: 0.7198, height: 0.0132, width: 0.027),
            .init(text: "umol/L 57-97", minX: 0.268, midY: 0.7193, height: 0.0174, width: 0.147),
            .init(text: "尿素氮 BUN", minX: 0.095, midY: 0.6907, height: 0.0151, width: 0.101),
            .init(text: "5.2", minX: 0.241, midY: 0.6918, height: 0.0129, width: 0.034),
            .init(text: "mmol/L 2.6-7.5", minX: 0.280, midY: 0.6918, height: 0.0129, width: 0.171),
            .init(text: "估算肾小球滤过率 eGFR 78.5 ml/min/1.73m2>90", minX: 0.095, midY: 0.6368, height: 0.0151, width: 0.439),
            .init(text: "血红蛋白 Hb", minX: 0.094, midY: 0.6110, height: 0.0153, width: 0.107),
            .init(text: "138", minX: 0.241, midY: 0.6121, height: 0.0130, width: 0.043),
            .init(text: "g/L", minX: 0.287, midY: 0.6099, height: 0.0130, width: 0.055),
            .init(text: "130-175", minX: 0.366, midY: 0.6121, height: 0.0130, width: 0.079),
            .init(text: "虚构演", minX: 0.354, midY: 0.5009, height: 0.1156, width: 0.215),
        ]
        let slope = OCRService.estimateSkewSlope(of: blocks)
        #expect(abs(slope) < 0.02)
        let text = OCRService.reconstructLines(from: blocks)
        let obs = MedicalTextParser().parse(text: text).filter { $0.kind == .observation }
        #expect(Set(obs.compactMap(\.name)) == ["肌酐", "尿素氮", "估算肾小球滤过率", "血红蛋白"])
        #expect(obs.first { $0.name == "肌酐" }?.valueNumeric == 87.0)

        // 跨行配对兜底:仅命中词典且单位兼容时合并,禁止跨指标错配
        let misaligned = """
        检验报告单
        报告日期：2026年11月1日
        肌酐Cr
        87 umol/L 57-97
        血红蛋白Hb
        138g/L 130-175
        白细胞计数
        5.2 mmol/L 3.5-9.5
        """
        let fallbackObs = MedicalTextParser().parse(text: misaligned).filter { $0.kind == .observation }
        #expect(fallbackObs.contains { $0.name == "肌酐" && $0.valueNumeric == 87.0 })
        #expect(fallbackObs.contains { $0.name == "血红蛋白" && $0.valueNumeric == 138.0 })
        #expect(!fallbackObs.contains { $0.name == "白细胞计数" })
    }

    @Test func ignoresCrossRowDiagonalPairsWhenColumnsAreNarrowlySpaced() {
        // 真实复测现场:列间距 0.11~0.146(< 0.15),且 138g/L 被 Vision 合并为单块;
        // 「上一行左列 ↔ 下一行中列」构成斜率约 +0.18 的伪对角线,绝不能把右列数值推给下一行项目名
        let blocks: [OCRTextBlock] = [
            .init(text: "检验报告单（虚构演示）", minX: 0.366, midY: 0.9310, height: 0.0216, width: 0.265),
            .init(text: "虚构市第一人民医院 检验报告单", minX: 0.098, midY: 0.8804, height: 0.0151, width: 0.262),
            .init(text: "姓名：测试甲科室：肾内科 样本类型：血清", minX: 0.095, midY: 0.8265, height: 0.0151, width: 0.348),
            .init(text: "报告日期：2026年11月1日", minX: 0.095, midY: 0.7985, height: 0.0151, width: 0.207),
            .init(text: "项目", minX: 0.095, midY: 0.7446, height: 0.0151, width: 0.040),
            .init(text: "肌酐Cr", minX: 0.094, midY: 0.7185, height: 0.0146, width: 0.071),
            .init(text: "结果", minX: 0.207, midY: 0.7446, height: 0.0151, width: 0.046),
            .init(text: "单位 参考区间", minX: 0.250, midY: 0.7446, height: 0.0151, width: 0.168),
            .init(text: "87", minX: 0.220, midY: 0.7198, height: 0.0132, width: 0.027),
            .init(text: "umol/L 57-97", minX: 0.265, midY: 0.7193, height: 0.0175, width: 0.150),
            .init(text: "尿素氮 BUN", minX: 0.095, midY: 0.6907, height: 0.0151, width: 0.101),
            .init(text: "5.2", minX: 0.241, midY: 0.6918, height: 0.0129, width: 0.037),
            .init(text: "mmol/L 2.6-7.5", minX: 0.277, midY: 0.6918, height: 0.0129, width: 0.174),
            .init(text: "尿酸 UA", minX: 0.095, midY: 0.6638, height: 0.0130, width: 0.070),
            .init(text: "356 umol/L 208-428", minX: 0.225, midY: 0.6641, height: 0.0168, width: 0.220),
            .init(text: "估算肾小球滤过率 eGFR 78.5 ml/min/1.73m2>90", minX: 0.095, midY: 0.6368, height: 0.0151, width: 0.439),
            .init(text: "血红蛋白 Hb", minX: 0.094, midY: 0.6110, height: 0.0152, width: 0.107),
            .init(text: "138g/L", minX: 0.240, midY: 0.6108, height: 0.0180, width: 0.111),
            .init(text: "130-175", minX: 0.354, midY: 0.6121, height: 0.0130, width: 0.091),
            .init(text: "检验者：虚构检验师 审核者：虚构审核师", minX: 0.095, midY: 0.5571, height: 0.0151, width: 0.326),
            .init(text: "（本报告为虚构演示数据，数值无医学意义）", minX: 0.095, midY: 0.5280, height: 0.0175, width: 0.335),
            .init(text: "虚构演", minX: 0.354, midY: 0.5010, height: 0.1170, width: 0.212),
            .init(text: "虚构演示数据·不构成医疗建议•SYNTHETIC DEMO", minX: 0.335, midY: 0.0323, height: 0.0132, width: 0.329),
        ]
        let slope = OCRService.estimateSkewSlope(of: blocks)
        #expect(abs(slope) < 0.02)
        let text = OCRService.reconstructLines(from: blocks)
        let obs = MedicalTextParser().parse(text: text).filter { $0.kind == .observation }
        #expect(obs.count == 5)
        #expect(obs.first { $0.name == "肌酐" }?.valueNumeric == 87.0)
        #expect(obs.first { $0.name == "尿素氮" }?.valueNumeric == 5.2)
        #expect(obs.first { $0.name == "尿酸" }?.valueNumeric == 356.0)
        #expect(obs.first { $0.name == "估算肾小球滤过率" }?.valueNumeric == 78.5)
        #expect(obs.first { $0.name == "血红蛋白" }?.valueNumeric == 138.0)
    }

    @Test func deepSeekPresetRequestBodyAndErrorMapping() {
        let preset = AIPreset.all.first { $0.id == "deepseek" }
        #expect(preset?.baseURL == "https://api.deepseek.com")
        #expect(preset?.model == "deepseek-flash")
        #expect(AIService.chatCompletionsURL(baseURL: "https://api.deepseek.com/") == "https://api.deepseek.com/chat/completions")
        #expect(AIService.chatCompletionsURL(baseURL: "https://api.deepseek.com/v1") == "https://api.deepseek.com/v1/chat/completions")

        let dsBody = AIService.requestBody(system: "只输出 JSON", prompt: "测试", model: "deepseek-flash", baseURL: "https://api.deepseek.com")
        #expect((dsBody["thinking"] as? [String: String])?["type"] == "disabled")
        #expect((dsBody["response_format"] as? [String: String])?["type"] == "json_object")

        let kimiBody = AIService.requestBody(system: "只输出 JSON", prompt: "测试", model: "kimi-k2-0905-preview", baseURL: "https://api.moonshot.cn/v1")
        #expect(kimiBody["thinking"] == nil)

        let r1Body = AIService.requestBody(system: "只输出 JSON", prompt: "测试", model: "deepseek-reasoner", baseURL: "https://api.deepseek.com")
        #expect(r1Body["thinking"] == nil)

        #expect(AIService.mapHTTPError(statusCode: 402, baseURL: "https://api.deepseek.com", model: "deepseek-flash") == .insufficientBalance)
        #expect(AIService.mapHTTPError(statusCode: 429, baseURL: "https://api.deepseek.com", model: "deepseek-flash") == .rateLimited)
        #expect(AIService.mapHTTPError(statusCode: 400, baseURL: "https://api.deepseek.com", model: "deepseek-chat") == .retiredModel("deepseek-chat"))
        #expect(AIService.mapHTTPError(statusCode: 401, baseURL: "https://api.deepseek.com", model: "deepseek-flash") == .httpError(401))

        #expect(AIConfigError.insufficientBalance.errorDescription?.contains("余额不足") == true)
        #expect(AIConfigError.retiredModel("deepseek-chat").errorDescription?.contains("deepseek-flash") == true)

        // DeepSeek JSON 模式要求提示词必须包含 JSON 指令,否则可能返回纯空白字符
        #expect(AIService.sharedPromptPack.system.contains("JSON"))
        #expect(AIService.sharedPromptPack.document_prompt_template.contains("JSON"))
        #expect(AIService.sharedPromptPack.encounter_prompt_template.contains("JSON"))
    }
}

struct SmartSuggestionAndAppLockTests {
    @Test func pinyinInitialsAndAliasMatchingFindsHospitalAndHistory() {
        let service = SmartSuggestionService()
        let py = SmartSuggestionService.pinyinIndex(of: "北医三院")
        #expect(py.full == "beiyisanyuan")
        #expect(py.initials == "bysy")

        var history: [String: SuggestionHistoryStat] = [:]
        SmartSuggestionService.record("北医三院", into: &history, at: Date().addingTimeInterval(-3600))
        SmartSuggestionService.record("北医三院", into: &history, at: Date())
        SmartSuggestionService.record("未知医院", into: &history, at: Date())

        let empty = service.suggestions(for: .hospital, query: "", history: history)
        #expect(empty.first?.title == "北医三院")
        #expect(empty.first?.count == 2)
        #expect(!empty.contains { $0.title == "未知医院" })

        // 词库含 7 家「北大/北医」开头的医院,单字「北」放宽至前 10;「北医」及拼音应在首屏前 5 命中
        let singleChar = service.suggestions(for: .hospital, query: "北", history: history, limit: 10)
        #expect(singleChar.contains { $0.title == "北京大学第三医院" })
        #expect(singleChar.first?.title == "北医三院")
        for q in ["北医", "北京大学", "bysy", "beiyisanyuan", "北医三"] {
            let res = service.suggestions(for: .hospital, query: q, history: history)
            #expect(res.contains { $0.title == "北京大学第三医院" }, "查询 \(q) 应命中北京大学第三医院")
        }

        let dept = service.suggestions(for: .department, query: "nfm", history: [:])
        #expect(dept.first?.title == "内分泌科")
        let cond = service.suggestions(for: .condition, query: "gxy", history: [:])
        #expect(cond.contains { $0.title == "高血压" })
        let ind = service.suggestions(for: .indicator, query: "hba1c", history: [:])
        #expect(ind.contains { $0.title == "糖化血红蛋白" })
    }

    @Test func diagnosisSplittingAndHistoryFrequencyOrdering() {
        let parts = SmartSuggestionService.splitDiagnoses("2型糖尿病; 高血压2级；高脂血症、冠心病")
        #expect(parts == ["2型糖尿病", "高血压2级", "高脂血症", "冠心病"])

        var history: [String: SuggestionHistoryStat] = [:]
        SmartSuggestionService.record("社区医院", into: &history, at: Date().addingTimeInterval(-7200))
        SmartSuggestionService.record("北京协和医院", into: &history, at: Date().addingTimeInterval(-3600))
        SmartSuggestionService.record("北京协和医院", into: &history, at: Date())
        let service = SmartSuggestionService()
        let top = service.suggestions(for: .hospital, query: "", history: history)
        #expect(top.first?.title == "北京协和医院")

        let matched = service.suggestions(for: .hospital, query: "协和", history: history)
        #expect(matched.first?.title == "北京协和医院")
        #expect(matched.first?.isFromHistory == true)
    }

    @MainActor
    @Test func appLockRespectsUserToggleAndBackgroundLock() {
        let key = "medarchive.applock.enabled"
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(false, forKey: key)
        let lock = AppLockService()
        #expect(!lock.isLocked)
        lock.lock()
        #expect(!lock.isLocked)

        lock.isEnabled = true
        #expect(UserDefaults.standard.bool(forKey: key))
        lock.lock()
        #expect(lock.isLocked)

        lock.isEnabled = false
        #expect(!lock.isLocked)
    }

    @MainActor
    @Test func appLockSetEnabledNeverReportsEnabledWithoutDevicePasscode() {
        let key = "medarchive.applock.enabled"
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(false, forKey: key)
        let lock = AppLockService()
        #expect(lock.setEnabled(false))
        #expect(!lock.isEnabled)

        let granted = lock.setEnabled(true)
        if granted {
            #expect(lock.isEnabled)
            #expect(lock.availabilityMessage == nil)
        } else {
            // 无锁屏密码的模拟器/设备必须诚实回退为关闭并给出引导说明
            #expect(!lock.isEnabled)
            #expect(!UserDefaults.standard.bool(forKey: key))
            #expect(lock.availabilityMessage?.contains("锁屏密码") == true)
        }
    }

    @MainActor
    private final class FakeBiometricContext: BiometricContext {
        var localizedCancelTitle: String?
        var canEvaluate = true
        var canEvaluateError: LAError.Code?
        var invalidated = false
        private var pendingReply: (@Sendable (Bool, Error?) -> Void)?

        func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
            if !canEvaluate, let code = canEvaluateError {
                error?.pointee = LAError(code) as NSError
                return false
            }
            return canEvaluate
        }

        func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void) {
            pendingReply = reply
        }

        func invalidate() {
            invalidated = true
        }

        func deliver(success: Bool, error: Error? = nil) {
            pendingReply?(success, error)
            pendingReply = nil
        }
    }

    @MainActor
    @Test func appLockTransientCapabilityErrorKeepsLockAndEnabledSetting() throws {
        let suite = "test.applock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "medarchive.applock.enabled")

        let fake = FakeBiometricContext()
        let lock = AppLockService(defaults: defaults, contextFactory: { fake }, bypassForTesting: false)
        #expect(lock.isLocked && lock.isEnabled)

        // R-01: notInteractive(-1004) / invalidContext(-10) 等临时错误不得解锁或永久关闭开关
        for code in [LAError.notInteractive, LAError.invalidContext] {
            fake.canEvaluate = false
            fake.canEvaluateError = code
            lock.unlock()
            #expect(lock.isLocked)
            #expect(lock.isEnabled)
            #expect(defaults.bool(forKey: "medarchive.applock.enabled"))
            #expect(lock.errorMessage != nil)
        }

        // 仅确实未设置锁屏密码才关闭开关并放行
        fake.canEvaluateError = .passcodeNotSet
        lock.unlock()
        #expect(!lock.isLocked)
        #expect(!lock.isEnabled)
        #expect(!defaults.bool(forKey: "medarchive.applock.enabled"))
        #expect(lock.availabilityMessage?.contains("锁屏密码") == true)
    }

    @MainActor
    @Test func appLockStaleSuccessCallbackCannotOverrideSubsequentLock() async throws {
        let suite = "test.applock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "medarchive.applock.enabled")

        let fake = FakeBiometricContext()
        let lock = AppLockService(defaults: defaults, contextFactory: { fake }, bypassForTesting: false)

        // R-02: 验证进行中切后台触发 lock(),随后投递旧的成功回调,必须被丢弃且 LAContext 被 invalidate
        lock.unlock()
        lock.lock()
        #expect(fake.invalidated)
        #expect(lock.isLocked)
        fake.deliver(success: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(lock.isLocked)

        // 新一轮验证成功后才能解锁
        lock.unlock()
        fake.deliver(success: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!lock.isLocked)
    }
}

@MainActor
struct UXWalkthroughRegressionTests {
    private func makeRepo() throws -> (ModelContainer, ArchiveRepository) {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self, MedicationRecord.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        return (container, ArchiveRepository(context: container.mainContext))
    }

    @MainActor
    @Test func freshInstallAppLockIsOptInAndUnlocked() {
        let suite = "test.applock.fresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let fresh = AppLockService(defaults: defaults, bypassForTesting: false)
        #expect(!fresh.isEnabled)
        #expect(!fresh.isLocked)
        fresh.lock()
        #expect(!fresh.isLocked)

        defaults.set(true, forKey: "medarchive.applock.enabled")
        let optedIn = AppLockService(defaults: defaults, bypassForTesting: false)
        #expect(optedIn.isEnabled)
        #expect(optedIn.isLocked)
    }

    @Test func guidanceSlipExtractsExamAppointmentAndInstructions() {
        let text = """
        北京大学第三医院检查导引单
        姓名：张伟    门诊号：M2026120501
        科室：内分泌科    申请医生：王建国
        申请日期：2026-12-05
        检查项目：腹部彩超（肝胆胰脾）
        检查地点：门诊楼3层 超声医学科 6诊室
        预约时间：2026-12-08 上午 08:30-09:00
        注意事项：
        1. 检查前需空腹8小时以上，禁食禁水。
        2. 请携带就诊卡及本导引单提前15分钟报到。
        """
        let cands = MedicalTextParser().parse(text: text)
        #expect(cands.first(where: { $0.kind == .documentType })?.documentType == DocumentKind.guidance.rawValue)
        #expect(cands.first(where: { $0.kind == .date })?.dateString == "2026-12-05")
        let exam = cands.first(where: { $0.kind == .actionItem })
        #expect(exam != nil)
        #expect(exam?.name == "腹部彩超（肝胆胰脾）")
        #expect(exam?.dateString == "2026-12-08")
        #expect(exam?.actionType == ActionKind.exam.rawValue)
        #expect(exam?.snippet?.contains("空腹8小时") == true)
        #expect(exam?.snippet?.contains("门诊楼3层") == true)
    }

    @Test func prescriptionExtractsMedicationsDosageAndDrugFee() {
        let text = """
        北京大学第三医院门诊处方笺
        科别：内分泌科    门诊号：M2026120501
        姓名：张伟    性别：男    年龄：38岁
        临床诊断：2型糖尿病
        开具日期：2026-12-05
        Rp.
        1. 盐酸二甲双胍缓释片 0.5g×30片 × 2盒
           用法：每次 0.5g  每日2次  口服
        2. 磷酸西格列汀片 100mg×7片 × 2盒
           用法：每次 100mg  每日1次  口服
        医师：王建国    审核药师：李明
        药费金额：128.50元
        """
        let cands = MedicalTextParser().parse(text: text)
        #expect(cands.first(where: { $0.kind == .documentType })?.documentType == DocumentKind.prescription.rawValue)
        #expect(cands.first(where: { $0.kind == .expense })?.amountYuan == "128.50")
        #expect(cands.first(where: { $0.kind == .conditionLink })?.name == "2型糖尿病")
        let meds = cands.filter { $0.kind == .medication }
        #expect(meds.count == 2)
        #expect(meds[0].name == "盐酸二甲双胍缓释片")
        #expect(meds[0].dosage == "0.5g")
        #expect(meds[0].frequency == "每日2次 口服")
        #expect(meds[1].name == "磷酸西格列汀片")
        #expect(meds[1].dosage == "100mg")
        #expect(meds[1].frequency == "每日1次 口服")
    }

    @Test func organizePreservesConfirmedDiagnosisLinksTagsAndDetectsBatchConflicts() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "本人")
        repo.context.insert(m)

        func makeDoc(_ name: String, date: String, hospital: String, text: String) throws -> MedicalDocument {
            let doc = MedicalDocument(member: m, title: name, storedFileName: name,
                                      originalFileName: name, mimeType: "image/jpeg", sha256: "sha-\(name)")
            repo.context.insert(doc)
            let cands = MedicalTextParser().parse(text: text)
            try repo.saveCandidates(cands, on: doc)
            _ = repo.confirmAll(on: doc)
            return doc
        }

        let rx = try makeDoc("rx.jpg", date: "2026-12-05", hospital: "北京大学第三医院", text: """
            北京大学第三医院门诊处方笺
            临床诊断：2型糖尿病
            开具日期：2026-12-05
            1. 盐酸二甲双胍缓释片 0.5g×30片 × 2盒
               用法：每次 0.5g  每日2次  口服
            """)
        let receipt = try makeDoc("receipt.jpg", date: "2026-12-05", hospital: "北京大学第三医院", text: """
            北京市门诊收费票据
            医院：北京大学第三医院
            就诊日期：2026-12-05
            合计金额：613.50
            个人自付：233.50
            医保统筹支付：380.00
            """)
        let oldLab = MedicalDocument(member: m, title: "old.jpg", storedFileName: "old.jpg",
                                     originalFileName: "old.jpg", mimeType: "image/jpeg", sha256: "sha-old")
        oldLab.documentDate = ArchiveRepository.parseISODate("2026-11-01")
        oldLab.hospital = "虚构市第一人民医院"
        oldLab.isReady = true
        repo.context.insert(oldLab)
        try repo.context.save()

        let docs = [rx, receipt, oldLab]
        let summary = repo.summarizeBatch(docs)
        #expect(summary.hasConflict)
        #expect(summary.distinctDates == ["2026-11-01", "2026-12-05"])
        #expect(summary.distinctHospitals.count == 2)
        #expect(summary.date?.medicalDateString == "2026-12-05")
        #expect(summary.hospital == "北京大学第三医院")
        #expect(summary.diagnosis == "2型糖尿病")

        let enc = try repo.organize(documents: docs, member: m, draft: OrganizeDraft(date: summary.date, hospital: summary.hospital))
        #expect(enc.diagnosisText == "2型糖尿病")
        let tags = try repo.context.fetch(FetchDescriptor<ConditionTag>())
        #expect(tags.first(where: { $0.name == "2型糖尿病" })?.encounterIDs.contains(enc.id) == true)
        let meds = try repo.context.fetch(FetchDescriptor<MedicationRecord>())
        #expect(meds.count == 1)
        #expect(meds[0].encounter?.id == enc.id)

        let existing = Encounter(member: m, encounterDate: Date(), hospital: "北京协和医院")
        repo.context.insert(existing)
        try repo.context.save()
        try repo.detachDocumentFromEncounter(rx)
        #expect(meds[0].encounter == nil)
        _ = try repo.organize(documents: [rx], member: m, draft: OrganizeDraft(encounterID: existing.id))
        #expect(existing.diagnosisText == "2型糖尿病")
        #expect(meds[0].encounter?.id == existing.id)

        try repo.deleteMember(m)
        #expect(try repo.context.fetch(FetchDescriptor<MedicationRecord>()).isEmpty)
    }

    @Test func hospitalAbbreviationExpandsForGlobalSearch() {
        let hits = SmartSuggestionService.shared.canonicalHospitals(matching: "北医三院")
        #expect(hits.contains("北京大学第三医院"))
    }

    @Test func prescriptionParsesGluedSpecInlineUsageAndConcentrationPrefix() {
        let text = """
        北京大学第三医院门诊处方笺
        开具日期：2026-12-05
        1. 阿莫西林胶囊0.25g×24粒 每次0.5g 每日3次 口服
        2. 0.9%氯化钠注射液 250ml
           用法：每次 250ml 每日1次 静脉滴注
        """
        let meds = MedicalTextParser().parse(text: text).filter { $0.kind == .medication }
        #expect(meds.count == 2)
        #expect(meds[0].name == "阿莫西林胶囊")
        #expect(meds[0].dosage == "0.5g")
        #expect(meds[0].frequency == "每日3次 口服")
        #expect(meds[1].name == "氯化钠注射液")
        #expect(meds[1].dosage == "250ml")
        #expect(meds[1].frequency == "每日1次 静脉滴注")
    }

    @Test func abnormalFlagDoesNotMarkNegativeOrNoAbnormalityText() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "本人")
        repo.context.insert(m)
        let ind = try repo.findOrCreateIndicator(name: "尿蛋白")

        for normalText in ["未见异常", "无异常", "未见明显异常", "阴性", "正常"] {
            let obs = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueText: normalText)
            #expect(EncounterDetailView.abnormalFlag(for: obs) == nil, "\(normalText) 不应被标为异常")
        }
        let positive = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueText: "阳性")
        #expect(EncounterDetailView.abnormalFlag(for: positive) == "!")
        let low = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 78.5, referenceLow: 90)
        #expect(EncounterDetailView.abnormalFlag(for: low) == "↓")
    }

    @Test func reminderPromptOnlyForTodayOrFutureAndWhenDisabled() {
        let saved = NotificationService.isEnabled
        defer { NotificationService.isEnabled = saved }
        NotificationService.isEnabled = false
        let now = ArchiveRepository.parseISODate("2026-12-06")!
        let past = ArchiveRepository.parseISODate("2023-05-01")!
        let future = ArchiveRepository.parseISODate("2026-12-08")!

        #expect(!NotificationService.shouldPromptForReminder(dueDate: past, now: now))
        #expect(NotificationService.shouldPromptForReminder(dueDate: now, now: now))
        #expect(NotificationService.shouldPromptForReminder(dueDate: future, now: now))
        #expect(!NotificationService.shouldPromptForReminder(dueDate: nil, now: now))

        NotificationService.isEnabled = true
        #expect(!NotificationService.shouldPromptForReminder(dueDate: future, now: now))
    }

    @Test func explicitDiagnosisOverrideAndStaticBatchSummaryAreConsistent() throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let m = FamilyMember(displayName: "本人")
        repo.context.insert(m)
        let doc = MedicalDocument(member: m, title: "rx.jpg", storedFileName: "rx.jpg",
                                  originalFileName: "rx.jpg", mimeType: "image/jpeg", sha256: "sha-rx-override")
        repo.context.insert(doc)
        let cands = MedicalTextParser().parse(text: "北京大学第三医院门诊处方笺\n临床诊断：2型糖尿病\n开具日期：2026-12-05")
        try repo.saveCandidates(cands, on: doc)
        _ = repo.confirmAll(on: doc)

        let staticSummary = ArchiveRepository.summarizeBatch([doc]) { repo.candidates(of: $0) }
        let repoSummary = repo.summarizeBatch([doc])
        #expect(staticSummary.date?.medicalDateString == repoSummary.date?.medicalDateString)
        #expect(staticSummary.hospital == repoSummary.hospital)
        #expect(staticSummary.diagnosis == "2型糖尿病")

        let cleared = try repo.organize(documents: [doc], member: m, draft: OrganizeDraft(diagnosis: ""))
        #expect(cleared.diagnosisText == nil, "用户在表单中显式清空诊断后,不得再自动填回")

        let custom = try repo.organize(documents: [doc], member: m, draft: OrganizeDraft(diagnosis: "高血压"))
        #expect(custom.diagnosisText == "高血压")
    }

    @Test func aiMedicationExtractionNormalizesDoseMergesAndAppliesEncounterIdempotently() throws {
        let reply = """
        以下是提取结果：
        ```json
        {
          "document_type": "prescription",
          "document_date": "2026-12-05",
          "hospital": "北京大学第三医院",
          "medications": [
            {"name": "盐酸二甲双胍缓释片", "dosage": "每次0.5g", "frequency": "每日2次 口服", "duration_text": "长期"},
            {"name": "  ", "dosage": "1片"},
            {"name": "阿莫西林胶囊", "dosage": "每次 0.5g", "frequency": "每日3次 口服", "duration_text": "7天"}
          ]
        }
        ```
        """
        let aiCands = try ExternalAIBridgeService.parseDocumentReply(reply)
        let aiMeds = aiCands.filter { $0.kind == .medication }
        #expect(aiMeds.count == 2)
        #expect(aiMeds[0].dosage == "0.5g")

        let ruleMeds = [ParsedCandidate(
            kind: .medication, provider: "swift_rules",
            name: "盐酸二甲双胍缓释片", dosage: "0.5g", frequency: "每日2次 口服", durationText: "长期"
        )]
        let merged = AIService.mergeCandidates(rule: ruleMeds, ai: aiCands)
        #expect(merged.filter { $0.kind == .medication }.count == 2)

        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let member = FamilyMember(displayName: "本人")
        repo.context.insert(member)
        let enc = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-12-05"))
        repo.context.insert(enc)
        try repo.context.save()

        let draft = try ExternalAIBridgeService.parseEncounterReply("""
        {"medications": [
          {"name": "盐酸二甲双胍缓释片", "dosage": "每次0.5g", "frequency": "每日2次 口服", "duration_text": "长期"},
          {"name": "盐酸二甲双胍缓释片", "dosage": "0.5g", "frequency": "每日2次 口服", "duration_text": "长期"}
        ]}
        """)
        #expect(try repo.applyEncounterDraft(draft, to: enc) == 1)
        #expect(try repo.applyEncounterDraft(draft, to: enc) == 0)
        let meds = try repo.context.fetch(FetchDescriptor<MedicationRecord>())
        #expect(meds.count == 1)
        #expect(meds[0].drugName == "盐酸二甲双胍缓释片")
        #expect(meds[0].dosage == "0.5g")
        #expect(meds[0].encounter?.id == enc.id)
        #expect(meds[0].sourceType == "ai_confirmed")
        #expect(AIService.sharedPromptPack.document_prompt_template.contains("medications"))
        #expect(AIService.sharedPromptPack.encounter_prompt_template.contains("medications"))
    }

    @Test func encounterAIReplyRejectsEmptyOrIrrelevantJSON() throws {
        for raw in ["{}", "{\"foo\": 1}", "{\"diagnosis_text\": \"   \", \"medications\": []}"] {
            #expect(throws: AIConfigError.self) {
                _ = try ExternalAIBridgeService.parseEncounterReply(raw)
            }
        }
        let emptyDraft = AIEncounterDraft()
        #expect(!emptyDraft.hasContent)
        let valid = try ExternalAIBridgeService.parseEncounterReply(#"{"summary_text": "复诊记录"}"#)
        #expect(valid.hasContent)
    }

    @Test func newTodoInfersCategoryFromTitleWithoutManualPicker() {
        #expect(TodosView.inferredKind(for: "3 个月后复查糖化血红蛋白") == .exam)
        #expect(TodosView.inferredKind(for: "下周做腹部彩超") == .exam)
        #expect(TodosView.inferredKind(for: "取病理报告") == .document)
        #expect(TodosView.inferredKind(for: "补充住院发票") == .document)
        #expect(TodosView.inferredKind(for: "提交商保报销材料") == .reimbursement)
        #expect(TodosView.inferredKind(for: "带老人去门诊看看") == .followup)
        #expect(TodosView.inferredKind(for: "3个月后复查肾功能并取报告") == .exam)
    }

    @Test func incompleteAPIConfigurationFallsBackToExternalHandoffReadiness() {
        let kimi = "https://api.moonshot.cn/v1"
        let model = "kimi-k2-0905-preview"
        #expect(!AISettingsStore.isConfigurationReady(enabled: false, baseURL: kimi, model: model, hasAPIKey: true, allowRemote: true))
        #expect(!AISettingsStore.isConfigurationReady(enabled: true, baseURL: kimi, model: model, hasAPIKey: false, allowRemote: false))
        #expect(!AISettingsStore.isConfigurationReady(enabled: true, baseURL: kimi, model: model, hasAPIKey: false, allowRemote: true))
        #expect(!AISettingsStore.isConfigurationReady(enabled: true, baseURL: kimi, model: model, hasAPIKey: true, allowRemote: false))
        #expect(AISettingsStore.isConfigurationReady(enabled: true, baseURL: kimi, model: model, hasAPIKey: true, allowRemote: true))
        #expect(AISettingsStore.isConfigurationReady(enabled: true, baseURL: "http://127.0.0.1:11434/v1", model: "qwen3:8b", hasAPIKey: false, allowRemote: false))
        #expect(!AISettingsStore.isConfigurationReady(enabled: true, baseURL: "not a url", model: "qwen3:8b", hasAPIKey: true, allowRemote: true))
        #expect(!AISettingsStore.isConfigurationReady(enabled: true, baseURL: kimi, model: "   ", hasAPIKey: true, allowRemote: true))
    }

    @Test func externalAISheetShowsOnlyMedicalTextAndWrapsInstructionsOnSend() {
        let raw = "姓名：张伟 电话：13800138000\n检查项目：腹部彩超\n预约时间：2026-12-08"
        let visible = ExternalAIBridgeService.reviewableDocumentText(ocrText: raw)
        #expect(!visible.contains("value_numeric"))
        #expect(!visible.contains("document_type"))
        #expect(!visible.contains("张伟"))
        #expect(!visible.contains("13800138000"))
        #expect(visible.contains("腹部彩超"))

        let outbound = ExternalAIBridgeService.wrapDocumentPrompt(reviewedText: visible)
        #expect(outbound.contains("document_type"))
        #expect(outbound.contains("medications"))
        #expect(outbound.contains("腹部彩超"))
        #expect(!outbound.contains("{{OCR_TEXT}}"))
        #expect(!outbound.contains("张伟"))
    }

    @Test func auditRound1ParsingAndRedactionFixes() throws {
        let le = ObservationValueParser.parse("<=0.5")
        #expect(le.numeric == 0.5)
        #expect(le.text == "<=0.5")
        let ge = ObservationValueParser.parse(">=100")
        #expect(ge.numeric == 100)
        #expect(ge.text == ">=100")
        let lt = ObservationValueParser.parse("<0.01")
        #expect(lt.numeric == 0.01)
        let partial = ObservationValueParser.parse("<=")
        #expect(partial.numeric == nil)
        #expect(partial.text == nil)
        #expect(throws: ObservationInputError.self) {
            _ = try ObservationValueParser.validated("<=", low: "", high: "")
        }
        #expect(ObservationValueParser.parse("0.05").numeric == 0.05)
        let validated = try ObservationValueParser.validated("<=0.5", low: "", high: "1.0")
        #expect(validated.numeric == 0.5)

        #expect(MoneyParser.toCents("¥ 48.60") == 4860)
        #expect(MoneyParser.toCents("120.50 元") == 12050)
        #expect(MoneyParser.toCents("1,280.50 元") == 128050)
        #expect(MoneyParser.toCents("¥") == nil)

        let parser = MedicalTextParser()
        let diagCands = parser.parse(text: "门诊诊断：1. 甲状腺结节1.2cm；2. 高血压\n报告日期：2025-02-31")
        let condNames = diagCands.filter { $0.kind == .conditionLink }.map(\.name)
        #expect(condNames.contains("甲状腺结节1.2cm"))
        #expect(condNames.contains("高血压"))
        #expect(!diagCands.contains { $0.kind == .date && $0.dateString == "2025-02-31" })
        let leapCands = parser.parse(text: "报告日期：2024-02-29")
        #expect(leapCands.contains { $0.kind == .date && $0.dateString == "2024-02-29" })

        let noColon = TextRedactor.deidentify("姓名 张三 性别 女 报告日期 2023-03-20")
        #expect(!noColon.contains("张三"))
        #expect(noColon.contains("性别 女"))
        #expect(noColon.contains("2023-03-20"))
        let adjacent = TextRedactor.deidentify("手机13800138000 身份证号11010119900307777X")
        #expect(!adjacent.contains("13800138000"))
        #expect(!adjacent.contains("11010119900307777X"))
        let withColon = TextRedactor.deidentify("姓名：李四 性别：男 科室：内科")
        #expect(!withColon.contains("李四"))
        #expect(withColon.contains("性别：男"))
    }

    @Test func auditRound2AIEndpointRedactionAndUnitMatching() throws {
        #expect(AIEndpointPolicy.origin("http://api.moonshot.cn/v1") == nil)
        #expect(AIEndpointPolicy.origin("http://8.8.8.8:11434/v1") == nil)
        #expect(AIEndpointPolicy.origin("https://api.moonshot.cn/v1") == "https://api.moonshot.cn:443")
        #expect(AIEndpointPolicy.origin("http://192.168.1.20:11434/v1") == "http://192.168.1.20:11434")
        #expect(AIEndpointPolicy.origin("http://localhost:11434/v1") == "http://localhost:11434")
        #expect(throws: AIConfigError.missingBaseURL) {
            try AISettingsStore.validate(baseURL: "http://api.openai.com/v1", model: "gpt-4o-mini", apiKey: "sk-test", allowRemote: true)
        }

        let raw = "姓名：张伟 电话：13800138000\n糖化血红蛋白 7.8 %"
        let remote = AIService.outboundOCRText(raw, baseURL: "https://api.moonshot.cn/v1")
        #expect(!remote.contains("张伟"))
        #expect(!remote.contains("13800138000"))
        #expect(remote.contains("7.8 %"))
        let local = AIService.outboundOCRText(raw, baseURL: "http://127.0.0.1:11434/v1")
        #expect(local == raw)

        let pctProcal = AIService.observationCandidate(
            .init(name: "PCT", value_numeric: 0.08, unit: "ng/mL", reference_high: 0.5),
            provider: "test"
        )
        #expect(pctProcal?.name == "降钙素原")
        let pctPlatelet = AIService.observationCandidate(
            .init(name: "PCT", value_numeric: 0.21, unit: "%", reference_low: 0.1, reference_high: 0.3),
            provider: "test"
        )
        #expect(pctPlatelet?.name == "血小板比积")
        let tgLipid = AIService.observationCandidate(
            .init(name: "TG", value_numeric: 1.7, unit: "mmol/L"),
            provider: "test"
        )
        #expect(tgLipid?.name == "甘油三酯")
    }

    @Test func auditRound3CascadeAndBackupIntegrity() async throws {
        let (container, repo) = try makeRepo()
        defer { withExtendedLifetime(container) {} }
        let ctx = container.mainContext
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let enc = Encounter(member: m, hospital: "测试医院")
        ctx.insert(enc)
        let doc = try repo.ingest(data: Data("cascade-doc-\(UUID().uuidString)".utf8), originalFileName: "a.jpg", mimeType: "image/jpeg", member: m)
        doc.encounter = enc
        let tag = ConditionTag(name: "测试疾病")
        tag.encounterIDs.append(enc.id)
        tag.documentIDs.append(doc.id)
        ctx.insert(tag)
        let manualExp = ExpenseRecord(encounter: enc, totalCents: 5000, document: nil)
        ctx.insert(manualExp)
        let manualMed = MedicationRecord(member: m, drugName: "手工药", document: nil, encounter: enc)
        ctx.insert(manualMed)
        let ind = try repo.findOrCreateIndicator(name: "肌酐")
        let manualObs = ObservationRecord(member: m, indicator: ind, observedAt: Date(), valueNumeric: 70, document: nil, encounter: enc)
        ctx.insert(manualObs)
        let manualTodo = ActionItemRecord(member: m, title: "手工待办", encounter: enc, sourceDocument: nil)
        ctx.insert(manualTodo)
        try Persistence.commit(ctx)

        try repo.deleteDocument(doc)
        #expect(!tag.documentIDs.contains(doc.id))

        try repo.deleteEncounter(enc)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<MedicationRecord>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<ActionItemRecord>()).isEmpty)
        #expect(!tag.encounterIDs.contains(enc.id))

        // 即使用户修改了演示成员备注，也能通过 isDemo 清除演示数据及其费用
        try repo.loadDemoIfNeeded()
        let demoMember = try ctx.fetch(FetchDescriptor<FamilyMember>()).first { $0.isDemo }
        demoMember?.notes = "用户改过的备注"
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).count == 1)
        try repo.clearDemoData()
        #expect(try ctx.fetch(FetchDescriptor<FamilyMember>()).allSatisfy { !$0.isDemo && $0.displayName != "妈妈(演示)" })
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).isEmpty)

        // 非 UUID 字符串 ID 的备份包：主外键确定性映射，成员/就诊/指标/观测完整关联
        let json = """
        {
          "format": "lma-portable-v1", "createdAt": "2026-12-01T00:00:00Z", "source": "desktop",
          "members": [{"id": "member-1", "displayName": "外部成员", "birthYear": 1980, "notes": null, "createdAt": "2026-12-01T00:00:00Z"}],
          "encounters": [{"id": "enc-1", "memberId": "member-1", "encounterDate": "2026-12-01", "hospital": "外部医院", "department": null, "encounterType": "outpatient", "diagnosisText": null, "summaryText": null, "sourceType": "manual", "createdAt": "2026-12-01T00:00:00Z"}],
          "documents": [], "conditions": [],
          "indicators": [{"id": "ind-1", "categoryName": "肾功能", "canonicalName": "外部肌酐", "aliases": [], "commonUnits": ["umol/L"], "loinc": null, "isActive": true}],
          "observations": [{"id": "obs-1", "memberId": "member-1", "encounterId": "enc-1", "indicatorId": "ind-1", "documentId": null, "observedAt": "2026-12-01T08:00:00Z", "valueNumeric": 66.0, "valueText": null, "unit": "umol/L", "referenceLow": 41, "referenceHigh": 81, "referenceText": null, "hospitalOrLab": null, "sourceSnippet": null, "sourceType": "manual", "isConfirmed": true}],
          "actionItems": [], "expenses": [], "medications": []
        }
        """
        let manifest = try JSONEncoder().encode(BackupManifest(
            format: "lma-portable-v1", createdAt: "2026-12-01T00:00:00Z", appVersion: "0.2.21",
            encrypted: false, kdf: nil, saltHex: nil, documentsCount: 0
        ))
        let zip = try ZipArchive.write(entries: [("manifest.json", manifest), ("data.json", Data(json.utf8))])
        _ = try await BackupService(context: ctx).importBackup(archiveData: zip, password: "")
        let extMember = try ctx.fetch(FetchDescriptor<FamilyMember>()).first { $0.displayName == "外部成员" }
        let extEnc = try ctx.fetch(FetchDescriptor<Encounter>()).first { $0.hospital == "外部医院" }
        let extObs = try ctx.fetch(FetchDescriptor<ObservationRecord>()).first { $0.valueNumeric == 66.0 }
        #expect(extMember != nil && extEnc != nil && extObs != nil)
        #expect(extEnc?.member?.id == extMember?.id)
        #expect(extObs?.member?.id == extMember?.id && extObs?.encounter?.id == extEnc?.id)
        #expect(extObs?.indicator?.canonicalName == "外部肌酐")
        #expect(BackupService.deterministicUUID(for: "member-1") != BackupService.deterministicUUID(for: "member-2"))
    }

    @Test func auditRound4ZipGateAndInboxPoisonPill() async throws {
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            func current() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let gate = OCRResumeGate()
        let counter = CounterBox()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    gate.resumeOnce { counter.increment() }
                }
            }
        }
        #expect(counter.current() == 1)

        let plainZip = try ZipArchive.write(entries: [("data.json", Data("{}".utf8))])
        let encZip = try ZipArchive.write(entries: [("payload.enc", Data([1, 2, 3]))])
        #expect(!ZipArchive.containsEncryptedPayload(in: plainZip))
        #expect(ZipArchive.containsEncryptedPayload(in: encZip))
        #expect(!BackupService.needsPassword(for: plainZip))
        #expect(BackupService.needsPassword(for: encZip))

        // 构造恶意 Deflate 条目头：compSize=1KB, rawSize=500MB，必须在预分配内存前拒绝
        var bomb = Data()
        func le<T: FixedWidthInteger>(_ v: T) {
            var x = v.littleEndian
            bomb.append(Data(bytes: &x, count: MemoryLayout<T>.size))
        }
        le(UInt32(0x02014b50)); le(UInt16(20)); le(UInt16(20)); le(UInt16(0x0800)); le(UInt16(0)); le(UInt16(0)); le(UInt16(0x21))
        le(UInt32(0)); le(UInt32(1024)); le(UInt32(500 * 1024 * 1024))
        le(UInt16(5)); le(UInt16(0)); le(UInt16(0)); le(UInt16(0)); le(UInt16(0)); le(UInt32(0)); le(UInt32(0))
        bomb.append(Data("a.bin".utf8))
        let centralSize = UInt32(bomb.count)
        le(UInt32(0x06054b50)); le(UInt16(0)); le(UInt16(0)); le(UInt16(1)); le(UInt16(1)); le(centralSize); le(UInt32(0)); le(UInt16(0))
        #expect(throws: ZipArchiveError.self) { _ = try ZipArchive.read(data: bomb) }
        #expect(!ZipArchive.containsEncryptedPayload(in: bomb))

        // 投递箱毒丸 .json：首次计入失败并清理，第二次不再重复报错
        let container = try ModelContainer(for: Schema([FamilyMember.self, Encounter.self, MedicalDocument.self, ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self, ActionItemRecord.self, ExpenseRecord.self, MedicationRecord.self]), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        defer { withExtendedLifetime(container) {} }
        container.mainContext.insert(FamilyMember(displayName: "本人"))
        try container.mainContext.save()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("poison-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("\(UUID().uuidString).json"))
        _ = SharedInboxService.drain(inboxDirectory: dir, into: container.mainContext)
        #expect(SharedInboxService.lastFailureCount == 1)
        _ = SharedInboxService.drain(inboxDirectory: dir, into: container.mainContext)
        #expect(SharedInboxService.lastFailureCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}

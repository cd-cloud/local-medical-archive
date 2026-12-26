import Foundation
import SwiftData
import Testing
@testable import MedArchive

@MainActor
struct EncounterQuickPhrasesAndTitleIndexTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        return container
    }

    @Test func carePhrasesAdjustByDepartmentAndKind() {
        let general = EncounterQuickPhrases.carePhrases(kind: .outpatient, department: "")
        #expect(general == ["需复诊", "正常", "有异常", "吃药"])

        let endo = EncounterQuickPhrases.carePhrases(kind: .outpatient, department: "内分泌科")
        #expect(endo.contains("需复诊") && endo.contains("吃药"))
        #expect(endo.contains("血糖偏高") && endo.contains("调降糖药"))
        #expect(!endo.contains("血压偏高"))

        let cardio = EncounterQuickPhrases.carePhrases(kind: .outpatient, department: "心内科")
        #expect(cardio.contains("血压偏高"))

        let er = EncounterQuickPhrases.carePhrases(kind: .emergency, department: "")
        #expect(er.contains("急诊留观"))

        let all = EncounterQuickPhrases.carePhrases(kind: .outpatient, department: "内分泌心内混合")
        #expect(Set(all).count == all.count, "短语不得重复")
    }

    @Test func phraseToggleAndSingleSelectWorkCleanly() {
        var text = ""
        text = EncounterQuickPhrases.togglePhrase("吃药", in: text)
        #expect(text == "吃药")
        text = EncounterQuickPhrases.togglePhrase("需复诊", in: text)
        #expect(text == "吃药、需复诊")
        #expect(EncounterQuickPhrases.hasPhrase("需复诊", in: text))
        text = EncounterQuickPhrases.togglePhrase("吃药", in: text)
        #expect(text == "需复诊")

        #expect(EncounterQuickPhrases.singleSelectPhrase("正常", in: "") == "正常")
        #expect(EncounterQuickPhrases.singleSelectPhrase("有异常", in: "正常") == "有异常")
        #expect(EncounterQuickPhrases.singleSelectPhrase("正常", in: "正常") == "")
    }

    @Test func examPairsSyncLegacyFieldsAndDecodeLegacyJSON() throws {
        let container = try makeContainer()
        let ctx = container.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let enc = Encounter(member: member, kind: .exam)
        ctx.insert(enc)
        enc.applyExamPairs([
            ExamItemPair(item: " 胃镜 ", result: "浅表性胃炎"),
            ExamItemPair(item: "", result: ""),
            ExamItemPair(item: "血常规", result: ""),
        ])
        #expect(enc.examPairs.count == 2)
        #expect(enc.examItemsText == "胃镜、血常规")
        #expect(enc.diagnosisText == "浅表性胃炎")

        let decoded = try JSONDecoder().decode([ExamItemPair].self, from: Data(#"[{"item":"CT","result":"正常"}]"#.utf8))
        #expect(decoded.first?.item == "CT" && decoded.first?.result == "正常")

        let legacyTextOnly = Encounter(member: member, kind: .exam, diagnosisText: "未见异常", examItemsText: "胃镜")
        let initial = legacyTextOnly.initialExamPairsForEditing()
        #expect(initial.count == 1 && initial.first?.item == "胃镜" && initial.first?.result == "未见异常")
        let brandNew = Encounter(member: member, kind: .exam)
        #expect(brandNew.initialExamPairsForEditing().isEmpty, "新建默认 0 对配对")
    }

    @Test func titleIndexPrefersPrintedTitleAndAvoidsPrescriptionMisjudgmentOnReceipt() {
        let rx = DocumentTitleIndex.suggest(ocrText: "北京大学人民医院\n处方笺\n姓名：张三\n阿莫西林胶囊 0.5g 口服")
        #expect(rx.title == "处方笺" && rx.kind == .prescription)

        let lab = DocumentTitleIndex.suggest(ocrText: "北京大学人民医院血常规检验报告单\n白细胞计数 6.2\n参考范围 3.5-9.5")
        #expect(lab.title == "血常规检验报告单" && lab.kind == .labReport)

        let invoice = DocumentTitleIndex.suggest(ocrText: "门诊电子收费票据\n票据代码 110001\n票据号码 00988\n阿莫西林胶囊 单价20 数量1\n个人现金支付 20\n合计金额 20")
        #expect(invoice.kind == .invoice, "带药名的缴费票据不能被误判为处方")
        #expect(invoice.title?.contains("收费票据") == true, "自带标题的票据优先用自带标题，实际 \(invoice.title ?? "nil")")

        let invoiceNoHeader = DocumentTitleIndex.suggest(ocrText: "票据代码 110001 票据号码 00988\n合计金额 20.00 个人现金支付 20.00")
        #expect(invoiceNoHeader.kind == .invoice && invoiceNoHeader.title == "缴费发票")

        let coarseRx = DocumentTitleIndex.suggest(ocrText: "Rp 阿莫西林胶囊 0.5g\n用法用量 每日三次 口服\n医师签名")
        #expect(coarseRx.title == "开药处方" && coarseRx.kind == .prescription)

        let none = DocumentTitleIndex.suggest(ocrText: "公园散步风景不错", fallbackKind: .other)
        #expect(none.title == nil && none.kind == .other)
    }

    @Test func ocrWritebackPrefillsKindAndTitleButNeverOverridesUserChoices() throws {
        let container = try makeContainer()
        let ctx = container.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "IMG_9911", storedFileName: "s1.png", originalFileName: "IMG_9911.png", mimeType: "image/png", sha256: UUID().uuidString)
        ctx.insert(doc)
        try ctx.save()
        let repo = ArchiveRepository(context: ctx)

        let text1 = "北京大学人民医院\n处方笺\n阿莫西林胶囊 0.5g 口服\n用法用量 每日三次"
        doc.ocrText = text1
        try repo.applyOCRWritebackCandidates(MedicalTextParser().parse(text: text1), on: doc)
        #expect(doc.kind == .prescription, "未分类单据应按 OCR 预填类型")
        #expect(doc.title == "处方笺", "未改过文件名应预填 OCR 智能标题，实际 \(doc.title)")

        // 用户手动改名 + 手动改类型后，重新 OCR 绝不覆盖
        try repo.renameDocument(doc, customTitle: "妈妈的开药单")
        doc.kind = .invoice
        let text2 = "北京大学人民医院血常规检验报告单\n白细胞 6.1"
        doc.ocrText = text2
        try repo.applyOCRWritebackCandidates(MedicalTextParser().parse(text: text2), on: doc)
        #expect(doc.title == "妈妈的开药单", "用户自定义文件名不能被重新识别覆盖")
        #expect(doc.kind == .invoice, "已确定的文件类型不能被重新识别覆盖")
    }

    @Test func encounterDTOLegacyJSONWithoutExamPairsDecodesCleanly() throws {
        let dto = PortableBackup.EncounterDTO(
            id: UUID().uuidString, memberId: UUID().uuidString, encounterDate: "2026-12-20",
            hospital: "市一医院", department: "消化内科", encounterType: "exam",
            diagnosisText: "浅表性胃炎", summaryText: nil, sourceType: "manual", createdAt: "2026-12-20T10:00:00Z",
            examItemsText: "胃镜", examPairs: [ExamItemPair(item: "胃镜", result: "浅表性胃炎")]
        )
        let data = try JSONEncoder().encode(dto)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "examPairs")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let legacyDecoded = try JSONDecoder().decode(PortableBackup.EncounterDTO.self, from: legacyData)
        #expect(legacyDecoded.examPairs == nil)
        #expect(legacyDecoded.examItemsText == "胃镜")

        let roundTrip = try JSONDecoder().decode(PortableBackup.EncounterDTO.self, from: data)
        #expect(roundTrip.examPairs?.first?.item == "胃镜")
        #expect(roundTrip.examPairs?.first?.result == "浅表性胃炎")
    }
}

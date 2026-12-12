import Foundation
import SwiftData

extension ArchiveRepository {
    @discardableResult
    func loadDemoIfNeeded() throws -> FamilyMember {
        try Persistence.transaction(context) {
            try loadDemoContent()
        }
    }

    private func loadDemoContent() throws -> FamilyMember {
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        if let existing = members.first(where: { $0.isDemo || $0.notes == "虚构演示数据" }) {
            return existing
        }
        let m = FamilyMember(displayName: "妈妈(演示)", birthYear: 1958, notes: "虚构演示数据")
        m.isDemo = true
        context.insert(m)
        let enc = Encounter(
            member: m, encounterDate: Self.parseISODate("2026-11-20"),
            hospital: "虚构市协和第一医院", department: "内分泌科",
            diagnosisText: "2型糖尿病; 高血压2级", summaryText: "口干多饮 2 月余,规律服药,3 个月后复查糖化血红蛋白。"
        )
        context.insert(enc)

        // 1. 已归档的虚构化验单原件(带 OCR 原文与已确认候选,新手可查看原件与指标来源)
        let ocr1 = """
        虚构市协和第一医院 检验报告单（虚构演示）
        姓名：妈妈(演示) 性别：女 年龄：68岁 科室：内分泌科
        报告日期：2026-11-20
        项目 结果 单位 参考范围
        糖化血红蛋白 7.8 ↑ % 4.0-6.0
        空腹血糖 8.72 ↑ mmol/L 3.9-6.1
        肌酐 68.5 umol/L 41-81
        本报告为虚构演示数据，仅用于功能体验，不构成任何医疗建议。
        """
        var archivedDoc: MedicalDocument?
        if let png1 = DemoReportRenderer.renderPNG(
            date: "2026-11-20", department: "内分泌科",
            items: [
                .init(name: "糖化血红蛋白", value: "7.8", unit: "%", reference: "4.0-6.0", abnormal: true),
                .init(name: "空腹血糖", value: "8.72", unit: "mmol/L", reference: "3.9-6.1", abnormal: true),
                .init(name: "肌酐", value: "68.5", unit: "umol/L", reference: "41-81", abnormal: false),
            ]
        ) {
            let doc = try ingest(data: png1, originalFileName: "2026-11-20-内分泌科检验报告(演示).png", mimeType: "image/png", member: m)
            doc.encounter = enc
            doc.kind = .labReport
            doc.documentDate = Self.parseISODate("2026-11-20")
            doc.hospital = "虚构市协和第一医院"
            doc.ocrText = ocr1
            doc.ocrEngine = "demo"
            doc.isReady = true
            let cands: [ParsedCandidate] = [
                ParsedCandidate(kind: .documentType, provider: "demo", documentType: "lab_report"),
                ParsedCandidate(kind: .date, provider: "demo", dateString: "2026-11-20"),
                ParsedCandidate(kind: .hospital, provider: "demo", hospital: "虚构市协和第一医院"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "糖化血红蛋白", valueNumeric: 7.8, unit: "%", referenceLow: 4.0, referenceHigh: 6.0, flag: "↑"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "空腹血糖", valueNumeric: 8.72, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1, flag: "↑"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "肌酐", valueNumeric: 68.5, unit: "umol/L", referenceLow: 41, referenceHigh: 81),
            ]
            doc.candidatesData = try JSONEncoder().encode(cands)
            doc.confirmedIndices = Array(cands.indices)
            archivedDoc = doc
        }

        // 2. 待整理/待核对的虚构复查单(encounter = nil,首页出现「待整理」提醒,供新手亲手体验核对归档)
        let ocr2 = """
        虚构市协和第一医院 检验报告单（虚构演示）
        姓名：妈妈(演示) 性别：女 年龄：68岁 科室：内分泌科
        报告日期：2026-12-01
        项目 结果 单位 参考范围
        糖化血红蛋白 7.4 ↑ % 4.0-6.0
        空腹血糖 7.9 ↑ mmol/L 3.9-6.1
        肌酐 66.0 umol/L 41-81
        本报告为虚构演示数据，仅用于功能体验，不构成任何医疗建议。
        """
        if let png2 = DemoReportRenderer.renderPNG(
            date: "2026-12-01", department: "内分泌科",
            items: [
                .init(name: "糖化血红蛋白", value: "7.4", unit: "%", reference: "4.0-6.0", abnormal: true),
                .init(name: "空腹血糖", value: "7.9", unit: "mmol/L", reference: "3.9-6.1", abnormal: true),
                .init(name: "肌酐", value: "66.0", unit: "umol/L", reference: "41-81", abnormal: false),
            ]
        ) {
            let pending = try ingest(data: png2, originalFileName: "2026-12-01-内分泌科复查单(演示).png", mimeType: "image/png", member: m)
            pending.kind = .labReport
            pending.documentDate = Self.parseISODate("2026-12-01")
            pending.hospital = "虚构市协和第一医院"
            pending.ocrText = ocr2
            pending.ocrEngine = "demo"
            pending.isReady = true
            let cands: [ParsedCandidate] = [
                ParsedCandidate(kind: .documentType, provider: "demo", documentType: "lab_report"),
                ParsedCandidate(kind: .date, provider: "demo", dateString: "2026-12-01"),
                ParsedCandidate(kind: .hospital, provider: "demo", hospital: "虚构市协和第一医院"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "糖化血红蛋白", valueNumeric: 7.4, unit: "%", referenceLow: 4.0, referenceHigh: 6.0, flag: "↑"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "空腹血糖", valueNumeric: 7.9, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1, flag: "↑"),
                ParsedCandidate(kind: .observation, provider: "demo", name: "肌酐", valueNumeric: 66.0, unit: "umol/L", referenceLow: 41, referenceHigh: 81),
            ]
            pending.candidatesData = try JSONEncoder().encode(cands)
        }

        // 3. 三个时间点的连续指标记录,让趋势图一眼可见变化
        let hba1c = try findOrCreateIndicator(name: "糖化血红蛋白")
        let glu = try findOrCreateIndicator(name: "空腹血糖")
        let cr = try findOrCreateIndicator(name: "肌酐")
        for (dateStr, a1c, glucose) in [("2026-05-12", 8.4, 9.6), ("2026-08-15", 8.1, 9.1)] {
            let d = Self.parseISODate(dateStr)!
            context.insert(ObservationRecord(
                member: m, indicator: hba1c, observedAt: d,
                valueNumeric: a1c, unit: "%", referenceLow: 4.0, referenceHigh: 6.0,
                hospitalOrLab: "虚构市协和第一医院"
            ))
            context.insert(ObservationRecord(
                member: m, indicator: glu, observedAt: d,
                valueNumeric: glucose, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1,
                hospitalOrLab: "虚构市协和第一医院"
            ))
        }
        let latest = Self.parseISODate("2026-11-20")!
        context.insert(ObservationRecord(
            member: m, indicator: hba1c, observedAt: latest,
            valueNumeric: 7.8, unit: "%", referenceLow: 4.0, referenceHigh: 6.0,
            hospitalOrLab: "虚构市协和第一医院", document: archivedDoc, encounter: enc, sourceType: "vision+rules"
        ))
        context.insert(ObservationRecord(
            member: m, indicator: glu, observedAt: latest,
            valueNumeric: 8.72, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1,
            hospitalOrLab: "虚构市协和第一医院", document: archivedDoc, encounter: enc, sourceType: "vision+rules"
        ))
        context.insert(ObservationRecord(
            member: m, indicator: cr, observedAt: latest,
            valueNumeric: 68.5, unit: "umol/L", referenceLow: 41, referenceHigh: 81,
            hospitalOrLab: "虚构市协和第一医院", document: archivedDoc, encounter: enc, sourceType: "vision+rules"
        ))

        context.insert(ExpenseRecord(
            encounter: enc, expenseDate: Self.parseISODate("2026-11-20"),
            totalCents: 48650, selfPayCents: 17450, insurancePaidCents: 31200,
            reimbursedCents: 8000, status: .reimbursed
        ))
        let t1 = try findOrCreateCondition(name: "2型糖尿病")
        let t2 = try findOrCreateCondition(name: "高血压")
        t1.encounterIDs.append(enc.id)
        t2.encounterIDs.append(enc.id)
        if let archivedDoc {
            t1.documentIDs.append(archivedDoc.id)
            t2.documentIDs.append(archivedDoc.id)
        }
        return m
    }

    func clearDemoData() throws {
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        let demoMembers = members.filter { $0.isDemo || $0.notes == "虚构演示数据" }
        guard !demoMembers.isEmpty else { return }
        let demoDocs = demoMembers.flatMap { $0.documents }
        let originals = demoDocs.map { ($0.sha256, $0.storedFileName) }
        try Persistence.transaction(context) {
            let demoEncIDs = Set(demoMembers.flatMap { $0.encounters.map(\.id) })
            let demoDocIDs = Set(demoDocs.map(\.id))
            let allExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
            for exp in allExpenses where exp.encounter.map({ demoEncIDs.contains($0.id) }) == true
                || exp.document.map({ demoDocIDs.contains($0.id) }) == true {
                context.delete(exp)
            }
            for doc in demoDocs { context.delete(doc) }
            for m in demoMembers { context.delete(m) }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags {
                tag.encounterIDs.removeAll { demoEncIDs.contains($0) }
                tag.documentIDs.removeAll { demoDocIDs.contains($0) }
            }
        }
        for (digest, stored) in originals where findDocumentBySHA256(digest) == nil {
            DocumentStore().delete(storedFileName: stored)
        }
    }
}

#if DEBUG
import Foundation
import SwiftData
import UIKit

@MainActor
enum UITestV10ScenarioSeeds {
    private static func makePDF(title: String, hospital: String?, dateText: String, code: String) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 595, height: 842))
            (title as NSString).draw(at: CGPoint(x: 48, y: 56), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 26), .foregroundColor: UIColor.black,
            ])
            let lines = [
                "机构：\(hospital ?? "未注明")",
                "报告日期 \(dateText)",
                "样本编号 \(code)",
                "虚构测试资料 · 仅供软件测试，无真实个人或诊疗信息。",
            ]
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 48, y: 120 + CGFloat(i) * 36), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.black,
                ])
            }
        }
    }

    @discardableResult
    private static func makeDoc(
        ctx: ModelContext, repo: ArchiveRepository, id: UUID? = nil,
        member: FamilyMember, title: String, hospital: String?, dateISO: String?,
        kindRaw: String?, code: String, encounter: Encounter? = nil,
        candidates: [ParsedCandidate]? = nil, confirmed: [Int] = [], rejected: [Int] = []
    ) -> MedicalDocument {
        let data = makePDF(title: title, hospital: hospital, dateText: dateISO ?? "未注明", code: code)
        let doc = try! repo.ingest(data: data, originalFileName: "\(code).pdf", mimeType: "application/pdf", member: member)
        if let id { doc.id = id }
        doc.title = title
        doc.hospital = hospital
        doc.documentDate = dateISO.flatMap(ArchiveRepository.parseISODate)
        doc.kindRaw = kindRaw
        doc.ocrText = "\(title)\n机构：\(hospital ?? "未注明")\n报告日期 \(dateISO ?? "未注明")\n样本编号 \(code)"
        doc.isReady = true
        doc.encounter = encounter
        if let candidates {
            try? repo.saveCandidates(candidates, on: doc)
        } else {
            try? repo.saveCandidates([
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.2, unit: "mmol/L"),
            ], on: doc)
        }
        doc.confirmedIndices = confirmed
        doc.rejectedIndices = rejected
        return doc
    }

    private static func fixedUUID(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "B2000000-0000-0000-0000-%012d", suffix))!
    }

    static func seedWalkthrough(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom)
        ctx.insert(dad)

        let eyeEnc = Encounter(
            member: mom, encounterDate: ArchiveRepository.parseISODate("2026-03-18"),
            hospital: "春城眼科中心", department: "眼科", kind: .outpatient
        )
        eyeEnc.id = fixedUUID(10)
        ctx.insert(eyeEnc)

        let cEnc1 = Encounter(
            member: mom, encounterDate: ArchiveRepository.parseISODate("2026-03-10"),
            hospital: "春城人民医院", department: "内分泌科", kind: .outpatient
        )
        cEnc1.id = fixedUUID(11)
        ctx.insert(cEnc1)

        let cEnc2 = Encounter(
            member: mom, encounterDate: ArchiveRepository.parseISODate("2026-03-12"),
            hospital: "春城社区门诊", department: "内科", kind: .outpatient
        )
        cEnc2.id = fixedUUID(12)
        ctx.insert(cEnc2)

        let yiEnc = Encounter(
            member: dad, encounterDate: ArchiveRepository.parseISODate("2026-03-11"),
            hospital: "爸爸单位医院", department: "内科", kind: .outpatient
        )
        yiEnc.id = fixedUUID(13)
        ctx.insert(yiEnc)

        // 妈妈已有就诊里的 1 份历史基线件（验证 A 不碰已有件）
        _ = makeDoc(
            ctx: ctx, repo: repo, id: fixedUUID(20), member: mom, title: "既往眼底病历",
            hospital: "春城眼科中心", dateISO: "2026-03-18", kindRaw: "outpatient_record",
            code: "W-BASE-20", encounter: eyeEnc
        )

        // A 任务：3 份待整理，3 月 18 日春城眼科中心（可自动匹配或手动选到眼科就诊）
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(1), member: mom, title: "眼底摄影", hospital: "春城眼科中心", dateISO: "2026-03-18", kindRaw: "lab_report", code: "W-A-01")
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(2), member: mom, title: "眼压检查", hospital: "春城眼科中心", dateISO: "2026-03-18", kindRaw: "lab_report", code: "W-A-02")
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(3), member: mom, title: "门诊病历", hospital: "春城眼科中心", dateISO: "2026-03-18", kindRaw: "outpatient_record", code: "W-A-03")

        // B 任务补充 PDF 用的额外 1 份未归类 PDF（A 不勾它）
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(4), member: mom, title: "出院带药处方", hospital: nil, dateISO: nil, kindRaw: "prescription", code: "W-B-04")

        // C 任务：妈妈 3 月两份相似「血常规」（春城人民医院 vs 春城社区门诊），爸爸另有 1 份 3 月同名「血常规」
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(21), member: mom, title: "血常规", hospital: "春城人民医院", dateISO: "2026-03-10", kindRaw: "lab_report", code: "W-C-21", encounter: cEnc1)
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(22), member: mom, title: "血常规", hospital: "春城社区门诊", dateISO: "2026-03-12", kindRaw: "lab_report", code: "W-C-22", encounter: cEnc2)
        _ = makeDoc(ctx: ctx, repo: repo, id: fixedUUID(23), member: dad, title: "血常规", hospital: "爸爸单位医院", dateISO: "2026-03-11", kindRaw: "lab_report", code: "W-C-23", encounter: yiEnc)

        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsSubTab = .encounters
        appState.recordsPath = []
    }

    static func seedT23Retained(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        _ = repo
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let eMed = Encounter(
            member: mom, encounterDate: ArchiveRepository.parseISODate("2026-03-18"),
            hospital: "市第一医院", department: "心内科", kind: .outpatient
        )
        eMed.id = fixedUUID(40)
        ctx.insert(eMed)
        let eCheckup = Encounter(
            member: mom, encounterDate: ArchiveRepository.parseISODate("2026-04-20"),
            hospital: "慈铭体检中心", department: nil, kind: .checkup
        )
        eCheckup.id = fixedUUID(41)
        eCheckup.examItemsText = "妇科体检"
        eCheckup.diagnosisText = "妇科体检未见明显异常"
        ctx.insert(eCheckup)

        let exp = ExpenseRecord(
            encounter: eMed, expenseDate: eMed.encounterDate, totalCents: 6600, selfPayCents: 3600,
            insurancePaidCents: 3000, status: .notRequired, notes: "原费用备注",
            sourceType: "manual", isConfirmed: true, member: mom
        )
        ctx.insert(exp)

        let med = MedicationRecord(
            member: mom, drugName: "虚构降压药T23", dosage: "1片", frequency: "每日1次",
            startDate: eMed.encounterDate, isActive: true, encounter: eMed,
            sourceType: "manual", isConfirmed: true
        )
        ctx.insert(med)

        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖T23", commonUnits: ["mmol/L"])
        ctx.insert(ind)
        let obs = ObservationRecord(
            member: mom, indicator: ind, observedAt: eMed.encounterDate ?? Date(), valueNumeric: 6.2,
            valueText: "6.2", unit: "mmol/L", encounter: eMed, sourceType: "manual_add", isConfirmed: true
        )
        ctx.insert(obs)
        try? ctx.save()
        appState.selectedMemberID = mom.id
        appState.selectedTab = .records
        appState.recordsSubTab = .encounters
        appState.recordsPath = []
    }

    static func seedB20CrossDevice(ctx: ModelContext, repo: ArchiveRepository, appState: AppState) {
        let jia = FamilyMember(displayName: "甲")
        let yi = FamilyMember(displayName: "乙")
        ctx.insert(jia)
        ctx.insert(yi)

        let e1 = Encounter(
            member: jia, encounterDate: ArchiveRepository.parseISODate("2026-03-18"),
            hospital: "示例医院", department: "眼科", kind: .outpatient
        )
        e1.id = UUID(uuidString: "B2000000-0000-0000-0000-0000000000E1")!
        ctx.insert(e1)
        let e2 = Encounter(
            member: jia, encounterDate: ArchiveRepository.parseISODate("2026-04-22"),
            hospital: "云杉示例医院", department: "复查门诊", kind: .outpatient
        )
        e2.id = UUID(uuidString: "B2000000-0000-0000-0000-0000000000E2")!
        ctx.insert(e2)

        let markers = [
            "血常规", "眼底摄影", "检查申请单", "门诊病历", "检查报告", "处方笺", "检查凭证", "缴费票据",
            "血常规", "复查报告", "检查申请单", "复诊记录", "复查项目单", "就诊凭证", "费用清单",
            "附页甲", "附页乙", "附页丙", "附页丁", "附页戊",
        ]
        var docs: [MedicalDocument] = []
        for i in 1...20 {
            let owner = i <= 18 ? jia : yi
            let dateISO = i <= 8 ? "2026-03-18" : (i <= 15 ? "2026-04-22" : nil)
            let hosp = i <= 8 ? "示例医院" : (i <= 15 ? "云杉示例医院" : nil)
            let enc = i <= 8 ? e1 : (i <= 15 ? e2 : nil)
            let marker = markers[i - 1]
            let kindRaw: String? = marker.contains("血常规") ? "lab_report" : (marker.contains("处方") ? "prescription" : (marker.contains("票据") || marker.contains("清单") ? "invoice" : nil))
            let doc = makeDoc(
                ctx: ctx, repo: repo, id: fixedUUID(100 + i), member: owner, title: marker,
                hospital: hosp, dateISO: dateISO, kindRaw: kindRaw, code: "M20-B20-\(String(format: "%02d", i))",
                encounter: enc,
                candidates: [ParsedCandidate(kind: .observation, provider: "rules", name: "参考项目\(i)", valueNumeric: Double(i) * 1.5, unit: "mmol/L")],
                confirmed: i % 2 == 1 ? [0] : [], rejected: i == 2 ? [0] : []
            )
            docs.append(doc)
        }

        let coll = CareCollection(member: jia, name: "眼科随访事项", note: "跨机恢复事项备注")
        ctx.insert(coll)
        e1.collection = coll

        let exp = ExpenseRecord(
            encounter: e1, expenseDate: e1.encounterDate, totalCents: 12850, selfPayCents: 7850,
            insurancePaidCents: 5000, status: .notRequired, notes: "B20跨机虚构缴费",
            document: docs[7], sourceType: "manual", isConfirmed: true, member: jia
        )
        ctx.insert(exp)

        let med = MedicationRecord(
            member: jia, drugName: "虚构玻璃酸钠B20", dosage: "1滴", frequency: "每日2次",
            durationText: "5天", startDate: e1.encounterDate, isActive: true,
            notes: "跨机恢复用药", document: docs[5], encounter: e1, sourceType: "manual", isConfirmed: true
        )
        ctx.insert(med)

        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖跨机B20", commonUnits: ["mmol/L"])
        ctx.insert(ind)
        let obs = ObservationRecord(
            member: jia, indicator: ind, observedAt: e1.encounterDate ?? Date(), valueNumeric: 5.6,
            valueText: "5.6", unit: "mmol/L", hospitalOrLab: "示例医院",
            document: docs[0], encounter: e1, sourceSnippet: nil, sourceType: "manual_add", isConfirmed: true
        )
        ctx.insert(obs)

        try? repo.renameDocument(docs[0], customTitle: "跨机改名-血常规01")
        try? ctx.save()
        appState.selectedMemberID = jia.id
        appState.selectedTab = .records
        appState.recordsSubTab = .encounters
        appState.recordsPath = []
    }
}
#endif

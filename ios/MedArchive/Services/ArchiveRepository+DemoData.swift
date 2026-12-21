import Foundation
import SwiftData

struct DemoCleanupResult: Sendable, Equatable {
    var removedSampleCount: Int = 0
    var preservedDocumentIDs: [UUID] = []
}

extension ArchiveRepository {
    static let demoEngineTag = "builtin_demo"
    static let demoHospitals: Set<String> = ["虚构市协和第一医院", "虚构市美年健康体检中心"]

    static func isDemoMember(_ member: FamilyMember) -> Bool {
        member.isDemo || member.notes == "虚构演示数据"
    }

    static func isBuiltInDemoDocument(_ doc: MedicalDocument) -> Bool {
        if doc.ocrEngine == demoEngineTag { return true }
        return doc.ocrEngine == "demo" && doc.originalFileName.hasSuffix("(演示).png")
    }

    static func isBuiltInDemoEncounter(_ enc: Encounter) -> Bool {
        guard let hospital = enc.hospital, demoHospitals.contains(hospital) else { return false }
        return enc.documents.allSatisfy(isBuiltInDemoDocument)
    }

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
            doc.ocrEngine = Self.demoEngineTag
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
            pending.ocrEngine = Self.demoEngineTag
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

        // 3. 三次内分泌科门诊（初诊 → 复查 → 调药）形成完整看病时间线与连续趋势
        let hba1c = try findOrCreateIndicator(name: "糖化血红蛋白")
        let glu = try findOrCreateIndicator(name: "空腹血糖")
        let cr = try findOrCreateIndicator(name: "肌酐")
        let t1 = try findOrCreateCondition(name: "2型糖尿病")
        let t2 = try findOrCreateCondition(name: "高血压")
        let t3 = try findOrCreateCondition(name: "高脂血症")

        let initialVisit = Encounter(
            member: m, encounterDate: Self.parseISODate("2026-05-12"),
            hospital: "虚构市协和第一医院", department: "内分泌科",
            diagnosisText: "2型糖尿病; 高血压2级",
            summaryText: "体检发现血糖偏高，首次来内分泌科就诊，开始规律服药并记录饮食。"
        )
        context.insert(initialVisit)
        t1.encounterIDs.append(initialVisit.id)
        t2.encounterIDs.append(initialVisit.id)
        context.insert(ExpenseRecord(
            encounter: initialVisit, expenseDate: initialVisit.encounterDate,
            totalCents: 21600, selfPayCents: 6800, insurancePaidCents: 14800, status: .notSubmitted
        ))

        let followUp = Encounter(
            member: m, encounterDate: Self.parseISODate("2026-08-15"),
            hospital: "虚构市协和第一医院", department: "内分泌科",
            diagnosisText: "2型糖尿病",
            summaryText: "规律服药 3 个月，空腹血糖较初诊下降，继续当前方案。"
        )
        context.insert(followUp)
        t1.encounterIDs.append(followUp.id)

        for (visit, a1c, glucose, creatinine) in [
            (initialVisit, 8.4, 9.6, 70.2),
            (followUp, 8.1, 9.1, 69.4),
        ] {
            let d = visit.encounterDate!
            context.insert(ObservationRecord(
                member: m, indicator: hba1c, observedAt: d,
                valueNumeric: a1c, unit: "%", referenceLow: 4.0, referenceHigh: 6.0,
                hospitalOrLab: "虚构市协和第一医院", encounter: visit
            ))
            context.insert(ObservationRecord(
                member: m, indicator: glu, observedAt: d,
                valueNumeric: glucose, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1,
                hospitalOrLab: "虚构市协和第一医院", encounter: visit
            ))
            context.insert(ObservationRecord(
                member: m, indicator: cr, observedAt: d,
                valueNumeric: creatinine, unit: "umol/L", referenceLow: 41, referenceHigh: 81,
                hospitalOrLab: "虚构市协和第一医院", encounter: visit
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
        t1.encounterIDs.append(enc.id)
        t2.encounterIDs.append(enc.id)
        if let archivedDoc {
            t1.documentIDs.append(archivedDoc.id)
            t2.documentIDs.append(archivedDoc.id)
        }

        // 4. 两次年度健康体检：让「我的 → 体检对比」开箱即可看到「已恢复正常 / 新出现异常 / 基本稳定」
        let tc = try findOrCreateIndicator(name: "总胆固醇")
        let ldl = try findOrCreateIndicator(name: "低密度脂蛋白胆固醇")
        let tg = try findOrCreateIndicator(name: "甘油三酯")
        let ua = try findOrCreateIndicator(name: "尿酸")

        let checkupPrev = Encounter(
            member: m, encounterDate: Self.parseISODate("2025-11-18"),
            hospital: "虚构市美年健康体检中心", department: "健康管理中心", kind: .checkup,
            diagnosisText: "高脂血症",
            summaryText: "总胆固醇、低密度脂蛋白偏高，建议控制饮食并加强运动。"
        )
        let checkupCurr = Encounter(
            member: m, encounterDate: Self.parseISODate("2026-11-15"),
            hospital: "虚构市美年健康体检中心", department: "健康管理中心", kind: .checkup,
            summaryText: "血脂较前明显改善，已恢复至参考范围；尿酸轻度偏高，注意多饮水。"
        )
        context.insert(checkupPrev)
        context.insert(checkupCurr)
        t3.encounterIDs.append(checkupPrev.id)

        for (ind, prevVal, prevLo, prevHi, prevText, currVal, currLo, currHi, currText, unit) in [
            (tc, 6.20, 2.8 as Double?, 5.2 as Double?, nil as String?, 4.85, 2.8 as Double?, 5.2 as Double?, nil as String?, "mmol/L"),
            (ldl, 3.95, nil as Double?, 3.4 as Double?, "<3.4" as String?, 3.12, nil as Double?, 3.4 as Double?, "<3.4" as String?, "mmol/L"),
            (tg, 1.65, 0.45 as Double?, 1.70 as Double?, nil as String?, 1.52, 0.45 as Double?, 1.70 as Double?, nil as String?, "mmol/L"),
            (ua, 308.0, 155.0 as Double?, 357.0 as Double?, nil as String?, 428.0, 155.0 as Double?, 357.0 as Double?, nil as String?, "umol/L"),
        ] {
            context.insert(ObservationRecord(
                member: m, indicator: ind, observedAt: checkupPrev.encounterDate!,
                valueNumeric: prevVal, unit: unit, referenceLow: prevLo, referenceHigh: prevHi, referenceText: prevText,
                hospitalOrLab: "虚构市美年健康体检中心", encounter: checkupPrev
            ))
            context.insert(ObservationRecord(
                member: m, indicator: ind, observedAt: checkupCurr.encounterDate!,
                valueNumeric: currVal, unit: unit, referenceLow: currLo, referenceHigh: currHi, referenceText: currText,
                hospitalOrLab: "虚构市美年健康体检中心", encounter: checkupCurr
            ))
        }
        context.insert(ExpenseRecord(
            encounter: checkupCurr, expenseDate: checkupCurr.encounterDate,
            totalCents: 128000, selfPayCents: 128000, status: .notRequired
        ))
        return m
    }

    /// 清理内置演示样本：只删除确认为内置虚构样本的单据与就诊；任何来源不明或真实导入的内容一律保留并迁移到正式成员，
    /// 若尚无正式成员则将演示成员转为正式成员以保住这些文件，绝不静默删除。
    @discardableResult
    func clearDemoData(migratingPreservedTo fallbackMember: FamilyMember? = nil) throws -> DemoCleanupResult {
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        let demoMembers = members.filter(Self.isDemoMember)
        guard !demoMembers.isEmpty else { return DemoCleanupResult() }
        let realTarget = fallbackMember.flatMap { Self.isDemoMember($0) ? nil : $0 }
            ?? members.first(where: { !Self.isDemoMember($0) })
        let demoMemberIDs = Set(demoMembers.map(\.id))
        let allDocs = demoMembers.flatMap { $0.documents }
        let sampleDocs = allDocs.filter(Self.isBuiltInDemoDocument)
        let sampleDocIDs = Set(sampleDocs.map(\.id))
        let preservedDocs = allDocs.filter { !sampleDocIDs.contains($0.id) }
        let allEncs = demoMembers.flatMap { $0.encounters }
        let sampleEncs = allEncs.filter { enc in
            Self.isBuiltInDemoEncounter(enc) && enc.documents.allSatisfy { sampleDocIDs.contains($0.id) }
        }
        let sampleEncIDs = Set(sampleEncs.map(\.id))
        let sampleOriginals = sampleDocs.map { ($0.sha256, $0.storedFileName) }
        let result = DemoCleanupResult(
            removedSampleCount: sampleDocs.count + sampleEncs.count,
            preservedDocumentIDs: preservedDocs.map(\.id)
        )

        try Persistence.transaction(context) {
            let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
            let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
            let allExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
            let demoObs = allObs.filter { $0.member.map { demoMemberIDs.contains($0.id) } == true }
            let demoMeds = allMeds.filter { $0.member.map { demoMemberIDs.contains($0.id) } == true }
            let demoExps = allExpenses.filter {
                $0.encounter.map { demoMemberIDs.contains($0.member?.id ?? UUID()) } == true
                    || $0.document.map { demoMemberIDs.contains($0.member?.id ?? UUID()) } == true
            }
            let preservedObs = demoObs.filter { obs in
                if let d = obs.document { return !sampleDocIDs.contains(d.id) }
                if let e = obs.encounter { return !sampleEncIDs.contains(e.id) }
                return !(obs.hospitalOrLab.map { Self.demoHospitals.contains($0) } ?? false)
            }
            let preservedMeds = demoMeds.filter { med in
                if let d = med.document { return !sampleDocIDs.contains(d.id) }
                if let e = med.encounter { return !sampleEncIDs.contains(e.id) }
                return true
            }
            let preservedExps = demoExps.filter { exp in
                if let d = exp.document { return !sampleDocIDs.contains(d.id) }
                if let e = exp.encounter { return !sampleEncIDs.contains(e.id) }
                return false
            }
            let hasPreserved = !preservedDocs.isEmpty || allEncs.contains(where: { !sampleEncIDs.contains($0.id) })
                || !preservedObs.isEmpty || !preservedMeds.isEmpty || !preservedExps.isEmpty

            let preservedObsIDs = Set(preservedObs.map(\.id))
            for obs in demoObs where !preservedObsIDs.contains(obs.id) {
                context.delete(obs)
            }
            let preservedMedIDs = Set(preservedMeds.map(\.id))
            for med in demoMeds where !preservedMedIDs.contains(med.id) {
                context.delete(med)
            }
            for exp in demoExps where !preservedExps.contains(where: { $0.id == exp.id }) {
                context.delete(exp)
            }
            for doc in sampleDocs { context.delete(doc) }
            for enc in sampleEncs { context.delete(enc) }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags {
                tag.encounterIDs.removeAll { sampleEncIDs.contains($0) }
                tag.documentIDs.removeAll { sampleDocIDs.contains($0) }
            }

            if let realTarget {
                for doc in preservedDocs { doc.member = realTarget }
                for enc in allEncs where !sampleEncIDs.contains(enc.id) { enc.member = realTarget }
                for obs in preservedObs { obs.member = realTarget }
                for med in preservedMeds { med.member = realTarget }
                for m in demoMembers { context.delete(m) }
            } else if hasPreserved, let keeper = demoMembers.first {
                keeper.isDemo = false
                keeper.notes = nil
                if keeper.displayName.hasSuffix("(演示)") {
                    keeper.displayName = String(keeper.displayName.dropLast("(演示)".count))
                }
                for m in demoMembers.dropFirst() { context.delete(m) }
            } else {
                for m in demoMembers { context.delete(m) }
            }
        }
        let store = self.store
        Persistence.afterCommit(context) {
            let repo = ArchiveRepository(context: context, store: store)
            for (digest, stored) in sampleOriginals where repo.findDocumentBySHA256(digest) == nil {
                store.delete(storedFileName: stored)
            }
        }
        return result
    }
}

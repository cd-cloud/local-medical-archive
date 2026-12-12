import Foundation
import SwiftData

extension ArchiveRepository {
    /// 保存新解析出的候选;若该单据此前已核对过,按内容指纹继承已确认与已忽略状态,
    /// 避免「重新识别」把人工驳回的错误项或已确认项重新丢回待核对。
    func saveCandidates(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        let previous = self.candidates(of: doc)
        if !previous.isEmpty && (!doc.confirmedIndices.isEmpty || !doc.rejectedIndices.isEmpty) {
            let confirmedFPs = Set(doc.confirmedIndices.compactMap { i in previous.indices.contains(i) ? previous[i].fingerprint : nil })
            let rejectedFPs = Set(doc.rejectedIndices.compactMap { i in previous.indices.contains(i) ? previous[i].fingerprint : nil })
            var usedConfirmed = Set<String>()
            var usedRejected = Set<String>()
            var newConfirmed: [Int] = []
            var newRejected: [Int] = []
            for (idx, cand) in candidates.enumerated() {
                let fp = cand.fingerprint
                if confirmedFPs.contains(fp) && !usedConfirmed.contains(fp) {
                    newConfirmed.append(idx)
                    usedConfirmed.insert(fp)
                } else if rejectedFPs.contains(fp) && !usedRejected.contains(fp) {
                    newRejected.append(idx)
                    usedRejected.insert(fp)
                }
            }
            doc.confirmedIndices = newConfirmed
            doc.rejectedIndices = newRejected
        } else {
            doc.confirmedIndices = []
            doc.rejectedIndices = []
        }
        doc.candidatesData = try JSONEncoder().encode(candidates)
        try Persistence.commit(context)
    }

    /// 仅保存用户在界面上手动修改后的候选草稿,不改变已确认/已忽略下标
    func saveCandidateDrafts(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        doc.candidatesData = try JSONEncoder().encode(candidates)
        try Persistence.commit(context)
    }

    func isReviewComplete(_ doc: MedicalDocument) -> Bool {
        let list = candidates(of: doc)
        guard !list.isEmpty else { return doc.isReady }
        // 旧版待办候选已废弃，不阻塞核对完成状态
        return list.indices.allSatisfy {
            list[$0].kind == .actionItem || doc.confirmedIndices.contains($0) || doc.rejectedIndices.contains($0)
        }
    }

    func candidates(of doc: MedicalDocument) -> [ParsedCandidate] {
        guard let data = doc.candidatesData else { return [] }
        return (try? JSONDecoder().decode([ParsedCandidate].self, from: data)) ?? []
    }

    func confirmCandidate(on doc: MedicalDocument, at index: Int, override updated: ParsedCandidate? = nil) throws {
        let list = candidates(of: doc)
        guard list.indices.contains(index) else { return }
        if doc.confirmedIndices.contains(index) || doc.rejectedIndices.contains(index) { return }
        let cand = updated ?? list[index]

        switch cand.kind {
        case .documentType:
            guard let raw = cand.documentType, let kind = DocumentKind(rawValue: raw) else { return }
            doc.kind = kind
            Self.refreshAutoTitleIfGeneric(doc)
        case .date:
            if let ds = cand.dateString, let d = Self.parseISODate(ds) {
                let previousDate = doc.documentDate
                if previousDate != d {
                    doc.documentDate = d
                    try syncConfirmedRecordsAfterMetadataChange(
                        doc: doc, previousDate: previousDate, previousHospital: doc.hospital
                    )
                }
                Self.refreshAutoTitleIfGeneric(doc)
            }
        case .hospital:
            let previousHospital = doc.hospital
            let newHospital = cand.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            if previousHospital != newHospital {
                doc.hospital = newHospital
                try syncConfirmedRecordsAfterMetadataChange(
                    doc: doc, previousDate: doc.documentDate, previousHospital: previousHospital
                )
            }
            Self.refreshAutoTitleIfGeneric(doc)
        case .observation:
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            guard cand.valueNumeric != nil || !(cand.valueText ?? "").isEmpty else {
                throw RepositoryError.missingValue
            }
            try ObservationValueParser.validate(numeric: cand.valueNumeric, text: cand.valueText,
                                                low: cand.referenceLow, high: cand.referenceHigh)
            let indicator = try findOrCreateIndicator(name: cand.name ?? "未命名指标")
            let docID = doc.id
            let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
            let existing = allObs.first {
                $0.document?.id == docID && $0.indicator?.id == indicator.id
                    && $0.valueNumeric == cand.valueNumeric && $0.valueText == cand.valueText
                    && ($0.unit ?? "") == (cand.unit ?? "") && $0.isConfirmed
            }
            if let existing {
                // The user has reviewed the changed reference range again. Update, do not duplicate.
                existing.referenceLow = cand.referenceLow
                existing.referenceHigh = cand.referenceHigh
                existing.referenceText = cand.referenceText
                existing.sourceSnippet = cand.snippet
            } else {
                context.insert(ObservationRecord(
                    member: member, indicator: indicator,
                    observedAt: doc.documentDate ?? doc.createdAt,
                    valueNumeric: cand.valueNumeric, valueText: cand.valueText, unit: cand.unit,
                    referenceLow: cand.referenceLow, referenceHigh: cand.referenceHigh,
                    referenceText: cand.referenceText, hospitalOrLab: doc.hospital,
                    document: doc, encounter: doc.encounter, sourceSnippet: cand.snippet,
                    sourceType: cand.provider, isConfirmed: true
                ))
            }
        case .expense:
            guard let total = try parseCentsStrict(cand.amountYuan) else {
                throw RepositoryError.invalidAmount(cand.amountYuan ?? "请填写总费用")
            }
            let selfPay = try parseCentsStrict(cand.selfPayYuan)
            let insurance = try parseCentsStrict(cand.insurancePaidYuan)
            let docID = doc.id
            let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
            if let existing = allExp.first(where: {
                $0.document?.id == docID && $0.totalCents == total && $0.isConfirmed
            }) {
                if existing.selfPayCents == nil { existing.selfPayCents = selfPay }
                if existing.insurancePaidCents == nil { existing.insurancePaidCents = insurance }
            } else {
                context.insert(ExpenseRecord(
                    encounter: doc.encounter, expenseDate: doc.documentDate,
                    totalCents: total, selfPayCents: selfPay, insurancePaidCents: insurance,
                    document: doc, sourceType: cand.provider, isConfirmed: true
                ))
            }
        case .conditionLink:
            guard let name = cand.name, !name.isEmpty else { return }
            let tag = try findOrCreateCondition(name: name)
            if !tag.documentIDs.contains(doc.id) { tag.documentIDs.append(doc.id) }
            if let encID = doc.encounter?.id, !tag.encounterIDs.contains(encID) {
                tag.encounterIDs.append(encID)
            }
        case .actionItem:
            // 兼容旧版单据中已保存的待办候选：待办功能已移除，不再生成任何记录
            return
        case .medication:
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            let name = (cand.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw RepositoryError.missingValue }
            let dosage = cand.dosage?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let freq = cand.frequency?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let duration = cand.durationText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let docID = doc.id
            let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
            let exists = allMeds.contains {
                $0.document?.id == docID && $0.drugName == name
                    && ($0.dosage ?? "") == (dosage ?? "") && ($0.frequency ?? "") == (freq ?? "") && $0.isConfirmed
            }
            if !exists {
                context.insert(MedicationRecord(
                    member: member, drugName: name, dosage: dosage, frequency: freq,
                    durationText: duration, startDate: doc.documentDate,
                    document: doc, encounter: doc.encounter,
                    sourceSnippet: cand.snippet, sourceType: cand.provider, isConfirmed: true
                ))
            }
        }
        if updated != nil {
            var mutableList = list
            mutableList[index] = cand
            doc.candidatesData = try JSONEncoder().encode(mutableList)
        }
        doc.confirmedIndices.append(index)
        doc.confirmedIndices.sort()
        try Persistence.commit(context)
    }

    @discardableResult
    func confirmAll(on doc: MedicalDocument, overrides: [Int: ParsedCandidate] = [:]) -> [Int: String] {
        let list = candidates(of: doc)
        var errors: [Int: String] = [:]
        var rejectedLegacyTodo = false
        // 单据类型/日期/医院优先确认（手动补录的日期可能排在列表末尾），确保随后创建的指标、费用、用药直接继承正确元数据
        let pending = list.indices.filter { !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0) }
        let metadataOrder: [CandidateKind] = [.documentType, .date, .hospital]
        let ordered = pending.sorted { lhs, rhs in
            let l = metadataOrder.firstIndex(of: list[lhs].kind) ?? metadataOrder.count
            let r = metadataOrder.firstIndex(of: list[rhs].kind) ?? metadataOrder.count
            return l == r ? lhs < rhs : l < r
        }
        for idx in ordered {
            if list[idx].kind == .actionItem {
                doc.rejectedIndices.append(idx)
                rejectedLegacyTodo = true
                continue
            }
            let guardState = ContextChangeGuard(context)
            do {
                try confirmCandidate(on: doc, at: idx, override: overrides[idx])
            } catch {
                guardState.undo(on: context)
                errors[idx] = error.localizedDescription
            }
        }
        if rejectedLegacyTodo {
            _ = Persistence.update(context) { doc.rejectedIndices.sort() }
        }
        return errors
    }

    /// 单独确认或更正单据日期/医院时，同步本单据下已确认但仍沿用旧值（含无日期时用创建时间兜底）的指标、费用与用药
    private func syncConfirmedRecordsAfterMetadataChange(
        doc: MedicalDocument, previousDate: Date?, previousHospital: String?
    ) throws {
        let observations = try context.fetch(FetchDescriptor<ObservationRecord>())
        let expenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let meds = try context.fetch(FetchDescriptor<MedicationRecord>())
        syncDocumentRecordsMetadata(
            docID: doc.id,
            previousDate: previousDate,
            previousEffectiveDate: previousDate ?? doc.createdAt,
            previousHospital: previousHospital,
            newDate: doc.documentDate,
            newHospital: doc.hospital,
            member: nil,
            encounter: nil,
            observations: observations,
            expenses: expenses,
            meds: meds
        )
    }

    private func parseCentsStrict(_ raw: String?) throws -> Int? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let cents = MoneyParser.toCents(raw) else { throw RepositoryError.invalidAmount(raw) }
        return cents
    }

    /// 应用经用户确认的 AI 就诊整理草稿:仅补全空缺字段,指标/用药/费用/疾病按内容幂等去重
    @discardableResult
    func applyEncounterDraft(_ draft: AIEncounterDraft, to encounter: Encounter) throws -> Int {
        guard let member = encounter.member else { return 0 }
        var added = 0
        var touched = false

        if encounter.encounterDate == nil, let d = draft.encounter_date.flatMap(Self.parseISODate) {
            encounter.encounterDate = d
            touched = true
        }
        if encounter.hospital?.isEmpty != false, let h = draft.hospital?.trimmingCharacters(in: .whitespaces), !h.isEmpty {
            encounter.hospital = h
            touched = true
        }
        if encounter.department?.isEmpty != false, let dep = draft.department?.trimmingCharacters(in: .whitespaces), !dep.isEmpty {
            encounter.department = dep
            touched = true
        }
        if encounter.diagnosisText?.isEmpty != false, let diag = draft.diagnosis_text?.trimmingCharacters(in: .whitespaces), !diag.isEmpty {
            encounter.diagnosisText = diag
            touched = true
        }
        if encounter.summaryText?.isEmpty != false, let sum = draft.summary_text?.trimmingCharacters(in: .whitespaces), !sum.isEmpty {
            encounter.summaryText = sum
            touched = true
        }

        for name in draft.conditions ?? [] {
            let cleaned = name.trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty else { continue }
            let tag = try findOrCreateCondition(name: cleaned)
            if !tag.encounterIDs.contains(encounter.id) {
                tag.encounterIDs.append(encounter.id)
                added += 1
            }
        }

        let obsDate = encounter.encounterDate ?? Date()
        let encID = encounter.id
        let memberID = member.id
        var allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for o in draft.observations ?? [] {
            guard let cand = AIService.observationCandidate(o, provider: "ai_confirmed") else { continue }
            let indicator = try findOrCreateIndicator(name: cand.name ?? "未命名指标")
            let valText = cand.valueText ?? ""
            let dup = allObs.contains {
                $0.member?.id == memberID && $0.encounter?.id == encID
                    && $0.indicator?.id == indicator.id
                    && $0.observedAt.medicalDateString == obsDate.medicalDateString
                    && $0.valueNumeric == cand.valueNumeric && ($0.valueText ?? "") == valText
            }
            if !dup {
                let obs = ObservationRecord(
                    member: member, indicator: indicator, observedAt: obsDate,
                    valueNumeric: cand.valueNumeric, valueText: cand.valueText, unit: cand.unit,
                    referenceLow: cand.referenceLow, referenceHigh: cand.referenceHigh,
                    hospitalOrLab: encounter.hospital, encounter: encounter,
                    sourceType: "ai_confirmed", isConfirmed: true
                )
                context.insert(obs)
                allObs.append(obs)
                added += 1
            }
        }

        var allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for e in draft.expenses ?? [] {
            guard let totalStr = e.total_yuan, let totalCents = MoneyParser.toCents(totalStr) else { continue }
            let dup = allExp.contains { $0.encounter?.id == encID && $0.totalCents == totalCents }
            if !dup {
                let exp = ExpenseRecord(
                    encounter: encounter, expenseDate: encounter.encounterDate,
                    totalCents: totalCents,
                    selfPayCents: MoneyParser.toCents(e.self_pay_yuan),
                    insurancePaidCents: MoneyParser.toCents(e.insurance_paid_yuan),
                    sourceType: "ai_confirmed", isConfirmed: true
                )
                context.insert(exp)
                allExp.append(exp)
                added += 1
            }
        }

        var allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for m in draft.medications ?? [] {
            guard let cand = AIService.medicationCandidate(m, provider: "ai_confirmed"),
                  let name = cand.name else { continue }
            let dup = allMeds.contains {
                $0.member?.id == memberID && $0.encounter?.id == encID
                    && $0.drugName == name && ($0.dosage ?? "") == (cand.dosage ?? "")
                    && ($0.frequency ?? "") == (cand.frequency ?? "") && $0.isConfirmed
            }
            if !dup {
                let med = MedicationRecord(
                    member: member, drugName: name, dosage: cand.dosage, frequency: cand.frequency,
                    durationText: cand.durationText, startDate: encounter.encounterDate,
                    encounter: encounter, sourceType: "ai_confirmed", isConfirmed: true
                )
                context.insert(med)
                allMeds.append(med)
                added += 1
            }
        }

        if touched || added > 0 {
            encounter.sourceType = encounter.sourceType == "manual" ? "mixed" : "ai_confirmed"
        }
        try Persistence.commit(context)
        return added
    }

    static func refreshAutoTitleIfGeneric(_ doc: MedicalDocument) {
        let genericPrefixes = ["扫描单据", "相册照片", "分享照片", "分享病历", "补拍单据", "微信截图"]
        let kindLabels = Set(DocumentKind.allCases.map(\.label))
        let isAutoGenerated = genericPrefixes.contains(where: { doc.title.hasPrefix($0) })
            || doc.title.contains(" · ")
            || Self.parseISODate(doc.title) != nil
            || kindLabels.contains(doc.title)
            || (doc.hospital != nil && doc.title == doc.hospital)
        guard isAutoGenerated else { return }
        var parts: [String] = []
        if let d = doc.documentDate { parts.append(d.medicalDateString) }
        if let kind = doc.kind { parts.append(kind.label) }
        if let h = doc.hospital, !h.isEmpty { parts.append(h) }
        if !parts.isEmpty {
            doc.title = parts.joined(separator: " · ")
        }
    }

    static func parseISODate(_ raw: String) -> Date? {
        CachedDateFormatters.parseISODate(raw)
    }
}

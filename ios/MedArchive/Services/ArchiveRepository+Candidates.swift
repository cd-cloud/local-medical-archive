import Foundation
import SwiftData

extension CandidateKind {
    /// 旧版待办候选（仅兼容历史单据与桌面备份解码；读写网关自动剥离，不再生成记录）
    var isLegacyActionItem: Bool { self == .actionItem }
}

extension ParsedCandidate {
    var isLegacyActionItem: Bool { kind.isLegacyActionItem }
}

extension ArchiveRepository {
    /// 保存新解析出的候选;若该单据此前已核对过,按内容指纹继承已确认与已忽略状态,
    /// 避免「重新识别」把人工驳回的错误项或已确认项重新丢回待核对。
    func saveCandidates(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        let sanitized = candidates.filter { !$0.isLegacyActionItem }
        try Persistence.transaction(context) {
            let previous = self.candidates(of: doc)
            if !previous.isEmpty && (!doc.confirmedIndices.isEmpty || !doc.rejectedIndices.isEmpty) {
                let confirmedFPs = Set(doc.confirmedIndices.compactMap { i in
                    previous.indices.contains(i) && !previous[i].isLegacyActionItem ? previous[i].fingerprint : nil
                })
                let rejectedFPs = Set(doc.rejectedIndices.compactMap { i in
                    previous.indices.contains(i) ? previous[i].fingerprint : nil
                })
                var usedConfirmed = Set<String>()
                var usedRejected = Set<String>()
                var newConfirmed: [Int] = []
                var newRejected: [Int] = []
                for (idx, cand) in sanitized.enumerated() {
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
            doc.candidatesData = try JSONEncoder().encode(sanitized)
        }
    }

    /// 仅保存用户在界面上手动修改后的候选草稿,不改变已确认/已忽略语义；同步剥离旧版待办并重映射下标
    func saveCandidateDrafts(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        try Persistence.transaction(context) {
            var sanitized: [ParsedCandidate] = []
            var indexMap: [Int: Int] = [:]
            for (idx, cand) in candidates.enumerated() where !cand.isLegacyActionItem {
                indexMap[idx] = sanitized.count
                sanitized.append(cand)
            }
            if sanitized.count != candidates.count {
                doc.confirmedIndices = doc.confirmedIndices.compactMap { indexMap[$0] }.sorted()
                doc.rejectedIndices = doc.rejectedIndices.compactMap { indexMap[$0] }.sorted()
            }
            doc.candidatesData = try JSONEncoder().encode(sanitized)
        }
    }

    func isReviewComplete(_ doc: MedicalDocument) -> Bool {
        let list = candidates(of: doc)
        guard !list.isEmpty else { return doc.isReady }
        return list.indices.allSatisfy {
            list[$0].isLegacyActionItem || doc.confirmedIndices.contains($0) || doc.rejectedIndices.contains($0)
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
        let docID = doc.id
        var workingList = list
        if let updated { workingList[index] = updated }
        try Persistence.transaction(context) {
            var docObs = try observations(forDocumentID: docID)
            var docExp = try expenses(forDocumentID: docID)
            var docMeds = try medications(forDocumentID: docID)
            try applyCandidate(
                on: doc, list: workingList, index: index, override: updated,
                observations: &docObs, expenses: &docExp, medications: &docMeds
            )
        }
    }

    /// 单事务批量确认：进循环前按单据一次性预取派生记录，全部校验应用完成后仅提交一次 SQLite 事务。
    /// 单项输入校验错误不影响其余有效项；数据库层异常则整体回滚，绝不留下半确认脏状态。
    @discardableResult
    func confirmAll(on doc: MedicalDocument, overrides: [Int: ParsedCandidate] = [:]) -> [Int: String] {
        let list = candidates(of: doc)
        var errors: [Int: String] = [:]
        // 单据类型/日期/医院优先确认（手动补录的日期可能排在列表末尾），确保随后创建的记录直接继承正确元数据
        let pending = list.indices.filter { !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0) }
        let metadataOrder: [CandidateKind] = [.documentType, .date, .hospital]
        let ordered = pending.sorted { lhs, rhs in
            let l = metadataOrder.firstIndex(of: list[lhs].kind) ?? metadataOrder.count
            let r = metadataOrder.firstIndex(of: list[rhs].kind) ?? metadataOrder.count
            return l == r ? lhs < rhs : l < r
        }
        guard !ordered.isEmpty else { return errors }
        let docID = doc.id
        var workingList = list
        for (idx, override) in overrides where workingList.indices.contains(idx) {
            workingList[idx] = override
        }
        do {
            try Persistence.transaction(context) {
                if !overrides.isEmpty {
                    doc.candidatesData = try JSONEncoder().encode(workingList)
                }
                var docObs = try observations(forDocumentID: docID)
                var docExp = try expenses(forDocumentID: docID)
                var docMeds = try medications(forDocumentID: docID)
                for idx in ordered {
                    if workingList[idx].isLegacyActionItem {
                        doc.rejectedIndices.append(idx)
                        continue
                    }
                    do {
                        try applyCandidate(
                            on: doc, list: workingList, index: idx, override: overrides[idx],
                            observations: &docObs, expenses: &docExp, medications: &docMeds
                        )
                    } catch let error as RepositoryError {
                        errors[idx] = error.localizedDescription
                    } catch let error as ObservationInputError {
                        errors[idx] = error.localizedDescription
                    }
                }
                doc.rejectedIndices.sort()
            }
        } catch {
            PersistenceErrors.shared.message = "保存未完成，未保存的修改已撤回。请检查手机剩余空间后重试。\n\(error.localizedDescription)"
            errors[-1] = error.localizedDescription
        }
        return errors
    }

    /// 纯内存应用单条候选（不自行提交事务）：所有输入校验均在修改模型前完成
    private func applyCandidate(
        on doc: MedicalDocument,
        list: [ParsedCandidate],
        index: Int,
        override updated: ParsedCandidate?,
        observations docObs: inout [ObservationRecord],
        expenses docExp: inout [ExpenseRecord],
        medications docMeds: inout [MedicationRecord]
    ) throws {
        let cand = updated ?? list[index]
        if cand.isLegacyActionItem { return }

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
                    syncDocumentRecordsMetadata(
                        docID: doc.id,
                        previousDate: previousDate,
                        previousEffectiveDate: previousDate ?? doc.createdAt,
                        previousHospital: doc.hospital,
                        newDate: d,
                        newHospital: doc.hospital,
                        member: nil,
                        encounter: nil,
                        observations: docObs,
                        expenses: docExp,
                        meds: docMeds
                    )
                }
                Self.refreshAutoTitleIfGeneric(doc)
            }
        case .hospital:
            let previousHospital = doc.hospital
            let newHospital = cand.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            if previousHospital != newHospital {
                doc.hospital = newHospital
                syncDocumentRecordsMetadata(
                    docID: doc.id,
                    previousDate: doc.documentDate,
                    previousEffectiveDate: doc.documentDate ?? doc.createdAt,
                    previousHospital: previousHospital,
                    newDate: doc.documentDate,
                    newHospital: newHospital,
                    member: nil,
                    encounter: nil,
                    observations: docObs,
                    expenses: docExp,
                    meds: docMeds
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
            let existing = docObs.first {
                $0.indicator?.id == indicator.id
                    && $0.valueNumeric == cand.valueNumeric && $0.valueText == cand.valueText
                    && ($0.unit ?? "") == (cand.unit ?? "") && $0.isConfirmed
            }
            if let existing {
                existing.referenceLow = cand.referenceLow
                existing.referenceHigh = cand.referenceHigh
                existing.referenceText = cand.referenceText
                existing.sourceSnippet = cand.snippet
            } else {
                let created = ObservationRecord(
                    member: member, indicator: indicator,
                    observedAt: doc.documentDate ?? doc.createdAt,
                    valueNumeric: cand.valueNumeric, valueText: cand.valueText, unit: cand.unit,
                    referenceLow: cand.referenceLow, referenceHigh: cand.referenceHigh,
                    referenceText: cand.referenceText, hospitalOrLab: doc.hospital,
                    document: doc, encounter: doc.encounter, sourceSnippet: cand.snippet,
                    sourceType: cand.provider, isConfirmed: true
                )
                context.insert(created)
                docObs.append(created)
            }
        case .expense:
            guard let total = try parseCentsStrict(cand.amountYuan) else {
                throw RepositoryError.invalidAmount(cand.amountYuan ?? "请填写总费用")
            }
            let selfPay = try parseCentsStrict(cand.selfPayYuan)
            let insurance = try parseCentsStrict(cand.insurancePaidYuan)
            if let existing = docExp.first(where: { $0.totalCents == total && $0.isConfirmed }) {
                if existing.selfPayCents == nil { existing.selfPayCents = selfPay }
                if existing.insurancePaidCents == nil { existing.insurancePaidCents = insurance }
            } else {
                let created = ExpenseRecord(
                    encounter: doc.encounter, expenseDate: doc.documentDate,
                    totalCents: total, selfPayCents: selfPay, insurancePaidCents: insurance,
                    document: doc, sourceType: cand.provider, isConfirmed: true
                )
                context.insert(created)
                docExp.append(created)
            }
        case .conditionLink:
            guard let name = cand.name, !name.isEmpty else { return }
            let tag = try findOrCreateCondition(name: name)
            if !tag.documentIDs.contains(doc.id) { tag.documentIDs.append(doc.id) }
            if let encID = doc.encounter?.id, !tag.encounterIDs.contains(encID) {
                tag.encounterIDs.append(encID)
            }
        case .actionItem:
            return
        case .medication:
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            let name = (cand.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw RepositoryError.missingValue }
            let dosage = cand.dosage?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let freq = cand.frequency?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let duration = cand.durationText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let exists = docMeds.contains {
                $0.drugName == name
                    && ($0.dosage ?? "") == (dosage ?? "") && ($0.frequency ?? "") == (freq ?? "") && $0.isConfirmed
            }
            if !exists {
                let created = MedicationRecord(
                    member: member, drugName: name, dosage: dosage, frequency: freq,
                    durationText: duration, startDate: doc.documentDate,
                    document: doc, encounter: doc.encounter,
                    sourceSnippet: cand.snippet, sourceType: cand.provider, isConfirmed: true
                )
                context.insert(created)
                docMeds.append(created)
            }
        }
        if updated != nil {
            doc.candidatesData = try JSONEncoder().encode(list)
        }
        doc.confirmedIndices.append(index)
        doc.confirmedIndices.sort()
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
        let encID = encounter.id
        let memberID = member.id
        return try Persistence.transaction(context) {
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
                if !tag.encounterIDs.contains(encID) {
                    tag.encounterIDs.append(encID)
                    added += 1
                }
            }

            let obsDate = encounter.encounterDate ?? Date()
            var allObs = try observations(forEncounterID: encID)
            for o in draft.observations ?? [] {
                guard let cand = AIService.observationCandidate(o, provider: "ai_confirmed") else { continue }
                let indicator = try findOrCreateIndicator(name: cand.name ?? "未命名指标")
                let valText = cand.valueText ?? ""
                let dup = allObs.contains {
                    $0.member?.id == memberID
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

            var allExp = try expenses(forEncounterID: encID)
            for e in draft.expenses ?? [] {
                guard let totalStr = e.total_yuan, let totalCents = MoneyParser.toCents(totalStr) else { continue }
                let dup = allExp.contains { $0.totalCents == totalCents }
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

            var allMeds = try medications(forEncounterID: encID)
            for m in draft.medications ?? [] {
                guard let cand = AIService.medicationCandidate(m, provider: "ai_confirmed"),
                      let name = cand.name else { continue }
                let dup = allMeds.contains {
                    $0.member?.id == memberID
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
            return added
        }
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

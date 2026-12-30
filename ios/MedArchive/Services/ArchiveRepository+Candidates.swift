import Foundation
import SwiftData

/// 候选只读快照：零副作用，绝不在 SwiftUI 渲染或 `init` 期间修改 `@Model`。
/// 若历史数据含已下线/损坏条目，提供重映射后的确认/忽略下标，供读取判断、备份导出或显式事务修复使用。
@MainActor
struct DecodedCandidates {
    let items: [ParsedCandidate]
    let confirmedIndices: [Int]
    let rejectedIndices: [Int]
    let droppedInvalidEntries: Bool

    func applyRepairIfNeeded(to doc: MedicalDocument) throws {
        guard droppedInvalidEntries else { return }
        doc.confirmedIndices = confirmedIndices
        doc.rejectedIndices = rejectedIndices
        doc.candidatesData = try JSONEncoder().encode(items)
    }
}

extension ArchiveRepository {
    /// 保存新解析出的候选;若该单据此前已核对过,按内容指纹继承已确认与已忽略状态,
    /// 避免「重新识别」把人工驳回的错误项或已确认项重新丢回待核对。
    func saveCandidates(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        try Persistence.transaction(context) {
            let previous = snapshot.items
            if !previous.isEmpty && (!snapshot.confirmedIndices.isEmpty || !snapshot.rejectedIndices.isEmpty) {
                let confirmedFPs = Set(snapshot.confirmedIndices.compactMap { i in
                    previous.indices.contains(i) ? previous[i].fingerprint : nil
                })
                let rejectedFPs = Set(snapshot.rejectedIndices.compactMap { i in
                    previous.indices.contains(i) ? previous[i].fingerprint : nil
                })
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
        }
    }

    /// OCR 后台识别完成回写专用合并：绝不冲掉识别期间用户已落库的修改与确认/驳回决定。
    /// - 保留用户锁定/手输项（user_picked/manual_add 等）、user_cleared 清空标记，以及所有已被用户确认或忽略的既有候选；
    /// - user_cleared 日期/医院压过新 OCR 同 kind 候选（防已清空日期复活）；活跃的用户锁定或已确认单值候选压过同 kind 新候选，锁定/已确认的指标/用药/疾病名压过同语义键新候选；费用不按名称键抑制；
    /// - 未被用户触碰的旧规则/AI 候选由本次新 OCR 候选替换（重新识别不堆积陈旧候选），再统一经 `saveCandidates` 按指纹继承确认/忽略状态。
    func applyOCRWritebackCandidates(_ ocrCandidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        guard !snapshot.items.isEmpty || !snapshot.confirmedIndices.isEmpty || !snapshot.rejectedIndices.isEmpty else {
            try saveCandidates(ocrCandidates, on: doc)
            prefillKindAndTitleAfterOCR(ocrCandidates: ocrCandidates, on: doc)
            return
        }
        let previous = snapshot.items
        let confirmedSet = Set(snapshot.confirmedIndices)
        let rejectedSet = Set(snapshot.rejectedIndices)

        var preserved: [ParsedCandidate] = []
        var preservedIDs = Set<UUID>()
        var blockedSingletonKinds = Set<CandidateKind>()
        var suppressedSemanticKeys = Set<String>()

        for (idx, cand) in previous.enumerated() {
            let wasConfirmed = confirmedSet.contains(idx)
            let wasRejected = rejectedSet.contains(idx)
            let isCleared = cand.provider == "user_cleared"
            let keep = isCleared || AIService.isUserLockedCandidate(cand) || wasConfirmed || wasRejected
            guard keep, preservedIDs.insert(cand.id).inserted else { continue }
            preserved.append(cand)

            if isCleared {
                if cand.kind == .date || cand.kind == .hospital { blockedSingletonKinds.insert(cand.kind) }
            } else if AIService.isUserLockedCandidate(cand) || wasConfirmed {
                if cand.kind == .date || cand.kind == .hospital || cand.kind == .documentType {
                    blockedSingletonKinds.insert(cand.kind)
                }
                if cand.kind == .observation || cand.kind == .medication || cand.kind == .conditionLink {
                    suppressedSemanticKeys.insert(AIService.semanticMergeKey(cand))
                }
            }
        }

        var preservedFingerprints = Set(preserved.map(\.fingerprint))
        var appendedOCR: [ParsedCandidate] = []
        var appendedFingerprints = Set<String>()
        for cand in ocrCandidates {
            if blockedSingletonKinds.contains(cand.kind) { continue }
            if cand.kind != .expense, suppressedSemanticKeys.contains(AIService.semanticMergeKey(cand)) { continue }
            if preservedFingerprints.contains(cand.fingerprint) { continue }
            if cand.kind != .expense, !appendedFingerprints.insert(cand.fingerprint).inserted { continue }
            preservedFingerprints.insert(cand.fingerprint)
            appendedOCR.append(cand)
        }
        try saveCandidates(preserved + appendedOCR, on: doc)
        prefillKindAndTitleAfterOCR(ocrCandidates: ocrCandidates, on: doc)
    }

    /// OCR 写回后保守预填文件类型与文件名：只填未分类类型（不动用户改过的类型/主动清空标记）；
    /// 文件名仅在仍为原始文件名或自动标题格式时更新，绝不覆盖用户手动改过的名称。
    private func prefillKindAndTitleAfterOCR(ocrCandidates: [ParsedCandidate], on doc: MedicalDocument) {
        let existingCands = candidates(of: doc)
        let userClearedKind = existingCands.contains { $0.kind == .documentType && $0.provider == "user_cleared" }
        let lockedKind = existingCands.first(where: { $0.kind == .documentType && AIService.isUserLockedCandidate($0) })
            .flatMap { $0.documentType }.flatMap(DocumentKind.init(rawValue:))
        let ocrKind = ocrCandidates.first(where: { $0.kind == .documentType && $0.provider != "user_cleared" })
            .flatMap { $0.documentType }.flatMap(DocumentKind.init(rawValue:))

        if doc.kind == nil && !userClearedKind {
            if let lockedKind {
                doc.kind = lockedKind
            } else if let suggested = DocumentTitleIndex.suggest(ocrText: doc.ocrText ?? "", fallbackKind: ocrKind).kind {
                doc.kind = suggested
            } else if let ocrKind {
                doc.kind = ocrKind
            }
        }

        let suggestion = DocumentTitleIndex.suggest(ocrText: doc.ocrText ?? "", fallbackKind: doc.kind ?? ocrKind)
        let stem = (doc.originalFileName as NSString).deletingPathExtension
        let canAutoTitle = doc.title == stem || DocumentTitleIndex.isAutoTitleFormat(doc.title, hospital: doc.hospital)
        if canAutoTitle, let title = suggestion.title, !title.isEmpty {
            doc.title = title
        }
    }

    /// 仅保存用户在界面上手动修改后的候选草稿,不改变已确认/已忽略语义（若旧数据含失效条目则在同一事务内重映射下标）
    func saveCandidateDrafts(_ candidates: [ParsedCandidate], on doc: MedicalDocument) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        try Persistence.transaction(context) {
            if snapshot.droppedInvalidEntries {
                doc.confirmedIndices = snapshot.confirmedIndices
                doc.rejectedIndices = snapshot.rejectedIndices
            }
            doc.candidatesData = try JSONEncoder().encode(candidates)
        }
    }

    func isReviewComplete(_ doc: MedicalDocument) -> Bool {
        let snapshot = Self.decodeSnapshot(of: doc)
        guard !snapshot.items.isEmpty else { return doc.isReady }
        let confirmed = Set(snapshot.confirmedIndices)
        let rejected = Set(snapshot.rejectedIndices)
        return snapshot.items.indices.allSatisfy { confirmed.contains($0) || rejected.contains($0) }
    }

    func candidates(of doc: MedicalDocument) -> [ParsedCandidate] {
        Self.decodeSnapshot(of: doc).items
    }

    /// 纯解码：常规走高速 `JSONDecoder`；若历史数据残留已下线的候选类型（如旧版 action_item）导致整包解码失败，
    /// 复用共用逐条容错解码器重映射下标，不修改任何模型属性。
    static func decodeSnapshot(of doc: MedicalDocument) -> DecodedCandidates {
        let rawConfirmed = doc.confirmedIndices
        let rawRejected = doc.rejectedIndices
        guard let data = doc.candidatesData else {
            return DecodedCandidates(items: [], confirmedIndices: rawConfirmed, rejectedIndices: rawRejected, droppedInvalidEntries: false)
        }
        if let direct = try? JSONDecoder().decode([ParsedCandidate].self, from: data) {
            return DecodedCandidates(items: direct, confirmedIndices: rawConfirmed, rejectedIndices: rawRejected, droppedInvalidEntries: false)
        }
        guard let snapshot = try? CandidateSnapshotDecoder.decode(
            data: data, confirmedIndices: rawConfirmed, rejectedIndices: rawRejected
        ) else {
            return DecodedCandidates(items: [], confirmedIndices: rawConfirmed, rejectedIndices: rawRejected, droppedInvalidEntries: false)
        }
        return DecodedCandidates(
            items: snapshot.items,
            confirmedIndices: snapshot.confirmedIndices,
            rejectedIndices: snapshot.rejectedIndices,
            droppedInvalidEntries: snapshot.droppedUnsupportedEntries
        )
    }

    func confirmCandidate(on doc: MedicalDocument, at index: Int, override updated: ParsedCandidate? = nil) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        let list = snapshot.items
        guard list.indices.contains(index) else { return }
        if snapshot.confirmedIndices.contains(index) || snapshot.rejectedIndices.contains(index) { return }
        let docID = doc.id
        var workingList = list
        if let updated { workingList[index] = updated }
        try Persistence.transaction(context) {
            try snapshot.applyRepairIfNeeded(to: doc)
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
        let snapshot = Self.decodeSnapshot(of: doc)
        let list = snapshot.items
        var errors: [Int: String] = [:]
        // 单据类型/日期/医院优先确认（手动补录的日期可能排在列表末尾），确保随后创建的记录直接继承正确元数据
        let pending = list.indices.filter {
            !snapshot.confirmedIndices.contains($0) && !snapshot.rejectedIndices.contains($0)
        }
        let metadataOrder: [CandidateKind] = [.documentType, .date, .hospital]
        let ordered = pending.sorted { lhs, rhs in
            let l = metadataOrder.firstIndex(of: list[lhs].kind) ?? metadataOrder.count
            let r = metadataOrder.firstIndex(of: list[rhs].kind) ?? metadataOrder.count
            return l == r ? lhs < rhs : l < r
        }
        let docID = doc.id
        var workingList = list
        for (idx, override) in overrides where workingList.indices.contains(idx) {
            workingList[idx] = override
        }
        do {
            try Persistence.transaction(context) {
                if snapshot.droppedInvalidEntries {
                    try snapshot.applyRepairIfNeeded(to: doc)
                    if ordered.isEmpty { return }
                } else if ordered.isEmpty {
                    return
                }
                if !overrides.isEmpty {
                    doc.candidatesData = try JSONEncoder().encode(workingList)
                }
                var docObs = try observations(forDocumentID: docID)
                var docExp = try expenses(forDocumentID: docID)
                var docMeds = try medications(forDocumentID: docID)
                for idx in ordered {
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
            guard ObservationValueParser.isUserAssertedProvider(cand.provider) || ObservationValueParser.isPlausibleLabResult(
                numeric: cand.valueNumeric, text: cand.valueText, indicatorName: indicator.canonicalName
            ) else {
                throw RepositoryError.invalidInput("未识别到有效结果，请对照原图修改或点 × 忽略")
            }
            let existing = docObs.first {
                $0.indicator?.id == indicator.id
                    && $0.valueNumeric == cand.valueNumeric && $0.valueText == cand.valueText
                    && ($0.unit ?? "") == (cand.unit ?? "") && $0.isConfirmed
            }
            if let existing {
                if ObservationValueParser.isUserAssertedProvider(cand.provider) {
                    existing.sourceType = cand.provider
                }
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
            let amounts = ExpenseAmountValidator.validate(
                total: cand.amountYuan ?? "", selfPay: cand.selfPayYuan ?? "", insurance: cand.insurancePaidYuan ?? ""
            )
            guard amounts.blockingMessage == nil, let total = amounts.totalCents else {
                throw RepositoryError.invalidInput(amounts.blockingMessage ?? "请填写总费用")
            }
            let selfPay = amounts.selfPayCents
            let insurance = amounts.insuranceCents
            if let existing = docExp.first(where: { $0.totalCents == total && $0.isConfirmed }) {
                let merged = ExpenseAmountValidator.validateCents(
                    total: total, selfPay: existing.selfPayCents ?? selfPay, insurance: existing.insurancePaidCents ?? insurance
                )
                if let error = merged.blockingMessage { throw RepositoryError.invalidInput(error) }
                existing.selfPayCents = merged.selfPayCents
                existing.insurancePaidCents = merged.insuranceCents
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
                    let amounts = ExpenseAmountValidator.validate(
                        total: totalStr, selfPay: e.self_pay_yuan ?? "", insurance: e.insurance_paid_yuan ?? ""
                    )
                    if let error = amounts.blockingMessage { throw RepositoryError.invalidInput(error) }
                    let exp = ExpenseRecord(
                        encounter: encounter, expenseDate: encounter.encounterDate,
                        totalCents: totalCents,
                        selfPayCents: amounts.selfPayCents,
                        insurancePaidCents: amounts.insuranceCents,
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
        // 自动拼接标题只以「ISO日期 ·」或「类型名 ·」开头；普通自定义名里含间隔号（如「传染四项 · 空腹」）不视为自动标题
        let hasDatePartPrefix = doc.title.range(of: #"^20\d{2}-\d{2}-\d{2}\s*·"#, options: .regularExpression) != nil
        let hasKindPartPrefix = kindLabels.contains(where: { doc.title.hasPrefix($0 + " ·") || doc.title.hasPrefix($0 + "·") })
        let isAutoGenerated = genericPrefixes.contains(where: { doc.title.hasPrefix($0) })
            || hasDatePartPrefix
            || hasKindPartPrefix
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

    /// 核对页先 confirmAll（此时单据可能尚未挂到新就诊）再归档：按已确认 .conditionLink 候选补齐标签的 encounterIDs
    func syncConditionEncounterLinks(for doc: MedicalDocument) {
        guard let encID = doc.encounter?.id, !doc.isDeleted else { return }
        let snapshot = Self.decodeSnapshot(of: doc)
        var names: [String] = []
        for idx in snapshot.items.indices {
            let c = snapshot.items[idx]
            guard c.kind == .conditionLink, snapshot.confirmedIndices.contains(idx),
                  !doc.rejectedIndices.contains(idx), let n = c.name, !n.isEmpty else { continue }
            if !names.contains(n) { names.append(n) }
        }
        guard !names.isEmpty else { return }
        let tags = (try? context.fetch(FetchDescriptor<ConditionTag>())) ?? []
        for tag in tags where names.contains(where: { $0.caseInsensitiveCompare(tag.name) == .orderedSame }) {
            if !tag.encounterIDs.contains(encID) { tag.encounterIDs.append(encID) }
        }
    }
}

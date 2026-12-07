import Foundation
import SwiftData

enum RepositoryError: Error, LocalizedError {
    case memberRequired
    case invalidAmount(String)
    case missingValue
    case duplicateDocument

    var errorDescription: String? {
        switch self {
        case .memberRequired: "请先选择一位家庭成员"
        case .invalidAmount(let raw): "金额格式不正确:\(raw)"
        case .missingValue: "数值与文本结果至少需要一个"
        case .duplicateDocument: "相同内容的原件已存在(单一原件库)"
        }
    }
}

struct OrganizeDraft: Sendable {
    var encounterID: UUID? = nil
    var date: Date?
    var hospital: String?
    var department: String?
    var kind: EncounterKind = .outpatient
    var diagnosis: String?
}

@MainActor
struct ArchiveRepository {
    let context: ModelContext
    let store = DocumentStore()

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - 字典

    func ensureSeedIndicators() throws {
        let existing = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let existingNames = Set(existing.map { $0.canonicalName.lowercased() })
        var inserted = 0
        for seed in IndicatorCatalog.defaults {
            let key = seed.canonical.lowercased()
            if existingNames.contains(key) {
                // 老库升级时补全已有种子指标的新增别名与单位(不覆盖用户自建指标)
                if let current = existing.first(where: { $0.canonicalName.lowercased() == key }) {
                    let mergedAliases = Array(Set(current.aliases + seed.aliases)).sorted()
                    let mergedUnits = Array(Set(current.commonUnits + seed.units)).sorted()
                    if mergedAliases != current.aliases { current.aliases = mergedAliases }
                    if mergedUnits != current.commonUnits { current.commonUnits = mergedUnits }
                    if current.loinc == nil, let loinc = seed.loinc { current.loinc = loinc }
                }
                continue
            }
            context.insert(IndicatorDefinition(
                categoryName: seed.category, canonicalName: seed.canonical,
                aliases: seed.aliases, commonUnits: seed.units, loinc: seed.loinc
            ))
            inserted += 1
        }
        if inserted > 0 || !existing.isEmpty {
            try Persistence.commit(context)
        }
    }

    func findOrCreateIndicator(name rawName: String) throws -> IndicatorDefinition {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let folded = name.lowercased()
        if let exact = all.first(where: { $0.canonicalName.lowercased() == folded }) {
            if !exact.isActive { exact.isActive = true }
            return exact
        }
        let tokens = name.replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
        for ind in all where ind.isActive {
            let candidates = ([ind.canonicalName] + ind.aliases).map { $0.lowercased() }
            if tokens.contains(where: { candidates.contains($0) }) {
                return ind
            }
        }
        let created = IndicatorDefinition(categoryName: "未分类", canonicalName: name)
        context.insert(created)
        return created
    }

    func findOrCreateCondition(name rawName: String) throws -> ConditionTag {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try context.fetch(FetchDescriptor<ConditionTag>())
        if let existing = all.first(where: { $0.name.lowercased() == name.lowercased() }) {
            existing.isActive = true
            return existing
        }
        let tag = ConditionTag(name: name)
        context.insert(tag)
        return tag
    }

    // MARK: - 原件入库

    func findDocumentBySHA256(_ digest: String) -> MedicalDocument? {
        let descriptor = FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.sha256 == digest })
        return (try? context.fetch(descriptor))?.first
    }

    func ingest(data: Data, originalFileName: String, mimeType: String, member: FamilyMember) throws -> MedicalDocument {
        let (storedName, digest) = try store.save(data: data, originalFileName: originalFileName)
        if findDocumentBySHA256(digest) != nil {
            throw RepositoryError.duplicateDocument
        }
        let title = (originalFileName as NSString).deletingPathExtension
        let doc = MedicalDocument(
            member: member, title: title, storedFileName: storedName,
            originalFileName: originalFileName, mimeType: mimeType, sha256: digest
        )
        context.insert(doc)
        try Persistence.commit(context)
        return doc
    }

    func deleteDocument(_ doc: MedicalDocument) throws {
        let digest = doc.sha256
        let stored = doc.storedFileName
        let docID = doc.id
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.documentIDs.contains(docID) {
            tag.documentIDs.removeAll { $0 == docID }
        }
        context.delete(doc)
        try Persistence.commit(context)
        if findDocumentBySHA256(digest) == nil {
            store.delete(storedFileName: stored)
        }
    }

    /// 删除就诊：原始单据移回待整理；单据派生的指标/费用/待办/用药保留并解除就诊关联；
    /// 无单据来源的手工补录记录随就诊一并删除，避免成为按成员过滤后永久不可见的孤儿数据。
    func deleteEncounter(_ encounter: Encounter) throws {
        let encID = encounter.id
        for doc in encounter.documents { doc.encounter = nil }
        var notificationIDs = Set<UUID>()
        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for obs in allObs where obs.encounter?.id == encID {
            if obs.document != nil { obs.encounter = nil } else { context.delete(obs) }
        }
        let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in allExp where exp.encounter?.id == encID {
            if exp.document != nil { exp.encounter = nil } else { context.delete(exp) }
        }
        let allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for todo in allTodos where todo.encounter?.id == encID {
            if todo.sourceDocument != nil {
                todo.encounter = nil
            } else {
                notificationIDs.insert(todo.id)
                context.delete(todo)
            }
        }
        let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for med in allMeds where med.encounter?.id == encID {
            if med.document != nil { med.encounter = nil } else { context.delete(med) }
        }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.encounterIDs.contains(encID) {
            tag.encounterIDs.removeAll { $0 == encID }
        }
        context.delete(encounter)
        try Persistence.commit(context)
        for id in notificationIDs { NotificationService.cancel(for: id) }
    }

    /// 删除家庭成员并级联清理其单据、就诊、指标、待办、费用与本地通知(单一原件库中仍被引用的原件保留)
    func deleteMember(_ member: FamilyMember) throws {
        let encIDs = Set(member.encounters.map(\.id))
        let docIDs = Set(member.documents.map(\.id))
        var notificationIDs = Set(member.actionItems.map(\.id))
        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for obs in allObs where obs.member?.id == member.id || obs.encounter.map({ encIDs.contains($0.id) }) == true {
            context.delete(obs)
        }
        let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in allExp where exp.encounter.map({ encIDs.contains($0.id) }) == true
            || exp.document.map({ docIDs.contains($0.id) }) == true {
            context.delete(exp)
        }
        let allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for t in allTodos where t.member?.id == member.id || t.encounter.map({ encIDs.contains($0.id) }) == true {
            notificationIDs.insert(t.id)
            context.delete(t)
        }
        let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for med in allMeds where med.member?.id == member.id
            || med.encounter.map({ encIDs.contains($0.id) }) == true
            || med.document.map({ docIDs.contains($0.id) }) == true {
            context.delete(med)
        }
        let originals = member.documents.map { ($0.sha256, $0.storedFileName) }
        for doc in member.documents { context.delete(doc) }
        for enc in member.encounters {
            context.delete(enc)
        }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags {
            tag.encounterIDs.removeAll { encIDs.contains($0) }
            tag.documentIDs.removeAll { docIDs.contains($0) }
        }
        context.delete(member)
        try Persistence.commit(context)
        for id in notificationIDs { NotificationService.cancel(for: id) }
        for (digest, stored) in originals where findDocumentBySHA256(digest) == nil {
            store.delete(storedFileName: stored)
        }
    }

    /// 将单据移回收件箱,并同步剥离其派生指标、费用与待办的就诊关联(与 Web 端行为一致)
    func detachDocumentFromEncounter(_ doc: MedicalDocument) throws {
        doc.encounter = nil
        let docID = doc.id
        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for obs in allObs where obs.document?.id == docID { obs.encounter = nil }
        let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in allExp where exp.document?.id == docID { exp.encounter = nil }
        let allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for todo in allTodos where todo.sourceDocument?.id == docID { todo.encounter = nil }
        let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for med in allMeds where med.document?.id == docID { med.encounter = nil }
        try Persistence.commit(context)
    }

    /// 合并两个属于同一成员的就诊:将 source 下所有单据、指标、费用、待办、用药和疾病关联转移到 target 并删除 source
    func mergeEncounter(source: Encounter, into target: Encounter) throws {
        guard source.id != target.id, source.member?.id == target.member?.id else {
            throw RepositoryError.memberRequired
        }
        for doc in source.documents {
            doc.encounter = target
        }
        let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for obs in allObs where obs.encounter?.id == source.id { obs.encounter = target }
        let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in allExp where exp.encounter?.id == source.id { exp.encounter = target }
        let allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for todo in allTodos where todo.encounter?.id == source.id { todo.encounter = target }
        let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for med in allMeds where med.encounter?.id == source.id { med.encounter = target }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.encounterIDs.contains(source.id) {
            tag.encounterIDs.removeAll { $0 == source.id }
            if !tag.encounterIDs.contains(target.id) { tag.encounterIDs.append(target.id) }
        }
        context.delete(source)
        try Persistence.commit(context)
    }

    // MARK: - 一键整理

    struct BatchSummary {
        let date: Date?
        let hospital: String?
        let diagnosis: String?
        let distinctDates: [String]
        let distinctHospitals: [String]
        var hasConflict: Bool { distinctDates.count > 1 || distinctHospitals.count > 1 }
    }

    func summarizeBatch(_ docs: [MedicalDocument]) -> BatchSummary {
        Self.summarizeBatch(docs, candidatesOf: { candidates(of: $0) })
    }

    static func summarizeBatch(_ docs: [MedicalDocument], candidatesOf: (MedicalDocument) -> [ParsedCandidate]) -> BatchSummary {
        let dateStrs = docs.compactMap { $0.documentDate?.medicalDateString }
        let hospitals = docs.compactMap { $0.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        func majority(_ values: [String]) -> String? {
            guard !values.isEmpty else { return nil }
            let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
            return values.enumerated().max { lhs, rhs in
                let lc = counts[lhs.element] ?? 0
                let rc = counts[rhs.element] ?? 0
                return lc == rc ? lhs.offset > rhs.offset : lc < rc
            }?.element
        }
        var diag: [String] = []
        for doc in docs {
            let list = candidatesOf(doc)
            for idx in doc.confirmedIndices where list.indices.contains(idx) {
                let cand = list[idx]
                if cand.kind == .conditionLink,
                   let name = cand.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                   !diag.contains(name) {
                    diag.append(name)
                }
            }
        }
        return BatchSummary(
            date: majority(dateStrs).flatMap(Self.parseISODate),
            hospital: majority(hospitals),
            diagnosis: diag.isEmpty ? nil : diag.joined(separator: "; "),
            distinctDates: Array(Set(dateStrs)).sorted(),
            distinctHospitals: Array(Set(hospitals)).sorted()
        )
    }

    func confirmedDiagnoses(in docs: [MedicalDocument]) -> [String] {
        var names: [String] = []
        for doc in docs {
            let list = candidates(of: doc)
            for idx in doc.confirmedIndices where list.indices.contains(idx) {
                let cand = list[idx]
                if cand.kind == .conditionLink,
                   let name = cand.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                   !names.contains(name) {
                    names.append(name)
                }
            }
        }
        return names
    }

    func organize(documents: [MedicalDocument], member: FamilyMember, draft: OrganizeDraft) throws -> Encounter {
        for doc in documents {
            if let owner = doc.member, owner.id != member.id {
                throw RepositoryError.memberRequired
            }
            doc.member = member
        }

        let summary = summarizeBatch(documents)
        let target: Encounter
        if let encID = draft.encounterID {
            let all = try context.fetch(FetchDescriptor<Encounter>())
            guard let found = all.first(where: { $0.id == encID && $0.member?.id == member.id }) else {
                throw RepositoryError.memberRequired
            }
            target = found
            if target.diagnosisText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                if let explicit = draft.diagnosis {
                    target.diagnosisText = explicit.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                } else if let diag = summary.diagnosis {
                    target.diagnosisText = diag
                }
            }
        } else {
            let inferredDate = draft.date ?? summary.date ?? documents.compactMap(\.documentDate).first
            let inferredHospital = draft.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty ?? summary.hospital ?? documents.compactMap(\.hospital).first
            let inferredDiagnosis: String?
            if let explicit = draft.diagnosis {
                inferredDiagnosis = explicit.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            } else {
                inferredDiagnosis = summary.diagnosis
            }
            target = Encounter(
                member: member, encounterDate: inferredDate, hospital: inferredHospital,
                department: draft.department?.nilIfEmpty, kind: draft.kind,
                diagnosisText: inferredDiagnosis
            )
            context.insert(target)
        }

        let docIDs = Set(documents.map(\.id))
        for doc in documents {
            doc.encounter = target
            if doc.documentDate == nil { doc.documentDate = target.encounterDate }
            if doc.hospital == nil { doc.hospital = target.hospital }
        }
        let observations = try context.fetch(FetchDescriptor<ObservationRecord>())
        for obs in observations where obs.document.map({ docIDs.contains($0.id) }) ?? false {
            obs.encounter = target
            obs.member = member
        }
        let expenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in expenses where exp.document.map({ docIDs.contains($0.id) }) ?? false {
            exp.encounter = target
        }
        let todos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for todo in todos where todo.sourceDocument.map({ docIDs.contains($0.id) }) ?? false {
            todo.encounter = target
            todo.member = member
        }
        let meds = try context.fetch(FetchDescriptor<MedicationRecord>())
        for med in meds where med.document.map({ docIDs.contains($0.id) }) ?? false {
            med.encounter = target
            med.member = member
        }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.documentIDs.contains(where: { docIDs.contains($0) }) {
            if !tag.encounterIDs.contains(target.id) { tag.encounterIDs.append(target.id) }
        }
        try Persistence.commit(context)
        return target
    }

    // MARK: - 候选确认

    /// 保存新解析出的候选;若该单据此前已核对过,按内容指纹继承已确认与已忽略状态,
    /// 避免「重新识别」把人工驳回的错误项或已确认项重新丢回待办。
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
        return list.indices.allSatisfy { doc.confirmedIndices.contains($0) || doc.rejectedIndices.contains($0) }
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
        var scheduledTodo: ActionItemRecord?

        switch cand.kind {
        case .documentType:
            guard let raw = cand.documentType, let kind = DocumentKind(rawValue: raw) else { return }
            doc.kind = kind
            Self.refreshAutoTitleIfGeneric(doc)
        case .date:
            if let ds = cand.dateString, let d = Self.parseISODate(ds) {
                doc.documentDate = d
                Self.refreshAutoTitleIfGeneric(doc)
            }
        case .hospital:
            doc.hospital = cand.hospital
            Self.refreshAutoTitleIfGeneric(doc)
        case .observation:
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            guard cand.valueNumeric != nil || !(cand.valueText ?? "").isEmpty else {
                throw RepositoryError.missingValue
            }
            try ObservationValueParser.validate(numeric: cand.valueNumeric, text: cand.valueText,
                                                low: cand.referenceLow, high: cand.referenceHigh)
            let indicator = try findOrCreateIndicator(name: cand.name ?? "未命名指标")
            let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
            let existing = allObs.first {
                $0.document?.id == doc.id && $0.indicator?.id == indicator.id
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
            let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
            if let existing = allExp.first(where: {
                $0.document?.id == doc.id && $0.totalCents == total && $0.isConfirmed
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
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            let title = (cand.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw RepositoryError.missingValue }
            let due = cand.dateString.flatMap(Self.parseISODate)
            let kind = ActionKind(rawValue: cand.actionType ?? "") ?? .followup
            let allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
            let exists = allTodos.contains {
                $0.member?.id == member.id && $0.title == title
                    && $0.dueDate?.medicalDateString == due?.medicalDateString
            }
            if !exists {
                let instructions = (cand.snippet?.contains("注意事项") == true || cand.snippet?.contains("预约时间") == true)
                    ? cand.snippet : nil
                let todo = ActionItemRecord(
                    member: member, title: title, kind: kind, dueDate: due,
                    encounter: doc.encounter, instructionsText: instructions, sourceDocument: doc,
                    sourceSnippet: cand.snippet, sourceType: cand.provider
                )
                context.insert(todo)
                scheduledTodo = todo
            }
        case .medication:
            guard let member = doc.member else { throw RepositoryError.memberRequired }
            let name = (cand.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw RepositoryError.missingValue }
            let dosage = cand.dosage?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let freq = cand.frequency?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let duration = cand.durationText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
            let exists = allMeds.contains {
                $0.document?.id == doc.id && $0.drugName == name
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
        if let scheduledTodo { NotificationService.schedule(for: scheduledTodo) }
    }

    @discardableResult
    func confirmAll(on doc: MedicalDocument, overrides: [Int: ParsedCandidate] = [:]) -> [Int: String] {
        let list = candidates(of: doc)
        var errors: [Int: String] = [:]
        for idx in list.indices where !doc.confirmedIndices.contains(idx) && !doc.rejectedIndices.contains(idx) {
            do {
                try confirmCandidate(on: doc, at: idx, override: overrides[idx])
            } catch {
                errors[idx] = error.localizedDescription
            }
        }
        return errors
    }

    private func parseCentsStrict(_ raw: String?) throws -> Int? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let cents = MoneyParser.toCents(raw) else { throw RepositoryError.invalidAmount(raw) }
        return cents
    }

    /// 应用经用户确认的 AI 就诊整理草稿:仅补全空缺字段,指标/用药/费用/待办/疾病按内容幂等去重
    @discardableResult
    func applyEncounterDraft(_ draft: AIEncounterDraft, to encounter: Encounter) throws -> Int {
        guard let member = encounter.member else { return 0 }
        var added = 0
        var touched = false
        var scheduledTodos: [ActionItemRecord] = []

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
        var allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        for o in draft.observations ?? [] {
            guard let cand = AIService.observationCandidate(o, provider: "ai_confirmed") else { continue }
            let indicator = try findOrCreateIndicator(name: cand.name ?? "未命名指标")
            let valText = cand.valueText ?? ""
            let dup = allObs.contains {
                $0.member?.id == member.id && $0.encounter?.id == encounter.id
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
            let dup = allExp.contains { $0.encounter?.id == encounter.id && $0.totalCents == totalCents }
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
                $0.member?.id == member.id && $0.encounter?.id == encounter.id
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

        var allTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        for t in draft.action_items ?? [] {
            let title = t.title?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !title.isEmpty else { continue }
            let due = t.due_date.flatMap(Self.parseISODate)
            let dup = allTodos.contains {
                $0.member?.id == member.id && $0.title == title
                    && $0.dueDate?.medicalDateString == due?.medicalDateString
            }
            if !dup {
                let todo = ActionItemRecord(
                    member: member, title: title,
                    kind: ActionKind(rawValue: t.action_type ?? "") ?? .followup,
                    dueDate: due, encounter: encounter, sourceType: "ai_confirmed"
                )
                context.insert(todo)
                allTodos.append(todo)
                scheduledTodos.append(todo)
                added += 1
            }
        }

        if touched || added > 0 {
            encounter.sourceType = encounter.sourceType == "manual" ? "mixed" : "ai_confirmed"
        }
        try Persistence.commit(context)
        for todo in scheduledTodos { NotificationService.schedule(for: todo) }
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

    // MARK: - 虚构演示数据

    func loadDemoIfNeeded() throws {
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        guard !members.contains(where: { $0.isDemo || $0.notes == "虚构演示数据" }) else { return }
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
            reimbursedCents: 31200, status: .reimbursed
        ))
        context.insert(ActionItemRecord(
            member: m, title: "3 个月后复查糖化血红蛋白与肾功能", kind: .exam,
            dueDate: Self.parseISODate("2027-02-20"), encounter: enc
        ))
        let t1 = try findOrCreateCondition(name: "2型糖尿病")
        let t2 = try findOrCreateCondition(name: "高血压")
        t1.encounterIDs.append(enc.id)
        t2.encounterIDs.append(enc.id)
        if let archivedDoc {
            t1.documentIDs.append(archivedDoc.id)
            t2.documentIDs.append(archivedDoc.id)
        }
        try Persistence.commit(context)
    }

    func clearDemoData() throws {
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        let demoMembers = members.filter { $0.isDemo || $0.notes == "虚构演示数据" }
        guard !demoMembers.isEmpty else { return }
        let demoEncIDs = Set(demoMembers.flatMap { $0.encounters.map(\.id) })
        let demoDocs = demoMembers.flatMap { $0.documents }
        let demoDocIDs = Set(demoDocs.map(\.id))
        let store = DocumentStore()
        let originals = demoDocs.map { ($0.sha256, $0.storedFileName) }
        let allExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        for exp in allExpenses where exp.encounter.map({ demoEncIDs.contains($0.id) }) == true
            || exp.document.map({ demoDocIDs.contains($0.id) }) == true {
            context.delete(exp)
        }
        for doc in demoDocs { context.delete(doc) }
        let notificationIDs = demoMembers.flatMap { $0.actionItems.map(\.id) }
        for m in demoMembers { context.delete(m) }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags {
            tag.encounterIDs.removeAll { demoEncIDs.contains($0) }
            tag.documentIDs.removeAll { demoDocIDs.contains($0) }
        }
        try Persistence.commit(context)
        for id in notificationIDs { NotificationService.cancel(for: id) }
        for (digest, stored) in originals where findDocumentBySHA256(digest) == nil {
            store.delete(storedFileName: stored)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

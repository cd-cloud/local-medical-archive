import Foundation
import SwiftData

struct QuickMedicationInput: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String = ""
    var usage: String = ""

    var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 手动「记一次看病」表单中顺手填写的可选费用与用药，随看病记录一次保存入库
struct ManualEncounterExtras: Equatable, Sendable {
    struct ValidationIssues: Equatable, Sendable {
        var totalError: String?
        var selfPayError: String?
        var insuranceError: String?
        var medicationErrors: [Int: String] = [:]

        var isEmpty: Bool {
            totalError == nil && selfPayError == nil && insuranceError == nil && medicationErrors.isEmpty
        }
        var firstMessage: String? {
            totalError ?? selfPayError ?? insuranceError ?? medicationErrors.sorted(by: { $0.key < $1.key }).first?.value
        }
    }

    var totalYuan: String = ""
    var selfPayYuan: String = ""
    var insuranceYuan: String = ""
    var medications: [QuickMedicationInput] = []

    var expenseAmounts: ExpenseAmountValidationResult? {
        guard [totalYuan, selfPayYuan, insuranceYuan].contains(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        return ExpenseAmountValidator.validate(total: totalYuan, selfPay: selfPayYuan, insurance: insuranceYuan)
    }

    func validate() -> ValidationIssues {
        var issues = ValidationIssues()
        if let amounts = expenseAmounts, let message = amounts.blockingMessage {
            switch amounts.blockingField {
            case .total: issues.totalError = message
            case .selfPay: issues.selfPayError = message
            case .insurance: issues.insuranceError = message
            }
        }
        for (idx, med) in medications.enumerated() where !med.isBlank && med.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.medicationErrors[idx] = "请填写药品名称，或点 × 移除"
        }
        return issues
    }

    func validationError() -> String? { validate().firstMessage }
}

extension ArchiveRepository {
    /// 将手动记看病时填写的可选费用与用药挂到本次看病下；空白行自动跳过，不产生空记录
    @discardableResult
    func attachManualExtras(_ extras: ManualEncounterExtras, to encounter: Encounter, member: FamilyMember) throws -> (expenseAdded: Bool, medicationsAdded: Int) {
        if let error = extras.validationError() {
            throw RepositoryError.invalidInput(error)
        }
        var expenseAdded = false
        if let amounts = extras.expenseAmounts, let cents = amounts.totalCents {
            context.insert(ExpenseRecord(
                encounter: encounter,
                expenseDate: encounter.encounterDate,
                totalCents: cents,
                selfPayCents: amounts.selfPayCents,
                insurancePaidCents: amounts.insuranceCents,
                sourceType: "manual", isConfirmed: true
            ))
            expenseAdded = true
        }

        var medCount = 0
        let encID = encounter.id
        let existingMeds = try medications(forEncounterID: encID)
        var seenKeys = Set(existingMeds.compactMap { record -> String? in
            guard record.isConfirmed else { return nil }
            return "\(record.drugName)|\(record.frequency ?? "")"
        })
        for med in extras.medications {
            let name = med.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let usage = med.usage.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            guard seenKeys.insert("\(name)|\(usage ?? "")").inserted else { continue }
            context.insert(MedicationRecord(
                member: member, drugName: name, frequency: usage,
                startDate: encounter.encounterDate, encounter: encounter,
                sourceType: "manual", isConfirmed: true
            ))
            medCount += 1
        }
        return (expenseAdded, medCount)
    }

    struct BatchSummary {
        let date: Date?
        let hospital: String?
        let diagnosis: String?
        let distinctDates: [String]
        let distinctHospitals: [String]
        var hasConflict: Bool { distinctDates.count > 1 || distinctHospitals.count > 1 }
    }

    func summarizeBatch(_ docs: [MedicalDocument]) -> BatchSummary {
        Self.summarizeBatchFromSnapshots(docs)
    }

    static func summarizeBatchFromSnapshots(_ docs: [MedicalDocument]) -> BatchSummary {
        let snapshots = docs.map { Self.decodeSnapshot(of: $0) }
        return Self.summarizeBatch(docs: docs, confirmedDiagnoses: {
            docs.indices.flatMap { i in
                let s = snapshots[i]
                return s.confirmedIndices.compactMap { idx -> String? in
                    guard s.items.indices.contains(idx), s.items[idx].kind == .conditionLink else { return nil }
                    return s.items[idx].name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                }
            }
        }())
    }

    static func summarizeBatch(_ docs: [MedicalDocument], candidatesOf: (MedicalDocument) -> [ParsedCandidate]) -> BatchSummary {
        let diagnoses = docs.flatMap { doc in
            let list = candidatesOf(doc)
            return doc.confirmedIndices.compactMap { idx -> String? in
                guard list.indices.contains(idx), list[idx].kind == .conditionLink else { return nil }
                return list[idx].name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            }
        }
        return summarizeBatch(docs: docs, confirmedDiagnoses: diagnoses)
    }

    private static func summarizeBatch(docs: [MedicalDocument], confirmedDiagnoses rawDiagnoses: [String]) -> BatchSummary {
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
        for name in rawDiagnoses where !diag.contains(name) {
            diag.append(name)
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
            let snapshot = Self.decodeSnapshot(of: doc)
            for idx in snapshot.confirmedIndices where snapshot.items.indices.contains(idx) {
                let cand = snapshot.items[idx]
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
        try Persistence.transaction(context) {
            for doc in documents {
                if let owner = doc.member, owner.id != member.id {
                    throw RepositoryError.memberRequired
                }
                doc.member = member
            }

            let summary = summarizeBatch(documents)
            var findingsParts: [String] = []
            for doc in documents {
                if let ocr = doc.ocrText, let findings = MedicalTextParser.extractReportSummary(from: ocr),
                   !findingsParts.contains(findings) {
                    findingsParts.append(findings)
                }
            }
            let autoSummary = findingsParts.isEmpty ? nil : String(findingsParts.joined(separator: "；").prefix(300))
            let target: Encounter
            if let encID = draft.encounterID {
                let descriptor = FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == encID })
                guard let found = try context.fetch(descriptor).first(where: { $0.member?.id == member.id }) else {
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
                if target.summaryText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false, let autoSummary {
                    target.summaryText = autoSummary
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
                    diagnosisText: inferredDiagnosis,
                    summaryText: autoSummary
                )
                context.insert(target)
            }

            let docIDs = Set(documents.map(\.id))
            // 新建看病且本批单据日期/医院无冲突时，以归档表单中用户确认的日期/医院为准（可纠正 OCR 误读）；
            // 并入已有看病时保留单据自己的日期/医院，仅回填空缺。
            let isNewEncounter = draft.encounterID == nil
            let overrideDocDate = isNewEncounter && !summary.hasConflict && draft.date != nil
            let overrideDocHospital = isNewEncounter && !summary.hasConflict && draft.hospital != nil

            for doc in documents {
                let previousDate = doc.documentDate
                let previousHospital = doc.hospital
                let previousEffectiveDate = previousDate ?? doc.createdAt

                doc.encounter = target
                if doc.documentDate == nil || overrideDocDate {
                    doc.documentDate = target.encounterDate
                }
                if doc.hospital?.isEmpty != false || overrideDocHospital {
                    doc.hospital = target.hospital
                }

                syncDocumentRecordsMetadata(
                    docID: doc.id,
                    previousDate: previousDate,
                    previousEffectiveDate: previousEffectiveDate,
                    previousHospital: previousHospital,
                    newDate: doc.documentDate,
                    newHospital: doc.hospital,
                    member: member,
                    encounter: target,
                    observations: try observations(forDocumentID: doc.id),
                    expenses: try expenses(forDocumentID: doc.id),
                    meds: try medications(forDocumentID: doc.id)
                )
            }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.documentIDs.contains(where: { docIDs.contains($0) }) {
                if !tag.encounterIDs.contains(target.id) { tag.encounterIDs.append(target.id) }
            }
            return target
        }
    }

    /// 编辑就诊日期/医院后，同步回填仍为空或与旧就诊信息一致的单据及其识别记录；
    /// 单据或指标若已单独填写了不同日期则保留，不强行覆盖。
    func propagateEncounterMetadata(_ encounter: Encounter, previousDate: Date?, previousHospital: String?) throws {
        let docs = encounter.documents
        let encID = encounter.id
        let prevDay = previousDate?.medicalDateString
        let cleanedPrevHospital = previousHospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        for doc in docs {
            let docPrevDate = doc.documentDate
            let docPrevHospital = doc.hospital
            let dateFollowsEncounter = docPrevDate == nil
                || (prevDay != nil && docPrevDate?.medicalDateString == prevDay)
            let hospitalFollowsEncounter = docPrevHospital?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                || docPrevHospital == cleanedPrevHospital

            if dateFollowsEncounter { doc.documentDate = encounter.encounterDate }
            if hospitalFollowsEncounter { doc.hospital = encounter.hospital }

            syncDocumentRecordsMetadata(
                docID: doc.id,
                previousDate: docPrevDate,
                previousEffectiveDate: docPrevDate ?? previousDate ?? doc.createdAt,
                previousHospital: docPrevHospital,
                newDate: dateFollowsEncounter ? encounter.encounterDate : docPrevDate,
                newHospital: hospitalFollowsEncounter ? encounter.hospital : docPrevHospital,
                member: nil,
                encounter: nil,
                observations: try observations(forDocumentID: doc.id),
                expenses: try expenses(forDocumentID: doc.id),
                meds: try medications(forDocumentID: doc.id)
            )
        }

        // 脱离单据直接记在本次就诊下的指标/费用/用药，若日期仍沿用旧就诊日期则一并联动
        for obs in try observations(forEncounterID: encID) where obs.document == nil {
            if let newDate = encounter.encounterDate, obs.observedAt.medicalDateString == prevDay {
                obs.observedAt = newDate
            }
            if let h = encounter.hospital, obs.hospitalOrLab == nil || obs.hospitalOrLab == cleanedPrevHospital {
                obs.hospitalOrLab = h
            }
        }
        for exp in try expenses(forEncounterID: encID) where exp.document == nil {
            if let newDate = encounter.encounterDate,
               exp.expenseDate == nil || exp.expenseDate?.medicalDateString == prevDay {
                exp.expenseDate = newDate
            }
        }
        for med in try medications(forEncounterID: encID) where med.document == nil {
            if let newDate = encounter.encounterDate,
               med.startDate == nil || med.startDate?.medicalDateString == prevDay {
                med.startDate = newDate
            }
        }
    }

    /// 单独修改某一张单据的日期、医院或类型：同步更新候选快照，并联动仍沿用该单据原日期/医院的指标、费用与用药
    /// - clearDate / clearHospital: 明确表示「清空」时同步清掉主字段与候选值并标 `user_cleared`（移入 rejectedIndices、界面隐藏且 AI 重读不回填）；
    ///   默认 false 时对应 nil 参数视为「未改动该项」，主字段与候选都保持不变。候选数组只原地改值或尾部追加，绝不平移已有候选下标。
    func updateDocumentMetadata(_ doc: MedicalDocument, date: Date?, hospital: String?, kind: DocumentKind?, clearDate: Bool = false, clearHospital: Bool = false) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        try Persistence.transaction(context) {
            try snapshot.applyRepairIfNeeded(to: doc)
            let previousDate = doc.documentDate
            let previousHospital = doc.hospital
            let previousEffectiveDate = previousDate ?? doc.createdAt
            let cleanedHospital = hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let nextDate: Date? = date ?? (clearDate ? nil : previousDate)
            let nextHospital: String? = cleanedHospital ?? (clearHospital ? nil : previousHospital)

            doc.documentDate = nextDate
            doc.hospital = nextHospital
            if let kind { doc.kind = kind }
            Self.refreshAutoTitleIfGeneric(doc)

            var list = snapshot.items
            var confirmed = doc.confirmedIndices
            var rejected = doc.rejectedIndices
            for idx in list.indices {
                switch list[idx].kind {
                case .date:
                    if let date {
                        let newString = date.medicalDateString
                        let wasClearedMarker = list[idx].provider == "user_cleared"
                        let changed = list[idx].dateString != newString
                        list[idx].dateString = newString
                        if changed { list[idx].provider = "user_picked" }
                        if wasClearedMarker { rejected.removeAll { $0 == idx } }
                    } else if clearDate {
                        list[idx].dateString = nil
                        list[idx].provider = "user_cleared"
                        if !rejected.contains(idx) { rejected.append(idx) }
                        confirmed.removeAll { $0 == idx }
                    }
                case .hospital:
                    if let cleanedHospital {
                        let wasClearedMarker = list[idx].provider == "user_cleared"
                        let oldHospital = list[idx].hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                        let changed = oldHospital != cleanedHospital
                        list[idx].hospital = cleanedHospital
                        if changed { list[idx].provider = "user_picked" }
                        if wasClearedMarker { rejected.removeAll { $0 == idx } }
                    } else if clearHospital {
                        list[idx].hospital = nil
                        list[idx].provider = "user_cleared"
                        if !rejected.contains(idx) { rejected.append(idx) }
                        confirmed.removeAll { $0 == idx }
                    }
                case .documentType:
                    if let kind, list[idx].documentType != kind.rawValue {
                        list[idx].documentType = kind.rawValue
                        list[idx].provider = "user_picked"
                    }
                default:
                    break
                }
            }
            // 日期/医院只原地更新已有候选、不新增候选行：避免内联基础信息表单（emptyDocumentMetadataForm）在拨动日期开关时
            // 因 visibleCandidateIndices 突变为非空而跳变成候选行列表、导致 DatePicker 无法使用
            if let kind, kind != .other, !list.contains(where: { $0.kind == .documentType }) {
                list.append(ParsedCandidate(
                    kind: .documentType, provider: "user_picked", documentType: kind.rawValue
                ))
            }
            doc.confirmedIndices = confirmed.sorted()
            doc.rejectedIndices = rejected.sorted()
            if !list.isEmpty {
                doc.candidatesData = try JSONEncoder().encode(list)
            }

            syncDocumentRecordsMetadata(
                docID: doc.id,
                previousDate: previousDate,
                previousEffectiveDate: previousEffectiveDate,
                previousHospital: previousHospital,
                newDate: nextDate,
                newHospital: nextHospital,
                member: nil,
                encounter: nil,
                observations: try observations(forDocumentID: doc.id),
                expenses: try expenses(forDocumentID: doc.id),
                meds: try medications(forDocumentID: doc.id)
            )
        }
    }

    /// 用户自定义单据显示名称：只改 `title`（随跨端备份互通），不动 `originalFileName` / `storedFileName` 与物理原件。
    /// 传入空白字符串表示恢复按「日期 · 类型 · 医院」自动命名。
    func renameDocument(_ doc: MedicalDocument, customTitle: String) throws {
        let cleaned = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count <= 60 else {
            throw RepositoryError.invalidInput("单据名称请控制在 60 字以内")
        }
        try Persistence.transaction(context) {
            if cleaned.isEmpty {
                doc.title = doc.kind?.label ?? doc.hospital ?? "医院单据"
                Self.refreshAutoTitleIfGeneric(doc)
                if doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    doc.title = doc.kind?.label ?? "医院单据"
                }
            } else {
                doc.title = cleaned
            }
        }
    }

    /// 候选确认时指标/费用/用药的日期与医院继承自单据；归档或改期时只同步仍与单据原值一致的记录
    func syncDocumentRecordsMetadata(
        docID: UUID,
        previousDate: Date?,
        previousEffectiveDate: Date,
        previousHospital: String?,
        newDate: Date?,
        newHospital: String?,
        member: FamilyMember?,
        encounter: Encounter?,
        observations: [ObservationRecord],
        expenses: [ExpenseRecord],
        meds: [MedicationRecord]
    ) {
        let prevObsDay = previousEffectiveDate.medicalDateString
        let prevDocDay = previousDate?.medicalDateString
        let cleanedPrevHospital = previousHospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        for obs in observations where obs.document?.id == docID {
            if let encounter { obs.encounter = encounter }
            if let member { obs.member = member }
            if let newDate, obs.observedAt.medicalDateString == prevObsDay {
                obs.observedAt = newDate
            }
            if let newHospital, obs.hospitalOrLab == nil || obs.hospitalOrLab == cleanedPrevHospital {
                obs.hospitalOrLab = newHospital
            }
        }
        for exp in expenses where exp.document?.id == docID {
            if let encounter { exp.encounter = encounter }
            let inheritedDate = exp.expenseDate == nil
                || (prevDocDay != nil && exp.expenseDate?.medicalDateString == prevDocDay)
            if let newDate, inheritedDate {
                exp.expenseDate = newDate
            }
        }
        for med in meds where med.document?.id == docID {
            if let encounter { med.encounter = encounter }
            if let member { med.member = member }
            let inheritedDate = med.startDate == nil
                || (prevDocDay != nil && med.startDate?.medicalDateString == prevDocDay)
            if let newDate, inheritedDate {
                med.startDate = newDate
            }
        }
    }
}

struct AttachmentTagLink: Sendable, Equatable {
    let tagID: UUID
    let encounterID: UUID
}

/// 一次快捷关联的回执：记录本次确实新增的文件、原有关联、新增的疾病标签关联与是否新建了就诊，供精确撤销
struct AttachmentReceipt: Sendable, Equatable {
    let id: UUID
    let memberID: UUID
    let targetEncounterID: UUID
    let addedDocumentIDs: [UUID]
    let previousEncounterIDs: [UUID: UUID]
    let addedTagLinks: [AttachmentTagLink]
    let createdEncounterID: UUID?
    let createdAt: Date
    let linkedObservationIDs: [UUID]
    let linkedExpenseIDs: [UUID]
    let linkedMedicationIDs: [UUID]

    init(
        id: UUID, memberID: UUID, targetEncounterID: UUID,
        addedDocumentIDs: [UUID], previousEncounterIDs: [UUID: UUID], addedTagLinks: [AttachmentTagLink],
        createdEncounterID: UUID?, createdAt: Date,
        linkedObservationIDs: [UUID] = [], linkedExpenseIDs: [UUID] = [], linkedMedicationIDs: [UUID] = []
    ) {
        self.id = id
        self.memberID = memberID
        self.targetEncounterID = targetEncounterID
        self.addedDocumentIDs = addedDocumentIDs
        self.previousEncounterIDs = previousEncounterIDs
        self.addedTagLinks = addedTagLinks
        self.createdEncounterID = createdEncounterID
        self.createdAt = createdAt
        self.linkedObservationIDs = linkedObservationIDs
        self.linkedExpenseIDs = linkedExpenseIDs
        self.linkedMedicationIDs = linkedMedicationIDs
    }

    func merging(_ other: AttachmentReceipt) -> AttachmentReceipt {
        func union(_ lhs: [UUID], _ rhs: [UUID]) -> [UUID] {
            var out = lhs
            for id in rhs where !out.contains(id) { out.append(id) }
            return out
        }
        var mergedLinks = addedTagLinks
        for link in other.addedTagLinks where !mergedLinks.contains(link) { mergedLinks.append(link) }
        var prev = previousEncounterIDs
        for (k, v) in other.previousEncounterIDs where prev[k] == nil { prev[k] = v }
        return AttachmentReceipt(
            id: id, memberID: memberID, targetEncounterID: targetEncounterID,
            addedDocumentIDs: union(addedDocumentIDs, other.addedDocumentIDs), previousEncounterIDs: prev,
            addedTagLinks: mergedLinks,
            createdEncounterID: createdEncounterID ?? other.createdEncounterID,
            createdAt: min(createdAt, other.createdAt),
            linkedObservationIDs: union(linkedObservationIDs, other.linkedObservationIDs),
            linkedExpenseIDs: union(linkedExpenseIDs, other.linkedExpenseIDs),
            linkedMedicationIDs: union(linkedMedicationIDs, other.linkedMedicationIDs)
        )
    }
}

struct AttachmentUndoResult: Sendable, Equatable {
    let detachedDocumentIDs: [UUID]
    let skippedDocumentIDs: [UUID]
    let keptCreatedEncounter: Bool
    let retainedTagNote: Bool
}

extension ArchiveRepository {
    /// 快捷关联（非事务入口，供外层事务组合「新建就诊 + 关联」）：
    /// 只同步文件及派生指标/费用/用药的就诊关系，不改日期、医院、标题、人工字段与确认状态。
    /// 已在本次就诊的文件跳过；任一文件跨成员、缺失或已属其他就诊则抛错，由外层事务整批回滚。
    func attachDocumentsInCurrentContext(
        documentIDs: [UUID],
        memberID: UUID,
        encounter target: Encounter,
        createdEncounterID: UUID? = nil,
        now: Date = Date()
    ) throws -> AttachmentReceipt {
        var seen = Set<UUID>()
        let uniqueIDs = documentIDs.filter { seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else {
            throw RepositoryError.invalidInput("请先选择要添加的文件")
        }
        guard let member = try context.fetch(FetchDescriptor<FamilyMember>(predicate: #Predicate { $0.id == memberID })).first,
              !member.isDeleted, !Self.isDemoMember(member) else {
            throw RepositoryError.invalidInput("家庭成员不存在或为演示档案，请重新选择")
        }
        guard !target.isDeleted, target.modelContext != nil, target.member?.id == memberID else {
            throw RepositoryError.invalidInput("目标就诊不存在或不属于该成员，请刷新后重选")
        }

        let fetched = try context.fetch(FetchDescriptor<MedicalDocument>(
            predicate: #Predicate { uniqueIDs.contains($0.id) }
        ))
        let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var docs: [MedicalDocument] = []
        for id in uniqueIDs {
            guard let doc = byID[id], !doc.isDeleted else {
                throw RepositoryError.invalidInput("部分文件已被删除或不存在，已整批取消，请刷新后重试")
            }
            guard let owner = doc.member, owner.id == memberID else {
                throw RepositoryError.invalidInput("包含其他家庭成员的文件，已整批取消")
            }
            if let current = doc.encounter, current.id != target.id {
                throw RepositoryError.invalidInput("部分文件已归入其他就诊，不能重复添加，已整批取消，请刷新后重试")
            }
            docs.append(doc)
        }

        let targetID = target.id
        var addedIDs: [UUID] = []
        var previousEncounterIDs: [UUID: UUID] = [:]
        var linkedObsIDs: [UUID] = []
        var linkedExpIDs: [UUID] = []
        var linkedMedIDs: [UUID] = []
        var confirmedConditionNames = Set<String>()
        for doc in docs {
            if doc.encounter?.id == targetID { continue }
            if let prev = doc.encounter?.id { previousEncounterIDs[doc.id] = prev }
            doc.encounter = target
            addedIDs.append(doc.id)
            for obs in try observations(forDocumentID: doc.id) where obs.encounter == nil && obs.isConfirmed {
                obs.encounter = target
                linkedObsIDs.append(obs.id)
            }
            for exp in try expenses(forDocumentID: doc.id) where exp.encounter == nil && exp.isConfirmed {
                exp.encounter = target
                linkedExpIDs.append(exp.id)
            }
            for med in try medications(forDocumentID: doc.id) where med.encounter == nil && med.isConfirmed {
                med.encounter = target
                linkedMedIDs.append(med.id)
            }
            let snapshot = Self.decodeSnapshot(of: doc)
            for idx in snapshot.confirmedIndices where snapshot.items.indices.contains(idx) {
                let cand = snapshot.items[idx]
                if cand.kind == .conditionLink,
                   let name = cand.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                    confirmedConditionNames.insert(name.lowercased())
                }
            }
        }

        var addedTagLinks: [AttachmentTagLink] = []
        if !confirmedConditionNames.isEmpty {
            let allTags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in allTags where confirmedConditionNames.contains(tag.name.lowercased()) {
                if !tag.encounterIDs.contains(targetID) {
                    tag.encounterIDs.append(targetID)
                    addedTagLinks.append(AttachmentTagLink(tagID: tag.id, encounterID: targetID))
                }
            }
        }

        return AttachmentReceipt(
            id: UUID(), memberID: memberID, targetEncounterID: targetID,
            addedDocumentIDs: addedIDs, previousEncounterIDs: previousEncounterIDs,
            addedTagLinks: addedTagLinks, createdEncounterID: createdEncounterID, createdAt: now,
            linkedObservationIDs: linkedObsIDs, linkedExpenseIDs: linkedExpIDs, linkedMedicationIDs: linkedMedIDs
        )
    }

    /// 将未归档的已有文件按 ID 关联到一次已存在的就诊（单事务，失败整批回滚）
    @discardableResult
    func attachDocuments(
        documentIDs: [UUID],
        memberID: UUID,
        toEncounterID encounterID: UUID,
        now: Date = Date()
    ) throws -> AttachmentReceipt {
        try Persistence.transaction(context) {
            guard let target = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == encounterID })).first,
                  !target.isDeleted else {
                throw RepositoryError.invalidInput("目标就诊已被删除，请刷新后重新选择")
            }
            return try attachDocumentsInCurrentContext(
                documentIDs: documentIDs, memberID: memberID, encounter: target, now: now
            )
        }
    }

    /// 新建一次就诊并关联文件：创建与关联在同一事务内完成，取消或失败不落任何记录
    @discardableResult
    func createEncounterAndAttach(
        documentIDs: [UUID],
        memberID: UUID,
        date: Date?,
        hospital: String?,
        department: String?,
        kind: EncounterKind = .outpatient,
        diagnosis: String? = nil
    ) throws -> (encounter: Encounter, receipt: AttachmentReceipt) {
        try Persistence.transaction(context) {
            guard let member = try context.fetch(FetchDescriptor<FamilyMember>(predicate: #Predicate { $0.id == memberID })).first,
                  !member.isDeleted, !Self.isDemoMember(member) else {
                throw RepositoryError.invalidInput("家庭成员不存在或为演示档案，请重新选择")
            }
            let enc = Encounter(
                member: member,
                encounterDate: date,
                hospital: hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                department: department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                kind: kind,
                diagnosisText: diagnosis?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            context.insert(enc)
            let receipt = try attachDocumentsInCurrentContext(
                documentIDs: documentIDs, memberID: memberID, encounter: enc, createdEncounterID: enc.id
            )
            return (enc, receipt)
        }
    }

    /// 一次事务把多组文件分别归入既有或新建就诊（非演示成员专用）：
    /// 任一组目标失效、跨成员或已属其他就诊时整批回滚，不留下半归档状态；按首次归档顺序返回每个就诊合并后的回执。
    func attachGroupsAtomically(
        groups: [ClusterAttachItem],
        memberID: UUID,
        now: Date = Date(),
        beforeGroupWrite: ((Int) throws -> Void)? = nil
    ) throws -> [AttachmentReceipt] {
        try Persistence.transaction(context) {
            guard let member = try context.fetch(FetchDescriptor<FamilyMember>(predicate: #Predicate { $0.id == memberID })).first,
                  !member.isDeleted, !Self.isDemoMember(member) else {
                throw RepositoryError.invalidInput("家庭成员不存在或为演示档案，请重新选择")
            }
            var order: [UUID] = []
            var byEnc: [UUID: AttachmentReceipt] = [:]
            for (groupIndex, group) in groups.enumerated() {
                guard !group.documentIDs.isEmpty else { continue }
                if let beforeGroupWrite { try beforeGroupWrite(groupIndex) }
                let target: Encounter
                var createdID: UUID?
                if let eid = group.existingEncounterID {
                    guard let found = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == eid })).first,
                          !found.isDeleted, found.member?.id == memberID else {
                        throw RepositoryError.invalidInput("目标就诊已不存在，请刷新后重新选择")
                    }
                    target = found
                    createdID = nil
                } else {
                    let enc = Encounter(
                        member: member,
                        encounterDate: group.date,
                        hospital: group.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                        department: nil,
                        kind: .outpatient,
                        diagnosisText: group.diagnosis?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    )
                    context.insert(enc)
                    target = enc
                    createdID = enc.id
                }
                let receipt = try attachDocumentsInCurrentContext(
                    documentIDs: group.documentIDs, memberID: memberID, encounter: target,
                    createdEncounterID: createdID, now: now
                )
                if byEnc[target.id] == nil { order.append(target.id) }
                byEnc[target.id] = byEnc[target.id].map { $0.merging(receipt) } ?? receipt
            }
            return order.compactMap { byEnc[$0] }
        }
    }

    /// 精确撤销一次快捷关联：只移出仍属于本次操作（文件存在、成员未变、仍挂在本次目标就诊下）的关系；
    /// 同步解除这些文件派生指标/费用/用药在本次就诊下的关系但保留记录与数值；不删除原件、不删除新建的就诊。
    func undoQuickAttach(
        _ receipt: AttachmentReceipt,
        expectedSelectedMemberID: UUID? = nil
    ) throws -> AttachmentUndoResult {
        if let selected = expectedSelectedMemberID, selected != receipt.memberID {
            throw RepositoryError.invalidInput("当前查看的成员已切换，未执行撤销；可在对应文件上手动移出")
        }
        return try Persistence.transaction(context) {
            try undoQuickAttachInCurrentContext(receipt)
        }
    }

    /// 非事务入口：供外层事务一次逆序撤回多个就诊回执（跨就诊整体撤销，失败时整体回滚，避免部分已撤回部分未撤回）
    func undoQuickAttachInCurrentContext(_ receipt: AttachmentReceipt) throws -> AttachmentUndoResult {
        let targetID = receipt.targetEncounterID
        let target = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == targetID })).first
        let targetExists = target != nil && target?.isDeleted == false

        var detached: [UUID] = []
        var skipped: [UUID] = []
        let linkedObs = Set(receipt.linkedObservationIDs)
        let linkedExp = Set(receipt.linkedExpenseIDs)
        let linkedMed = Set(receipt.linkedMedicationIDs)
        for docID in receipt.addedDocumentIDs {
            guard let doc = try context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first,
                  !doc.isDeleted,
                  doc.member?.id == receipt.memberID,
                  doc.encounter?.id == targetID else {
                skipped.append(docID)
                continue
            }
            doc.encounter = nil
            for obs in try observations(forDocumentID: docID) where obs.encounter?.id == targetID
                && (linkedObs.contains(obs.id) || obs.createdAt >= receipt.createdAt) {
                obs.encounter = nil
            }
            for exp in try expenses(forDocumentID: docID) where exp.encounter?.id == targetID
                && (linkedExp.contains(exp.id) || exp.createdAt >= receipt.createdAt) {
                exp.encounter = nil
            }
            for med in try medications(forDocumentID: docID) where med.encounter?.id == targetID
                && (linkedMed.contains(med.id) || med.createdAt >= receipt.createdAt) {
                med.encounter = nil
            }
            detached.append(docID)
        }

        var retainedTagNote = false
        if targetExists, !detached.isEmpty {
            let detachedSet = Set(detached)
            let remainingDocs = try context.fetch(FetchDescriptor<MedicalDocument>(
                predicate: #Predicate { $0.encounter?.id == targetID }
            )).filter { !detachedSet.contains($0.id) && $0.member?.id == receipt.memberID }
            for link in receipt.addedTagLinks where link.encounterID == targetID {
                let tagID = link.tagID
                guard let tag = try context.fetch(FetchDescriptor<ConditionTag>(predicate: #Predicate { $0.id == tagID })).first,
                      tag.encounterIDs.contains(targetID) else { continue }
                let backedByRemainingDoc = remainingDocs.contains { tag.documentIDs.contains($0.id) }
                if backedByRemainingDoc {
                    retainedTagNote = true
                } else {
                    tag.encounterIDs.removeAll { $0 == targetID }
                }
            }
        }

    return AttachmentUndoResult(
        detachedDocumentIDs: detached,
        skippedDocumentIDs: skipped,
        keptCreatedEncounter: receipt.createdEncounterID != nil && targetExists,
        retainedTagNote: retainedTagNote
    )
    }
}

struct ClusterAttachItem: Sendable, Equatable {
    var documentIDs: [UUID]
    var existingEncounterID: UUID?
    var date: Date?
    var hospital: String?
    var diagnosis: String?
}

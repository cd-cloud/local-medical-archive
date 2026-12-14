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

    func validate() -> ValidationIssues {
        var issues = ValidationIssues()
        let totalRaw = totalYuan.trimmingCharacters(in: .whitespaces)
        if !totalRaw.isEmpty && MoneyParser.toCents(totalRaw) == nil {
            issues.totalError = "总费用格式不正确，请输入数字（如 86.50）"
        }
        let selfRaw = selfPayYuan.trimmingCharacters(in: .whitespaces)
        if !selfRaw.isEmpty && MoneyParser.toCents(selfRaw) == nil {
            issues.selfPayError = "个人自付格式不正确"
        }
        let insRaw = insuranceYuan.trimmingCharacters(in: .whitespaces)
        if !insRaw.isEmpty && MoneyParser.toCents(insRaw) == nil {
            issues.insuranceError = "医保支付格式不正确"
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
        if let cents = MoneyParser.toCents(extras.totalYuan) {
            context.insert(ExpenseRecord(
                encounter: encounter,
                expenseDate: encounter.encounterDate,
                totalCents: cents,
                selfPayCents: MoneyParser.toCents(extras.selfPayYuan),
                insurancePaidCents: MoneyParser.toCents(extras.insuranceYuan),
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
    func updateDocumentMetadata(_ doc: MedicalDocument, date: Date?, hospital: String?, kind: DocumentKind?) throws {
        let snapshot = Self.decodeSnapshot(of: doc)
        try Persistence.transaction(context) {
            try snapshot.applyRepairIfNeeded(to: doc)
            let previousDate = doc.documentDate
            let previousHospital = doc.hospital
            let previousEffectiveDate = previousDate ?? doc.createdAt
            let cleanedHospital = hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            doc.documentDate = date
            doc.hospital = cleanedHospital
            if let kind { doc.kind = kind }
            Self.refreshAutoTitleIfGeneric(doc)

            // 同步候选中的日期/医院/类型，避免下次打开核对页仍显示旧的误读内容；
            // 仅在类型值确实被用户改变时标记 user_picked，避免只改医院/日期时误锁死后续 AI 分类
            var list = snapshot.items
            var hasTypeCandidate = false
            for idx in list.indices {
                switch list[idx].kind {
                case .date:
                    if let date { list[idx].dateString = date.medicalDateString }
                case .hospital:
                    if let cleanedHospital { list[idx].hospital = cleanedHospital }
                case .documentType:
                    hasTypeCandidate = true
                    if let kind, list[idx].documentType != kind.rawValue {
                        list[idx].documentType = kind.rawValue
                        list[idx].provider = "user_picked"
                    }
                default:
                    break
                }
            }
            if let kind, kind != .other, !hasTypeCandidate {
                list.insert(ParsedCandidate(
                    kind: .documentType, provider: "user_picked", documentType: kind.rawValue
                ), at: 0)
            }
            if !list.isEmpty {
                doc.candidatesData = try JSONEncoder().encode(list)
            }

            syncDocumentRecordsMetadata(
                docID: doc.id,
                previousDate: previousDate,
                previousEffectiveDate: previousEffectiveDate,
                previousHospital: previousHospital,
                newDate: date,
                newHospital: cleanedHospital,
                member: nil,
                encounter: nil,
                observations: try observations(forDocumentID: doc.id),
                expenses: try expenses(forDocumentID: doc.id),
                meds: try medications(forDocumentID: doc.id)
            )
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

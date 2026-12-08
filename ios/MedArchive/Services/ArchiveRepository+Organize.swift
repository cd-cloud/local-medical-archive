import Foundation
import SwiftData

extension ArchiveRepository {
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
}

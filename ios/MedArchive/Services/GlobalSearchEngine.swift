import Foundation

/// 可在后台线程安全匹配的值类型搜索快照（不持有 SwiftData 模型，避免跨 actor 访问 ModelContext）
struct GlobalSearchSnapshot: Sendable {
    struct EncounterItem: Sendable {
        let id: UUID
        let hospital: String?
        let department: String?
        let diagnosisText: String?
        let summaryText: String?
    }
    struct DocumentItem: Sendable {
        let id: UUID
        let title: String
        let hospital: String?
        let ocrText: String?
    }
    struct ObservationItem: Sendable {
        let id: UUID
        let indicatorName: String
        let aliasText: String
        let valueText: String?
        let hospitalOrLab: String?
    }
    struct MedicationItem: Sendable {
        let id: UUID
        let drugName: String
        let dosage: String?
        let frequency: String?
        let notes: String?
    }
    struct ExpenseItem: Sendable {
        let id: UUID
        let notes: String?
        let statusLabel: String
        let formattedTotal: String
        let encounterHospital: String?
    }

    var encounters: [EncounterItem] = []
    var documents: [DocumentItem] = []
    var observations: [ObservationItem] = []
    var medications: [MedicationItem] = []
    var expenses: [ExpenseItem] = []
}

struct GlobalSearchResult: Sendable, Equatable {
    var encounterIDs: [UUID] = []
    var documentIDs: [UUID] = []
    var observationIDs: [UUID] = []
    var medicationIDs: [UUID] = []
    var expenseIDs: [UUID] = []
    var documentSnippets: [UUID: String] = [:]

    var isEmpty: Bool {
        encounterIDs.isEmpty && documentIDs.isEmpty && observationIDs.isEmpty
            && medicationIDs.isEmpty && expenseIDs.isEmpty
    }
}

enum GlobalSearchEngine {
    nonisolated static func search(
        _ snapshot: GlobalSearchSnapshot, query rawQuery: String, hospitalSynonyms: [String]
    ) -> GlobalSearchResult {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return GlobalSearchResult() }
        func matchesHospital(_ raw: String?) -> Bool {
            guard let raw, !raw.isEmpty else { return false }
            return raw.localizedStandardContains(q)
                || hospitalSynonyms.contains(where: { raw.localizedStandardContains($0) })
        }

        var result = GlobalSearchResult()
        result.encounterIDs = snapshot.encounters.filter {
            matchesHospital($0.hospital)
                || ($0.department ?? "").localizedStandardContains(q)
                || ($0.diagnosisText ?? "").localizedStandardContains(q)
                || ($0.summaryText ?? "").localizedStandardContains(q)
        }.map(\.id)

        var docIDs = Set<UUID>()
        for doc in snapshot.documents {
            let hit = doc.title.localizedStandardContains(q)
                || matchesHospital(doc.hospital)
                || (doc.ocrText ?? "").localizedStandardContains(q)
            if hit {
                result.documentIDs.append(doc.id)
                docIDs.insert(doc.id)
                if let snip = snippet(for: doc.ocrText, matching: q) {
                    result.documentSnippets[doc.id] = snip
                }
            }
        }

        result.observationIDs = snapshot.observations.filter {
            $0.indicatorName.localizedStandardContains(q)
                || $0.aliasText.localizedStandardContains(q)
                || ($0.valueText ?? "").localizedStandardContains(q)
                || ($0.hospitalOrLab ?? "").localizedStandardContains(q)
        }.map(\.id)

        result.medicationIDs = snapshot.medications.filter {
            $0.drugName.localizedStandardContains(q)
                || ($0.dosage ?? "").localizedStandardContains(q)
                || ($0.frequency ?? "").localizedStandardContains(q)
                || ($0.notes ?? "").localizedStandardContains(q)
        }.map(\.id)

        result.expenseIDs = snapshot.expenses.filter {
            ($0.notes ?? "").localizedStandardContains(q)
                || $0.statusLabel.localizedStandardContains(q)
                || $0.formattedTotal.localizedStandardContains(q)
                || ($0.encounterHospital ?? "").localizedStandardContains(q)
        }.map(\.id)

        return result
    }

    nonisolated static func snippet(for text: String?, matching q: String) -> String? {
        guard let text, !text.isEmpty, !q.isEmpty,
              let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -18, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 36, limitedBy: text.endIndex) ?? text.endIndex
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        let slice = text[start..<end].replacingOccurrences(of: "\n", with: " ")
        return "\(prefix)\(slice)\(suffix)"
    }
}

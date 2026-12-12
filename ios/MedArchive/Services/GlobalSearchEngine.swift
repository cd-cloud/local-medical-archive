import Foundation

/// 可在后台线程安全匹配的值类型搜索快照（不持有 SwiftData 模型，避免跨 actor 访问 ModelContext）
struct GlobalSearchSnapshot: Sendable {
    struct EncounterItem: Sendable {
        let id: UUID
        let hospital: String?
        let department: String?
        let diagnosisText: String?
        let summaryText: String?
        var conditionNames: String = ""
    }
    struct MemberItem: Sendable {
        let id: UUID
        let displayName: String
        let notes: String?
        let birthYear: Int?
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
    var members: [MemberItem] = []
}

struct GlobalSearchResult: Sendable, Equatable {
    var encounterIDs: [UUID] = []
    var documentIDs: [UUID] = []
    var observationIDs: [UUID] = []
    var medicationIDs: [UUID] = []
    var expenseIDs: [UUID] = []
    var memberIDs: [UUID] = []
    var documentSnippets: [UUID: String] = [:]

    var isEmpty: Bool {
        encounterIDs.isEmpty && documentIDs.isEmpty && observationIDs.isEmpty
            && medicationIDs.isEmpty && expenseIDs.isEmpty && memberIDs.isEmpty
    }
}

enum GlobalSearchEngine {
    /// 常见医疗关联词：让用户搜「血糖」也能找到写着「糖化血红蛋白 / 糖尿病」的记录
    private static let medicalTermGroups: [[String]] = [
        ["血糖", "糖化血红蛋白", "葡萄糖", "hba1c", "糖耐量", "糖尿病"],
        ["血压", "高血压", "收缩压", "舒张压"],
        ["血脂", "总胆固醇", "甘油三酯", "低密度脂蛋白", "高密度脂蛋白"],
        ["转氨酶", "丙氨酸氨基转移酶", "天门冬氨酸氨基转移酶", "肝功能"],
        ["肌酐", "尿素氮", "肾功能"],
        ["甲状腺", "甲功", "tsh", "ft3", "ft4"]
    ]

    nonisolated static func expandedTerms(for query: String) -> [String] {
        let q = query.lowercased()
        var terms = [query]
        for group in medicalTermGroups where group.contains(where: { q == $0.lowercased() }) {
            for term in group where !terms.contains(term) { terms.append(term) }
        }
        return terms
    }

    nonisolated static func search(
        _ snapshot: GlobalSearchSnapshot, query rawQuery: String, hospitalSynonyms: [String]
    ) -> GlobalSearchResult {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return GlobalSearchResult() }
        let terms = expandedTerms(for: q)
        func matchesText(_ raw: String?) -> Bool {
            guard let raw, !raw.isEmpty else { return false }
            return terms.contains { raw.localizedStandardContains($0) }
        }
        func matchesHospital(_ raw: String?) -> Bool {
            guard let raw, !raw.isEmpty else { return false }
            return raw.localizedStandardContains(q)
                || hospitalSynonyms.contains(where: { raw.localizedStandardContains($0) })
        }

        var result = GlobalSearchResult()
        result.encounterIDs = snapshot.encounters.filter {
            matchesHospital($0.hospital)
                || matchesText($0.department)
                || matchesText($0.diagnosisText)
                || matchesText($0.summaryText)
                || matchesText($0.conditionNames)
        }.map(\.id)

        // 急诊/复诊时可直接搜过敏史、血型等成员备注
        result.memberIDs = snapshot.members.filter {
            matchesText($0.displayName)
                || matchesText($0.notes)
                || ($0.birthYear.map { matchesText(String($0)) } ?? false)
        }.map(\.id)

        for doc in snapshot.documents {
            let hit = matchesText(doc.title)
                || matchesHospital(doc.hospital)
                || matchesText(doc.ocrText)
            if hit {
                result.documentIDs.append(doc.id)
                if let matchedTerm = terms.first(where: { (doc.ocrText ?? "").localizedStandardContains($0) }),
                   let snip = snippet(for: doc.ocrText, matching: matchedTerm) {
                    result.documentSnippets[doc.id] = snip
                }
            }
        }

        result.observationIDs = snapshot.observations.filter {
            matchesText($0.indicatorName)
                || matchesText($0.aliasText)
                || matchesText($0.valueText)
                || matchesHospital($0.hospitalOrLab)
        }.map(\.id)

        result.medicationIDs = snapshot.medications.filter {
            matchesText($0.drugName)
                || matchesText($0.dosage)
                || matchesText($0.frequency)
                || matchesText($0.notes)
        }.map(\.id)

        result.expenseIDs = snapshot.expenses.filter {
            matchesText($0.notes)
                || $0.statusLabel.localizedStandardContains(q)
                || $0.formattedTotal.localizedStandardContains(q)
                || matchesHospital($0.encounterHospital)
        }.map(\.id)

        return result
    }

    /// 按完整行截取命中行：避免跨行硬切把上一条指标的数值截断后拼到当前指标前；超长单行才在命中处附近省略
    nonisolated static func snippet(for text: String?, matching q: String) -> String? {
        guard let text, !text.isEmpty, !q.isEmpty,
              let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let lineStart = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        let rawLine = String(text[lineStart..<lineEnd])
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        if line.count <= 110 { return line }
        let matchInLine = rawLine.range(of: q, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound ?? rawLine.startIndex
        let offsetInRaw = rawLine.distance(from: rawLine.startIndex, to: matchInLine)
        let startOffset = max(0, offsetInRaw - 24)
        let start = rawLine.index(rawLine.startIndex, offsetBy: startOffset, limitedBy: rawLine.endIndex) ?? rawLine.startIndex
        let end = rawLine.index(start, offsetBy: 110, limitedBy: rawLine.endIndex) ?? rawLine.endIndex
        let prefix = start > rawLine.startIndex ? "…" : ""
        let suffix = end < rawLine.endIndex ? "…" : ""
        return "\(prefix)\(rawLine[start..<end].trimmingCharacters(in: .whitespaces))\(suffix)"
    }
}

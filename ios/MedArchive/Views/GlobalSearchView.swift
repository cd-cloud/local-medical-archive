import SwiftData
import SwiftUI

struct GlobalSearchView: View {
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var todos: [ActionItemRecord]
    @Query private var expenses: [ExpenseRecord]
    @State private var query = ""
    @State private var reviewDoc: MedicalDocument?
    @State private var editingObs: ObservationRecord?
    @State private var editingTodo: ActionItemRecord?
    @State private var editingExp: ExpenseRecord?

    private var memberEncounters: [Encounter] {
        encounters.filter { $0.member?.id == member?.id }
    }
    private var memberEncIDs: Set<UUID> { Set(memberEncounters.map(\.id)) }
    private var memberDocIDs: Set<UUID> { Set(documents.filter { $0.member?.id == member?.id }.map(\.id)) }

    private var matchedEncounters: [Encounter] {
        guard !query.isEmpty else { return [] }
        return memberEncounters.filter {
            ($0.hospital ?? "").localizedStandardContains(query)
                || ($0.department ?? "").localizedStandardContains(query)
                || ($0.diagnosisText ?? "").localizedStandardContains(query)
                || ($0.summaryText ?? "").localizedStandardContains(query)
        }
    }
    private var matchedDocs: [MedicalDocument] {
        guard !query.isEmpty else { return [] }
        return documents.filter { doc in
            let belongs = doc.member?.id == member?.id || doc.encounter.map({ memberEncIDs.contains($0.id) }) ?? false
            guard belongs else { return false }
            return doc.title.localizedStandardContains(query)
                || (doc.hospital ?? "").localizedStandardContains(query)
                || (doc.ocrText ?? "").localizedStandardContains(query)
        }
    }
    private var matchedObservations: [ObservationRecord] {
        guard !query.isEmpty else { return [] }
        return observations.filter { obs in
            guard obs.member?.id == member?.id, obs.isConfirmed else { return false }
            let name = obs.indicator?.canonicalName ?? ""
            let aliases = (obs.indicator?.aliases ?? []).joined(separator: " ")
            return name.localizedStandardContains(query)
                || aliases.localizedStandardContains(query)
                || (obs.valueText ?? "").localizedStandardContains(query)
                || (obs.hospitalOrLab ?? "").localizedStandardContains(query)
        }
    }
    private var matchedTodos: [ActionItemRecord] {
        guard !query.isEmpty else { return [] }
        return todos.filter { t in
            guard t.member?.id == member?.id else { return false }
            return t.title.localizedStandardContains(query)
                || (t.instructionsText ?? "").localizedStandardContains(query)
        }
    }
    private var matchedExpenses: [ExpenseRecord] {
        guard !query.isEmpty else { return [] }
        return expenses.filter { x in
            let belongs = x.encounter.map({ memberEncIDs.contains($0.id) })
                ?? x.document.map({ memberDocIDs.contains($0.id) }) ?? false
            guard belongs else { return false }
            return (x.notes ?? "").localizedStandardContains(query)
                || x.status.label.localizedStandardContains(query)
                || MoneyParser.formatYuan(x.totalCents).localizedStandardContains(query)
                || (x.encounter?.hospital ?? "").localizedStandardContains(query)
        }
    }

    private func snippet(for text: String?, matching q: String) -> String? {
        guard let text, !text.isEmpty, !q.isEmpty,
              let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -18, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 36, limitedBy: text.endIndex) ?? text.endIndex
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        let slice = text[start..<end].replacingOccurrences(of: "\n", with: " ")
        return "\(prefix)\(slice)\(suffix)"
    }

    var body: some View {
        List {
            if !matchedEncounters.isEmpty {
                Section("就诊(\(matchedEncounters.count))") {
                    ForEach(matchedEncounters) { enc in
                        NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")")
                                    .font(.subheadline.weight(.medium))
                                if let diag = enc.diagnosisText, !diag.isEmpty {
                                    Text(diag).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if !matchedDocs.isEmpty {
                Section("单据全文(\(matchedDocs.count))") {
                    ForEach(matchedDocs) { doc in
                        Button { reviewDoc = doc } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(doc.title).font(.subheadline).foregroundStyle(AppTheme.ink).lineLimit(1)
                                    Spacer()
                                    Text(doc.documentDate?.medicalDateString ?? "").font(.caption).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                if let snip = snippet(for: doc.ocrText, matching: query) {
                                    Text(snip).font(.caption2).foregroundStyle(AppTheme.primary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            if !matchedObservations.isEmpty {
                Section("指标记录(\(matchedObservations.count))") {
                    ForEach(matchedObservations) { obs in
                        Button { editingObs = obs } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(obs.indicator?.canonicalName ?? "指标").font(.subheadline).foregroundStyle(AppTheme.ink)
                                    Text(obs.observedAt.medicalDateString).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primary)
                            }
                        }
                    }
                }
            }
            if !matchedTodos.isEmpty {
                Section("待办事项(\(matchedTodos.count))") {
                    ForEach(matchedTodos) { t in
                        Button { editingTodo = t } label: {
                            HStack {
                                BadgeView(text: t.kind.label, tint: t.isOverdue ? .red : AppTheme.secondary)
                                Text(t.title).font(.subheadline).foregroundStyle(AppTheme.ink).lineLimit(1)
                                Spacer()
                                if let due = t.dueDate {
                                    Text(due.medicalDateString).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !matchedExpenses.isEmpty {
                Section("费用与报销(\(matchedExpenses.count))") {
                    ForEach(matchedExpenses) { x in
                        Button { editingExp = x } label: {
                            HStack {
                                Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption).foregroundStyle(.secondary)
                                BadgeView(text: x.status.label)
                                Spacer()
                                Text(MoneyParser.formatYuan(x.totalCents)).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                            }
                        }
                    }
                }
            }
            if !query.isEmpty && matchedEncounters.isEmpty && matchedDocs.isEmpty
                && matchedObservations.isEmpty && matchedTodos.isEmpty && matchedExpenses.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .appListBackground()
        .navigationTitle("统一搜索")
        .searchable(text: $query, prompt: "医院、药名、指标、待办、费用")
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
        .sheet(item: $editingObs) { obs in ObservationEditSheet(obs: obs) { editingObs = nil } }
        .sheet(item: $editingTodo) { todo in TodoEditSheet(todo: todo) { editingTodo = nil } }
        .sheet(item: $editingExp) { exp in ExpenseEditSheet(exp: exp) { editingExp = nil } }
    }
}

import SwiftData
import SwiftUI

struct GlobalSearchView: View {
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var memberDocuments: [MedicalDocument]
    @Query private var encounterDocuments: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var encounterExpenses: [ExpenseRecord]
    @Query private var documentExpenses: [ExpenseRecord]
    @Query private var medications: [MedicationRecord]
    @Query private var allConditions: [ConditionTag]
    @Query(sort: \FamilyMember.createdAt) private var allMembers: [FamilyMember]
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var searchResult = GlobalSearchResult()
    @State private var isSearching = false
    @State private var completedQuery = ""
    @State private var editRefreshToken = 0
    @State private var reviewDoc: MedicalDocument?
    @State private var editingObs: ObservationRecord?
    @State private var editingExp: ExpenseRecord?
    @State private var editingMed: MedicationRecord?

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _memberDocuments = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _encounterDocuments = Query(filter: #Predicate<MedicalDocument> { $0.encounter?.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _encounterExpenses = Query(filter: #Predicate<ExpenseRecord> { $0.encounter?.member?.id == mid })
        _documentExpenses = Query(filter: #Predicate<ExpenseRecord> { $0.document?.member?.id == mid })
        _medications = Query(filter: #Predicate<MedicationRecord> { $0.member?.id == mid && $0.isConfirmed })
    }

    private var documents: [MedicalDocument] {
        ArchiveSummary.uniqueByID(memberDocuments, encounterDocuments, id: \.id)
    }

    private var expenses: [ExpenseRecord] {
        ArchiveSummary.uniqueByID(encounterExpenses, documentExpenses, id: \.id)
    }

    private struct SearchTrigger: Hashable {
        let query: String
        let dataSignature: Int
        let editRefreshToken: Int
    }

    /// 轻量变更指纹：仅哈希 ID 与文本长度（O(N) 整数），后台 OCR 完成或增删记录时自动重搜；
    /// 同长度文本编辑由返回本页（onAppear）与弹窗关闭（onDismiss）触发刷新，避免敲字时哈希整份 OCR 原文。
    private var dataSignature: Int {
        var hasher = Hasher()
        hasher.combine(encounters.count)
        hasher.combine(observations.count)
        hasher.combine(medications.count)
        for enc in encounters {
            hasher.combine(enc.persistentModelID)
            hasher.combine(enc.diagnosisText?.count ?? 0)
            hasher.combine(enc.summaryText?.count ?? 0)
        }
        for doc in documents {
            hasher.combine(doc.persistentModelID)
            hasher.combine(doc.title.count)
            hasher.combine(doc.ocrText?.count ?? 0)
        }
        for exp in expenses {
            hasher.combine(exp.persistentModelID)
            hasher.combine(exp.totalCents)
        }
        return hasher.finalize()
    }

    private func makeSnapshot() -> GlobalSearchSnapshot {
        var conditionNamesByEncounter: [UUID: [String]] = [:]
        for tag in allConditions where tag.isActive {
            for encID in tag.encounterIDs {
                conditionNamesByEncounter[encID, default: []].append(tag.name)
            }
        }
        return GlobalSearchSnapshot(
            encounters: encounters.map {
                .init(id: $0.id, hospital: $0.hospital, department: $0.department,
                      diagnosisText: $0.diagnosisText, summaryText: $0.summaryText,
                      conditionNames: (conditionNamesByEncounter[$0.id] ?? []).joined(separator: " "))
            },
            documents: documents.map {
                .init(id: $0.id, title: $0.title, hospital: $0.hospital, ocrText: $0.ocrText)
            },
            observations: observations.map {
                .init(id: $0.id, indicatorName: $0.indicator?.canonicalName ?? "",
                      aliasText: ($0.indicator?.aliases ?? []).joined(separator: " "),
                      valueText: $0.valueText, hospitalOrLab: $0.hospitalOrLab)
            },
            medications: medications.map {
                .init(id: $0.id, drugName: $0.drugName, dosage: $0.dosage, frequency: $0.frequency, notes: $0.notes)
            },
            expenses: expenses.map {
                .init(id: $0.id, notes: $0.notes, statusLabel: $0.status.label,
                      formattedTotal: MoneyParser.formatYuan($0.totalCents), encounterHospital: $0.encounter?.hospital)
            },
            members: allMembers.filter { !$0.isDemo }.map {
                .init(id: $0.id, displayName: $0.displayName, notes: $0.notes, birthYear: $0.birthYear)
            }
        )
    }

    var body: some View {
        let encByID = Dictionary(encounters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let docByID = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let obsByID = Dictionary(observations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let medByID = Dictionary(medications.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let expByID = Dictionary(expenses.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let matchedEncounters = searchResult.encounterIDs.compactMap { encByID[$0] }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
        let matchedDocs = searchResult.documentIDs.compactMap { docByID[$0] }
            .sorted { ($0.documentDate ?? $0.createdAt) > ($1.documentDate ?? $1.createdAt) }
        let matchedObs = searchResult.observationIDs.compactMap { obsByID[$0] }
            .sorted { $0.observedAt > $1.observedAt }
        let matchedMeds = searchResult.medicationIDs.compactMap { medByID[$0] }
            .sorted { ($0.startDate ?? $0.createdAt) > ($1.startDate ?? $1.createdAt) }
        let matchedExps = searchResult.expenseIDs.compactMap { expByID[$0] }
            .sorted { ($0.expenseDate ?? .distantPast) > ($1.expenseDate ?? .distantPast) }
        let memberByID = Dictionary(allMembers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let matchedMembers = searchResult.memberIDs.compactMap { memberByID[$0] }

        List {
            if !matchedMembers.isEmpty {
                Section("家庭成员(\(matchedMembers.count))") {
                    ForEach(matchedMembers) { m in
                        Button {
                            state.selectedMemberID = m.id
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(AppTheme.primary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.displayName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                    if let notes = m.notes, !notes.isEmpty {
                                        Text(notes).font(.caption).foregroundStyle(AppTheme.primary).lineLimit(2)
                                    } else if let y = m.birthYear {
                                        Text(verbatim: "\(y) 年生").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !matchedEncounters.isEmpty {
                Section("就诊(\(matchedEncounters.count))") {
                    ForEach(matchedEncounters) { enc in
                        NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")")
                                    .font(.subheadline.weight(.medium))
                                if let diag = enc.diagnosisText, !diag.isEmpty {
                                    Text(diag.medicalDiagnosisDisplay).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                                if let snip = searchResult.documentSnippets[doc.id] {
                                    Text(snip).font(.caption2).foregroundStyle(AppTheme.primary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            if !matchedObs.isEmpty {
                Section("指标记录(\(matchedObs.count))") {
                    ForEach(matchedObs) { obs in
                        let flag = ObservationAbnormality.flag(
                            valueNumeric: obs.valueNumeric, valueText: obs.valueText,
                            referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
                        )
                        let tint: Color = flag == "↓" ? .orange : (flag != nil ? AppTheme.abnormal : AppTheme.ink)
                        Button { editingObs = obs } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(obs.indicator?.canonicalName ?? "指标").font(.subheadline).foregroundStyle(AppTheme.ink)
                                    Text(obs.observedAt.medicalDateString).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")\(flag.map { " \($0)" } ?? "")")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                            }
                        }
                    }
                }
            }
            if !matchedMeds.isEmpty {
                Section("用药记录(\(matchedMeds.count))") {
                    ForEach(matchedMeds) { med in
                        Button { editingMed = med } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(med.drugName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                    Text([med.dosage, med.frequency].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !med.isActive {
                                    Text("已停药").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !matchedExps.isEmpty {
                Section("费用与报销(\(matchedExps.count))") {
                    ForEach(matchedExps) { x in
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
            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedQuery.isEmpty {
                ContentUnavailableView(
                    "搜索本机病历",
                    systemImage: "magnifyingglass",
                    description: Text("可搜医院、疾病、药名、指标、费用或过敏史")
                )
                .listRowBackground(Color.clear)
            } else if isSearching || completedQuery != trimmedQuery {
                if searchResult.isEmpty {
                    ProgressView("正在搜索…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .listRowBackground(Color.clear)
                }
            } else if searchResult.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .appListBackground()
        .navigationTitle("统一搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "医院、疾病、药名、指标、过敏史")
        .task(id: SearchTrigger(query: query, dataSignature: dataSignature, editRefreshToken: editRefreshToken)) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                searchResult = GlobalSearchResult()
                completedQuery = ""
                isSearching = false
                return
            }
            isSearching = true
            // 连续输入时 220ms 防抖，取消上一次未触发的搜索
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            let snapshot = makeSnapshot()
            let synonyms = SmartSuggestionService.shared.canonicalHospitals(matching: trimmed)
            let computed = await Task.detached(priority: .userInitiated) {
                GlobalSearchEngine.search(snapshot, query: trimmed, hospitalSynonyms: synonyms)
            }.value
            guard !Task.isCancelled else { return }
            searchResult = computed
            completedQuery = trimmed
            isSearching = false
        }
        .onAppear {
            // 从 NavigationLink 推进的就诊详情编辑返回时刷新搜索结果
            editRefreshToken += 1
        }
        .sheet(item: $reviewDoc, onDismiss: { editRefreshToken += 1 }) { doc in DocumentReviewSheet(doc: doc) }
        .sheet(item: $editingObs, onDismiss: { editRefreshToken += 1 }) { obs in ObservationEditSheet(obs: obs) { editingObs = nil } }
        .sheet(item: $editingExp, onDismiss: { editRefreshToken += 1 }) { exp in ExpenseEditSheet(exp: exp) { editingExp = nil } }
        .sheet(item: $editingMed, onDismiss: { editRefreshToken += 1 }) { med in
            if let m = med.member {
                MedicationEditSheet(member: m, encounter: med.encounter, existing: med) { editingMed = nil }
            }
        }
    }
}

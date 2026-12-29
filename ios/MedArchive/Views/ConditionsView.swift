import SwiftData
import SwiftUI

struct ConditionsView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Query(sort: \ConditionTag.name) private var conditions: [ConditionTag]
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @State private var newName = ""
    @State private var isAddingCondition = false
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
    }

    private var memberEncounterIDs: Set<UUID> { Set(encounters.map(\.id)) }
    private var memberDocumentIDs: Set<UUID> { Set(documents.map(\.id)) }

    private var activeConditions: [ConditionTag] { conditions.filter(\.isActive) }

    var body: some View {
        List {
            listSections
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("疾病档案")
        .toolbar {
            KeyboardBarToolbar.dismissItem()
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isAddingCondition.toggle()
                } label: {
                    Label(isAddingCondition ? "收起" : "新建", systemImage: isAddingCondition ? "xmark" : "plus")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityLabel(isAddingCondition ? "收起" : "新建")
            }
        }
        .onAppear { refreshCondHistory() }
        .onChange(of: conditions.count) { _, _ in refreshCondHistory() }
        .onChange(of: member?.id) { _, _ in refreshCondHistory() }
        .onChange(of: encounters.map(\.id)) { _, _ in refreshCondHistory() }
    }

    @ViewBuilder
    private var listSections: some View {
        if isAddingCondition {
            Section {
                HStack(alignment: .top) {
                    SmartSuggestField(
                        placeholder: "疾病名称（如：高血压）",
                        text: $newName,
                        kind: .condition,
                        history: condHist,
                        onPick: addCondition
                    )
                    Button(action: addCondition) {
                        Text("添加")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }

        if activeConditions.isEmpty && !isAddingCondition {
            Section {
                EmptyStateView(
                    icon: "cross.case",
                    title: "还没有疾病分类",
                    hint: "病历核对确认后的诊断会同步到这里；历史手动分类可点右上角「新建」。",
                    buttonTitle: "新建疾病分类",
                    action: { isAddingCondition = true }
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        } else {
            ForEach(activeConditions, id: \.id) { tag in
                conditionRow(for: tag)
            }
            .onDelete(perform: deleteConditions)
        }
    }

    private func encounterCount(for tag: ConditionTag) -> Int {
        guard member != nil else { return tag.encounterIDs.count }
        let ids = memberEncounterIDs
        return tag.encounterIDs.filter { ids.contains($0) }.count
    }

    private func documentCount(for tag: ConditionTag) -> Int {
        guard member != nil else { return tag.documentIDs.count }
        let ids = memberDocumentIDs
        return tag.documentIDs.filter { ids.contains($0) }.count
    }

    private func conditionRow(for tag: ConditionTag) -> some View {
        let encCount = encounterCount(for: tag)
        let docCount = documentCount(for: tag)
        let subtitle = "关联 \(encCount) 次看病 · \(docCount) 份单据"
        return NavigationLink(destination: ConditionDetailView(tag: tag, member: member)) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tag.name).font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
    }

    private func deleteConditions(at idxSet: IndexSet) {
        let active = activeConditions
        _ = Persistence.update(context, {
            for i in idxSet { context.delete(active[i]) }
        })
    }

    private func refreshCondHistory() {
        condHist = SmartSuggestionService.conditionHistory(encounters: encounters, conditions: conditions)
    }

    private func addCondition() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard Persistence.update(context, { _ = try ArchiveRepository(context: context).findOrCreateCondition(name: trimmed) }) else { return }
        newName = ""
        isAddingCondition = false
    }
}

/// 疾病详情:按当前家庭成员隔离查看关联的历次就诊与原始单据
struct ConditionDetailView: View {
    @Bindable var tag: ConditionTag
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @State private var reviewDoc: MedicalDocument?

    init(tag: ConditionTag, member: FamilyMember?) {
        self.tag = tag
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
    }

    private var linkedEncounters: [Encounter] {
        encounters.filter { tag.encounterIDs.contains($0.id) }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }
    private var linkedDocs: [MedicalDocument] {
        documents.filter { tag.documentIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        List {
            Section("关联就诊(\(linkedEncounters.count))") {
                if linkedEncounters.isEmpty {
                    Text("暂无关联就诊").font(.caption).foregroundStyle(AppTheme.secondary)
                }
                ForEach(linkedEncounters, id: \.id) { enc in
                    NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                .font(.subheadline.weight(.medium))
                            Text("\(enc.member?.displayName ?? "") \((enc.diagnosisText ?? "").medicalDiagnosisDisplay)")
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                    }
                }
            }
            Section("关联单据(\(linkedDocs.count))") {
                ForEach(linkedDocs, id: \.id) { doc in
                    Button { reviewDoc = doc } label: {
                        HStack {
                            Text(doc.title).font(.subheadline).foregroundStyle(AppTheme.ink)
                            Spacer()
                            Text(doc.documentDate?.medicalDateString ?? "").font(.caption).foregroundStyle(AppTheme.secondary)
                            Image(systemName: "doc.text").font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .appListBackground()
        .navigationTitle(tag.name)
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
    }
}

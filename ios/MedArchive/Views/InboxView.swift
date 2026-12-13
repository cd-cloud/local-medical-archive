import SwiftData
import SwiftUI

struct OrganizeRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    var autoPresented: Bool = false
}

/// 待整理单据列表（从病历页顶部提醒条进入）：
/// 未核对显示「去核对」，核对确认时即可一步选择放入哪次看病；已核对未归档显示「放到看病记录」。
struct InboxView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(filter: #Predicate<MedicalDocument> { $0.encounter == nil }, sort: \MedicalDocument.createdAt, order: .reverse)
    private var allDocs: [MedicalDocument]
    @Query private var allEncounters: [Encounter]

    @State private var organizeDocs: OrganizeRequest?
    @State private var reviewSession: ReviewSession?
    @State private var pickerTargetDoc: MedicalDocument?

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _allEncounters = Query(
            filter: #Predicate<Encounter> { $0.member?.id == mid },
            sort: \Encounter.encounterDate, order: .reverse
        )
    }

    struct GroupKey: Hashable {
        let date: String
        let hospital: String
    }

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.member?.id == member?.id }
    }
    private var memberEncounters: [Encounter] { allEncounters }
    private var groupedInbox: [(key: GroupKey, docs: [MedicalDocument])] {
        let grouped = Dictionary(grouping: inboxDocs) { doc in
            GroupKey(date: doc.documentDate?.medicalDateString ?? "未定日期",
                     hospital: doc.hospital?.isEmpty == false ? doc.hospital! : "未知医院")
        }
        return grouped.map { ($0.key, $0.value) }.sorted { $0.key.date > $1.key.date }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if inboxDocs.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.circle",
                        title: "所有单据都已整理完",
                        hint: "拍照扫描或导入新单据后，会先经核对再归入看病时间线。",
                        buttonTitle: "添加新单据",
                        action: { state.showCaptureSheet = true }
                    )
                } else {
                    let repo = ArchiveRepository(context: context)
                    ForEach(groupedInbox, id: \.key) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(group.key.date) · \(group.key.hospital)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .lineLimit(1)
                                Spacer()
                                let reviewedInGroup = group.docs.filter { repo.isReviewComplete($0) }
                                if reviewedInGroup.count > 1 {
                                    Button("一起归档(\(reviewedInGroup.count))") {
                                        organizeDocs = OrganizeRequest(docs: reviewedInGroup, autoPresented: true)
                                    }
                                    .font(.caption.weight(.medium))
                                }
                            }
                            ForEach(group.docs, id: \.id) { doc in
                                inboxCard(doc, reviewed: repo.isReviewComplete(doc), groupDate: group.key.date)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("待整理单据")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: member?.id) { _, _ in
            reviewSession = nil
            organizeDocs = nil
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(session: session)
        }
        .sheet(item: $pickerTargetDoc) { doc in
            EncounterPickerSheet(
                title: "放到哪次看病？",
                encounters: memberEncounters,
                onPick: { enc in
                    pickerTargetDoc = nil
                    assign(doc, to: enc.id)
                },
                onCancel: { pickerTargetDoc = nil }
            )
        }
        .sheet(item: $organizeDocs) { req in
            if let member {
                OrganizeSheet(
                    member: member, docs: req.docs,
                    isAutoPresented: req.autoPresented,
                    onDone: {
                        organizeDocs = nil
                        state.selectedTab = .records
                        state.recordsSubTab = .encounters
                        state.recordsPath = []
                    },
                    onCancel: { organizeDocs = nil }
                )
            }
        }
    }

    /// 分组头已展示日期时，去掉标题开头重复的日期前缀，让待整理卡片更干净
    private func displayTitle(for doc: MedicalDocument, groupDate: String) -> String {
        let title = doc.title
        for prefix in ["\(groupDate)-", "\(groupDate) · ", "\(groupDate) "] where title.hasPrefix(prefix) {
            let rest = String(title.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return title
    }

    private func inboxCard(_ doc: MedicalDocument, reviewed: Bool, groupDate: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    // 未核对单据无论点卡片还是点「去核对」，确认后都进入内嵌归档流程；已核对单据仅复查
                    reviewSession = ReviewSession(docs: [doc], isBatchImport: !reviewed)
                } label: {
                    HStack(spacing: 12) {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 42, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(displayTitle(for: doc, groupDate: groupDate))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                            Text(reviewed ? "已核对" : (doc.recognitionError != nil ? "识别未完成，点此处理" : (doc.isReady ? "待核对" : "识别中…")))
                                .font(.caption)
                                .foregroundStyle(reviewed ? .green : .orange)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                DocumentKindPickerBadge(
                    doc: doc,
                    tint: doc.kind == nil ? AppTheme.secondary : AppTheme.primary
                )
                .padding(.leading, 54)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !reviewed {
                Button("去核对") {
                    // 核对页内已内嵌「保存到」归档行，确认后直接放入看病记录，无需二次弹窗
                    reviewSession = ReviewSession(docs: [doc], isBatchImport: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Menu {
                    Button {
                        organizeDocs = OrganizeRequest(docs: [doc])
                    } label: {
                        Label("记为一次新看病…", systemImage: "plus.rectangle.on.folder")
                    }
                    if !memberEncounters.isEmpty {
                        Divider()
                        ForEach(memberEncounters.prefix(8), id: \.id) { enc in
                            Button("放入 \(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")") {
                                assign(doc, to: enc.id)
                            }
                        }
                        if memberEncounters.count > 8 {
                            Button("搜索全部 \(memberEncounters.count) 次看病记录…") {
                                pickerTargetDoc = doc
                            }
                        }
                    }
                } label: {
                    Text("放到看病记录")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .appCardBackground(cornerRadius: 14)
    }

    private func assign(_ doc: MedicalDocument, to encounterID: UUID) {
        guard let member else { return }
        guard Persistence.update(context, {
            _ = try ArchiveRepository(context: context).organize(
                documents: [doc], member: member, draft: OrganizeDraft(encounterID: encounterID)
            )
        }) else { return }
        state.toastMessage = "已归入所选看病记录"
    }

}

struct OrganizeSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    var isAutoPresented: Bool = false
    var onDone: () -> Void
    var onCancel: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allEncounters: [Encounter]
    @Query private var allDocuments: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var conditions: [ConditionTag]

    @State private var date: Date
    @State private var hasDate: Bool
    @State private var hospital: String
    @State private var department = ""
    @State private var diagnosis = ""
    @State private var selectedExistingID: UUID?
    @State private var showEncounterPicker = false
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

    private let distinctDates: [Date]
    private let distinctHospitals: [String]

    private var memberEncounters: [Encounter] {
        allEncounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    init(member: FamilyMember, docs: [MedicalDocument], isAutoPresented: Bool = false,
         onDone: @escaping () -> Void, onCancel: @escaping () -> Void = {}) {
        self.member = member
        self.docs = docs
        self.isAutoPresented = isAutoPresented
        self.onDone = onDone
        self.onCancel = onCancel
        let mid = member.id
        _allEncounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _allDocuments = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid })
        let summary = ArchiveRepository.summarizeBatch(docs) { doc in
            guard let data = doc.candidatesData else { return [] }
            return (try? JSONDecoder().decode([ParsedCandidate].self, from: data)) ?? []
        }
        self.distinctDates = summary.distinctDates.compactMap { ArchiveRepository.parseISODate($0) }
        self.distinctHospitals = summary.distinctHospitals
        _date = State(initialValue: summary.date ?? Date())
        _hasDate = State(initialValue: true)
        _hospital = State(initialValue: summary.hospital ?? "")
        _diagnosis = State(initialValue: summary.diagnosis ?? "")
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                if distinctDates.count > 1 || distinctHospitals.count > 1 {
                    Section {
                        Label("所选单据包含不同日期或医院，如非同一次看病建议分批归档", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Section("这次看病的基本信息（已自动带出）") {
                    Toggle("已知就诊日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    }
                    SmartSuggestField(placeholder: "医院", text: $hospital, kind: .hospital, history: hospitalHist)
                    SmartSuggestField(placeholder: "科室（可选）", text: $department, kind: .department, history: deptHist)
                    SmartSuggestField(placeholder: "诊断（可选）", text: $diagnosis, kind: .condition, history: condHist)
                }
                if !memberEncounters.isEmpty {
                    Section("或并入已有看病记录（可选）") {
                        Picker("已有看病记录", selection: $selectedExistingID) {
                            Text("不并入，新建一次看病").tag(UUID?.none)
                            ForEach(memberEncounters.prefix(10), id: \.id) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
                        Button("搜索全部 \(memberEncounters.count) 次看病记录…") {
                            showEncounterPicker = true
                        }
                        .accessibilityIdentifier("organize_search_all_encounters")
                    }
                }
                Section {
                    Button {
                        save()
                    } label: {
                        Text("保存并归档（\(docs.count) 份单据）")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .appListBackground()
            .navigationTitle("记为一次看病")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isAutoPresented ? "稍后" : "取消", action: onCancel)
                }
            }
            .toast($state.toastMessage)
            .sheet(isPresented: $showEncounterPicker) {
                EncounterPickerSheet(
                    title: "并入哪次看病？",
                    encounters: memberEncounters,
                    onPick: { enc in
                        selectedExistingID = enc.id
                        showEncounterPicker = false
                    },
                    onCancel: { showEncounterPicker = false }
                )
            }
            .onAppear {
                hospitalHist = SmartSuggestionService.hospitalHistory(encounters: allEncounters, documents: allDocuments, observations: observations)
                deptHist = SmartSuggestionService.departmentHistory(encounters: allEncounters)
                condHist = SmartSuggestionService.conditionHistory(encounters: allEncounters, conditions: conditions)
            }
        }
    }

    private func save() {
        guard Persistence.update(context, {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member,
                draft: OrganizeDraft(
                    encounterID: selectedExistingID,
                    date: hasDate ? date : nil, hospital: hospital,
                    department: department, diagnosis: diagnosis
                )
            )
        }) else { return }
        state.toastMessage = "已归入看病时间线"
        onDone()
    }
}

import SwiftData
import SwiftUI

struct OrganizeRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    var autoPresented: Bool = false
}

struct BatchChoiceRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
}

/// 待整理单据列表（从病历页顶部提醒条进入）：
/// 去掉多余步骤条与 3 按钮排，每张单据只给一个明确动作——未核对显示「去核对」，已核对显示「归入就诊」。
struct InboxView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \MedicalDocument.createdAt, order: .reverse) private var allDocs: [MedicalDocument]
    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    @State private var selectionMode = false
    @State private var selectedIDs = Set<UUID>()
    @State private var organizeDocs: OrganizeRequest?
    @State private var reviewSession: ReviewSession?
    @State private var batchChoice: BatchChoiceRequest?

    struct GroupKey: Hashable {
        let date: String
        let hospital: String
    }

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.encounter == nil && $0.member?.id == member?.id }
    }
    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member?.id }
    }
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
                if selectionMode {
                    HStack {
                        Text(selectedIDs.isEmpty ? "勾选要合并的单据" : "已选 \(selectedIDs.count) 份")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button("合并归档") {
                            organizeDocs = OrganizeRequest(docs: inboxDocs.filter { selectedIDs.contains($0.id) })
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedIDs.isEmpty)
                    }
                    .padding(12)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12))
                }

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
                                        organizeDocs = OrganizeRequest(docs: reviewedInGroup)
                                    }
                                    .font(.caption.weight(.medium))
                                }
                            }
                            ForEach(group.docs) { doc in
                                inboxCard(doc, reviewed: repo.isReviewComplete(doc))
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if inboxDocs.count > 1 {
                    Button(selectionMode ? "完成" : "多选") {
                        selectionMode.toggle()
                        selectedIDs = []
                    }
                }
            }
        }
        .onChange(of: member?.id) { _, _ in
            selectionMode = false
            selectedIDs = []
            reviewSession = nil
            organizeDocs = nil
            batchChoice = nil
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(
                session: session,
                onBatchFinished: { unfiled in
                    guard !unfiled.isEmpty else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        batchChoice = BatchChoiceRequest(docs: unfiled)
                    }
                }
            )
        }
        .sheet(item: $batchChoice) { req in
            if let member {
                BatchOrganizeChoiceSheet(
                    member: member,
                    docs: req.docs,
                    onQuickCreateNew: {
                        batchChoice = nil
                        quickCreateEncounter(for: req.docs)
                    },
                    onEditBeforeCreate: {
                        batchChoice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            organizeDocs = OrganizeRequest(docs: req.docs, autoPresented: true)
                        }
                    },
                    onMergeInto: { enc in
                        batchChoice = nil
                        assignAll(req.docs, to: enc)
                    },
                    onLeaveInInbox: {
                        batchChoice = nil
                        state.toastMessage = "已暂存，可随时回来归档"
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $organizeDocs) { req in
            if let member {
                OrganizeSheet(
                    member: member, docs: req.docs,
                    isAutoPresented: req.autoPresented,
                    onDone: {
                        selectionMode = false
                        selectedIDs = []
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

    private func inboxCard(_ doc: MedicalDocument, reviewed: Bool) -> some View {
        HStack(spacing: 10) {
            if selectionMode {
                Button {
                    if selectedIDs.contains(doc.id) { selectedIDs.remove(doc.id) }
                    else { selectedIDs.insert(doc.id) }
                } label: {
                    Image(systemName: selectedIDs.contains(doc.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selectedIDs.contains(doc.id) ? AppTheme.primary : AppTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择\(doc.title)")
            }

            Button {
                reviewSession = ReviewSession(docs: [doc], isBatchImport: false)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(1)
                    Text("\(doc.kind?.label ?? "未分类") · \(reviewed ? "已核对" : (doc.recognitionError != nil ? "识别未完成，点此处理" : (doc.isReady ? "待核对" : "识别中…")))")
                        .font(.caption)
                        .foregroundStyle(reviewed ? .green : .orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !selectionMode {
                if !reviewed {
                    Button("去核对") {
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
                            ForEach(memberEncounters.prefix(8)) { enc in
                                Button("归入 \(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")") {
                                    assign(doc, to: enc.id)
                                }
                            }
                        }
                    } label: {
                        Text("归入就诊")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .appCardBackground(cornerRadius: 14)
    }

    private func assign(_ doc: MedicalDocument, to encounterID: UUID) {
        guard let member else { return }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: [doc], member: member, draft: OrganizeDraft(encounterID: encounterID)
            )
            state.toastMessage = "已归入所选看病记录"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func quickCreateEncounter(for docs: [MedicalDocument]) {
        guard let member else { return }
        let date = docs.compactMap(\.documentDate).first ?? Date()
        let hospital = docs.compactMap(\.hospital).first(where: { !$0.isEmpty }) ?? ""
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member,
                draft: OrganizeDraft(date: date, hospital: hospital)
            )
            state.toastMessage = "已记为一次看病并归入时间线"
            state.selectedTab = .records
            state.recordsSubTab = .encounters
            state.recordsPath = []
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func assignAll(_ docs: [MedicalDocument], to encounter: Encounter) {
        guard let member else { return }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member, draft: OrganizeDraft(encounterID: encounter.id)
            )
            state.toastMessage = "已将 \(docs.count) 张单据并入 \(encounter.encounterDate?.medicalDateString ?? "该次") 看病记录"
            state.selectedTab = .records
            state.recordsSubTab = .encounters
            state.recordsPath = []
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

/// 第 2 步一步直达归档卡：「这 N 张单据属于哪次看病？」
/// 已有识别出的日期或医院时，主按钮直接一键创建并归档（不再连弹第二个表单）；
/// 需要手动微调日期/医院/科室时点下方轻按钮进入编辑表单。
struct BatchOrganizeChoiceSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    let onQuickCreateNew: () -> Void
    let onEditBeforeCreate: () -> Void
    let onMergeInto: (Encounter) -> Void
    let onLeaveInInbox: () -> Void

    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member.id }
    }

    private var hasDetectedSummary: Bool {
        docs.contains { $0.documentDate != nil || !($0.hospital ?? "").isEmpty }
    }

    private var suggestedSubtitle: String {
        let d = docs.compactMap(\.documentDate).first?.medicalDateString
        let h = docs.compactMap(\.hospital).first(where: { !$0.isEmpty })
        let parts = [d, h].compactMap { $0 }
        return parts.isEmpty ? "补充日期与医院后保存" : parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(AppTheme.primary)
                    Text("这 \(docs.count) 张单据属于哪次看病？")
                        .font(.headline)
                    Text("\(member.displayName) 的本机档案")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                .padding(.top, 10)

                VStack(spacing: 8) {
                    Button {
                        if hasDetectedSummary {
                            onQuickCreateNew()
                        } else {
                            onEditBeforeCreate()
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(hasDetectedSummary ? "记为一次新看病（一键归档）" : "记为一次新看病")
                                    .font(.headline)
                                Text(suggestedSubtitle)
                                    .font(.caption)
                                    .opacity(0.9)
                            }
                            Spacer()
                            Image(systemName: hasDetectedSummary ? "checkmark.circle.fill" : "chevron.right")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(16)
                        .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if hasDetectedSummary {
                        Button("修改日期 / 医院后再归档", action: onEditBeforeCreate)
                            .font(.caption)
                            .foregroundStyle(AppTheme.primary)
                    }
                }

                if !memberEncounters.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("或直接并入已有看病记录")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(memberEncounters.prefix(3).enumerated()), id: \.element.id) { idx, enc in
                                Button {
                                    onMergeInto(enc)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(AppTheme.ink)
                                            if let diag = enc.diagnosisText, !diag.isEmpty {
                                                Text(diag).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Text("并入")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(AppTheme.primary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if idx < min(memberEncounters.count, 3) - 1 {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                        .appCardBackground(cornerRadius: 14)
                    }
                }

                Spacer(minLength: 4)

                Button("先放一边，以后再整理", action: onLeaveInInbox)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 20)
            .background(AppTheme.bg)
            .navigationBarTitleDisplayMode(.inline)
        }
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
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

    private let distinctDates: [Date]
    private let distinctHospitals: [String]

    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    init(member: FamilyMember, docs: [MedicalDocument], isAutoPresented: Bool = false,
         onDone: @escaping () -> Void, onCancel: @escaping () -> Void = {}) {
        self.member = member
        self.docs = docs
        self.isAutoPresented = isAutoPresented
        self.onDone = onDone
        self.onCancel = onCancel
        let dates = docs.compactMap(\.documentDate)
        let hospitals = docs.compactMap(\.hospital)
        self.distinctDates = Array(Set(dates.map { $0.medicalDateString })).compactMap { ArchiveRepository.parseISODate($0) }
        self.distinctHospitals = Array(Set(hospitals))
        _date = State(initialValue: dates.first ?? Date())
        _hasDate = State(initialValue: true)
        _hospital = State(initialValue: hospitals.first ?? "")
    }

    var body: some View {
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
                    Section("或并入已有记录（可选）") {
                        Picker("已有记录", selection: $selectedExistingID) {
                            Text("不并入，新建一次看病").tag(UUID?.none)
                            ForEach(memberEncounters.prefix(10)) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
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
            .onAppear {
                hospitalHist = SmartSuggestionService.hospitalHistory(encounters: allEncounters, documents: allDocuments, observations: observations)
                deptHist = SmartSuggestionService.departmentHistory(encounters: allEncounters)
                condHist = SmartSuggestionService.conditionHistory(encounters: allEncounters, conditions: conditions)
            }
        }
    }

    private func save() {
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member,
                draft: OrganizeDraft(
                    encounterID: selectedExistingID,
                    date: hasDate ? date : nil, hospital: hospital,
                    department: department, diagnosis: diagnosis
                )
            )
            state.toastMessage = "已归入看病时间线"
            onDone()
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

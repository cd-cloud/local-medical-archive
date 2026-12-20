import SwiftData
import SwiftUI

@MainActor
enum InboxDisplayLogic {
    static func groupByAddedDay(_ docs: [MedicalDocument], calendar: Calendar = .current) -> [(dayStart: Date, docs: [MedicalDocument])] {
        let grouped = Dictionary(grouping: docs) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.map { (dayStart: $0.key, docs: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.dayStart > $1.dayStart }
    }

    static func dayGroupTitle(forDayStart dayStart: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        if calendar.isDate(dayStart, inSameDayAs: now) { return "今天添加" }
        if calendar.isDate(dayStart, inSameDayAs: yesterday) { return "昨天添加" }
        let y = calendar.component(.year, from: dayStart)
        let m = calendar.component(.month, from: dayStart)
        let d = calendar.component(.day, from: dayStart)
        return y == calendar.component(.year, from: now) ? "\(m)月\(d)日添加" : "\(y)年\(m)月\(d)日添加"
    }

    static func addedTimeText(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        let hm = f.string(from: date)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        if calendar.isDate(date, inSameDayAs: now) { return "今天 \(hm) 添加" }
        if calendar.isDate(date, inSameDayAs: yesterday) { return "昨天 \(hm) 添加" }
        let y = calendar.component(.year, from: date)
        let m = calendar.component(.month, from: date)
        let d = calendar.component(.day, from: date)
        return y == calendar.component(.year, from: now) ? "\(m)月\(d)日 \(hm) 添加" : "\(y)年\(m)月\(d)日 \(hm) 添加"
    }
}

/// 待整理单据列表（从病历页顶部提醒条进入）：按添加日期分组并显示每份添加时间，去掉未核对前无意义的「未分类」标签。
/// 支持「全部核对」一次进入连续核对，以及「批量添加」勾选多份后统一添加到既有或新建就诊；单份仍可直接「添加到就诊」「去核对」。
struct InboxView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(filter: #Predicate<MedicalDocument> { $0.encounter == nil }, sort: \MedicalDocument.createdAt, order: .reverse)
    private var allDocs: [MedicalDocument]

    @State private var reviewSession: ReviewSession?
    @State private var attachRequest: AttachDocumentsRequest?
    @State private var isSelecting = false
    @State private var selectedIDs = Set<UUID>()

    init(member: FamilyMember?) {
        self.member = member
    }

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.member?.id == member?.id }
    }

    private var addedDayGroups: [(dayStart: Date, docs: [MedicalDocument])] {
        InboxDisplayLogic.groupByAddedDay(inboxDocs)
    }

    private var orderedInboxDocs: [MedicalDocument] {
        addedDayGroups.flatMap(\.docs)
    }

    private var liveSelectedIDs: Set<UUID> {
        selectedIDs.intersection(Set(inboxDocs.map(\.id)))
    }

    private var allSelected: Bool {
        !inboxDocs.isEmpty && liveSelectedIDs.count == inboxDocs.count
    }

    var body: some View {
        let repo = ArchiveRepository(context: context)
        let reviewedIDs = Set(inboxDocs.filter { repo.isReviewComplete($0) }.map(\.id))
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if inboxDocs.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.circle",
                        title: "所有单据都已整理完",
                        hint: "拍照或导入后原件会立即存好，可随时来这里核对或添加到就诊。",
                        buttonTitle: "添加新单据",
                        action: { state.showCaptureSheet = true }
                    )
                } else {
                    topActionBar
                    ForEach(addedDayGroups, id: \.dayStart) { group in
                        addedDaySection(group, reviewedIDs: reviewedIDs)
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("待整理文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消", action: toggleSelectionMode)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("inbox_toggle_selection")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting && !inboxDocs.isEmpty {
                selectionBottomBar
            }
        }
        .onChange(of: member?.id) { _, _ in
            reviewSession = nil
            attachRequest = nil
            isSelecting = false
            selectedIDs = []
        }
        .onChange(of: inboxDocs.map(\.id)) { _, ids in
            selectedIDs.formIntersection(Set(ids))
            if ids.isEmpty { isSelecting = false }
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(session: session)
        }
        .attachToEncounterFlow(request: $attachRequest) { enc, receipt in
            isSelecting = false
            selectedIDs = []
            AttachmentActions.completeDefaultAttach(enc: enc, receipt: receipt, state: state)
        }
    }

    @ViewBuilder
    private var topActionBar: some View {
        if isSelecting {
            HStack(spacing: 10) {
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        selectedIDs = []
                    } else {
                        selectedIDs = Set(inboxDocs.map(\.id))
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primary)
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox_select_all_toggle")

                Spacer(minLength: 8)
                Text("已选 \(liveSelectedIDs.count) 份")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("inbox_selected_count")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 10) {
                Button {
                    startReviewAll()
                } label: {
                    Label("核对并整理", systemImage: "checklist")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(AppTheme.onPrimary)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox_review_all")

                Button {
                    enterSelectionMode()
                } label: {
                    Label("批量添加", systemImage: "square.on.square")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.primary.opacity(0.35), lineWidth: 1))
                        .foregroundStyle(AppTheme.primary)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox_batch_select_enter")
            }
        }
    }

    private var selectionBottomBar: some View {
        let count = liveSelectedIDs.count
        return VStack(spacing: 0) {
            Divider().opacity(0.5)
            Button {
                startBatchAttach()
            } label: {
                Text("添加到就诊（\(count)）")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(count == 0 ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(count == 0 ? AppTheme.secondary : AppTheme.onPrimary)
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .accessibilityIdentifier("inbox_batch_attach_confirm")
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    @ViewBuilder
    private func addedDaySection(_ group: (dayStart: Date, docs: [MedicalDocument]), reviewedIDs: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(InboxDisplayLogic.dayGroupTitle(forDayStart: group.dayStart))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondary)
                .padding(.horizontal, 2)
            ForEach(group.docs, id: \.id) { doc in
                inboxCard(doc, reviewed: reviewedIDs.contains(doc.id))
            }
        }
    }

    private func statusText(for doc: MedicalDocument, reviewed: Bool) -> String {
        if reviewed { return "已核对 · 待归档" }
        if doc.recognitionError != nil { return "识别未完成，点此处理" }
        return doc.isReady ? "待核对" : "识别中…"
    }

    @ViewBuilder
    private func cardInfoContent(_ doc: MedicalDocument, reviewed: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                .frame(width: 44, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.line.opacity(0.4)))
            VStack(alignment: .leading, spacing: 3) {
                Text(DocumentDisplayNaming.title(for: doc))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(1)
                Text(statusText(for: doc, reviewed: reviewed))
                    .font(.caption)
                    .foregroundStyle(reviewed ? AppTheme.primary : .orange)
                Text(InboxDisplayLogic.addedTimeText(for: doc.createdAt))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("inbox_added_time_\(doc.id.uuidString)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func inboxCard(_ doc: MedicalDocument, reviewed: Bool) -> some View {
        if isSelecting {
            let selected = liveSelectedIDs.contains(doc.id)
            Button {
                toggleSelection(for: doc.id)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                    cardInfoContent(doc, reviewed: reviewed)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .background(selected ? AppTheme.primarySoft : AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(selected ? AppTheme.primary.opacity(0.6) : AppTheme.line.opacity(0.4), lineWidth: selected ? 1.5 : 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox_select_card_\(doc.id.uuidString)")
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    reviewSession = ReviewSession(docs: [doc], isBatchImport: !reviewed)
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        cardInfoContent(doc, reviewed: reviewed)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(DocumentDisplayNaming.title(for: doc))，\(statusText(for: doc, reviewed: reviewed))，去核对")
                .accessibilityIdentifier("inbox_doc_row_\(doc.id.uuidString)")

                Button {
                    guard AttachmentActions.canAttach(member: member, state: state) else { return }
                    attachRequest = AttachDocumentsRequest(memberID: member!.id, documentIDs: [doc.id])
                } label: {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加到就诊")
                .accessibilityHint("不核对，直接归入一次就诊")
                .accessibilityIdentifier("inbox_attach_\(doc.id.uuidString)")
            }
            .padding(12)
            .appCardBackground(cornerRadius: 14)
        }
    }

    private func enterSelectionMode() {
        selectedIDs = Set(inboxDocs.map(\.id))
        isSelecting = true
    }

    private func toggleSelectionMode() {
        if isSelecting {
            isSelecting = false
            selectedIDs = []
        } else {
            enterSelectionMode()
        }
    }

    private func toggleSelection(for id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func startReviewAll() {
        guard !inboxDocs.isEmpty else { return }
        let repo = ArchiveRepository(context: context)
        let unreviewed = orderedInboxDocs.filter { !repo.isReviewComplete($0) }
        let actionable = unreviewed.filter { $0.isReady || $0.recognitionError != nil }
        let targets = actionable.isEmpty ? (unreviewed.isEmpty ? orderedInboxDocs : unreviewed) : actionable
        reviewSession = ReviewSession(docs: targets, isBatchImport: true)
    }

    private func startBatchAttach() {
        guard let member, AttachmentActions.canAttach(member: member, state: state) else { return }
        let live = liveSelectedIDs
        let orderedIDs = orderedInboxDocs.map(\.id).filter { live.contains($0) }
        guard !orderedIDs.isEmpty else { return }
        attachRequest = AttachDocumentsRequest(memberID: member.id, documentIDs: orderedIDs)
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
        let summary = ArchiveRepository.summarizeBatchFromSnapshots(docs)
        self.distinctDates = summary.distinctDates.compactMap { ArchiveRepository.parseISODate($0) }
        self.distinctHospitals = summary.distinctHospitals
        _date = State(initialValue: summary.date ?? Date())
        _hasDate = State(initialValue: summary.date != nil)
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

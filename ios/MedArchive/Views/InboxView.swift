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
        let f = FormattersCache.date(key: "inbox_hm_" + calendar.timeZone.identifier) { f in
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = calendar.timeZone
            f.dateFormat = "HH:mm"
        }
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

/// 待整理单据列表：卡片展示报告日期·医院与添加时间（不展示无意义的「未分类」标签），支持关键词搜索、按报告日期/添加时间分组、
/// 「全部核对」连续整理、「批量添加」勾选添加就诊、「同组一起选」与「核对所选」。
struct InboxView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private struct InboxSection: Identifiable {
        let id: String
        let title: String
        let docs: [MedicalDocument]
    }

    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(filter: #Predicate<MedicalDocument> { $0.encounter == nil }, sort: \MedicalDocument.createdAt, order: .reverse)
    private var allDocs: [MedicalDocument]

    @State private var reviewSession: ReviewSession?
    @State private var attachRequest: AttachDocumentsRequest?
    @State private var isSelecting = false
    @State private var selectedIDs = Set<UUID>()
    @State private var searchText = ""
    @State private var groupByReportDate = false

    init(member: FamilyMember?) {
        self.member = member
    }

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.member?.id == member?.id }
    }

    private var orderedInboxDocs: [MedicalDocument] {
        InboxDisplayLogic.groupByAddedDay(inboxDocs).flatMap(\.docs)
    }

    private var liveSelectedIDs: Set<UUID> {
        selectedIDs.intersection(Set(inboxDocs.map(\.id)))
    }

    private var outsideSelectedCount: Int {
        liveSelectedIDs.subtracting(Set(visibleInboxDocs.map(\.id))).count
    }

    private var allSelected: Bool {
        !visibleInboxDocs.isEmpty && visibleInboxDocs.allSatisfy { liveSelectedIDs.contains($0.id) }
    }

    private func matchesSearch(_ doc: MedicalDocument, dateISO: String?, hospital: String?, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let hay = "\(DocumentDisplayNaming.title(for: doc)) \(doc.originalFileName) \(doc.hospital ?? "") \(hospital ?? "") \(dateISO ?? "") \(doc.documentDate?.medicalDateString ?? "")".lowercased()
        var candHay: String?
        for token in tokens {
            let needles = tokenNeedles(token)
            if needles.contains(where: { hay.contains($0) }) { continue }
            if candHay == nil {
                candHay = ArchiveRepository.decodeSnapshot(of: doc).items
                    .map { "\($0.displaySummary) \($0.name ?? "")" }
                    .joined(separator: " ")
                    .lowercased()
            }
            if let candHay, !needles.contains(where: { candHay.contains($0) }) { return false }
        }
        return true
    }

    private func tokenNeedles(_ token: String) -> [String] {
        var needles = [token]
        if token.hasSuffix("月"), let m = Int(token.dropLast()), (1...12).contains(m) {
            needles.append(String(format: "-%02d-", m))
        }
        return needles
    }

    private var searchTokens: [String] {
        searchText.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var visibleInboxDocs: [MedicalDocument] {
        let tokens = searchTokens
        guard !tokens.isEmpty else { return inboxDocs }
        return inboxDocs.filter { doc in
            matchesSearch(doc, dateISO: ReviewArchivePlanner.dateISO(for: doc), hospital: ReviewArchivePlanner.hospitalName(for: doc), tokens: tokens)
        }
    }

    private var orderedVisibleDocs: [MedicalDocument] {
        visibleSections.flatMap(\.docs)
    }

    private var reviewAllTargets: [MedicalDocument] {
        let visible = orderedVisibleDocs
        let repo = ArchiveRepository(context: context)
        let unreviewed = visible.filter { !repo.isReviewComplete($0) }
        let actionable = unreviewed.filter { $0.isReady || $0.recognitionError != nil }
        // 纯「识别中」未完成项不强行拉进无法确认指标的核对页（可在核对页手动补录，或等识别完成/失败后再核对）
        return actionable.isEmpty ? (unreviewed.isEmpty ? visible : []) : actionable
    }

    private var outsideSimilarCount: Int {
        guard isSelecting, !liveSelectedIDs.isEmpty else { return 0 }
        let inVisible = ReviewArchivePlanner.similarSelectionIDs(selectedIDs: liveSelectedIDs, in: visibleInboxDocs)
        let inAll = ReviewArchivePlanner.similarSelectionIDs(selectedIDs: liveSelectedIDs, in: inboxDocs)
        return inAll.subtracting(inVisible).count
    }

    private var visibleSections: [InboxSection] {
        let visible = visibleInboxDocs
        if groupByReportDate {
            let grouped = Dictionary(grouping: visible) { ReviewArchivePlanner.dateISO(for: $0) ?? "no-date" }
            let dateKeys = grouped.keys.filter { $0 != "no-date" }.sorted(by: >)
            var sections = dateKeys.map { key in
                InboxSection(
                    id: "date-\(key)", title: "\(key) 报告",
                    docs: (grouped[key] ?? []).sorted { $0.createdAt > $1.createdAt }
                )
            }
            if let noDate = grouped["no-date"], !noDate.isEmpty {
                sections.append(InboxSection(
                    id: "date-none", title: "报告日期待补",
                    docs: noDate.sorted { $0.createdAt > $1.createdAt }
                ))
            }
            return sections
        }
        return InboxDisplayLogic.groupByAddedDay(visible).map {
            InboxSection(
                id: "day-\(Int($0.dayStart.timeIntervalSince1970))",
                title: InboxDisplayLogic.dayGroupTitle(forDayStart: $0.dayStart),
                docs: $0.docs
            )
        }
    }

    var body: some View {
        let repo = ArchiveRepository(context: context)
        let reviewedIDs = Set(inboxDocs.filter { repo.isReviewComplete($0) }.map(\.id))
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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
                    searchAndGroupBar
                    if visibleInboxDocs.isEmpty {
                        VStack(spacing: 10) {
                            Text("没有找到匹配的待整理文件")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondary)
                            Button("清除搜索") { searchText = "" }
                                .font(.subheadline.weight(.medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.primary)
                                .accessibilityIdentifier("inbox_clear_search_button")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else {
                        ForEach(visibleSections) { section in
                            inboxSectionView(section, reviewedIDs: reviewedIDs)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .scrollDismissesKeyboard(.immediately)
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
            searchText = ""
        }
        .onChange(of: inboxDocs.map(\.id)) { _, ids in
            selectedIDs.formIntersection(Set(ids))
            if ids.isEmpty { isSelecting = false }
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(session: session)
                .interactiveDismissDisabled(true)
        }
        .attachToEncounterFlow(request: $attachRequest) { enc, receipt in
            isSelecting = false
            selectedIDs = []
            AttachmentActions.completeDefaultAttach(enc: enc, receipt: receipt, state: state)
        }
    }

    @ViewBuilder
    private var topActionBar: some View {
        let selectAllButton = Button(outsideSelectedCount > 0 ? "清空已选" : (allSelected ? "取消全选" : "全选当前 \(visibleInboxDocs.count) 份")) {
            if outsideSelectedCount > 0 {
                selectedIDs = []
                return
            }
            let visibleIDs = Set(visibleInboxDocs.map(\.id))
            if allSelected {
                selectedIDs.subtract(visibleIDs)
            } else {
                selectedIDs.formUnion(visibleIDs)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(AppTheme.primary)
        .buttonStyle(.plain)
        .lineLimit(1)
        .accessibilityIdentifier("inbox_select_all_toggle")

        let similarButton = Button("同组一起选") {
            selectedIDs.formUnion(ReviewArchivePlanner.similarSelectionIDs(selectedIDs: liveSelectedIDs, in: visibleInboxDocs))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(liveSelectedIDs.isEmpty ? AppTheme.secondary : AppTheme.primary)
        .buttonStyle(.plain)
        .lineLimit(1)
        .disabled(liveSelectedIDs.isEmpty)
        .accessibilityIdentifier("inbox_select_similar")

        let countLabel = Text(outsideSelectedCount > 0 ? "已选 \(liveSelectedIDs.count) 份（含筛选外 \(outsideSelectedCount)）" : "已选 \(liveSelectedIDs.count) 份")
            .font(.subheadline)
            .foregroundStyle(AppTheme.secondary)
            .accessibilityIdentifier("inbox_selected_count")

        let reviewTargets = reviewAllTargets
        let reviewAllButton = Button {
            startReviewAll()
        } label: {
            Label(searchTokens.isEmpty ? "核对指标" : "核对结果中的 \(reviewTargets.count) 份", systemImage: "checklist")
                .font(.subheadline.weight(.semibold))
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.line.opacity(0.7), lineWidth: 1))
                .foregroundStyle(AppTheme.secondary)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(reviewTargets.isEmpty)
        .accessibilityIdentifier("inbox_review_all")

        let batchSelectButton = Button {
            enterSelectionMode()
        } label: {
            Label("批量选文件", systemImage: "square.on.square")
                .font(.subheadline.weight(.semibold))
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(AppTheme.onPrimary)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inbox_batch_select_enter")

        if isSelecting {
            VStack(alignment: .leading, spacing: 6) {
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 16) {
                            selectAllButton
                            Spacer(minLength: 4)
                            similarButton
                        }
                        countLabel
                    }
                } else {
                    HStack(spacing: 14) {
                        selectAllButton
                        similarButton
                        Spacer(minLength: 4)
                        countLabel
                    }
                }
                if outsideSimilarCount > 0 {
                    Button("筛选外还有 \(outsideSimilarCount) 份同组文件，点此一并选中") {
                        selectedIDs.formUnion(ReviewArchivePlanner.similarSelectionIDs(selectedIDs: liveSelectedIDs, in: inboxDocs))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.primary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inbox_select_similar_outside")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        } else {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(spacing: 10) {
                    reviewAllButton
                    batchSelectButton
                }
            } else {
                HStack(spacing: 10) {
                    reviewAllButton
                    batchSelectButton
                }
            }
        }
    }

    private var searchAndGroupBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                TextField("搜名称、医院、项目或月份（如 3月）", text: $searchText)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)
                    .submitLabel(.search)
                    .onSubmit {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .accessibilityIdentifier("inbox_search_field")
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                    .accessibilityIdentifier("inbox_search_clear")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppTheme.line.opacity(0.4)))

            HStack {
                Text("分组")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                Spacer(minLength: 8)
                Picker("分组方式", selection: $groupByReportDate) {
                    Text("按添加时间").tag(false)
                    Text("按报告日期").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
                .accessibilityIdentifier("inbox_group_mode_picker")
            }
        }
    }

    private var selectionBottomBar: some View {
        let count = liveSelectedIDs.count
        let reviewSelectedButton = Button {
            startReviewSelected()
        } label: {
            Text("核对所选（\(count)）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(count == 0 ? AppTheme.secondary : AppTheme.primary)
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(count == 0 ? AppTheme.line.opacity(0.3) : AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .accessibilityIdentifier("inbox_review_selected")

        let attachButton = Button {
            startBatchAttach()
        } label: {
            Text("添加到就诊（\(count)）")
                .font(.subheadline.weight(.semibold))
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(count == 0 ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(count == 0 ? AppTheme.secondary : AppTheme.onPrimary)
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .accessibilityIdentifier("inbox_batch_attach_confirm")

        return VStack(spacing: 0) {
            Divider().opacity(0.5)
            Group {
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(spacing: 8) {
                        reviewSelectedButton
                        attachButton
                    }
                } else {
                    HStack(spacing: 10) {
                        reviewSelectedButton
                        attachButton
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppTheme.surface)
        }
    }

    @ViewBuilder
    private func inboxSectionView(_ group: InboxSection, reviewedIDs: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.title)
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
        let dateISO = ReviewArchivePlanner.dateISO(for: doc)
        let hospital = ReviewArchivePlanner.hospitalName(for: doc)
        let clueLine = "\(dateISO ?? "日期待补") · \(hospital ?? "医院待补")"
        HStack(alignment: .center, spacing: 12) {
            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                .frame(width: 44, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.line.opacity(0.4)))
            VStack(alignment: .leading, spacing: 3) {
                Text(DocumentDisplayNaming.title(for: doc))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                Text(clueLine)
                    .font(.caption)
                    .foregroundStyle(dateISO != nil || hospital != nil ? AppTheme.ink : AppTheme.secondary)
                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                let statusLabel = Text(statusText(for: doc, reviewed: reviewed))
                    .font(.caption2)
                    .foregroundStyle(reviewed ? AppTheme.primary : AppTheme.secondary)
                let addedLabel = Text(InboxDisplayLogic.addedTimeText(for: doc.createdAt))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("inbox_added_time_\(doc.id.uuidString)")
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        statusLabel
                        addedLabel
                    }
                } else {
                    HStack(spacing: 6) {
                        statusLabel
                        addedLabel
                    }
                }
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
                HStack(spacing: 10) {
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
                .accessibilityLabel("\(DocumentDisplayNaming.title(for: doc))，\(clueLabel(for: doc))，\(statusText(for: doc, reviewed: reviewed))，去核对")
                .accessibilityIdentifier("inbox_doc_row_\(doc.id.uuidString)")

                Button {
                    guard AttachmentActions.canAttach(member: member, state: state) else { return }
                    attachRequest = AttachDocumentsRequest(memberID: member!.id, documentIDs: [doc.id])
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.caption.weight(.semibold))
                        Text("加就诊")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.primary)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 72, minHeight: 36)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

    private func clueLabel(for doc: MedicalDocument) -> String {
        let dateISO = ReviewArchivePlanner.dateISO(for: doc)
        let hospital = ReviewArchivePlanner.hospitalName(for: doc)
        return "\(dateISO ?? "日期待补") · \(hospital ?? "医院待补")"
    }

    private func enterSelectionMode() {
        selectedIDs = []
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
        let targets = reviewAllTargets
        guard !targets.isEmpty else { return }
        reviewSession = ReviewSession(docs: targets, isBatchImport: true)
    }

    private func startReviewSelected() {
        let live = liveSelectedIDs
        let docs = orderedInboxDocs.filter { live.contains($0.id) }
        guard !docs.isEmpty else { return }
        selectedIDs = []
        isSelecting = false
        reviewSession = ReviewSession(docs: docs, isBatchImport: true)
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
                            .foregroundStyle(AppTheme.warning)
                    }
                }
                Section("这次看病的基本信息（已自动带出）") {
                    HStack(spacing: 8) {
                        Text("就诊日期")
                        Spacer(minLength: 8)
                        if hasDate {
                            DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                                .labelsHidden()
                                .accessibilityIdentifier("encounter_date_picker")
                        } else {
                            Text("日期未知")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        Button(hasDate ? "设为未知" : "选日期") {
                            hasDate.toggle()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityIdentifier("encounter_date_unknown_toggle")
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
                            .pickerStyle(.navigationLink)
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
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("记为一次看病")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isAutoPresented ? "稍后" : "取消", action: onCancel)
                }
                KeyboardBarToolbar.dismissItem()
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

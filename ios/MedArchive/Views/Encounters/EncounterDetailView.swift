import SwiftData
import SwiftUI

struct EncounterDetailView: View {
    @Bindable var encounter: Encounter
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @Query private var observations: [ObservationRecord]
    @Query private var expenses: [ExpenseRecord]
    @Query private var medications: [MedicationRecord]
    @Query private var allIndicators: [IndicatorDefinition]
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var showAddFilesMenu = false
    @State private var pendingQuickAttachEntry: QuickAttachEntry?
    @State private var showAddObs = false
    @State private var showAddExp = false
    @State private var editingMed: MedicationRecord?
    @State private var editingExp: ExpenseRecord?
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var docToEdit: MedicalDocument?
    @State private var reviewUnreviewedSession: ReviewSession?
    @State private var isSelectingShareDocs = false
    @State private var shareSelectedIDs = Set<UUID>()
    @State private var multiShareRequest: MultiShareRequest?
    @State private var renameDoc: MedicalDocument?
    @State private var kindBatchFilter: KindBatchFilter?
    @State private var highlightedDocIDs = Set<UUID>()
    @State private var highlightTask: Task<Void, Never>?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrollProxy: ScrollViewProxy?
    /// 页面停留期间冻结单据展示顺序：点类型标签改类型后徽标与顶部计数即时更新，但当前行不跳位，退出重进再按新分类归位
    @State private var frozenOrderedDocIDs: [UUID] = []
    @State private var collapsedDocCategories: Set<String> = []

    private struct KindBatchFilter: Identifiable {
        let kind: DocumentKind?
        var id: String { kind?.rawValue ?? "unclassified" }
    }

    private func syncFrozenDocOrder(with liveDocs: [MedicalDocument]) {
        let liveByID = Dictionary(liveDocs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let liveIDs = Set(liveByID.keys)
        var order = frozenOrderedDocIDs.filter { liveIDs.contains($0) }
        let known = Set(order)
        let newlyAdded = ArchiveSummary.documentGroups(liveDocs).sortedDocuments
            .map(\.id)
            .filter { !known.contains($0) }
        order.append(contentsOf: newlyAdded)
        if order != frozenOrderedDocIDs { frozenOrderedDocIDs = order }
    }

    /// 保持当前屏幕内行位置稳定，同时类别计数与分组归属按最新类型实时计算
    private func stableDocumentGroups(for docs: [MedicalDocument]) -> ArchiveSummary.DocumentGroups {
        let live = ArchiveSummary.documentGroups(docs)
        let rank = Dictionary(uniqueKeysWithValues: frozenOrderedDocIDs.enumerated().map { ($0.element, $0.offset) })
        let byCategory = Dictionary(grouping: docs) { $0.kind?.category ?? .other }
        let orderedCategories = byCategory.keys.sorted { ca, cb in
            let ra = (byCategory[ca] ?? []).compactMap { rank[$0.id] }.min() ?? Int.max
            let rb = (byCategory[cb] ?? []).compactMap { rank[$0.id] }.min() ?? Int.max
            if ra != rb { return ra < rb }
            return ca.sortOrder < cb.sortOrder
        }
        let orderedDocs = orderedCategories.flatMap { cat in
            (byCategory[cat] ?? []).sorted {
                let la = rank[$0.id] ?? Int.max
                let lb = rank[$1.id] ?? Int.max
                return la != lb ? la < lb : $0.createdAt < $1.createdAt
            }
        }
        return ArchiveSummary.DocumentGroups(
            sortedDocuments: frozenOrderedDocIDs.isEmpty ? live.sortedDocuments : orderedDocs,
            kindCounts: live.kindCounts,
            categories: frozenOrderedDocIDs.isEmpty ? live.categories : orderedCategories
        )
    }

    init(encounter: Encounter) {
        self.encounter = encounter
        let eid = encounter.id
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _expenses = Query(filter: #Predicate<ExpenseRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _medications = Query(filter: #Predicate<MedicationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
    }

    private var encObs: [ObservationRecord] { observations }
    private var encExpenses: [ExpenseRecord] { expenses }
    private var encMeds: [MedicationRecord] { medications }

    static func abnormalFlag(for obs: ObservationRecord) -> String? {
        ObservationAbnormality.flag(
            valueNumeric: obs.valueNumeric, valueText: obs.valueText,
            referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
        )
    }

    private var navigationTitleText: String {
        if let hospital = encounter.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return hospital
        }
        if let department = encounter.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return department
        }
        return encounter.kind.label
    }

    private var targetLabelText: String {
        EncounterFormatting.targetLabel(
            memberName: encounter.member?.displayName ?? "家人",
            encounter: encounter
        )
    }

    var body: some View {
        let base = ScrollViewReader { proxy in
            List {
                summarySection()
                    .id("encounter_summary_section_top")
                documentsSection()
                observationsSection()
                medicationsSection()
                expensesSection()
                deleteSection
            }
            .appListBackground()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelectingShareDocs { shareSelectionBottomBar }
            }
            .onAppear { scrollProxy = proxy }
        }
        let s1 = base
            .navigationTitle(navigationTitleText)
            .navigationBarHidden(false)
            .navigationBarTitleDisplayMode(.inline)
        let s2 = s1
            .sheet(isPresented: $showAddFilesMenu, onDismiss: {
                guard let entry = pendingQuickAttachEntry else { return }
                pendingQuickAttachEntry = nil
                launchQuickAttach(entry)
            }) {
                EncounterAddFilesMenuSheet(
                    targetLabel: targetLabelText,
                    onPick: { entry in
                        pendingQuickAttachEntry = entry
                        showAddFilesMenu = false
                    },
                    onCancel: {
                        pendingQuickAttachEntry = nil
                        showAddFilesMenu = false
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showEdit) {
                if let m = encounter.member {
                    EncounterEditSheet(member: m, existing: encounter) { showEdit = false }
                }
            }
            .sheet(isPresented: $showAddObs) {
                if let m = encounter.member {
                    ObservationEntrySheet(member: m, indicators: allIndicators.filter(\.isActive), encounter: encounter) { ind, summary in
                        state.toastMessage = summary.isEmpty ? "已记录「\(ind.canonicalName)」" : "已记录「\(ind.canonicalName) \(summary)」"
                        showAddObs = false
                    }
                }
            }
            .sheet(isPresented: $showAddExp) {
                NewExpenseSheet(encounters: [encounter]) { showAddExp = false }
            }
            .sheet(item: $editingMed) { med in
                if let m = encounter.member {
                    MedicationEditSheet(member: m, encounter: encounter, existing: med) { editingMed = nil }
                }
            }
            .sheet(item: $editingExp) { exp in
                ExpenseEditSheet(exp: exp) { editingExp = nil }
            }
            .sheet(item: $viewerRequest, onDismiss: {
                if let target = pendingViewerEditDoc {
                    pendingViewerEditDoc = nil
                    docToEdit = target
                }
            }) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                    pendingViewerEditDoc = target
                }
            }
            .sheet(item: $docToEdit) { doc in
                DocumentReviewSheet(doc: doc)
            }
            .sheet(item: $reviewUnreviewedSession) { session in
                DocumentReviewSheet(session: session)
            }
            .sheet(item: $multiShareRequest) { req in
                ShareDocumentsConfirmSheet(
                    request: req,
                    memberName: encounter.member?.displayName ?? "家人",
                    onShareCompleted: {
                        shareSelectedIDs = []
                        isSelectingShareDocs = false
                    }
                )
            }
            .sheet(item: $kindBatchFilter) { filter in
                let matched = encounter.documents
                    .filter { $0.kind == filter.kind }
                    .sorted { $0.createdAt > $1.createdAt }
                DocumentKindBatchSheet(
                    title: filter.kind?.label ?? "未分类单据",
                    docs: matched,
                    tintFor: { documentTint(for: $0) },
                    encounterKind: encounter.kind,
                    onClose: { kindBatchFilter = nil }
                )
            }
            .onAppear {
                state.activeEncounterDetailID = encounter.id
                syncFrozenDocOrder(with: encounter.documents)
                consumeExternalAddFilesMenuRequest()
                handleHighlightIfNeeded(state.documentHighlightRequest)
            }
            .onDisappear {
                if state.activeEncounterDetailID == encounter.id {
                    state.activeEncounterDetailID = nil
                }
                highlightTask?.cancel()
            }
            .onChange(of: encounter.member?.id) { _, _ in
                isSelectingShareDocs = false
                shareSelectedIDs = []
                multiShareRequest = nil
            }
            .onChange(of: encounter.documents.map(\.id)) { _, _ in
                syncFrozenDocOrder(with: encounter.documents)
            }
            .onChange(of: state.encounterAddFilesMenuRequest) { _, _ in
                consumeExternalAddFilesMenuRequest()
            }
            .onChange(of: state.documentHighlightRequest?.id) { _, _ in
                handleHighlightIfNeeded(state.documentHighlightRequest)
            }
        let s3 = s2
            .sheet(item: $renameDoc) { doc in
                DocumentRenameSheet(doc: doc) { renameDoc = nil }
            }
            .alert("删除这次就诊？", isPresented: $showDeleteConfirm) {
                Button("删除就诊", role: .destructive) {
                    guard Persistence.update(context, { try ArchiveRepository(context: context).deleteEncounterDetachingRecords(encounter) }) else { return }
                    AttachmentActions.registerNonReceiptChange(state: state)
                    state.toastMessage = "就诊记录已删除，单据已回到待整理，关联指标与费用已保留"
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(deleteEncounterMessage)
            }
        return s3
    }

    private var isExamGroup: Bool {
        encounter.kind == .exam || encounter.kind == .checkup
    }

    private var trimmedExamItemsText: String {
        encounter.examItemsText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var trimmedDiagnosisText: String {
        encounter.diagnosisText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var promotesExamItemsToTitle: Bool {
        encounter.examPairs.isEmpty && !trimmedExamItemsText.isEmpty
    }

    private var promotesDiagnosisToTitle: Bool {
        encounter.examPairs.isEmpty && trimmedExamItemsText.isEmpty && !trimmedDiagnosisText.isEmpty
    }

    private var summaryTitleCaption: String? {
        promotesDiagnosisToTitle ? (isExamGroup ? "检查结果" : "诊断") : nil
    }

    private var fallbackSummaryTitleText: String {
        if !encounter.examPairs.isEmpty, !trimmedExamItemsText.isEmpty {
            return trimmedExamItemsText
        }
        return navigationTitleText
    }

    @ViewBuilder
    private func summarySection() -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if let summaryTitleCaption {
                    Text(summaryTitleCaption)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        summaryTitleText
                        HStack(spacing: 8) {
                            summaryKindCapsule
                            Spacer(minLength: 8)
                            summaryEditButton
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        summaryTitleText
                        summaryKindCapsule
                        summaryEditButton
                    }
                }
                summaryMetaRow
            }
            .padding(.vertical, 2)
            .listRowSeparator(.hidden)
            summaryActionButtons
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
            if !encounter.examPairs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(encounter.examPairs, id: \.id) { pair in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(pair.item.isEmpty ? "检查项" : pair.item)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.ink)
                            Spacer(minLength: 8)
                            if !pair.result.isEmpty {
                                Text(pair.result)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.ink)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("encounter_exam_pair_\(pair.id.uuidString)")
                    }
                }
            } else if !promotesDiagnosisToTitle, !trimmedDiagnosisText.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isExamGroup ? "检查结果" : "诊断")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                    Text(encounter.diagnosisText?.medicalDiagnosisDisplay ?? trimmedDiagnosisText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                }
            }
            if let sum = encounter.summaryText, !sum.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isExamGroup ? "摘要" : "就诊摘要")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                    Text(sum)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.ink)
                }
            }
            if let coll = encounter.collection, !coll.isDeleted {
                NavigationLink(destination: CollectionDetailView(collection: coll)) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.primary)
                        Text("所属事项：\(coll.name)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("encounter_collection_link")
            }
            if encounter.kind == .checkup {
                NavigationLink {
                    CheckupComparisonView(member: encounter.member, initialCurrentID: encounter.id)
                } label: {
                    Label("与既往体检对比", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.ink)
                }
                .accessibilityIdentifier("encounter_checkup_compare_link")
            }
        }
    }

    @ViewBuilder
    private var summaryTitleText: some View {
        if promotesExamItemsToTitle {
            Text("检查项目：\(trimmedExamItemsText)")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("encounter_exam_items_text")
        } else if promotesDiagnosisToTitle {
            Text(encounter.diagnosisText?.medicalDiagnosisDisplay ?? trimmedDiagnosisText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(fallbackSummaryTitleText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summaryKindCapsule: some View {
        Text(encounter.kind.label)
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.primary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppTheme.primarySoft, in: Capsule())
            .fixedSize()
    }

    private var summaryEditButton: some View {
        Button {
            showEdit = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                Text("编辑")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(AppTheme.primarySoft, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("编辑信息")
        .accessibilityIdentifier("encounter_edit_info_button")
    }

    private var summaryMetaRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "calendar")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
                .accessibilityHidden(true)
            Text(summaryMetaLineText)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encounter_summary_date_owner")
    }

    private var summaryMetaLineText: String {
        let dateText = encounter.encounterDate?.medicalDateString ?? "就诊日期待补"
        let trimmedHospital = encounter.hospital?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parts: [String] = [dateText]
        if let dept = encounter.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
           dept != trimmedHospital,
           dept != navigationTitleText {
            parts.append(dept)
        }
        parts.append("档案：\(encounter.member?.displayName ?? "家人")")
        return parts.joined(separator: " · ")
    }

    private var summaryActionButtons: some View {
        HStack(spacing: 8) {
            addFilesDirectButton
            expenseSummaryButton
        }
    }

    private var addFilesDirectButton: some View {
        summaryTileButton(title: "加文件", icon: "doc.badge.plus", identifier: "encounter_add_files_button", prominent: true) {
            openAddFilesMenu()
        }
    }

    private var expenseSummaryButton: some View {
        summaryTileButton(title: "记费用", icon: "yensign.circle", identifier: "encounter_add_expense_button", prominent: false) {
            guard state.guardWritableArchive() else { return }
            showAddExp = true
        }
    }

    private func summaryTileButton(title: String, icon: String, identifier: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(prominent ? AppTheme.onPrimary : AppTheme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(prominent ? AppTheme.primary : AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private var deleteEncounterMessage: String {
        let docCount = encounter.documents.count
        let obsCount = encObs.count
        let expCount = encExpenses.count
        let medCount = encMeds.count
        var s = "关联的 \(docCount) 份单据会回到待整理，原件不会删除"
        if obsCount + expCount + medCount > 0 {
            s += "；本次就诊下的 \(obsCount) 条指标、\(expCount) 笔费用、\(medCount) 种用药也会保留（改为未关联就诊，可在指标/费用页重新关联）。"
        } else {
            s += "。"
        }
        return s
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Text("删除这次就诊")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.abnormal)
                    .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("encounter_delete_button")
        }
    }

    @ViewBuilder
    private func documentsSection() -> some View {
        let docGroups = stableDocumentGroups(for: encounter.documents)
        let sortedDocs = docGroups.sortedDocuments
        let repo = ArchiveRepository(context: context)
        let unreviewedDocs = sortedDocs.filter { !repo.isReviewComplete($0) }
        Section {
            if sortedDocs.isEmpty {
                Text("暂无文件")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("encounter_empty_docs_hint")
            } else {
                if sortedDocs.count > 1 {
                    documentTypeSummaryRow(groups: docGroups)
                }

                if docGroups.shouldGroupByCategory {
                    if !isSelectingShareDocs {
                        HStack {
                            Spacer()
                            Button {
                                toggleAllDocCategories(in: docGroups)
                            } label: {
                                Text(allDocCategoriesCollapsed(in: docGroups) ? "全部展开" : "全部收起")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.primarySoft, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(allDocCategoriesCollapsed(in: docGroups) ? "全部展开分类" : "全部收起分类")
                            .accessibilityIdentifier("encounter_doc_groups_toggle_all")
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }

                    ForEach(docGroups.categories) { category in
                        let groupDocs = docGroups.documents(in: category)
                        let isCollapsed = collapsedDocCategories.contains(category.rawValue)
                        categoryGroupHeader(category: category, count: groupDocs.count, isCollapsed: isCollapsed)
                        if !isCollapsed {
                            ForEach(groupDocs, id: \.id) { doc in
                                encounterDocumentRow(doc, in: sortedDocs)
                            }
                        }
                    }
                } else {
                    ForEach(sortedDocs, id: \.id) { doc in
                        encounterDocumentRow(doc, in: sortedDocs)
                    }
                }
            }
        } header: {
            Group {
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(sortedDocs.isEmpty ? "本次就诊的文件" : "本次就诊的文件（\(sortedDocs.count)）")
                            .textCase(nil)
                            .lineLimit(2)
                        HStack {
                            if isSelectingShareDocs {
                                Button("取消") {
                                    isSelectingShareDocs = false
                                    shareSelectedIDs = []
                                }
                                .font(.caption.weight(.medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.primary)
                                .accessibilityIdentifier("encounter_share_select_cancel")
                            } else if !unreviewedDocs.isEmpty {
                                Button {
                                    reviewUnreviewedSession = ReviewSession(docs: unreviewedDocs, isBatchImport: true)
                                } label: {
                                    Text("核对剩余 \(unreviewedDocs.count) 份")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.primary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(AppTheme.primarySoft, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("encounter_review_unreviewed")
                            }
                            Spacer()
                        }
                    }
                } else {
                    HStack {
                        Text(sortedDocs.isEmpty ? "本次就诊的文件" : "本次就诊的文件（\(sortedDocs.count)）")
                            .textCase(nil)
                        Spacer(minLength: 8)
                        if isSelectingShareDocs {
                            Button("取消") {
                                isSelectingShareDocs = false
                                shareSelectedIDs = []
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityIdentifier("encounter_share_select_cancel")
                        } else if !unreviewedDocs.isEmpty {
                            Button {
                                reviewUnreviewedSession = ReviewSession(docs: unreviewedDocs, isBatchImport: true)
                            } label: {
                                Text("核对剩余 \(unreviewedDocs.count) 份")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.primarySoft, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("encounter_review_unreviewed")
                        }
                    }
                }
            }
            .textCase(nil)
        }
    }

    @ViewBuilder
    private func observationsSection() -> some View {
        Section {
            if encObs.isEmpty {
                Text("暂无已确认指标")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("encounter_empty_obs_hint")
            } else {
                ForEach(encObs, id: \.id) { obs in
                    let flag = Self.abnormalFlag(for: obs)
                    NavigationLink {
                        IndicatorsView(member: encounter.member, initialIndicatorID: obs.indicator?.id)
                            .navigationTitle(obs.indicator?.canonicalName ?? "指标趋势")
                            .navigationBarHidden(false)
                    } label: {
                        HStack(spacing: 8) {
                            Text(obs.indicator?.canonicalName ?? "指标")
                                .font(.subheadline)
                                .foregroundStyle(flag == nil ? AppTheme.ink : AppTheme.abnormal)
                            Spacer()
                            Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")\(flag.map { " \($0)" } ?? "")")
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(flag == nil ? AppTheme.ink : AppTheme.abnormal)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(encObs.isEmpty ? "检验指标" : "检验指标(\(encObs.count))")
                Spacer()
                Button {
                    guard state.guardWritableArchive() else { return }
                    showAddObs = true
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                        Text("记指标").font(.caption.weight(.medium))
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primary)
                .accessibilityIdentifier("encounter_add_indicator_button")
            }
            .textCase(nil)
        }
    }

    @ViewBuilder
    private func medicationsSection() -> some View {
        if !encMeds.isEmpty {
            Section("用药记录(\(encMeds.count))") {
                ForEach(encMeds, id: \.id) { med in
                    Button { editingMed = med } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Image(systemName: "pills.fill").foregroundStyle(AppTheme.primary).font(.caption)
                                    Text(med.drugName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                    if !med.isActive {
                                        Text("已停药")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                }
                                let detail = [med.dosage, med.frequency, med.durationText]
                                    .compactMap { s -> String? in
                                        guard let s, !s.isEmpty else { return nil }
                                        return s
                                    }.joined(separator: " · ")
                                if !detail.isEmpty {
                                    Text(detail).font(.caption).foregroundStyle(AppTheme.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("encounter_medication_row_\(med.id.uuidString)")
                }
            }
        }
    }

    @ViewBuilder
    private func expensesSection() -> some View {
        if !encExpenses.isEmpty {
            Section("费用汇总（\(encExpenses.count) 笔）") {
                let totals = ArchiveSummary.expenseTotals(encExpenses)
                let columns = [GridItem](
                    repeating: GridItem(.flexible(), alignment: .leading),
                    count: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 1 : 3
                )
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("总费用").font(.caption).foregroundStyle(AppTheme.secondary)
                        Text(MoneyParser.formatYuan(totals.total)).font(.headline).foregroundStyle(AppTheme.primary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("个人自付").font(.caption).foregroundStyle(AppTheme.secondary)
                        Text(MoneyParser.formatYuan(totals.selfPay)).font(.headline).foregroundStyle(AppTheme.ink)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("医保支付").font(.caption).foregroundStyle(AppTheme.secondary)
                        Text(MoneyParser.formatYuan(totals.insurancePaid)).font(.headline).foregroundStyle(AppTheme.info)
                    }
                }
                ForEach(encExpenses, id: \.id) { exp in
                    Button { editingExp = exp } label: {
                        HStack(spacing: 8) {
                            Text(exp.expenseDate?.medicalDateString ?? "未定日期")
                                .font(.subheadline).foregroundStyle(AppTheme.secondary)
                            Spacer(minLength: 8)
                            Text(MoneyParser.formatYuan(exp.totalCents))
                                .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func consumeExternalAddFilesMenuRequest() {
        guard state.encounterAddFilesMenuRequest == encounter.id else { return }
        state.encounterAddFilesMenuRequest = nil
        openAddFilesMenu()
    }

    private func openAddFilesMenu() {
        guard state.guardWritableArchive() else { return }
        guard let member = encounter.member else {
            state.toastMessage = "该就诊缺少归属成员，请编辑就诊后再添加文件"
            return
        }
        guard !ArchiveRepository.isDemoMember(member) else {
            state.toastMessage = "演示档案仅用于体验，请先建自己的档案再添加真实文件"
            return
        }
        showAddFilesMenu = true
    }

    private func launchQuickAttach(_ entry: QuickAttachEntry) {
        guard let member = encounter.member, !ArchiveRepository.isDemoMember(member) else { return }
        if state.selectedMemberID != member.id {
            state.selectedMemberID = member.id
        }
        state.quickAttachRequest = QuickAttachRequest(memberID: member.id, encounterID: encounter.id, entry: entry)
    }

    private func handleHighlightIfNeeded(_ request: DocumentHighlightRequest?) {
        guard let request, request.encounterID == encounter.id else { return }
        state.documentHighlightRequest = nil
        let liveIDs = Set(encounter.documents.map(\.id))
        let validIDs = request.documentIDs.filter { liveIDs.contains($0) }
        guard let firstID = validIDs.first else { return }
        highlightTask?.cancel()
        highlightedDocIDs = Set(validIDs)
        let firstIndex = frozenOrderedDocIDs.firstIndex(of: firstID) ?? 0
        highlightTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            if firstIndex <= 5 {
                scrollProxy?.scrollTo("encounter_summary_section_top", anchor: .top)
            } else {
                scrollProxy?.scrollTo(firstID, anchor: .center)
            }
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                highlightedDocIDs.removeAll()
            }
        }
    }

    /// 深浅色自适应的单据分类配色，保证深色模式卡片上依然清晰可读
    private func allDocCategoriesCollapsed(in groups: ArchiveSummary.DocumentGroups) -> Bool {
        !groups.categories.isEmpty && groups.categories.allSatisfy { collapsedDocCategories.contains($0.rawValue) }
    }

    private func toggleDocCategory(_ category: DocumentCategory) {
        if collapsedDocCategories.contains(category.rawValue) {
            collapsedDocCategories.remove(category.rawValue)
        } else {
            collapsedDocCategories.insert(category.rawValue)
        }
    }

    private func toggleAllDocCategories(in groups: ArchiveSummary.DocumentGroups) {
        if allDocCategoriesCollapsed(in: groups) {
            collapsedDocCategories.removeAll()
        } else {
            collapsedDocCategories = Set(groups.categories.map(\.rawValue))
        }
    }

    private func categoryGroupHeader(category: DocumentCategory, count: Int, isCollapsed: Bool) -> some View {
        Button {
            toggleDocCategory(category)
        } label: {
            HStack(spacing: 8) {
                Text(category.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                Text("\(count) 份")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                Spacer(minLength: 8)
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowSeparator(isCollapsed ? .automatic : .hidden)
        .listRowBackground(AppTheme.primarySoft)
        .accessibilityLabel("\(category.label)，\(count) 份")
        .accessibilityValue(isCollapsed ? "已收起" : "已展开")
        .accessibilityHint("轻点\(isCollapsed ? "展开" : "收起")此分类")
        .accessibilityIdentifier("encounter_doc_group_header_\(category.rawValue)")
    }

    private func documentTint(for kind: DocumentKind?) -> Color {
        func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
            Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        }
        switch kind?.category ?? .other {
        case .labAndExam:
            return adaptive(UIColor(red: 0.10, green: 0.38, blue: 0.76, alpha: 1),
                            UIColor(red: 0.48, green: 0.75, blue: 1.00, alpha: 1))
        case .recordAndPrescription:
            return AppTheme.primary
        case .billing:
            return adaptive(UIColor(red: 0.74, green: 0.42, blue: 0.04, alpha: 1),
                            UIColor(red: 1.00, green: 0.74, blue: 0.38, alpha: 1))
        case .other:
            return AppTheme.secondary
        }
    }

    /// 单据类型一览：顶部一排小标签直观展示类型分布，点按（尤其「未分类」）可直接弹出快速分类面板
    private func documentTypeSummaryRow(groups: ArchiveSummary.DocumentGroups) -> some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(groups.kindCounts, id: \.kind?.rawValue) { entry in
                        let kind = entry.kind
                        Button {
                            kindBatchFilter = KindBatchFilter(kind: kind)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: kind?.iconName ?? "doc.badge.plus")
                                    .font(.caption2)
                                Text("\(kind?.label ?? "未分类") \(entry.count)")
                                    .font(.caption2.weight(.medium))
                                if kind == nil {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8, weight: .semibold))
                                }
                            }
                            .foregroundStyle(kind == nil ? AppTheme.warning : AppTheme.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AppTheme.surface, in: Capsule())
                            .overlay(
                                Capsule().stroke(kind == nil ? AppTheme.warning.opacity(0.45) : AppTheme.line, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(kind?.label ?? "未分类") \(entry.count) 份，点按管理类型")
                        .accessibilityIdentifier("encounter_doc_kind_chip_\(kind?.rawValue ?? "unclassified")")
                    }
                }
                .padding(.vertical, 2)
            }
            if !isSelectingShareDocs {
                Button {
                    isSelectingShareDocs = true
                    shareSelectedIDs = []
                    collapsedDocCategories.removeAll()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption2)
                        Text("选择分享")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AppTheme.primarySoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("encounter_share_select_toggle")
            }
        }
        .padding(.vertical, 2)
        .listRowSeparator(.hidden)
    }

    private var shareSelectionBottomBar: some View {
        let orderedDocs = stableDocumentGroups(for: encounter.documents).sortedDocuments
        let allSelected = !orderedDocs.isEmpty && orderedDocs.allSatisfy { shareSelectedIDs.contains($0.id) }
        return VStack(spacing: 0) {
            Divider().opacity(0.5)
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                shareBottomBarAccessibilityContent(orderedDocs: orderedDocs, allSelected: allSelected)
            } else {
                shareBottomBarRegularContent(orderedDocs: orderedDocs, allSelected: allSelected)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func shareBottomBarAccessibilityContent(orderedDocs: [MedicalDocument], allSelected: Bool) -> some View {
        let selectedCount = shareSelectedIDs.intersection(Set(orderedDocs.map(\.id))).count
        return VStack(spacing: 8) {
            HStack {
                Button(allSelected ? "取消全选" : "全选") {
                    shareSelectedIDs = allSelected ? [] : Set(orderedDocs.map(\.id))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primary)
                .buttonStyle(.plain)
                .accessibilityIdentifier("encounter_share_select_all")

                Spacer(minLength: 12)

                Text("已选 \(selectedCount) 份")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("encounter_share_selected_count")
            }

            Button {
                guard selectedCount > 0 else { return }
                multiShareRequest = MultiShareRequest(docs: orderedDocs.filter { shareSelectedIDs.contains($0.id) })
            } label: {
                Text("分享原件（\(selectedCount)）")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(selectedCount == 0 ? AppTheme.secondary : AppTheme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 12)
                    .background(selectedCount == 0 ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(selectedCount == 0)
            .accessibilityIdentifier("encounter_share_confirm")
        }
    }

    private func shareBottomBarRegularContent(orderedDocs: [MedicalDocument], allSelected: Bool) -> some View {
        let selectedDocs = orderedDocs.filter { shareSelectedIDs.contains($0.id) }
        return HStack(spacing: 12) {
            Button(allSelected ? "取消全选" : "全选") {
                shareSelectedIDs = allSelected ? [] : Set(orderedDocs.map(\.id))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppTheme.primary)
            .buttonStyle(.plain)
            .accessibilityIdentifier("encounter_share_select_all")

            Text("已选 \(selectedDocs.count) 份")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
                .accessibilityIdentifier("encounter_share_selected_count")

            Spacer(minLength: 4)

            Button {
                guard !selectedDocs.isEmpty else { return }
                multiShareRequest = MultiShareRequest(docs: selectedDocs)
            } label: {
                Text("分享原件（\(selectedDocs.count)）")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(selectedDocs.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(selectedDocs.isEmpty ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedDocs.isEmpty)
            .accessibilityIdentifier("encounter_share_confirm")
        }
    }

    @ViewBuilder
    private func encounterDocumentRow(_ doc: MedicalDocument, in sortedDocs: [MedicalDocument]) -> some View {
        if isSelectingShareDocs {
            let selected = shareSelectedIDs.contains(doc.id)
            Button {
                if shareSelectedIDs.contains(doc.id) { shareSelectedIDs.remove(doc.id) } else { shareSelectedIDs.insert(doc.id) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                    DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                        .frame(width: 40, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(DocumentDisplayNaming.title(for: doc))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                            .lineLimit(1)
                        Text(subtitleLine(for: doc))
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("encounter_share_row_\(doc.id.uuidString)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .listRowBackground(selected ? AppTheme.primarySoft : AppTheme.surface)
        } else {
            normalEncounterDocumentRow(doc, in: sortedDocs)
        }
    }

    private func normalEncounterDocumentRow(_ doc: MedicalDocument, in sortedDocs: [MedicalDocument]) -> some View {
        let highlighted = highlightedDocIDs.contains(doc.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    if let idx = sortedDocs.firstIndex(where: { $0.id == doc.id }) {
                        viewerRequest = DocumentViewerRequest(docs: sortedDocs, initialIndex: idx)
                    }
                } label: {
                    HStack(spacing: 12) {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 44, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(DocumentDisplayNaming.title(for: doc))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                            Text(subtitleLine(for: doc))
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(DocumentDisplayNaming.title(for: doc))，\(subtitleLine(for: doc))")
                .accessibilityIdentifier("encounter_doc_row_\(doc.id.uuidString)")

                Button { renameDoc = doc } label: {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .frame(width: 32, height: 32)
                        .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重命名单据")
                .accessibilityHint("对照原图修改单据显示名称")
                .accessibilityIdentifier("doc_rename_\(doc.id.uuidString)")

                Button {
                    if let idx = sortedDocs.firstIndex(where: { $0.id == doc.id }) {
                        viewerRequest = DocumentViewerRequest(docs: sortedDocs, initialIndex: idx)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.gray)
                        .frame(width: 22, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看原件：\(DocumentDisplayNaming.title(for: doc))")
                .accessibilityIdentifier("encounter_open_doc_\(doc.id.uuidString)")
            }

            HStack(spacing: 6) {
                DocumentKindPickerBadge(doc: doc, tint: documentTint(for: doc.kind))
                if !ArchiveRepository(context: context).isReviewComplete(doc) {
                    Text(doc.isReady ? "待核对" : (doc.recognitionError != nil ? "待补录" : "识别中"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.warning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                        .accessibilityIdentifier("encounter_doc_pending_\(doc.id.uuidString)")
                }
                Spacer(minLength: 8)
            }
            .padding(.leading, 56)
        }
        .padding(.vertical, 3)
        .listRowBackground(highlighted ? AppTheme.primarySoft : AppTheme.surface)
        .swipeActions(edge: .trailing) {
            Button("重命名") { renameDoc = doc }
                .tint(AppTheme.primary)
            Button("从这次看病移出") {
                guard Persistence.update(context, { try ArchiveRepository(context: context).detachDocumentFromEncounter(doc) }) else { return }
                AttachmentActions.registerNonReceiptChange(state: state)
                state.toastMessage = "已移出本次就诊，原件保留在待整理"
            }
            .tint(AppTheme.warning)
        }
    }

    private func subtitleLine(for doc: MedicalDocument) -> String {
        doc.documentDate?.medicalDateString ?? "日期待补"
    }
}

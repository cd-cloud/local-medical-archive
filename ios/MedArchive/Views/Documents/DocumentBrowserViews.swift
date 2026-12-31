import SwiftData
import SwiftUI

struct DocumentViewerRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    let initialIndex: Int
}

/// 统一的文件行：标题优先，其次医院·报告日期与必要状态/命中线索，帮用户区分同院同日的多份相似报告
struct DocumentRowCard: View {
    let doc: MedicalDocument
    var snippet: String? = nil
    var dateNote: String? = nil
    var showReviewState: Bool = true
    var reasonNote: String? = nil
    var showsChevron: Bool = true
    var filenameNote: String? = nil

    private var statusText: String? {
        guard showReviewState else { return nil }
        if !doc.isReady && doc.recognitionError == nil { return "后台识别中" }
        if doc.recognitionError != nil { return "待补录" }
        let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
        let reviewed = snapshot.items.isEmpty ? doc.isReady : snapshot.items.indices.allSatisfy {
            snapshot.confirmedIndices.contains($0) || snapshot.rejectedIndices.contains($0)
        }
        return reviewed ? nil : "待核对"
    }

    var body: some View {
        HStack(spacing: 12) {
            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                .frame(width: 42, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(AppTheme.line.opacity(0.5)))

            VStack(alignment: .leading, spacing: 4) {
                Text(DocumentDisplayNaming.title(for: doc))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(2)

                Text(metaLine)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)

                if let filenameNote, !filenameNote.isEmpty {
                    Text(filenameNote)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }

                if doc.kind != nil || statusText != nil {
                    HStack(spacing: 8) {
                        if let kind = doc.kind {
                            Text(kind.label)
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondary)
                                .lineLimit(1)
                        }
                        if let statusText {
                            Text(statusText)
                                .font(.caption2)
                                .foregroundStyle(statusText == "后台识别中" ? AppTheme.secondary : AppTheme.warning)
                                .lineLimit(1)
                        }
                    }
                }

                let notes = [reasonNote, dateNote].compactMap { $0 }.filter { !$0.isEmpty }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .lineLimit(2)
                }

                if let snippet, !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    private var metaLine: String {
        let hospital = (doc.hospital?.isEmpty == false ? doc.hospital : doc.encounter?.hospital) ?? "未填写医院"
        let datePart: String
        if let reportDate = doc.documentDate {
            datePart = "报告 \(reportDate.medicalDateString)"
        } else {
            let f = FormattersCache.date(key: "row_meta_mmdd") { f in
                f.timeZone = .current
                f.dateFormat = "MM-dd HH:mm"
            }
            datePart = "报告日期待补 · 存于 \(f.string(from: doc.createdAt))"
        }
        return "\(hospital) · \(datePart)"
    }
}

/// 成员文件浏览页：默认按保存时间浏览当前成员全部原件；`unfiledOnly` 时仅浏览未归入就诊的文件，点开即看，左滑删除带二次确认保护
struct MemberDocumentsView: View {
    let member: FamilyMember?
    var unfiledOnly: Bool = false
    @Query private var encounters: [Encounter]
    @Query private var allDocuments: [MedicalDocument]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var reviewDoc: MedicalDocument?
    @State private var docPendingDelete: MedicalDocument?
    @State private var isSelectingShare = false
    @State private var shareSelectedIDs = Set<UUID>()
    @State private var multiShareRequest: MultiShareRequest?

    init(member: FamilyMember?, unfiledOnly: Bool = false) {
        self.member = member
        self.unfiledOnly = unfiledOnly
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
    }

    private var documents: [MedicalDocument] {
        let base = ArchiveSummary.memberDocuments(
            allDocuments, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id))
        )
        .sorted { $0.createdAt > $1.createdAt }
        guard unfiledOnly else { return base }
        return base.filter { $0.encounter == nil }
    }

    private var liveShareIDs: Set<UUID> {
        shareSelectedIDs.intersection(Set(documents.map(\.id)))
    }

    var body: some View {
        List {
            if documents.isEmpty {
                if unfiledOnly {
                    ContentUnavailableView("没有未归类的文件", systemImage: "tray")
                        .listRowBackground(Color.clear)
                } else {
                    ContentUnavailableView(
                        "还没有保存的文件",
                        systemImage: "tray",
                        description: Text("点底部「+」拍照或从文件导入，保存后随时可在这里找到")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(Array(documents.enumerated()), id: \.element.id) { idx, doc in
                        if isSelectingShare {
                            let selected = liveShareIDs.contains(doc.id)
                            Button {
                                if shareSelectedIDs.contains(doc.id) { shareSelectedIDs.remove(doc.id) }
                                else { shareSelectedIDs.insert(doc.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                                    DocumentRowCard(doc: doc, showsChevron: false)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("member_docs_share_row_\(doc.id.uuidString)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        } else {
                            Button {
                                viewerRequest = DocumentViewerRequest(docs: documents, initialIndex: idx)
                            } label: {
                                DocumentRowCard(doc: doc)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    docPendingDelete = doc
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text("共 \(documents.count) 份 · 按保存时间排列")
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(unfiledOnly ? "未归类文件" : "\(member?.displayName ?? "")的全部文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !documents.isEmpty {
                    Button(isSelectingShare ? "取消" : "选择分享") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        isSelectingShare.toggle()
                        shareSelectedIDs = []
                    }
                    .accessibilityIdentifier("member_docs_share_select_toggle")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelectingShare, !documents.isEmpty {
                let selCount = liveShareIDs.count
                let allSelected = selCount == documents.count
                VStack(spacing: 0) {
                    Divider().opacity(0.5)
                    HStack(spacing: 10) {
                        Button(allSelected ? "取消全选" : "全选 \(documents.count) 份") {
                            shareSelectedIDs = allSelected ? [] : Set(documents.map(\.id))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("member_docs_share_select_all")

                        Text("已选 \(selCount) 份")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("member_docs_share_selected_count")

                        Spacer(minLength: 4)
                        Button {
                            let chosen = documents.filter { liveShareIDs.contains($0.id) }
                            guard !chosen.isEmpty else { return }
                            multiShareRequest = MultiShareRequest(docs: chosen)
                        } label: {
                            Text(selCount == 0 ? "分享原件" : "分享原件（\(selCount)）")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(selCount == 0 ? AppTheme.secondary : AppTheme.onPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(selCount == 0 ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(selCount == 0)
                        .accessibilityIdentifier("member_docs_share_confirm")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.bar)
                }
            }
        }
        .onChange(of: member?.id) { _, _ in
            isSelectingShare = false
            shareSelectedIDs = []
            multiShareRequest = nil
        }
        .sheet(item: $multiShareRequest) { req in
            ShareDocumentsConfirmSheet(
                request: req,
                memberName: member?.displayName ?? "家人",
                onShareCompleted: {
                    shareSelectedIDs = []
                    isSelectingShare = false
                }
            )
        }
        .sheet(item: $viewerRequest, onDismiss: {
            if let target = pendingViewerEditDoc {
                pendingViewerEditDoc = nil
                reviewDoc = target
            }
        }) { req in
            DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                pendingViewerEditDoc = target
            }
        }
        .sheet(item: $reviewDoc) { doc in
            DocumentReviewSheet(doc: doc)
        }
        .confirmationDialog(
            "确定删除「\(docPendingDelete?.title ?? "这份文件")」吗？",
            isPresented: Binding(get: { docPendingDelete != nil }, set: { if !$0 { docPendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除原件", role: .destructive) {
                guard let target = docPendingDelete, state.guardWritableArchive() else { return }
                docPendingDelete = nil
                if Persistence.update(context, { try ArchiveRepository(context: context).deleteDocumentKeepingConfirmed(target) }) {
                    AttachmentActions.registerNonReceiptChange(state: state)
                    state.toastMessage = "已删除该文件原件"
                }
            }
            Button("取消", role: .cancel) { docPendingDelete = nil }
        } message: {
            Text("原件将从本机永久删除（已导出的备份包不受影响）；已确认或手动补录的指标、费用、用药会保留，未确认的识别草稿一并清除。")
        }
    }
}
/// 保存即刻确认弹窗：纯成功只给「已保存到档案 + 可点缩略图 + 添加到就诊 + 完成」；
/// 多份可勾选（日期/医院冲突默认不勾），混合/失败结果逐项如实交代并保留重试与归属纠正。
struct SavedFilesConfirmationSheet: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    let memberName: String
    let memberID: UUID?
    let savedDocs: [MedicalDocument]
    let outcome: ImportOutcomeSummary
    let onDone: () -> Void
    let onPreviewDoc: (Int) -> Void
    let onAttachToEncounter: ([UUID]) -> Void
    var onGroupOrganize: (([UUID]) -> Void)? = nil
    let onReview: (([UUID]) -> Void)?
    let onOpenDuplicate: (DuplicateDocumentInfo) -> Void
    let onPrepareTransfer: (DuplicateDocumentInfo) -> DuplicateTransferImpact?
    let onConfirmTransfer: (DuplicateDocumentInfo) -> Void
    let onRetry: (ImportRetrySource) -> Void

    @State private var pendingTransfer: (dup: DuplicateDocumentInfo, impact: DuplicateTransferImpact)?
    @State private var selectedDocIDs: Set<UUID>
    @State private var detent: PresentationDetent
    @State private var userTouchedSelection = false
    @State private var inlinePreviewRequest: DocumentViewerRequest?
    @State private var titleDrafts: [UUID: String]
    @State private var dirtyTitleIDs: Set<UUID> = []
    @State private var didInitialAppear = false

    init(
        memberName: String, memberID: UUID?, savedDocs: [MedicalDocument], outcome: ImportOutcomeSummary,
        onDone: @escaping () -> Void,
        onPreviewDoc: @escaping (Int) -> Void,
        onAttachToEncounter: @escaping ([UUID]) -> Void,
        onGroupOrganize: (([UUID]) -> Void)? = nil,
        onReview: (([UUID]) -> Void)? = nil,
        onOpenDuplicate: @escaping (DuplicateDocumentInfo) -> Void,
        onPrepareTransfer: @escaping (DuplicateDocumentInfo) -> DuplicateTransferImpact?,
        onConfirmTransfer: @escaping (DuplicateDocumentInfo) -> Void,
        onRetry: @escaping (ImportRetrySource) -> Void
    ) {
        self.memberName = memberName
        self.memberID = memberID
        self.savedDocs = savedDocs
        self.outcome = outcome
        self.onDone = onDone
        self.onPreviewDoc = onPreviewDoc
        self.onAttachToEncounter = onAttachToEncounter
        self.onGroupOrganize = onGroupOrganize
        self.onReview = onReview
        self.onOpenDuplicate = onOpenDuplicate
        self.onPrepareTransfer = onPrepareTransfer
        self.onConfirmTransfer = onConfirmTransfer
        self.onRetry = onRetry
        let eligible = Self.eligibleUnfiledDocs(savedDocs: savedDocs, memberID: memberID)
        _selectedDocIDs = State(initialValue: Self.hasKnownConflict(eligible) ? [] : Set(eligible.map(\.id)))
        _titleDrafts = State(initialValue: Dictionary(uniqueKeysWithValues: savedDocs.map { ($0.id, DocumentDisplayNaming.title(for: $0)) }))
        // 冲突/多份/含失败或重复的复杂结果直接以 .large 展开，避免 medium 半屏小窗把勾选与问题卡挤进窄滚动缝；单份纯成功保持轻量 .medium
        _detent = State(initialValue: Self.hasKnownConflict(eligible) || !outcome.isPureSuccess || eligible.count > 1 ? .large : .medium)
    }

    static func eligibleUnfiledDocs(savedDocs: [MedicalDocument], memberID: UUID?) -> [MedicalDocument] {
        var seen = Set<UUID>()
        return savedDocs.filter { doc in
            guard !doc.isDeleted, doc.encounter == nil, seen.insert(doc.id).inserted else { return false }
            guard let memberID else { return doc.member != nil }
            return doc.member?.id == memberID
        }
    }

    static func hasKnownConflict(_ docs: [MedicalDocument]) -> Bool {
        // OCR 识别结果先写 candidates 主字段可能仍为空，必须主字段优先回退候选读取，否则真实冲突批被误判为无冲突全选
        let dates = Set(docs.compactMap { ReviewArchivePlanner.dateISO(for: $0) })
        let hospitals = Set(docs.compactMap { ReviewArchivePlanner.hospitalName(for: $0) })
        return dates.count > 1 || hospitals.count > 1
    }

    private static func rowDateText(_ doc: MedicalDocument) -> String {
        ReviewArchivePlanner.dateISO(for: doc) ?? "日期待补"
    }

    private static func rowHospitalText(_ doc: MedicalDocument) -> String {
        ReviewArchivePlanner.hospitalName(for: doc) ?? "医院未填"
    }

    private var eligibleDocs: [MedicalDocument] {
        Self.eligibleUnfiledDocs(savedDocs: savedDocs, memberID: memberID)
    }

    private var showsSelectionCard: Bool {
        !eligibleDocs.isEmpty
    }

    private var effectiveSelectedIDs: [UUID] {
        if eligibleDocs.count == 1 { return eligibleDocs.map(\.id) }
        let order = Dictionary(uniqueKeysWithValues: eligibleDocs.enumerated().map { ($0.element.id, $0.offset) })
        return selectedDocIDs.filter { order[$0] != nil }.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }
    }

    private var headerIcon: String {
        if outcome.needsAttention { return "exclamationmark.circle.fill" }
        if outcome.isPureSuccess { return "checkmark.circle.fill" }
        return "doc.on.doc.fill"
    }
    private var headerTint: Color {
        if outcome.needsAttention { return AppTheme.warning }
        return AppTheme.primary
    }
    private var headlineText: String {
        outcome.isPureSuccess ? "已保存到\(memberName)的档案" : outcome.headline(memberName: memberName)
    }
    private var subtitle: String {
        if outcome.isPureSuccess {
            if outcome.savedStitchedSourceCount > 1 {
                return "\(outcome.savedStitchedSourceCount) 张截图已自动拼接为长报告，原件已存好"
            }
            return savedDocs.count > 1 ? "\(savedDocs.count) 份原件已存好" : "原件已存好"
        }
        if outcome.needsAttention {
            return savedDocs.isEmpty ? "请核对下方需要处理的项目。" : "已存好的文件已在档案中；请先处理下方未保存或归属冲突的项目。"
        }
        return "相同内容的原件全库只存一份。"
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    var body: some View {
        Group {
            if let req = inlinePreviewRequest {
                DocumentViewerSheet(
                    docs: req.docs,
                    initialIndex: req.initialIndex,
                    showsEncounterBar: false,
                    closeOverride: { self.inlinePreviewRequest = nil }
                )
                .id(req.id)
            } else {
                NavigationStack {
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 14) {
                                headerBlock

                                if !outcome.failures.isEmpty {
                                    failuresCard
                                }

                                if !outcome.crossMemberDuplicates.isEmpty {
                                    crossMemberCard
                                }

                                if !outcome.sameMemberDuplicates.isEmpty {
                                    sameMemberCard
                                }

                                if showsSelectionCard {
                                    selectionCard
                                }

                                if outcome.isPureSuccess, !savedDocs.isEmpty {
                                    pureSuccessThumbnails
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.bottom, 12)
                        }

                        bottomBar
                    }
                    .background(AppTheme.bg)
                    .toast(Binding(get: { state.toastMessage }, set: { state.toastMessage = $0 }))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        KeyboardBarToolbar.dismissItem()
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: handleDoneWithCommit) {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                            }
                            .accessibilityLabel("关闭")
                            .accessibilityIdentifier("saved_confirm_close")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .interactiveDismissDisabled(inlinePreviewRequest != nil)
        .onChange(of: eligibleDocs.map(\.isReady)) { _, _ in
            // OCR 后台完成后才得知候选日期/医院：用户尚未手动改勾选时重算默认选中，冲突批自动全不选保护
            guard !userTouchedSelection else { return }
            selectedDocIDs = Self.hasKnownConflict(eligibleDocs) ? [] : Set(eligibleDocs.map(\.id))
        }
        .confirmationDialog(
            "确认调整归属？",
            isPresented: Binding(
                get: { pendingTransfer != nil },
                set: { if !$0 { pendingTransfer = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pendingTransfer {
                Button("确认移到\(pendingTransfer.impact.toMemberName)") {
                    let dup = pendingTransfer.dup
                    self.pendingTransfer = nil
                    onConfirmTransfer(dup)
                }
                .accessibilityIdentifier("saved_dup_move_confirm")
            }
            Button("取消", role: .cancel) { pendingTransfer = nil }
        } message: {
            if let pendingTransfer {
                Text(pendingTransfer.impact.confirmationMessage)
            }
        }
        .onDisappear {
            _ = commitTitleDrafts()
        }
        .onAppear {
            guard !didInitialAppear else { return }
            didInitialAppear = true
            userTouchedSelection = false
            selectedDocIDs = eligibleDocs.count == 1 || !Self.hasKnownConflict(eligibleDocs) ? Set(eligibleDocs.map(\.id)) : []
            let valid = Set(eligibleDocs.map(\.id))
            selectedDocIDs = selectedDocIDs.intersection(valid)
            if eligibleDocs.count == 1, let only = eligibleDocs.first {
                selectedDocIDs.insert(only.id)
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    @ViewBuilder
    private var headerBlock: some View {
        if outcome.isPureSuccess {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(AppTheme.primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headlineText)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(headerTint.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: headerIcon)
                        .font(.system(size: 20))
                        .foregroundStyle(headerTint)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(headlineText)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var pureSuccessThumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(savedDocs.enumerated()), id: \.element.id) { idx, doc in
                    Button {
                        _ = commitTitleDrafts()
                        dismissKeyboard()
                        inlinePreviewRequest = DocumentViewerRequest(docs: savedDocs, initialIndex: idx)
                    } label: {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 92, height: 108)
                            .overlay(alignment: .bottom) {
                                Text(DocumentDisplayNaming.title(for: doc))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(1)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity)
                                    .background(AppTheme.surface)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.line.opacity(0.5)))
                            .frame(width: 96, height: 112)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看原件：\(DocumentDisplayNaming.title(for: doc))")
                    .accessibilityIdentifier("saved_confirm_thumb_\(idx)")
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private func titleBinding(for doc: MedicalDocument) -> Binding<String> {
        Binding(
            get: { dirtyTitleIDs.contains(doc.id) ? (titleDrafts[doc.id] ?? "") : DocumentDisplayNaming.title(for: doc) },
            set: { newVal in
                titleDrafts[doc.id] = String(newVal.prefix(60))
                dirtyTitleIDs.insert(doc.id)
            }
        )
    }

    static func commitTitles(_ entries: [(doc: MedicalDocument, title: String)], context: ModelContext) throws {
        let repo = ArchiveRepository(context: context)
        let originals: [(doc: MedicalDocument, title: String)] = entries.map { ($0.doc, $0.doc.title) }
        do {
            for (doc, raw) in entries where !doc.isDeleted {
                try repo.renameDocument(doc, customTitle: raw)
            }
        } catch {
            for item in originals where !item.doc.isDeleted && item.doc.modelContext != nil {
                item.doc.title = item.title
            }
            throw error
        }
    }

    @discardableResult
    private func commitTitleDrafts() -> Bool {
        guard !dirtyTitleIDs.isEmpty else { return true }
        let dirtyIDs = dirtyTitleIDs
        let entries: [(doc: MedicalDocument, title: String)] = savedDocs.compactMap { doc in
            guard dirtyIDs.contains(doc.id), !doc.isDeleted else { return nil }
            return (doc, titleDrafts[doc.id] ?? "")
        }
        do {
            if !entries.isEmpty {
                try Persistence.transaction(context) {
                    try Self.commitTitles(entries, context: context)
                }
            }
            dirtyTitleIDs.subtract(dirtyIDs)
            return true
        } catch {
            state.toastMessage = "名称未保存成功，请重试或修改后再退出：\(error.localizedDescription)"
            return false
        }
    }

    private func handleDoneWithCommit() {
        guard commitTitleDrafts() else { return }
        onDone()
    }

    private var selectionCard: some View {
        let selectedCount = effectiveSelectedIDs.count
        let conflict = Self.hasKnownConflict(eligibleDocs)
        return VStack(alignment: .leading, spacing: 10) {
            if eligibleDocs.count > 1 {
                HStack(spacing: 8) {
                    Spacer(minLength: 4)
                    Button {
                        userTouchedSelection = true
                        if selectedDocIDs.count == eligibleDocs.count {
                            selectedDocIDs = []
                        } else {
                            selectedDocIDs = Set(eligibleDocs.map(\.id))
                        }
                    } label: {
                        Text(selectedDocIDs.count == eligibleDocs.count ? "全不选" : "全选")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved_batch_select_all_toggle")
                }
            }
            ForEach(Array(eligibleDocs.enumerated()), id: \.element.id) { idx, doc in
                let docID = doc.id
                let selected = selectedDocIDs.contains(docID)
                if eligibleDocs.count == 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            if let origIdx = savedDocs.firstIndex(where: { $0.id == docID }) {
                                _ = commitTitleDrafts()
                                dismissKeyboard()
                                inlinePreviewRequest = DocumentViewerRequest(docs: savedDocs, initialIndex: origIdx)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text.fill")
                                    .font(.title3)
                                    .foregroundStyle(AppTheme.primary)
                                    .accessibilityHidden(true)
                                Text("\(Self.rowDateText(doc)) · \(Self.rowHospitalText(doc))")
                                    .font(.caption).foregroundStyle(AppTheme.secondary)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved_single_file_preview_row")

                        TextField("给这份文件起个好认的名字", text: titleBinding(for: doc))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                            .submitLabel(.done)
                            .onSubmit { _ = commitTitleDrafts() }
                            .accessibilityIdentifier("saved_title_field_\(docID.uuidString)")
                            .appInputField()
                    }
                    .padding(.vertical, 2)
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        Button {
                            userTouchedSelection = true
                            if selected { selectedDocIDs.remove(docID) } else { selectedDocIDs.insert(docID) }
                        } label: {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                                .frame(width: 32, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved_attach_select_\(docID.uuidString)")
                        .accessibilityAddTraits(selected ? .isSelected : [])

                        VStack(alignment: .leading, spacing: 4) {
                            TextField("文件名称", text: titleBinding(for: doc))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                                .submitLabel(.done)
                                .onSubmit { _ = commitTitleDrafts() }
                                .accessibilityIdentifier("saved_title_field_\(docID.uuidString)")
                                .appInputField()
                            Text("\(Self.rowDateText(doc)) · \(Self.rowHospitalText(doc))")
                                .font(.caption2).foregroundStyle(AppTheme.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let origIdx = savedDocs.firstIndex(where: { $0.id == docID }) {
                            Button {
                                _ = commitTitleDrafts()
                                dismissKeyboard()
                                inlinePreviewRequest = DocumentViewerRequest(docs: savedDocs, initialIndex: origIdx)
                            } label: {
                                Text("预览")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("saved_attach_preview_\(idx)")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if conflict, selectedCount > 0 {
                Text("所选 \(selectedCount) 份日期或医院不同：直接「添加到就诊」会把它们放进同一次就诊")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("saved_conflict_mixed_hint")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    nonisolated static func primaryGroupButtonTitle(selectedCount: Int, totalCount: Int) -> String {
        if selectedCount <= 0 { return "预览全部 \(totalCount) 份分组" }
        if selectedCount < totalCount { return "预览所选 \(selectedCount) 份分组" }
        return "预览这 \(totalCount) 份分组"
    }

    private var doneButton: some View {
        Button(action: handleDoneWithCommit) {
            Text("完成")
                .font(.subheadline.weight(.medium))
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.line.opacity(0.7)))
                .foregroundStyle(AppTheme.ink)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("saved_confirm_done")
    }

    private var bottomBar: some View {
        let attachIDs = effectiveSelectedIDs
        let conflict = Self.hasKnownConflict(eligibleDocs)
        let groupIDs = attachIDs.isEmpty ? eligibleDocs.map(\.id) : attachIDs
        let reviewIDs = attachIDs
        let isAX = effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize

        return VStack(spacing: 8) {
            if !eligibleDocs.isEmpty, (onReview != nil || onGroupOrganize != nil) {
                if eligibleDocs.count == 1 {
                    // 主操作：归档到就诊；次操作：完成（当场改名已随动作落库）；核对指标弱化为底部小字入口
                    Button {
                        guard commitTitleDrafts() else { return }
                        guard !attachIDs.isEmpty else { return }
                        onAttachToEncounter(attachIDs)
                    } label: {
                        Text("添加到就诊")
                            .font(.headline)
                            .lineLimit(isAX ? 2 : 1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(attachIDs.isEmpty)
                    .accessibilityIdentifier("saved_attach_encounter")

                    doneButton

                    if let onReview {
                        Button {
                            guard commitTitleDrafts() else { return }
                            guard !reviewIDs.isEmpty else { return }
                            onReview(reviewIDs)
                        } label: {
                            Text("核对指标")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                                .frame(minWidth: 120, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(reviewIDs.isEmpty)
                        .accessibilityIdentifier("saved_confirm_review")
                    }
                } else {
                    // 多份主路径：先按分组归档（预览不写入）或直接添加到就诊；核对指标放到最下方弱化入口
                    Button {
                        guard commitTitleDrafts() else { return }
                        if let onGroupOrganize {
                            guard !groupIDs.isEmpty else { return }
                            onGroupOrganize(groupIDs)
                        } else {
                            guard !attachIDs.isEmpty else { return }
                            onReview?(attachIDs)
                        }
                    } label: {
                        Text(Self.primaryGroupButtonTitle(selectedCount: attachIDs.count, totalCount: eligibleDocs.count))
                            .font(.headline)
                            .lineLimit(isAX ? 2 : 1)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved_group_organize")

                    Group {
                        if attachIDs.isEmpty {
                            Text(conflict ? "日期/医院不同已默认不勾选，请先勾选或预览分组" : "勾选后可一键添加到同一次就诊")
                                .font(.caption2)
                                .foregroundStyle(conflict ? AppTheme.warning : AppTheme.secondary)
                                .lineLimit(isAX ? 2 : 1)
                                .multilineTextAlignment(.leading)
                                .accessibilityIdentifier(conflict ? "saved_attach_conflict_hint" : "saved_attach_selection_hint")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: isAX ? 56 : 18, alignment: .leading)

                    let attachButton = Button {
                        guard commitTitleDrafts() else { return }
                        guard !attachIDs.isEmpty else { return }
                        onAttachToEncounter(attachIDs)
                    } label: {
                        Text(attachIDs.count > 1 ? "添加到就诊（\(attachIDs.count) 份）" : "添加到就诊")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(isAX ? 2 : 1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(attachIDs.isEmpty ? AppTheme.secondary : AppTheme.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(attachIDs.isEmpty)
                    .accessibilityIdentifier("saved_attach_encounter")

                    Group {
                        if isAX {
                            VStack(spacing: 8) {
                                attachButton
                                doneButton
                            }
                        } else {
                            HStack(spacing: 10) {
                                attachButton
                                doneButton
                            }
                        }
                    }

                    Button {
                        guard commitTitleDrafts() else { return }
                        guard !reviewIDs.isEmpty else { return }
                        onReview?(reviewIDs)
                    } label: {
                        Text("核对指标")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(reviewIDs.isEmpty)
                    .accessibilityIdentifier("saved_confirm_review")
                }
            } else if !eligibleDocs.isEmpty {
                let ids = effectiveSelectedIDs
                if ids.isEmpty {
                    Text(Self.hasKnownConflict(eligibleDocs) ? "可能来自不同就诊，请勾选要一起添加的文件" : "请先勾选要添加的文件")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Self.hasKnownConflict(eligibleDocs) ? AppTheme.warning : AppTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(Self.hasKnownConflict(eligibleDocs) ? "saved_attach_conflict_hint" : "saved_attach_selection_hint")
                }
                Button {
                    guard commitTitleDrafts() else { return }
                    guard !ids.isEmpty else { return }
                    onAttachToEncounter(ids)
                } label: {
                    Text(ids.count > 1 ? "添加到就诊（\(ids.count) 份）" : "添加到就诊")
                        .font(.headline)
                        .lineLimit(isAX ? 2 : 1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(ids.isEmpty ? AppTheme.line.opacity(0.45) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(ids.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                }
                .buttonStyle(.plain)
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("saved_attach_encounter")

                doneButton
            } else {
                doneButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private var failuresCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(outcome.failures.enumerated()), id: \.offset) { _, failure in
                Label("\(failure.itemLabel)：\(failure.reason)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hint = outcome.retryHint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
            }
            if let source = outcome.retrySource {
                Button {
                    onRetry(source)
                } label: {
                    Text(source == .photos ? "重新选择照片" : (source == .scanner ? "重新扫描" : "重新选择文件"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AppTheme.primarySoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("saved_retry_failed")
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var crossMemberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(outcome.crossMemberDuplicates.enumerated()), id: \.offset) { idx, dup in
                VStack(alignment: .leading, spacing: 8) {
                    Label("这份文件已存在于「\(dup.ownerName)」的档案，本次未存到\(memberName)", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            onOpenDuplicate(dup)
                        } label: {
                            Text("查看已有原件")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(AppTheme.primarySoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved_dup_open_owner_\(idx)")

                        Button {
                            if let impact = onPrepareTransfer(dup) {
                                pendingTransfer = (dup, impact)
                            }
                        } label: {
                            Text("移到「\(memberName)」…")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(AppTheme.primarySoft, in: Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved_dup_correct_menu_\(idx)")
                    }
                }
                if idx < outcome.crossMemberDuplicates.count - 1 {
                    Divider()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var sameMemberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(outcome.sameMemberDuplicates.enumerated()), id: \.offset) { idx, dup in
                Button {
                    onOpenDuplicate(dup)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityHidden(true)
                        Text("\(dup.fileName) 已在「\(dup.ownerName)」的档案中")
                            .font(.caption)
                            .foregroundStyle(AppTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("saved_dup_open_same_\(idx)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

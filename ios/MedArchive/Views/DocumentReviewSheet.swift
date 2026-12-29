import SwiftData
import SwiftUI

@MainActor
final class ViewerReviewDraftBridge {
    var saveForCollapse: (() -> Bool)?
    var ownerToken: UUID?
}

private struct ConditionalToastModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var message: String?
    var serial: Int = 0
    var undoAction: ToastUndoAction? = nil
    var onClearUndo: (() -> Void)? = nil

    func body(content: Content) -> some View {
        if isEnabled {
            content.toast($message, serial: serial, undoAction: undoAction, onClearUndo: onClearUndo)
        } else {
            content
        }
    }
}

/// 极简核对页（纯视图层）：状态与业务流转由 `DocumentReviewViewModel` 驱动。
/// 第一屏直接呈现识别结果（异常与关键信息置顶、正常指标默认折叠），底部内嵌「去向」行与主按钮完成核对归档；
/// 预览/元信息/去向/更多/合并/分组预览等子页在常驻外层 Group 内按单一 activeSubpage 同级分支切换，不叠 modal 也不嵌套 NavigationStack。
struct DocumentReviewSheet: View {
    var onSingleFinished: (() -> Void)? = nil
    var onRequestClose: (() -> Void)? = nil
    var onRequestFinish: (() -> Void)? = nil
    var showsToast: Bool = true
    var draftSaveBridge: ViewerReviewDraftBridge? = nil
    @State private var bridgeToken = UUID()

    private enum LocalReviewSubpage: Equatable {
        case archiveTarget
        case more
        case manualAdd
        case emptyKind
        case archivePlan
        case batchMerge
    }

    private enum ActiveReviewSubpage: Equatable {
        case compare
        case metaEdit
        case local(LocalReviewSubpage)
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var conditions: [ConditionTag]
    @State private var vm: DocumentReviewViewModel
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]
    @State private var indicatorHist: [String: SuggestionHistoryStat] = [:]
    @State private var keyboardBar = KeyboardSuggestionBarModel()
    @State private var isKeyboardVisible = false
    @State private var pdfPage = 1
    @State private var pdfPageCount = 0
    @State private var didLoadInlineOriginal = false
    @State private var localSubpage: LocalReviewSubpage? = nil
    @State private var longImageDetected = false

    init(
        session: ReviewSession,
        onSingleFinished: (() -> Void)? = nil,
        onRequestClose: (() -> Void)? = nil,
        onRequestFinish: (() -> Void)? = nil,
        showsToast: Bool = true,
        draftSaveBridge: ViewerReviewDraftBridge? = nil
    ) {
        self.onSingleFinished = onSingleFinished
        self.onRequestClose = onRequestClose
        self.onRequestFinish = onRequestFinish
        self.showsToast = showsToast
        self.draftSaveBridge = draftSaveBridge
        _vm = State(initialValue: DocumentReviewViewModel(session: session))
        let mid: UUID = (session.docs.first?.member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _conditions = Query(filter: #Predicate<ConditionTag> { $0.isActive })
    }

    init(doc: MedicalDocument, onConfirmedAll: (() -> Void)? = nil) {
        self.init(
            session: ReviewSession(docs: [doc], isBatchImport: false),
            onSingleFinished: onConfirmedAll
        )
    }

    private var currentDoc: MedicalDocument { vm.currentDoc }

    private var memberEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var currentBatchSummary: ArchiveRepository.BatchSummary {
        ArchiveRepository(context: context).summarizeBatch(vm.batchDocs)
    }

    private func refreshSuggestionHistory() {
        hospitalHist = SmartSuggestionService.hospitalHistory(encounters: encounters, documents: documents, observations: observations)
        condHist = SmartSuggestionService.conditionHistory(encounters: encounters, conditions: conditions)
        indicatorHist = SmartSuggestionService.indicatorHistory(observations: observations)
    }

    private func suggestionHistory(for kind: CandidateKind) -> [String: SuggestionHistoryStat] {
        switch kind {
        case .hospital: return hospitalHist
        case .conditionLink: return condHist
        case .observation: return indicatorHist
        default: return [:]
        }
    }

    private func showToast(_ message: String) {
        state.presentToast(message, undo: nil)
    }

    private func handleMergeWithUndo(snapshot: MergeUndoSnapshot, toastMessage: String) {
        let context = self.context
        state.presentToast(toastMessage, undo: ToastUndoAction(label: "撤销") {
            MergeUndoActions.runUndo(
                snapshot: snapshot,
                vm: vm,
                context: context,
                state: state,
                onUndoSucceeded: { refreshSuggestionHistory() }
            )
        })
    }

    private func dismissReview() {
        if let onRequestFinish { onRequestFinish() } else { dismiss() }
    }

    private func closePanelOnly() {
        if let onRequestClose { onRequestClose() } else { dismiss() }
    }

    private func saveDraftsForPanelCollapse() -> Bool {
        guard !vm.session.docs.isEmpty else { return true }
        if vm.currentDoc.isReady {
            guard vm.saveDrafts(context: context) else { return false }
        }
        if vm.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count <= 60 {
            _ = vm.saveDraftTitleIfNeeded(context: context)
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        return true
    }

    private var activeSubpage: ActiveReviewSubpage? {
        if vm.previewTab != nil { return .compare }
        if vm.showDocMetaEdit { return .metaEdit }
        if let localSubpage { return .local(localSubpage) }
        return nil
    }

    private var currentDocIsReady: Bool {
        guard !vm.session.docs.isEmpty else { return false }
        return currentDoc.isReady
    }

    private var dialogTitle: String {
        guard !vm.session.docs.isEmpty else { return "删除单据？" }
        return "删除单据「\(currentDoc.title)」？"
    }

    private var originalTaskKey: String {
        guard let doc = vm.session.docs[safe: vm.currentIndex] else { return "empty" }
        return "\(doc.id.uuidString)-\(doc.storedFileName)"
    }

    private func closeLocalSubpage() {
        localSubpage = nil
    }

    private func handleMetaEditSubpageClosed() {
        guard vm.showDocMetaEdit else { return }
        vm.showDocMetaEdit = false
        localSubpage = nil
        if vm.shouldDismissAfterMetaEdit() {
            dismissReview()
        } else {
            vm.loadCandidates(context: context)
        }
    }

    var body: some View {
        @Bindable var state = state
        @Bindable var vm = vm
        Group {
            if vm.session.docs.isEmpty {
                NavigationStack {
                    ContentUnavailableView("单据已移除", systemImage: "doc.text.magnifyingglass", description: Text("这张单据已被删除或不在当前批次中"))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { closePanelOnly() }
                            }
                        }
                }
            } else if let activeSubpage {
                subpageView(activeSubpage)
            } else {
                mainReviewStack
            }
        }
        .background(AppTheme.bg)
        .modifier(ConditionalToastModifier(
            isEnabled: showsToast,
            message: $state.toastMessage,
            serial: state.toastSerial,
            undoAction: state.toastUndoAction,
            onClearUndo: { state.toastUndoAction = nil }
        ))
        .confirmationDialog(dialogTitle,
                            isPresented: $vm.showDeleteConfirm, titleVisibility: .visible) {
            Button("删除单据", role: .destructive) {
                guard !vm.session.docs.isEmpty else { return }
                vm.deleteCurrentDocument(context: context, onToast: showToast, onDismiss: { dismissReview() })
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("原件将从本机删除（不可恢复；已导出的备份包不受影响）。未确认的识别草稿会一并清除；已确认或手动补录的指标、费用、用药会保留。")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .task(id: originalTaskKey) {
            guard !vm.session.docs.isEmpty else { return }
            pdfPage = 1
            pdfPageCount = 0
            didLoadInlineOriginal = false
            longImageDetected = false
            await vm.loadOriginalAndCheckEncryption()
            guard !Task.isCancelled else { return }
            longImageDetected = vm.inlineOriginalLongAspect
            didLoadInlineOriginal = true
        }
        .onAppear {
            if let draftSaveBridge {
                draftSaveBridge.saveForCollapse = saveDraftsForPanelCollapse
                draftSaveBridge.ownerToken = bridgeToken
            }
            guard !vm.session.docs.isEmpty else { return }
            vm.loadCandidates(context: context)
            refreshSuggestionHistory()
            vm.maybeAutoRunAI(context: context, onToast: showToast)
        }
        .onChange(of: vm.currentIndex) { _, _ in
            guard !vm.session.docs.isEmpty else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            vm.loadCandidates(context: context)
            refreshSuggestionHistory()
            vm.maybeAutoRunAI(context: context, onToast: showToast)
        }
        .onChange(of: observations.count) { _, _ in
            refreshSuggestionHistory()
        }
        .onChange(of: currentDocIsReady) { _, ready in
            guard ready, !vm.session.docs.isEmpty else { return }
            // 用户正展开编辑某行候选时，晚到的 OCR 完成不得从库里重载冲掉该行尚未落库的内存草稿
            if vm.editingCandidateID == nil {
                vm.loadCandidates(context: context)
            }
            vm.maybeAutoRunAI(context: context, onToast: showToast)
        }
        .onDisappear {
            if let draftSaveBridge, draftSaveBridge.ownerToken == bridgeToken {
                draftSaveBridge.saveForCollapse = nil
                draftSaveBridge.ownerToken = nil
            }
            vm.saveDraftsOnDisappear(context: context)
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    @ViewBuilder
    private func subpageView(_ subpage: ActiveReviewSubpage) -> some View {
        switch subpage {
        case .compare:
            DocumentComparePreview(
                doc: currentDoc,
                initialTab: vm.previewTab ?? .image,
                closeOverride: { vm.previewTab = nil }
            )
        case .metaEdit:
            DocumentMetaEditSheet(
                doc: currentDoc,
                onDone: { handleMetaEditSubpageClosed() },
                closeOverride: { handleMetaEditSubpageClosed() }
            )
        case .local(let local):
            switch local {
            case .archiveTarget:
                makeArchiveTargetSheet()
            case .more:
                makeReviewMoreSheet()
            case .manualAdd:
                makeManualAddSheet()
            case .emptyKind:
                let doc = currentDoc
                DocumentKindOptionSheetContent(
                    title: "单据类型",
                    encounterKind: doc.encounter?.kind,
                    current: doc.kind,
                    onSelect: { kind in
                        vm.updateInlineMetadata(date: doc.documentDate, hospital: doc.hospital, kind: kind, context: context)
                    },
                    closeOverride: { closeLocalSubpage() }
                )
            case .archivePlan:
                ReviewArchivePlanSheet(
                    vm: vm,
                    memberEncounters: memberEncounters,
                    onFinish: { result in
                        localSubpage = nil
                        handleReviewFlowFinished(result)
                    },
                    closeOverride: { closeLocalSubpage() }
                )
            case .batchMerge:
                BatchMergePagesSheet(vm: vm, closeOverride: { closeLocalSubpage() })
            }
        }
    }

    @ViewBuilder
    private var batchNavigationBar: some View {
        if vm.session.docs.count > 1 {
            let prevButton = Button {
                _ = vm.goToRelativeDoc(offset: -1, context: context)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .dynamicTypeSize(.large)
                    .frame(minWidth: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 28, minHeight: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(vm.canGoPreviousDoc ? AppTheme.primary : AppTheme.secondary.opacity(0.45))
            .disabled(!vm.canGoPreviousDoc)
            .accessibilityLabel("上一张")
            .accessibilityIdentifier("previous_review_doc")

            let live = vm.liveDocIndices
            let position = (live.firstIndex(of: vm.currentIndex) ?? 0) + 1
            let pageText = Text("第 \(position) / \(live.count) 张")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            let nextButton = Button {
                _ = vm.goToRelativeDoc(offset: 1, context: context)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .dynamicTypeSize(.large)
                    .frame(minWidth: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 28, minHeight: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(vm.canGoNextDoc ? AppTheme.primary : AppTheme.secondary.opacity(0.45))
            .disabled(!vm.canGoNextDoc)
            .accessibilityLabel("下一张")
            .accessibilityIdentifier("next_review_doc")

            let progress = ProgressView(value: Double(position), total: Double(max(live.count, 1)))
                .tint(AppTheme.primary)

            let mergeButton = vm.canMergeWithPrevious ? AnyView(Button {
                vm.mergeWithPrevious(
                    context: context,
                    onUndoableMerge: { snapshot, message in
                        handleMergeWithUndo(snapshot: snapshot, toastMessage: message)
                    },
                    onToast: showToast
                )
            } label: {
                Label("合并上一张", systemImage: "arrow.merge")
                    .font(.caption.weight(.medium))
                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                    .foregroundStyle(AppTheme.primary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("merge_with_previous_doc")
            .accessibilityHint("同一份多页报告可合并为一份单据")) : nil

            Group {
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(spacing: 2) {
                        HStack(spacing: 8) {
                            prevButton
                            Spacer(minLength: 4)
                            pageText
                            Spacer(minLength: 4)
                            nextButton
                        }
                        HStack(spacing: 10) {
                            progress.frame(height: 4)
                            if let mergeButton { mergeButton }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        prevButton
                        pageText
                        progress
                        if let mergeButton { mergeButton }
                        nextButton
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(AppTheme.bg)
        }
    }

    @ViewBuilder
    private func reviewListContent(doc: MedicalDocument) -> some View {
        @Bindable var vm = vm
        if vm.isDocEncryptedPDF {
            Section("PDF 已加密，需输入密码") {
                Text("密码仅在本机解锁，不会上传；解锁后原 PDF 密码保护将移除，改由本机沙盒保护。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                SecureField("PDF 打开密码（如身份证后6位或手机号）", text: $vm.pdfPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("pdf_password_field")
                if let pdfUnlockError = vm.pdfUnlockError {
                    Text(pdfUnlockError)
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .accessibilityIdentifier("pdf_unlock_error")
                }
                Button {
                    vm.unlockCurrentPDF(context: context, onToast: showToast)
                } label: {
                    HStack(spacing: 6) {
                        if vm.pdfUnlocking { ProgressView().controlSize(.small) }
                        Text(vm.pdfUnlocking ? "正在解锁识别…" : "解锁并识别")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primary)
                .disabled(vm.pdfPassword.isEmpty || vm.pdfUnlocking)
                .accessibilityIdentifier("unlock_pdf_button")
                Button("不解锁，先手动补录单据信息") {
                    vm.enterManualEntry(context: context)
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .buttonStyle(.plain)
                .accessibilityIdentifier("encrypted_manual_entry_button")
            }
        } else if let error = doc.recognitionError {
            Section("识别未完成") {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AppTheme.warning)
                Button("重新识别") {
                    vm.runAnalysis(context: context, onToast: showToast)
                }
                .disabled(vm.analyzing)
                Button("查看原件后手动补录") {
                    vm.enterManualEntry(context: context)
                }
            }
        } else if !doc.isReady {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在本机识别第 \(vm.currentIndex + 1) 张单据…")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
                .padding(.vertical, 8)
                Text("原件已保存在本机，退出不会丢失。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                Button {
                    vm.enterManualEntry(context: context)
                } label: {
                    Text("停止等待，手动补录")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pending_manual_entry_button")
            }
        } else {
            documentNameSection
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                Section {
                    originalPreviewPanel(doc: doc)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(AppTheme.bg)
            }
            candidateSections(doc: doc)
            rejectedSection(doc: doc)
        }
    }

    private var bottomReviewBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            VStack(spacing: 8) {
                if currentDoc.encounter == nil {
                    inlineArchiveBar
                }
                if let confirmError = vm.confirmError {
                    Button {
                        vm.revealErrorCandidate()
                    } label: {
                        Text(confirmError)
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.confirmErrorIndex == nil)
                    .accessibilityIdentifier("confirm_error_locator")
                }
                Button {
                    vm.confirmAndContinue(
                        context: context,
                        onMessage: { msg in showToast(msg) },
                        onAdvance: {},
                        onFinish: handleReviewFlowFinished
                    )
                } label: {
                    Text(vm.primaryActionTitle(context: context))
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(AppTheme.onPrimary)
                }
                .buttonStyle(.plain)
                .disabled(vm.analyzing || vm.aiExtracting)
                .accessibilityIdentifier("confirm_review_button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppTheme.surface)
        }
    }

    private var mainReviewStack: some View {
        let doc = currentDoc
        return NavigationStack {
            VStack(spacing: 0) {
                batchNavigationBar
                if !isKeyboardVisible, !effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    originalPreviewPanel(doc: doc)
                }

                ScrollViewReader { proxy in
                    List {
                        reviewListContent(doc: doc)
                    }
                    .appListBackground()
                    .scrollDismissesKeyboard(.immediately)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !isKeyboardVisible, currentDoc.isReady {
                            bottomReviewBar
                        }
                    }
                    .onChange(of: vm.editingCandidateID, initial: true) { _, targetID in
                        guard let targetID else { return }
                        for delay in [0.12, 0.35] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                guard activeSubpage == nil, vm.editingCandidateID == targetID else { return }
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(targetID, anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
            .background(AppTheme.bg)
            .navigationTitle("核对单据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { reviewToolbar }
        }
    }

    @ToolbarContentBuilder
    private var reviewToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(vm.currentDoc.encounter == nil ? "暂不核对" : "关闭") {
                if onRequestClose != nil {
                    if saveDraftsForPanelCollapse() { closePanelOnly() }
                    return
                }
                if vm.currentDoc.isReady { guard vm.saveDrafts(context: context) else { return } }
                if vm.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count <= 60 {
                    _ = vm.saveDraftTitleIfNeeded(context: context)
                }
                dismiss()
            }
            .accessibilityIdentifier("close_review")
        }
        KeyboardBarToolbar.suggestionItem(model: keyboardBar)
        if isKeyboardVisible {
            ToolbarItem(placement: .topBarTrailing) {
                Button { vm.previewTab = .image } label: {
                    Image(systemName: "photo")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityLabel("看原图对照")
                .accessibilityIdentifier("review_keyboard_show_original")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                localSubpage = .more
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("更多操作")
            .accessibilityIdentifier("review_more_menu")
        }
    }

    private func makeReviewMoreSheet() -> OptionListSheet {
        var items: [OptionListItem] = [
            OptionListItem(id: "compare", title: "全屏 / 原文对照", icon: "arrow.up.left.and.arrow.down.right",
                           accessibilityID: "open_compare_preview", dismissFirst: true,
                           action: { vm.previewTab = .image }),
        ]
        if vm.unfiledBatchDocs.count > 1 {
            items.append(OptionListItem(id: "group-plan", title: "按分组添加（先看预览）", icon: "square.stack.3d.up",
                                        accessibilityID: "open_archive_plan_from_toolbar", dismissFirst: true,
                                        action: { self.localSubpage = .archivePlan }))
        }
        if vm.batchDocs.filter({ $0.isReady && !vm.deletedIDs.contains($0.id) }).count >= 2 {
            items.append(OptionListItem(id: "merge", title: "多选合并几页…", icon: "rectangle.stack.badge.plus",
                                        accessibilityID: "open_batch_merge_pages", dismissFirst: true,
                                        action: { self.localSubpage = .batchMerge }))
        }
        items.append(OptionListItem(id: "rerun", title: "重新本机识别", icon: "arrow.clockwise",
                                    isEnabled: !(vm.analyzing || vm.aiExtracting),
                                    action: { vm.runAnalysis(context: context, onToast: showToast) }))
        items.append(OptionListItem(id: "delete", title: "删除这张单据", icon: "trash",
                                    isDestructive: true, dismissFirst: true,
                                    action: { vm.showDeleteConfirm = true }))
        return OptionListSheet(title: "更多操作", items: items, closeOverride: { closeLocalSubpage() })
    }

    private func makeManualAddSheet() -> OptionListSheet {
        let addSection = OptionListSection(id: "add", header: nil, items: [
            OptionListItem(id: "obs", title: "补一条检验指标", icon: "waveform.path.ecg",
                           action: { vm.addCandidate(of: .observation, context: context) }),
            OptionListItem(id: "med", title: "补一条用药 / 药品", icon: "pills",
                           action: { vm.addCandidate(of: .medication, context: context) }),
            OptionListItem(id: "exp", title: "补一条费用金额", icon: "yensign.circle",
                           action: { vm.addCandidate(of: .expense, context: context) }),
            OptionListItem(id: "cond", title: "补一条诊断", icon: "cross.case",
                           action: { vm.addCandidate(of: .conditionLink, context: context) }),
        ])
        let metaSection = OptionListSection(id: "meta", header: nil, items: [
            OptionListItem(id: "kind", title: "改单据类型", icon: "doc.text",
                           action: { vm.addCandidate(of: .documentType, context: context) }),
            OptionListItem(id: "date", title: "补单据日期", icon: "calendar",
                           action: { vm.addCandidate(of: .date, context: context) }),
            OptionListItem(id: "hosp", title: "补医院名称", icon: "building.2",
                           action: { vm.addCandidate(of: .hospital, context: context) }),
        ])
        return OptionListSheet(title: "手动补一条", sections: [addSection, metaSection], closeOverride: { closeLocalSubpage() })
    }

    private func handleReviewFlowFinished(_ completion: ReviewBatchCompletion) {
        let memberID = vm.session.docs.first(where: { $0.member != nil })?.member?.id ?? currentDoc.member?.id
        let finishCallback = onSingleFinished
        dismissReview()
        finishCallback?()
        AttachmentActions.handleReviewCompletion(completion, memberID: memberID, state: state)
    }

    // MARK: - 子区块

    private var documentNameSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("如：查血传染四项 / 12月血糖报告", text: Binding(
                        get: { vm.draftTitle },
                        set: { vm.updateDraftTitle($0) }
                    ))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.ink)
                    .submitLabel(.done)
                    .onSubmit {
                        _ = vm.saveDraftTitleIfNeeded(context: context)
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .accessibilityIdentifier("review_doc_title_field")

                    if vm.titleDirty {
                        Button("还原") { vm.resetDraftTitle() }
                            .font(.caption)
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityIdentifier("reset_review_doc_title")
                    }
                }
                if vm.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count > 60 {
                    Text("名称最长 60 字，当前 \(vm.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count) 字")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.abnormal)
                }
            }
        } header: {
            Text("单据名称")
        }
    }

    @ViewBuilder
    private func originalPreviewPanel(doc: MedicalDocument) -> some View {
        let isPDF = doc.mimeType == "application/pdf"
        VStack(spacing: 6) {
            if vm.showInlineOriginal && !isKeyboardVisible {
                VStack(spacing: 6) {
                    let longFitButton = Button(vm.longImageAutoFit ? "铺满" : "整页") {
                        vm.longImageAutoFit.toggle()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("长图显示方式：\(vm.longImageAutoFit ? "按宽铺满上下滑" : "整页缩放")")
                    .accessibilityIdentifier("toggle_long_image_fit")

                    let heightButton = AnyView(Button(vm.largePreview ? "标准" : "大图") {
                        withAnimation(.easeInOut(duration: 0.18)) { vm.largePreview.toggle() }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel(vm.largePreview ? "切换为标准原图高度" : "切换为大图原图高度")
                    .accessibilityIdentifier("toggle_preview_height"))

                    let collapseButton = AnyView(Button("收起原图") {
                        withAnimation(.easeInOut(duration: 0.18)) { vm.showInlineOriginal = false }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("toggle_original_preview"))

                    let zoomButton = AnyView(Button {
                        vm.previewTab = .image
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.semibold))
                                .dynamicTypeSize(.large)
                                .accessibilityHidden(true)
                            Text("放大对照")
                                .font(.caption.weight(.medium))
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.primary)
                    .accessibilityIdentifier("review_zoom_original_button"))

                    if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("原图对照")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                if isPDF {
                                    Text("第 \(pdfPage) / \(pdfPageCount) 页")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                        .lineLimit(1)
                                        .opacity(pdfPageCount > 1 ? 1 : 0)
                                        .accessibilityHidden(pdfPageCount <= 1)
                                        .frame(minWidth: 58, alignment: .leading)
                                }
                                Spacer()
                            }
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                                if isPDF {
                                    Color.clear
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                        .accessibilityHidden(true)
                                } else {
                                    longFitButton
                                        .padding(5)
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .opacity(longImageDetected ? 1 : 0)
                                        .allowsHitTesting(longImageDetected)
                                        .accessibilityHidden(!longImageDetected)
                                }
                                heightButton
                                    .padding(5)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                collapseButton
                                    .padding(5)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                zoomButton
                                    .padding(5)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Text("原图对照")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.secondary)
                                .fixedSize()
                            if isPDF {
                                Text("第 \(pdfPage) / \(pdfPageCount) 页")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondary)
                                    .lineLimit(1)
                                    .opacity(pdfPageCount > 1 ? 1 : 0)
                                    .accessibilityHidden(pdfPageCount <= 1)
                                    .frame(width: 62, alignment: .leading)
                            }
                            Spacer(minLength: 8)
                            if !isPDF {
                                longFitButton
                                    .frame(width: 36, alignment: .center)
                                    .opacity(longImageDetected ? 1 : 0)
                                    .allowsHitTesting(longImageDetected)
                                    .accessibilityHidden(!longImageDetected)
                            }
                            heightButton
                            collapseButton
                            zoomButton
                        }
                    }

                    Group {
                        if let data = vm.inlineOriginalData {
                            DocumentPreview(
                                data: data, mimeType: doc.mimeType, pagedPDF: true,
                                currentPDFPage: $pdfPage,
                                onPDFPageCount: { count in pdfPageCount = count },
                                cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-review-top",
                                maxPreviewPixelSize: 1600,
                                longImageFitWidth: vm.longImageAutoFit,
                                onLongImageDetected: { isLong in
                                    if longImageDetected != isLong { longImageDetected = isLong }
                                }
                            )
                        } else if didLoadInlineOriginal {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12).fill(AppTheme.surface)
                                Text("原图暂未载入")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12).fill(AppTheme.surface)
                                ProgressView("正在加载原图…")
                            }
                        }
                    }
                    .frame(height: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? (vm.largePreview ? 220 : 110) : (vm.largePreview ? 320 : 200))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("review_inline_original_container")
                }
            } else {
                Button {
                    if isKeyboardVisible && vm.showInlineOriginal {
                        vm.previewTab = .image
                    } else {
                        withAnimation(.easeInOut(duration: 0.18)) { vm.showInlineOriginal = true }
                    }
                } label: {
                    HStack(spacing: 8) {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 22, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(isKeyboardVisible && vm.showInlineOriginal ? "原图输入中暂收起" : "展开原图对照")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                            .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toggle_original_preview")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(AppTheme.bg)
        .animation(.easeInOut(duration: 0.2), value: isKeyboardVisible)
    }

    @ViewBuilder
    private func candidateSections(doc: MedicalDocument) -> some View {
        Section {
            if vm.visibleCandidateIndices.isEmpty {
                emptyDocumentMetadataForm(doc: doc)
            } else {
                ForEach(vm.prioritizedIndices.compactMap { vm.candidates[safe: $0]?.id }, id: \.self) { candidateID in
                    candidateRow(forCandidateID: candidateID, doc: doc)
                }
                if !vm.normalObservationIndices.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { vm.showNormalObs.toggle() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .foregroundStyle(AppTheme.secondary)
                                .font(.subheadline)
                                .accessibilityHidden(true)
                            Text(vm.showNormalObs ? "\(vm.normalObservationIndices.count) 项正常指标" : "另有 \(vm.normalObservationIndices.count) 项正常指标")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.ink)
                            Spacer()
                            Text(vm.showNormalObs ? "收起" : "展开查看")
                                .font(.caption)
                                .foregroundStyle(AppTheme.primary)
                            Image(systemName: vm.showNormalObs ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("toggle_normal_observations")

                    if vm.showNormalObs {
                        ForEach(vm.normalObservationIndices.compactMap { vm.candidates[safe: $0]?.id }, id: \.self) { candidateID in
                            candidateRow(forCandidateID: candidateID, doc: doc)
                        }
                    }
                }
            }
        } header: {
            Text("识别结果")
        }

        Section {
            HStack(spacing: 10) {
                if AISettingsStore.shared.isAPIReady && !(doc.ocrText ?? "").isEmpty {
                    Button {
                        vm.runAIExtraction(context: context, onToast: showToast)
                    } label: {
                        HStack(spacing: 6) {
                            if vm.aiExtracting {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(vm.aiExtracting ? "AI 重读中…" : "AI 帮我重读")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.analyzing || vm.aiExtracting)
                    .accessibilityHint("用已配置的 AI 模型补充提取")
                    .accessibilityIdentifier("ai_reread_button")
                }

                Button {
                    localSubpage = .manualAdd
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                        Text("手动补一条")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manual_add_candidate")
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func emptyDocumentMetadataForm(doc: MedicalDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("未读出文字，可按需补充类型、日期和医院（均可留空）")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)

            HStack {
                Text("单据类型").font(.subheadline)
                Spacer()
                Button {
                    localSubpage = .emptyKind
                } label: {
                    HStack(spacing: 4) {
                        Text(doc.kind?.label ?? "未分类")
                            .font(.subheadline)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(AppTheme.primary)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("empty_doc_kind_picker")
            }
            Divider()
            Toggle("已知单据日期", isOn: Binding(
                get: { doc.documentDate != nil },
                set: { known in
                    if known {
                        vm.updateInlineMetadata(date: doc.documentDate ?? Date(), hospital: doc.hospital, kind: nil, context: context)
                    } else {
                        vm.updateInlineMetadata(date: nil, hospital: doc.hospital, kind: nil, context: context, clearDate: true)
                    }
                }
            ))
            .font(.subheadline)
            if doc.documentDate != nil {
                DatePicker(
                    "单据日期",
                    selection: Binding(
                        get: { doc.documentDate ?? Date() },
                        set: { newDate in
                            vm.updateInlineMetadata(date: newDate, hospital: doc.hospital, kind: nil, context: context)
                        }
                    ),
                    displayedComponents: .date
                )
                .font(.subheadline)
            }
            Divider()
            SmartSuggestField(
                placeholder: "医院或机构（可选）",
                text: Binding(
                    get: { doc.hospital ?? "" },
                    set: { newHospital in
                        vm.updateInlineMetadata(
                            date: doc.documentDate, hospital: newHospital, kind: nil, context: context,
                            clearHospital: newHospital.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                ),
                kind: .hospital,
                history: hospitalHist,
                barModel: keyboardBar
            )
            .accessibilityIdentifier("empty_doc_hospital_field")
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func rejectedSection(doc: MedicalDocument) -> some View {
        let visibleRejected = vm.visibleRejectedIndices
        if !visibleRejected.isEmpty {
            Section {
                Button {
                    withAnimation { vm.showIgnored.toggle() }
                } label: {
                    HStack {
                        Text("已忽略 \(visibleRejected.count) 项")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        Spacer()
                        Image(systemName: vm.showIgnored ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                .buttonStyle(.plain)

                if vm.showIgnored {
                    ForEach(visibleRejected.compactMap { vm.candidates[safe: $0]?.id }, id: \.self) { candidateID in
                        if let curIdx = vm.candidates.firstIndex(where: { $0.id == candidateID }) {
                            HStack {
                                Text(vm.candidates[curIdx].displaySummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .strikethrough()
                                Spacer()
                                Button("恢复") {
                                    guard let i = vm.candidates.firstIndex(where: { $0.id == candidateID }) else { return }
                                    vm.setIgnored(i, false, context: context)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func candidateRow(forCandidateID candidateID: UUID, doc: MedicalDocument) -> some View {
        if let renderIdx = vm.candidates.firstIndex(where: { $0.id == candidateID }) {
            let itemKind = vm.candidates[renderIdx].kind
            let safeBinding = Binding<ParsedCandidate>(
                get: {
                    if let i = vm.candidates.firstIndex(where: { $0.id == candidateID }) {
                        return vm.candidates[i]
                    }
                    return vm.candidates[safe: renderIdx] ?? ParsedCandidate(kind: itemKind, provider: "manual_add")
                },
                set: { newValue in
                    guard let i = vm.candidates.firstIndex(where: { $0.id == candidateID }) else { return }
                    vm.candidates[i] = newValue
                }
            )
            CandidateRow(
                candidate: safeBinding,
                isConfirmed: doc.confirmedIndices.contains(renderIdx),
                isRejected: false,
                isEditing: vm.editingCandidateID == candidateID,
                onToggleEdit: { vm.toggleEditing(candidateID, context: context) },
                onCollapseEdit: { vm.collapseEditing(context: context) },
                onReject: {
                    guard let curIdx = vm.candidates.firstIndex(where: { $0.id == candidateID }) else { return }
                    let wasManual = vm.candidates[curIdx].provider == "manual_add"
                    if vm.setIgnored(curIdx, true, context: context) {
                        showToast(wasManual ? "已取消补录（可在下方「已忽略」中恢复）" : "已忽略该项（可在下方「已忽略」中恢复）")
                    }
                },
                onTapConfirmed: { kind in
                    switch kind {
                    case .observation:
                        showToast("已记入档案，可在「病历 → 指标」中点按修改")
                    case .expense:
                        showToast("已记入档案，可在「我的 → 费用与报销」中修改")
                    case .medication:
                        showToast("已记入用药记录，可在对应看病记录中查看")
                    case .date, .hospital, .documentType:
                        _ = vm.openDocMetaEdit(context: context)
                    default:
                        showToast("已确认保存")
                    }
                },
                suggestionHistory: suggestionHistory(for: itemKind),
                suggestionBarModel: keyboardBar,
                encounterKind: doc.encounter?.kind
            )
            .id(candidateID)
            .swipeActions(edge: .trailing) {
                if !doc.confirmedIndices.contains(renderIdx) {
                    Button("忽略", role: .destructive) {
                        guard let curIdx = vm.candidates.firstIndex(where: { $0.id == candidateID }) else { return }
                        vm.setIgnored(curIdx, true, context: context)
                    }
                }
            }
        }
    }

    private func makeArchiveTargetSheet() -> OptionListSheet {
        let choice = vm.choice(for: currentDoc, encounters: memberEncounters)
        let unfiledCount = vm.unfiledBatchDocs.count
        let candidates = vm.ambiguousCandidates(for: currentDoc, encounters: memberEncounters)
        let candidateIDs = Set(candidates.map(\.id))
        let otherEncounters = memberEncounters.filter { !candidateIDs.contains($0.id) }

        var sections: [OptionListSection] = []
        if !candidates.isEmpty {
            let candItems = candidates.map { enc in
                OptionListItem(id: "cand-\(enc.id.uuidString)",
                               title: ReviewArchivePlanner.candidateClueLabel(for: enc),
                               icon: "clock",
                               subtitle: ReviewArchivePlanner.encounterMenuLabel(for: enc),
                               isSelected: choice == .existingEncounter(enc.id),
                               action: { vm.setChoice(.existingEncounter(enc.id)) })
            }
            sections.append(OptionListSection(id: "candidates", header: "候选就诊（请按科室或时间选择）", items: candItems))
        }

        var quickItems: [OptionListItem] = [
            OptionListItem(id: "new", title: "新建就诊（按本张日期医院）", icon: "plus.circle",
                           isSelected: choice == .newEncounter,
                           action: { vm.setChoice(.newEncounter) }),
            OptionListItem(id: "leave-inbox", title: "留在待整理", icon: "tray",
                           isSelected: choice == .leaveInInbox,
                           action: { vm.setChoice(.leaveInInbox) }),
            OptionListItem(id: "edit-meta", title: "修改名称 / 日期 / 医院…", icon: "pencil",
                           dismissFirst: true,
                           action: { _ = vm.openDocMetaEdit(context: context) }),
        ]
        if unfiledCount > 1 {
            let applyCount = unfiledCount - 1
            quickItems.append(OptionListItem(id: "apply-rest", title: "将此去向应用到剩余全部", icon: "arrow.down.to.line.compact",
                                            accessibilityID: "apply_choice_to_remaining", dismissFirst: true,
                                            action: {
                                                vm.applyCurrentChoiceToRemaining(encounters: memberEncounters)
                                                showToast("已将当前去向应用到剩余 \(applyCount) 份")
                                            }))
            quickItems.append(OptionListItem(id: "group-plan", title: "按分组添加（先看预览）", icon: "square.stack.3d.up",
                                            accessibilityID: "open_archive_plan_from_menu", dismissFirst: true,
                                            action: { self.localSubpage = .archivePlan }))
        }
        sections.append(OptionListSection(id: "quick", header: nil, items: quickItems))

        if !otherEncounters.isEmpty {
            let encItems = otherEncounters.map { enc in
                let clue = enc.diagnosisText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    ?? enc.summaryText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                return OptionListItem(id: "enc-\(enc.id.uuidString)",
                                      title: ReviewArchivePlanner.encounterMenuLabel(for: enc),
                                      icon: "calendar",
                                      subtitle: clue.map { String($0.prefix(20)) },
                                      isSelected: choice == .existingEncounter(enc.id),
                                      action: { vm.setChoice(.existingEncounter(enc.id)) })
            }
            sections.append(OptionListSection(id: "encounters", header: "已有就诊（可搜索全部）", items: encItems))
        }
        return OptionListSheet(
            title: "选择去向",
            sections: sections,
            showsSearch: true,
            searchPrompt: "搜索日期、医院、科室",
            closeOverride: { closeLocalSubpage() }
        )
    }

    private var inlineArchiveBar: some View {
        let summary = currentBatchSummary
        let unfiledCount = vm.unfiledBatchDocs.count
        let hasAmbiguous = !vm.ambiguousCandidates(for: currentDoc, encounters: memberEncounters).isEmpty
        return VStack(spacing: 4) {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    archiveTargetRow(summary: summary, encounters: memberEncounters)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if unfiledCount > 1 { groupPlanButton }
                }
            } else {
                HStack(spacing: 8) {
                    archiveTargetRow(summary: summary, encounters: memberEncounters)
                    Spacer(minLength: 4)
                    if unfiledCount > 1 { groupPlanButton }
                }
            }
            if !effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize, let hint = vm.archiveHintText(summary: summary, encounters: memberEncounters) {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(hasAmbiguous ? AppTheme.warning : AppTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func archiveTargetRow(summary: ArchiveRepository.BatchSummary, encounters: [Encounter]) -> some View {
        Button {
            localSubpage = .archiveTarget
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.subheadline)
                    .dynamicTypeSize(.large)
                    .foregroundStyle(AppTheme.primary)
                    .accessibilityHidden(true)
                    .padding(.trailing, 2)
                Text("去向")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(vm.archiveTargetTitle(summary: summary, encounters: encounters))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.primary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inline_archive_target")
    }

    private var groupPlanButton: some View {
        Button {
            localSubpage = .archivePlan
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up")
                    .font(.caption2.weight(.semibold))
                    .dynamicTypeSize(.large)
                Text("分组添加")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(AppTheme.primary)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("open_archive_plan_button")
    }
}

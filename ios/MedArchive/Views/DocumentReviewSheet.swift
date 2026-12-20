import SwiftData
import SwiftUI

/// 极简核对页（纯视图层）：状态与业务流转由 `DocumentReviewViewModel` 驱动。
/// 第一屏直接呈现识别结果（异常与关键信息置顶、正常指标默认折叠），底部内嵌「保存到」一步完成核对归档。
struct DocumentReviewSheet: View {
    var onSingleFinished: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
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

    init(session: ReviewSession, onSingleFinished: (() -> Void)? = nil) {
        self.onSingleFinished = onSingleFinished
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
        ArchiveRepository(context: context).summarizeBatch(vm.unfiledSessionDocs)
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
        state.toastMessage = message
    }

    private func dismissReview() {
        dismiss()
    }

    private func advanceAfterConfirm() {
        vm.handleCurrentDocCompleted(
            context: context,
            onToast: showToast,
            onDismiss: dismissReview,
            onSingleFinished: onSingleFinished
        )
    }

    var body: some View {
        if vm.session.docs.isEmpty {
            NavigationStack {
                ContentUnavailableView("单据已移除", systemImage: "doc.text.magnifyingglass", description: Text("这张单据已被删除或不在当前批次中"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { dismiss() }
                        }
                    }
            }
        } else {
            reviewContent
        }
    }

    @ViewBuilder
    private var reviewContent: some View {
        @Bindable var vm = vm
        @Bindable var state = state
        let doc = currentDoc
        NavigationStack {
            VStack(spacing: 0) {
                if vm.session.docs.count > 1 {
                    HStack(spacing: 8) {
                        Text("第 \(vm.currentIndex + 1) / \(vm.session.docs.count) 张")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                        ProgressView(value: Double(vm.currentIndex + 1), total: Double(vm.session.docs.count))
                            .tint(AppTheme.primary)
                        Spacer(minLength: 8)
                        if vm.canMergeWithPrevious {
                            Button {
                                vm.mergeWithPrevious(context: context, onToast: showToast)
                            } label: {
                                Label("与上一张合并", systemImage: "arrow.merge")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("merge_with_previous_doc")
                            .accessibilityHint("同一份多页报告可合并为一份单据")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                ScrollViewReader { proxy in
                    List {
                        Section {
                            originalRow(doc: doc)
                        }

                        if let error = doc.recognitionError {
                            Section("识别未完成") {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                if vm.isDocEncryptedPDF {
                                    SecureField("PDF 打开密码（如身份证后6位或手机号）", text: $vm.pdfPassword)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .accessibilityIdentifier("pdf_password_field")
                                    if let pdfUnlockError = vm.pdfUnlockError {
                                        Text(pdfUnlockError).font(.caption).foregroundStyle(.red)
                                    }
                                    Button {
                                        vm.unlockCurrentPDF(context: context, onToast: showToast)
                                    } label: {
                                        HStack {
                                            if vm.pdfUnlocking { ProgressView().controlSize(.small) }
                                            Text(vm.pdfUnlocking ? "正在解锁识别…" : "解锁并识别 PDF")
                                        }
                                    }
                                    .disabled(vm.pdfPassword.isEmpty || vm.pdfUnlocking)
                                    .accessibilityIdentifier("unlock_pdf_button")
                                } else {
                                    Button("重新识别") {
                                        vm.runAnalysis(context: context, onToast: showToast)
                                    }
                                    .disabled(vm.analyzing)
                                }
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
                                .padding(.vertical, 12)
                            }
                        } else {
                            candidateSections(doc: doc)
                            rejectedSection(doc: doc)
                        }
                    }
                    .appListBackground()
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: vm.editingCandidateID) { _, targetID in
                        guard let targetID else { return }
                        // 慢机型展开「正常指标折叠区」时排版可能超过 0.12s，做两次幂等滚动兜底
                        for delay in [0.12, 0.35] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                guard vm.editingCandidateID == targetID else { return }
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(targetID, anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if doc.isReady {
                    VStack(spacing: 0) {
                        Divider().opacity(0.6)
                        VStack(spacing: 8) {
                            // 键盘弹起时只保留紧凑主按钮与校验报错，收起去向选择与次要归档按钮，把可视高度还给候选编辑区；
                            // 键盘收起后立即恢复完整归档栏
                            if !isKeyboardVisible, !vm.unfiledSessionDocs.isEmpty {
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
                                if !vm.pendingIndices.isEmpty {
                                    vm.confirmAll(context: context, onAdvance: advanceAfterConfirm)
                                } else {
                                    advanceAfterConfirm()
                                }
                            } label: {
                                Text(vm.primaryActionTitle(context: context))
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(AppTheme.onPrimary)
                            }
                            .buttonStyle(.plain)
                            .disabled(vm.analyzing || vm.aiExtracting)
                            .accessibilityIdentifier("confirm_review_button")

                            if !isKeyboardVisible, let archiveTitle = vm.explicitArchiveButtonTitle(context: context) {
                                Button {
                                    vm.archiveUnfiledExplicitly(context: context, onToast: showToast, onDismiss: {
                                        AttachmentActions.registerNonReceiptChange(state: state)
                                        state.selectedTab = .records
                                        state.recordsSubTab = .encounters
                                        state.recordsPath = []
                                        dismiss()
                                    })
                                } label: {
                                    Text(archiveTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .foregroundStyle(AppTheme.primary)
                                }
                                .buttonStyle(.plain)
                                .disabled(vm.analyzing || vm.aiExtracting)
                                .accessibilityIdentifier("explicit_archive_button")
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                        isKeyboardVisible = true
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                        isKeyboardVisible = false
                    }
                }
            }
            .navigationTitle("核对单据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后整理") {
                        guard vm.saveDrafts(context: context) else { return }
                        dismiss()
                    }
                }
                KeyboardBarToolbar.suggestionItem(model: keyboardBar)
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { vm.previewTab = .image } label: {
                            Label("全屏 / 原文对照", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .accessibilityIdentifier("open_compare_preview")
                        Button {
                            vm.runAnalysis(context: context, onToast: showToast)
                        } label: {
                            Label("重新本机识别", systemImage: "arrow.clockwise")
                        }
                        .disabled(vm.analyzing || vm.aiExtracting)
                        Divider()
                        Button(role: .destructive) { vm.showDeleteConfirm = true } label: {
                            Label("删除这张单据", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
            .alert("解锁加密 PDF", isPresented: $vm.showPDFUnlockAlert) {
                SecureField("PDF 打开密码（如身份证后6位）", text: $vm.pdfPassword)
                Button("取消", role: .cancel) {}
                Button("解锁并识别") { vm.unlockCurrentPDF(context: context, onToast: showToast) }
                    .disabled(vm.pdfPassword.isEmpty)
            } message: {
                Text("密码仅在本机用于解密这份 PDF，不会上传。")
            }
            .toast($state.toastMessage)
            .confirmationDialog("确定删除单据「\(doc.title)」吗？本地原件与未归档识别记录将被移除。",
                                isPresented: $vm.showDeleteConfirm, titleVisibility: .visible) {
                Button("删除单据", role: .destructive) {
                    vm.deleteCurrentDocument(context: context, onToast: showToast, onDismiss: { dismiss() })
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $vm.previewTab) { tab in
                DocumentComparePreview(doc: doc, initialTab: tab)
            }
            .sheet(isPresented: $vm.showDocMetaEdit, onDismiss: {
                vm.loadCandidates(context: context)
            }) {
                DocumentMetaEditSheet(doc: currentDoc) { vm.showDocMetaEdit = false }
            }
            .sheet(isPresented: $vm.showEncounterPicker) {
                EncounterPickerSheet(
                    title: "并入哪次看病？",
                    encounters: memberEncounters,
                    onPick: { enc in
                        vm.archiveChoice = .existingEncounter(enc.id)
                        vm.showEncounterPicker = false
                    },
                    onCancel: { vm.showEncounterPicker = false }
                )
            }
            .sheet(isPresented: $vm.showCustomOrganize) {
                if let member = vm.unfiledSessionDocs.first?.member ?? currentDoc.member {
                    OrganizeSheet(
                        member: member, docs: vm.unfiledSessionDocs,
                        isAutoPresented: true,
                        onDone: {
                            vm.showCustomOrganize = false
                            AttachmentActions.registerNonReceiptChange(state: state)
                            dismissReview()
                        },
                        onCancel: { vm.showCustomOrganize = false }
                    )
                }
            }
            .task(id: "\(doc.id.uuidString)-\(doc.storedFileName)") {
                await vm.loadOriginalAndCheckEncryption()
            }
            .onAppear {
                vm.loadCandidates(context: context)
                refreshSuggestionHistory()
                vm.maybeAutoRunAI(context: context, onToast: showToast)
            }
            .onChange(of: vm.currentIndex) { _, _ in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                vm.loadCandidates(context: context)
                refreshSuggestionHistory()
                vm.maybeAutoRunAI(context: context, onToast: showToast)
            }
            .onChange(of: observations.count) { _, _ in
                refreshSuggestionHistory()
            }
            .onChange(of: doc.isReady) { _, ready in
                if ready {
                    vm.loadCandidates(context: context)
                    vm.maybeAutoRunAI(context: context, onToast: showToast)
                }
            }
            .onDisappear {
                vm.saveDraftsOnDisappear(context: context)
            }
        }
    }

    // MARK: - 子区块

    @ViewBuilder
    private func originalRow(doc: MedicalDocument) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { vm.showInlineOriginal.toggle() }
        } label: {
            HStack(spacing: 10) {
                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                    .frame(width: 38, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(DocumentDisplayNaming.title(for: doc))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(2)
                    Text(vm.showInlineOriginal ? "收起原图" : "展开原图对照")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: vm.showInlineOriginal ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)

        if vm.showInlineOriginal {
            if let data = vm.inlineOriginalData {
                DocumentPreview(
                    data: data, mimeType: doc.mimeType,
                    cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-inline",
                    maxPreviewPixelSize: 1600
                )
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.top, 6)
            } else {
                ProgressView("正在加载原图…")
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }

        if vm.isDocEncryptedPDF && doc.recognitionError == nil {
            Button {
                vm.pdfUnlockError = nil
                vm.showPDFUnlockAlert = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: vm.pdfUnlocking ? "hourglass" : "lock.fill")
                    Text(vm.pdfUnlocking ? "正在解锁识别 PDF…" : "PDF 已加密，点这里输入密码解锁查看与识别")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(AppTheme.primary)
            }
            .buttonStyle(.plain)
            .disabled(vm.pdfUnlocking)
            .accessibilityIdentifier("review_unlock_encrypted_pdf")
            if let pdfUnlockError = vm.pdfUnlockError, doc.recognitionError == nil {
                Text(pdfUnlockError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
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
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.subheadline)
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
            Text(vm.visibleCandidateIndices.isEmpty ? "识别结果" : "识别结果（点行可修改）")
        } footer: {
            if !vm.visibleCandidateIndices.isEmpty {
                Text("点「确认指标」保存结果；行尾 × 为忽略。归入就诊请用「保存到」选择去向。")
            }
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

                Menu {
                    Button { vm.addCandidate(of: .observation, context: context) } label: { Label("补一条检验指标", systemImage: "waveform.path.ecg") }
                    Button { vm.addCandidate(of: .medication, context: context) } label: { Label("补一条用药 / 药品", systemImage: "pills") }
                    Button { vm.addCandidate(of: .expense, context: context) } label: { Label("补一条费用金额", systemImage: "yensign.circle") }
                    Button { vm.addCandidate(of: .conditionLink, context: context) } label: { Label("补一条诊断 / 疾病", systemImage: "cross.case") }
                    Divider()
                    Button { vm.addCandidate(of: .documentType, context: context) } label: { Label("改单据类型", systemImage: "doc.text") }
                    Button { vm.addCandidate(of: .date, context: context) } label: { Label("补单据日期", systemImage: "calendar") }
                    Button { vm.addCandidate(of: .hospital, context: context) } label: { Label("补医院名称", systemImage: "building.2") }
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
                Picker("单据类型", selection: Binding<DocumentKind?>(
                    get: { doc.kind },
                    set: { newKind in
                        if let newKind {
                            vm.updateInlineMetadata(date: doc.documentDate, hospital: doc.hospital, kind: newKind, context: context)
                        }
                    }
                )) {
                    if doc.kind == nil {
                        Text("未分类").tag(DocumentKind?.none)
                    }
                    ForEach(DocumentKind.allCases) { Text($0.label).tag(DocumentKind?.some($0)) }
                }
                .labelsHidden()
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
                        vm.showDocMetaEdit = true
                    default:
                        showToast("已确认保存")
                    }
                },
                suggestionHistory: suggestionHistory(for: itemKind),
                suggestionBarModel: keyboardBar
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

    private var inlineArchiveBar: some View {
        @Bindable var vm = vm
        let summary = currentBatchSummary
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primary)
                Text("保存到")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                Menu {
                    Button {
                        vm.archiveChoice = .newEncounter
                        vm.userExplicitlyChoseArchiveTarget = true
                    } label: {
                        Label((summary.hasConflict || vm.lacksVisitClues(summary: summary)) ? "确认是同一次看病，合并归档" : "新建一次看病",
                              systemImage: vm.effectiveArchiveChoice(summary: summary) == .newEncounter ? "checkmark" : "plus.circle")
                    }
                    if !memberEncounters.isEmpty {
                        Divider()
                        ForEach(memberEncounters.prefix(5), id: \.id) { enc in
                            Button {
                                vm.archiveChoice = .existingEncounter(enc.id)
                                vm.userExplicitlyChoseArchiveTarget = true
                            } label: {
                                Label(
                                    "\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")",
                                    systemImage: vm.effectiveArchiveChoice(summary: summary) == .existingEncounter(enc.id) ? "checkmark" : "calendar"
                                )
                            }
                        }
                        if memberEncounters.count > 5 {
                            Button("搜索全部 \(memberEncounters.count) 次看病记录…") {
                                vm.showEncounterPicker = true
                            }
                            .accessibilityIdentifier("search_all_encounters_for_archive")
                        }
                    }
                    Divider()
                    Button { vm.openCustomOrganize(context: context) } label: {
                        Label("修改日期 / 医院后归档…", systemImage: "pencil")
                    }
                    Button {
                        vm.archiveChoice = .leaveInInbox
                        vm.userExplicitlyChoseArchiveTarget = true
                    } label: {
                        Label("先分开保存，稍后再整理",
                              systemImage: vm.effectiveArchiveChoice(summary: summary) == .leaveInInbox ? "checkmark" : "tray")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(vm.archiveTargetTitle(summary: summary, encounters: memberEncounters))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.primary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("inline_archive_target")
                Spacer(minLength: 0)
            }
            if summary.hasConflict || vm.lacksVisitClues(summary: summary) {
                Text(archiveConflictHint(summary: summary))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func archiveConflictHint(summary: ArchiveRepository.BatchSummary) -> String {
        let merged = vm.effectiveArchiveChoice(summary: summary) == .newEncounter
        if summary.hasConflict {
            return merged
                ? "已选择合并为同一次看病；若非同日同院就诊请改为分开保存"
                : "本批日期或医院不同，已默认分开保存，不会混入同一次看病"
        }
        return merged
            ? "已选择合并为同一次看病"
            : "本批全部或部分单据缺少日期/医院，已默认分开保存；若确为同一次看病可手动合并"
    }
}

import ImageIO
import SwiftData
import SwiftUI

struct ReviewSession: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    /// 本次刚导入的一批单据:核对完最后一张后由用户选择如何归档;手动点开单张复查则不弹归档
    let isBatchImport: Bool
}

/// 极简核对页：
/// 第一屏直接呈现识别结果（点击任意项即改、点 × 忽略），顶部只留一行缩略原件预览，
/// 「重扫 / 看原文 / 删除」收进右上角 `···`，底部仅留 1 个悬浮主按钮「没问题，确认保存」。
struct DocumentReviewSheet: View {
    let session: ReviewSession
    var onBatchFinished: (([MedicalDocument]) -> Void)? = nil
    var onSingleFinished: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var conditions: [ConditionTag]
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]
    @State private var indicatorHist: [String: SuggestionHistoryStat] = [:]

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

    @State private var currentIndex: Int
    @State private var deletedIDs = Set<UUID>()
    @State private var analyzing = false
    @State private var candidates: [ParsedCandidate] = []
    @State private var showIgnored = false
    @State private var confirmError: String?
    @State private var showDeleteConfirm = false
    @State private var newlyAddedIndex: Int?
    @State private var aiExtracting = false
    @State private var autoAIAttempted = Set<UUID>()
    @State private var showExternalAI = false
    @State private var showAIChoice = false
    @State private var showAISettingsSheet = false
    @State private var previewTab: PreviewTab?
    @State private var needsReminderPrompt = false

    init(session: ReviewSession,
         onBatchFinished: (([MedicalDocument]) -> Void)? = nil,
         onSingleFinished: (() -> Void)? = nil) {
        self.session = session
        self.onBatchFinished = onBatchFinished
        self.onSingleFinished = onSingleFinished
        let firstPending = session.docs.firstIndex(where: { !$0.isReady })
            ?? session.docs.firstIndex(where: { doc in
                let list = (try? JSONDecoder().decode([ParsedCandidate].self, from: doc.candidatesData ?? Data())) ?? []
                return list.indices.contains { !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0) }
            }) ?? 0
        _currentIndex = State(initialValue: firstPending)
    }

    init(doc: MedicalDocument, onConfirmedAll: (() -> Void)? = nil) {
        self.init(
            session: ReviewSession(docs: [doc], isBatchImport: false),
            onSingleFinished: onConfirmedAll
        )
    }

    private var currentDoc: MedicalDocument { session.docs[currentIndex] }

    private var pendingIndices: [Int] {
        candidates.indices.filter {
            !currentDoc.confirmedIndices.contains($0) && !currentDoc.rejectedIndices.contains($0)
        }
    }

    private var hasMoreInBatch: Bool {
        let repo = ArchiveRepository(context: context)
        return session.docs.indices.contains {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }
    }

    private var remainingBatchCount: Int {
        let repo = ArchiveRepository(context: context)
        return session.docs.indices.filter {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }.count
    }

    private var primaryActionTitle: String {
        if analyzing { return "正在识别…" }
        if aiExtracting { return "AI 正在重读…" }
        if !pendingIndices.isEmpty {
            if hasMoreInBatch {
                return "没问题，确认本张（还剩 \(remainingBatchCount) 张）"
            }
            return "没问题，确认保存"
        }
        return hasMoreInBatch ? "前往下一张 →" : "完成核对 ✓"
    }

    var body: some View {
        @Bindable var doc = currentDoc
        NavigationStack {
            VStack(spacing: 0) {
                if session.docs.count > 1 {
                    HStack(spacing: 8) {
                        Text("第 \(currentIndex + 1) / \(session.docs.count) 张")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                        ProgressView(value: Double(currentIndex + 1), total: Double(session.docs.count))
                            .tint(AppTheme.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                List {
                    // 1. 紧凑单行原件条：不占半屏，点击放大对照原件与识别原文
                    Section {
                        Button {
                            previewTab = .image
                        } label: {
                            HStack(spacing: 12) {
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 44, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.line.opacity(0.4)))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(doc.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(1)
                                    Text(doc.kind?.label ?? "点击查看清晰原件")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Spacer()
                                Label("原图 / 原文", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }

                    if let error = doc.recognitionError {
                        Section("识别未完成") {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Button("重新识别", action: runAnalysis).disabled(analyzing)
                            Button("查看原件后手动补录") {
                                doc.isReady = true
                                doc.recognitionError = nil
                                guard Persistence.save(context) else { return }
                                loadCandidatesForCurrent()
                            }
                        }
                    } else if !doc.isReady {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在本机识别第 \(currentIndex + 1) 张单据…")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .padding(.vertical, 12)
                        }
                    } else {
                        // 2. 识别结果清单：点任意项直接改，点 × 忽略，无需逐条点确认
                        Section {
                            if candidates.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("本机规则暂未提取到明确字段")
                                        .font(.subheadline.weight(.medium))
                                    Text("可点下方「AI 帮我重读」或「手动补一条」，也可直接确认先存档原件。")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                .padding(.vertical, 6)
                            } else {
                                ForEach(candidates.indices, id: \.self) { idx in
                                    if !doc.rejectedIndices.contains(idx) {
                                        CandidateRow(
                                            candidate: $candidates[idx],
                                            isConfirmed: doc.confirmedIndices.contains(idx),
                                            isRejected: false,
                                            startEditing: newlyAddedIndex == idx,
                                            onSaveDraft: { _ = saveDrafts() },
                                            onReject: { setIgnored(idx, true) },
                                            onTapConfirmed: { kind in
                                                switch kind {
                                                case .observation:
                                                    state.toastMessage = "已记入档案，可在「病历 → 指标」中点按修改"
                                                case .expense:
                                                    state.toastMessage = "已记入档案，可在「我的 → 费用与报销」中修改"
                                                case .actionItem:
                                                    state.toastMessage = "已记入档案，可在「我的 → 待办事项」中修改"
                                                case .medication:
                                                    state.toastMessage = "已记入用药记录，可在就诊详情中查看或修改"
                                                default:
                                                    state.toastMessage = "已确认保存；识别不准可点下方「AI 帮我重读」"
                                                }
                                            },
                                            suggestionHistory: suggestionHistory(for: candidates[idx].kind)
                                        )
                                        .id(candidates[idx].id)
                                        .swipeActions(edge: .trailing) {
                                            if !doc.confirmedIndices.contains(idx) {
                                                Button("忽略", role: .destructive) {
                                                    setIgnored(idx, true)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text(candidates.isEmpty ? "识别结果" : "识别结果（点任意项可修改，点 × 忽略）")
                        }

                        // 3. 轻量辅助行：AI 重读与手动补一条并排收纳，把视觉焦点留给识别结果和底部确认按钮
                        Section {
                            HStack(spacing: 10) {
                                if !(doc.ocrText ?? "").isEmpty {
                                    Button {
                                        triggerSmartAI()
                                    } label: {
                                        HStack(spacing: 6) {
                                            if aiExtracting {
                                                ProgressView().controlSize(.small)
                                            } else {
                                                Image(systemName: "sparkles")
                                            }
                                            Text(aiExtracting ? "AI 重读中…" : "AI 帮我重读")
                                                .font(.subheadline.weight(.medium))
                                        }
                                        .foregroundStyle(AppTheme.ink)
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(analyzing || aiExtracting)
                                    .accessibilityHint(AISettingsStore.shared.isAPIReady ? "用已配置的 AI 模型补充提取" : "未配置 API，可选择配置 API 或使用免 Key 手机 AI 帮看")
                                    .accessibilityIdentifier("ai_reread_button")
                                }

                                Menu {
                                    Button { addCandidate(of: .observation) } label: { Label("补一条检验指标", systemImage: "waveform.path.ecg") }
                                    Button { addCandidate(of: .medication) } label: { Label("补一条用药 / 药品", systemImage: "pills") }
                                    Button { addCandidate(of: .expense) } label: { Label("补一条费用金额", systemImage: "yensign.circle") }
                                    Button { addCandidate(of: .conditionLink) } label: { Label("补一条诊断 / 疾病", systemImage: "cross.case") }
                                    Button { addCandidate(of: .actionItem) } label: { Label("补一条复查待办", systemImage: "bell") }
                                    Divider()
                                    Button { addCandidate(of: .documentType) } label: { Label("改单据类型", systemImage: "doc.text") }
                                    Button { addCandidate(of: .date) } label: { Label("补单据日期", systemImage: "calendar") }
                                    Button { addCandidate(of: .hospital) } label: { Label("补医院名称", systemImage: "building.2") }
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

                        if !doc.rejectedIndices.isEmpty {
                            Section {
                                Button {
                                    withAnimation { showIgnored.toggle() }
                                } label: {
                                    HStack {
                                        Text("已忽略 \(doc.rejectedIndices.count) 项")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                        Spacer()
                                        Image(systemName: showIgnored ? "chevron.up" : "chevron.down")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                }
                                .buttonStyle(.plain)

                                if showIgnored {
                                    ForEach(doc.rejectedIndices, id: \.self) { idx in
                                        if idx < candidates.count {
                                            HStack {
                                                Text(candidates[idx].displaySummary)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .strikethrough()
                                                Spacer()
                                                Button("恢复") { setIgnored(idx, false) }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.mini)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .appListBackground()
            }
            .safeAreaInset(edge: .bottom) {
                if doc.isReady {
                    VStack(spacing: 0) {
                        Divider().opacity(0.6)
                        VStack(spacing: 8) {
                            if let confirmError {
                                Text(confirmError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Button {
                                if !pendingIndices.isEmpty {
                                    confirmAll()
                                } else {
                                    handleCurrentDocCompleted()
                                }
                            } label: {
                                Text(primaryActionTitle)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(analyzing || aiExtracting)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)
                    }
                }
            }
            .navigationTitle("核对单据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        guard saveDrafts() else { return }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { runAnalysis() } label: {
                            Label("重新本机识别", systemImage: "arrow.clockwise")
                        }
                        .disabled(analyzing || aiExtracting)
                        Divider()
                        Button(role: .destructive) { showDeleteConfirm = true } label: {
                            Label("删除这张单据", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
            .confirmationDialog("确定删除单据「\(doc.title)」吗？本地原件与未归档识别记录将被移除。",
                                isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除单据", role: .destructive) {
                    let removedID = doc.id
                    guard Persistence.perform(context, { try ArchiveRepository(context: context).deleteDocument(doc) }) else { return }
                    deletedIDs.insert(removedID)
                    handleAfterDelete()
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $previewTab) { tab in
                DocumentComparePreview(doc: doc, initialTab: tab)
            }
            .confirmationDialog("AI 辅助识别", isPresented: $showAIChoice, titleVisibility: .visible) {
                Button("配置 AI API（推荐，一键自动识别）") { showAISettingsSheet = true }
                Button("免 Key 手机 AI App 帮看（实验，需手动复制粘贴）") { showExternalAI = true }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showAISettingsSheet) {
                NavigationStack {
                    AISettingsPage(showsBatchOrganizeLink: false)
                }
            }
            .sheet(isPresented: $showExternalAI) {
                ExternalAIAssistSheet(
                    reviewText: ExternalAIBridgeService.reviewableDocumentText(ocrText: currentDoc.ocrText ?? ""),
                    buildOutboundText: ExternalAIBridgeService.wrapDocumentPrompt(reviewedText:),
                    onImportJSON: { raw in
                        guard saveDrafts() else { throw CocoaError(.fileWriteUnknown) }
                        let aiCands = try ExternalAIBridgeService.parseDocumentReply(raw)
                        let merged = AIService.mergeCandidates(rule: candidates, ai: aiCands)
                        try ArchiveRepository(context: context).saveCandidates(merged, on: currentDoc)
                        candidates = merged
                        newlyAddedIndex = nil
                        return aiCands.count
                    },
                    onDone: { showExternalAI = false }
                )
            }
            .onAppear {
                loadCandidatesForCurrent()
                refreshSuggestionHistory()
                maybeAutoRunAI()
            }
            .onChange(of: currentIndex) { _, _ in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                loadCandidatesForCurrent()
                maybeAutoRunAI()
            }
            .onChange(of: doc.isReady) { _, ready in
                if ready {
                    loadCandidatesForCurrent()
                    maybeAutoRunAI()
                }
            }
        }
    }

    private func triggerSmartAI() {
        if AISettingsStore.shared.isAPIReady {
            runAIExtraction()
        } else {
            showAIChoice = true
        }
    }

    private func addCandidate(of kind: CandidateKind) {
        guard saveDrafts() else { return }
        let fresh: ParsedCandidate
        switch kind {
        case .documentType:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", documentType: currentDoc.kindRaw ?? DocumentKind.other.rawValue)
        case .date:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", dateString: (currentDoc.documentDate ?? Date()).medicalDateString)
        case .hospital:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", hospital: currentDoc.hospital ?? "")
        case .observation:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "", valueText: "")
        case .medication:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "")
        case .expense:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", amountYuan: "")
        case .conditionLink:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "")
        case .actionItem:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "", actionType: ActionKind.followup.rawValue)
        }
        candidates.append(fresh)
        guard saveDrafts() else { return }
        newlyAddedIndex = candidates.count - 1
    }

    private func loadCandidatesForCurrent() {
        candidates = ArchiveRepository(context: context).candidates(of: currentDoc)
        confirmError = nil
        newlyAddedIndex = nil
        showIgnored = false
    }

    private func saveDrafts() -> Bool {
        guard currentDoc.isReady else { return true }
        return Persistence.perform(context) {
            try ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: currentDoc)
        }
    }

    private func setIgnored(_ idx: Int, _ ignored: Bool) {
        guard saveDrafts() else { return }
        if ignored {
            if !currentDoc.rejectedIndices.contains(idx) { currentDoc.rejectedIndices.append(idx) }
        } else {
            currentDoc.rejectedIndices.removeAll { $0 == idx }
        }
        guard Persistence.save(context) else { return }
    }

    private func runAnalysis() {
        guard saveDrafts() else { return }
        analyzing = true
        confirmError = nil
        let target = currentDoc
        DocumentIngestService.recognizeExisting(target, context: context, onFinish: {
            analyzing = false
            if currentDoc.id == target.id { loadCandidatesForCurrent() }
        }, onReady: { _ in
            state.toastMessage = "识别完成，请核对结果"
        })
    }

    private func maybeAutoRunAI() {
        let s = AISettingsStore.shared
        guard s.isAPIReady, s.autoExtractOnScan, currentDoc.isReady,
              !(currentDoc.ocrText ?? "").isEmpty,
              !autoAIAttempted.contains(currentDoc.id) else { return }
        autoAIAttempted.insert(currentDoc.id)
        runAIExtraction()
    }

    private func runAIExtraction() {
        let text = currentDoc.ocrText ?? ""
        guard !text.isEmpty, !aiExtracting else { return }
        guard saveDrafts() else { return }
        aiExtracting = true
        confirmError = nil
        let targetID = currentDoc.id
        Task { @MainActor in
            defer { aiExtracting = false }
            do {
                let result = try await AIService().extractDocument(ocrText: text)
                guard currentDoc.id == targetID else { return }
                let aiCands = AIService.candidates(from: result, provider: "ai:\(AISettingsStore.shared.model)")
                let merged = AIService.mergeCandidates(rule: candidates, ai: aiCands)
                try ArchiveRepository(context: context).saveCandidates(merged, on: currentDoc)
                candidates = merged
                newlyAddedIndex = nil
                state.toastMessage = "AI 已补充提取 \(aiCands.count) 项"
            } catch {
                confirmError = "AI 提取失败：\(error.localizedDescription)"
            }
        }
    }

    private func confirmAll() {
        guard saveDrafts() else { return }
        var overrides: [Int: ParsedCandidate] = [:]
        for idx in candidates.indices {
            overrides[idx] = candidates[idx]
        }
        let hasFutureTodo = pendingIndices.contains { idx in
            guard candidates[idx].kind == .actionItem,
                  let ds = candidates[idx].dateString,
                  let due = ArchiveRepository.parseISODate(ds) else { return false }
            return NotificationService.shouldPromptForReminder(dueDate: due)
        }
        let errors = ArchiveRepository(context: context).confirmAll(on: currentDoc, overrides: overrides)
        if errors.isEmpty {
            confirmError = nil
            newlyAddedIndex = nil
            needsReminderPrompt = needsReminderPrompt || hasFutureTodo
            handleCurrentDocCompleted()
        } else {
            confirmError = "\(errors.count) 项信息不完整：\(errors.values.first ?? "请点开补填或点 × 忽略")"
        }
    }

    private func handleAfterDelete() {
        let repo = ArchiveRepository(context: context)
        if let nextIdx = session.docs.indices.first(where: {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }) ?? session.docs.indices.first(where: {
            !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }) {
            currentIndex = nextIdx
            state.toastMessage = "已删除，继续核对第 \(nextIdx + 1) / \(session.docs.count) 张"
            return
        }
        dismiss()
        if session.isBatchImport {
            let remaining = session.docs.filter { !deletedIDs.contains($0.id) && $0.encounter == nil }
            if remaining.isEmpty {
                state.toastMessage = "单据已删除"
            } else {
                onBatchFinished?(remaining)
            }
        } else {
            state.toastMessage = "单据已删除"
        }
    }

    /// 当前张核对完成:同批还有下一张则原位切换(不退出弹窗),全部完成才关闭并交由用户决定如何归档本批单据
    private func handleCurrentDocCompleted() {
        let repo = ArchiveRepository(context: context)
        if let nextIdx = session.docs.indices.first(where: {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }) {
            let finishedNo = currentIndex + 1
            currentIndex = nextIdx
            state.toastMessage = "第 \(finishedNo) 张已保存，请核对第 \(nextIdx + 1) / \(session.docs.count) 张"
            return
        }
        if needsReminderPrompt {
            needsReminderPrompt = false
            NotificationService.promptForReminderIfNeeded(dueDate: Date(), state: state, context: context)
        }
        dismiss()
        if session.isBatchImport {
            let unfiled = session.docs.filter { !deletedIDs.contains($0.id) && $0.encounter == nil }
            onBatchFinished?(unfiled)
        } else {
            state.toastMessage = "单据已保存"
            onSingleFinished?()
        }
    }
}

/// 单行原件缩略图：后台按 180px 降采样解码并缓存，避免编辑候选时在主线程重复解码几 MB 原图造成掉帧。
private struct DocumentThumbnail: View {
    let storedFileName: String
    let mimeType: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            AppTheme.surface
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: mimeType == "application/pdf" ? "doc.richtext.fill" : "doc.text.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.primary)
            }
        }
        .task(id: storedFileName) {
            guard mimeType.hasPrefix("image/") else {
                image = nil
                return
            }
            let fileName = storedFileName
            let decoded: UIImage? = await Task.detached(priority: .utility) {
                guard let data = DocumentStore().data(for: fileName),
                      let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 180,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                    return UIImage(data: data)
                }
                return UIImage(cgImage: cg)
            }.value
            if !Task.isCancelled {
                image = decoded
            }
        }
    }
}

/// 精简后的单条候选行：默认选中准备确认；点击整行展开编辑，右侧仅 1 个轻量 × 忽略。
struct CandidateRow: View {
    @Binding var candidate: ParsedCandidate
    let isConfirmed: Bool
    let isRejected: Bool
    var startEditing: Bool = false
    let onSaveDraft: () -> Void
    let onReject: () -> Void
    var onTapConfirmed: ((CandidateKind) -> Void)? = nil
    var suggestionHistory: [String: SuggestionHistoryStat] = [:]

    @State private var editing: Bool

    init(candidate: Binding<ParsedCandidate>, isConfirmed: Bool, isRejected: Bool,
         startEditing: Bool = false, onSaveDraft: @escaping () -> Void, onReject: @escaping () -> Void,
         onTapConfirmed: ((CandidateKind) -> Void)? = nil,
         suggestionHistory: [String: SuggestionHistoryStat] = [:]) {
        self._candidate = candidate
        self.isConfirmed = isConfirmed
        self.isRejected = isRejected
        self.startEditing = startEditing
        self.onSaveDraft = onSaveDraft
        self.onReject = onReject
        self.suggestionHistory = suggestionHistory
        self.onTapConfirmed = onTapConfirmed
        _editing = State(initialValue: startEditing)
    }

    private var kindLabel: String {
        switch candidate.kind {
        case .documentType: "类型"
        case .date: "日期"
        case .hospital: "医院"
        case .observation: "指标"
        case .expense: "费用"
        case .conditionLink: "诊断"
        case .actionItem: "待办"
        case .medication: "用药"
        }
    }

    private var isAbnormal: Bool {
        candidate.flag == "↑" || candidate.flag == "↓"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if isConfirmed {
                        onTapConfirmed?(candidate.kind)
                    } else {
                        if editing { onSaveDraft() }
                        withAnimation(.easeInOut(duration: 0.18)) { editing.toggle() }
                    }
                } label: {
                    HStack(spacing: 8) {
                        BadgeView(
                            text: kindLabel,
                            tint: isAbnormal ? .red : (candidate.kind == .observation ? .blue : AppTheme.primary)
                        )
                        Text(candidate.displaySummary.isEmpty ? "点击填写内容" : candidate.displaySummary)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(candidate.displaySummary.isEmpty ? AppTheme.secondary : (isAbnormal ? .red : AppTheme.ink))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isConfirmed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button {
                        onReject()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("忽略此项")
                }
            }

            if !isConfirmed && !isRejected && editing {
                VStack(alignment: .leading, spacing: 8) {
                    editFields
                    HStack {
                        Spacer()
                        Button("收起") {
                            onSaveDraft()
                            withAnimation { editing = false }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var editFields: some View {
        switch candidate.kind {
        case .documentType:
            Picker("单据类型", selection: Binding(
                get: { DocumentKind(rawValue: candidate.documentType ?? "") ?? .other },
                set: { candidate.documentType = $0.rawValue }
            )) {
                ForEach(DocumentKind.allCases) { Text($0.label).tag($0) }
            }
        case .date:
            DatePicker(
                "单据日期",
                selection: Binding(
                    get: { candidate.dateString.flatMap(ArchiveRepository.parseISODate) ?? Date() },
                    set: { candidate.dateString = $0.medicalDateString }
                ),
                displayedComponents: .date
            )
        case .observation:
            SmartSuggestField(placeholder: "指标名称", text: binding(\.name), kind: .indicator, history: suggestionHistory)
            HStack {
                ObservationValueTextField(title: "数值或定性结果", numeric: binding(\.valueNumeric), text: binding(\.valueText))
                TextField("单位", text: binding(\.unit))
            }
            HStack {
                ObservationValueTextField(title: "参考下限", numeric: binding(\.referenceLow), text: .constant(nil), keyboard: .decimalPad)
                ObservationValueTextField(title: "参考上限", numeric: binding(\.referenceHigh), text: .constant(nil), keyboard: .decimalPad)
            }
        case .expense:
            TextField("总费用(元)", text: binding(\.amountYuan)).keyboardType(.decimalPad)
            HStack {
                TextField("自付(元)", text: binding(\.selfPayYuan)).keyboardType(.decimalPad)
                TextField("医保(元)", text: binding(\.insurancePaidYuan)).keyboardType(.decimalPad)
            }
        case .hospital:
            SmartSuggestField(placeholder: "医院", text: binding(\.hospital), kind: .hospital, history: suggestionHistory)
        case .conditionLink:
            SmartSuggestField(placeholder: "疾病名称", text: binding(\.name), kind: .condition, history: suggestionHistory)
        case .actionItem:
            TextField("待办事项(如 3个月后复查)", text: binding(\.name))
            Picker("待办类型", selection: Binding(
                get: { ActionKind(rawValue: candidate.actionType ?? "") ?? .followup },
                set: { candidate.actionType = $0.rawValue }
            )) {
                ForEach(ActionKind.allCases) { Text($0.label).tag($0) }
            }
            Toggle("有截止日期", isOn: Binding(
                get: { candidate.dateString != nil },
                set: { candidate.dateString = $0 ? (candidate.dateString ?? Date().medicalDateString) : nil }
            ))
            if candidate.dateString != nil {
                DatePicker(
                    "截止日期",
                    selection: Binding(
                        get: { candidate.dateString.flatMap(ArchiveRepository.parseISODate) ?? Date() },
                        set: { candidate.dateString = $0.medicalDateString }
                    ),
                    displayedComponents: .date
                )
            }
        case .medication:
            TextField("药品名称（如 盐酸二甲双胍缓释片）", text: binding(\.name))
            HStack {
                TextField("每次剂量（如 0.5g）", text: binding(\.dosage))
                TextField("频次与用法（如 每日2次 口服）", text: binding(\.frequency))
            }
            TextField("疗程（可选，如 7天）", text: binding(\.durationText))
        }
    }

    private func binding(_ keyPath: WritableKeyPath<ParsedCandidate, String?>) -> Binding<String> {
        Binding(get: { candidate[keyPath: keyPath] ?? "" },
                set: { candidate[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ParsedCandidate, T?>) -> Binding<T?> {
        Binding(get: { candidate[keyPath: keyPath] },
                set: { candidate[keyPath: keyPath] = $0 })
    }
}

/// 指标数值与参考范围输入框：聚焦编辑期间保留本地草稿（如 "3."、"0.05"、"<"、"<="），
/// 不因每次按键立即格式化回写而吞掉小数点或比较符，失焦后再同步规范化文本。
private struct ObservationValueTextField: View {
    let title: String
    @Binding var numeric: Double?
    @Binding var text: String?
    var keyboard: UIKeyboardType = .default

    @State private var draft = ""
    @FocusState private var focused: Bool

    private var upstream: String { text ?? numeric?.cleanNumberString ?? "" }

    var body: some View {
        TextField(title, text: $draft)
            .keyboardType(keyboard)
            .focused($focused)
            .onAppear { draft = upstream }
            .onChange(of: upstream) { _, newValue in
                if !focused { draft = newValue }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { draft = upstream }
            }
            .onChange(of: draft) { _, raw in
                if keyboard == .decimalPad {
                    let trimmed = raw.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        numeric = nil
                    } else if let value = Double(trimmed), value.isFinite {
                        numeric = value
                    }
                } else {
                    let parsed = ObservationValueParser.parse(raw)
                    numeric = parsed.numeric
                    text = parsed.text
                }
            }
    }
}

enum PreviewTab: Int, Identifiable {
    case image = 0
    case text = 1
    var id: Int { rawValue }
}

/// 原件与识别原文同屏切换:核对错漏时无需反复开关两个弹窗,原文支持选中复制
private struct DocumentComparePreview: View {
    let doc: MedicalDocument
    let initialTab: PreviewTab
    @Environment(\.dismiss) private var dismiss
    @State private var tab: PreviewTab

    init(doc: MedicalDocument, initialTab: PreviewTab) {
        self.doc = doc
        self.initialTab = initialTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !(doc.ocrText ?? "").isEmpty {
                    Picker("查看方式", selection: $tab) {
                        Text("原件图片").tag(PreviewTab.image)
                        Text("识别原文").tag(PreviewTab.text)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                if tab == .image || (doc.ocrText ?? "").isEmpty {
                    DocumentPreview(data: DocumentStore().data(for: doc.storedFileName), mimeType: doc.mimeType)
                        .padding(12)
                } else {
                    ScrollView {
                        Text(doc.ocrText ?? "")
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
            .background(AppTheme.bg)
            .navigationTitle("原件与识别对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

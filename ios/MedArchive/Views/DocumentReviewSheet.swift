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

    init(session: ReviewSession,
         onBatchFinished: (([MedicalDocument]) -> Void)? = nil,
         onSingleFinished: (() -> Void)? = nil) {
        self.session = session
        self.onBatchFinished = onBatchFinished
        self.onSingleFinished = onSingleFinished
        let mid: UUID = (session.docs.first?.member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _conditions = Query(filter: #Predicate<ConditionTag> { $0.isActive })
        let firstPending = session.docs.firstIndex(where: { !$0.isReady })
            ?? session.docs.firstIndex(where: { doc in
                let list = (try? JSONDecoder().decode([ParsedCandidate].self, from: doc.candidatesData ?? Data())) ?? []
                return list.indices.contains {
                    list[$0].kind != .actionItem && !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0)
                }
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
            candidates[$0].kind != .actionItem
                && !currentDoc.confirmedIndices.contains($0) && !currentDoc.rejectedIndices.contains($0)
        }
    }

    private var visibleCandidateIndices: [Int] {
        candidates.indices.filter {
            candidates[$0].kind != .actionItem && !currentDoc.rejectedIndices.contains($0)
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
        @Bindable var state = state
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
                            if visibleCandidateIndices.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("本机规则暂未提取到明确字段")
                                        .font(.subheadline.weight(.medium))
                                    Text("可点下方「AI 帮我重读」或「手动补一条」，也可直接确认先存档原件。")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                .padding(.vertical, 6)
                            } else {
                                ForEach(visibleCandidateIndices, id: \.self) { idx in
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
                        } header: {
                            Text(visibleCandidateIndices.isEmpty ? "识别结果" : "识别结果（点任意项可修改，点 × 忽略）")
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

                        let visibleRejected = doc.rejectedIndices.filter {
                            $0 < candidates.count && candidates[$0].kind != .actionItem
                        }
                        if !visibleRejected.isEmpty {
                            Section {
                                Button {
                                    withAnimation { showIgnored.toggle() }
                                } label: {
                                    HStack {
                                        Text("已忽略 \(visibleRejected.count) 项")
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
                                    ForEach(visibleRejected, id: \.self) { idx in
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
            .toast($state.toastMessage)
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
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showAISettingsSheet = false }
                                    .accessibilityIdentifier("close_ai_settings_sheet")
                            }
                        }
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
                refreshSuggestionHistory()
                maybeAutoRunAI()
            }
            .onChange(of: observations.count) { _, _ in
                refreshSuggestionHistory()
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
            return
        }
        candidates.append(fresh)
        guard saveDrafts() else { return }
        newlyAddedIndex = candidates.count - 1
    }

    private func loadCandidatesForCurrent() {
        candidates = ArchiveRepository(context: context).candidates(of: currentDoc)
        // 旧版单据可能包含待办候选：自动并入已忽略，避免待办功能移除后老单据一直卡在「待核对」
        let legacyTodoIndices = candidates.indices.filter {
            candidates[$0].kind == .actionItem && !currentDoc.rejectedIndices.contains($0)
        }
        if !legacyTodoIndices.isEmpty {
            currentDoc.rejectedIndices.append(contentsOf: legacyTodoIndices)
            currentDoc.rejectedIndices.sort()
            _ = Persistence.save(context)
        }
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
        let errors = ArchiveRepository(context: context).confirmAll(on: currentDoc, overrides: overrides)
        if errors.isEmpty {
            confirmError = nil
            newlyAddedIndex = nil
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

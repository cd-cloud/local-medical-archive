import SwiftData
import SwiftUI

struct ReviewSession: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    /// 本次刚导入的一批单据:核对完最后一张后由用户选择如何归档;手动点开单张复查则不弹归档
    let isBatchImport: Bool
}

/// 极简核对页：
/// 第一屏直接呈现识别结果（异常与关键信息置顶、正常指标默认折叠，点未确认项即改、点 × 忽略），
/// 顶部可页内展开原图对照，底部内嵌「保存到」归档去向与「确认并记为一次看病」主按钮一步完成归档。
struct DocumentReviewSheet: View {
    let session: ReviewSession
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
    @State private var closingAfterDeletingCurrent = false
    @State private var analyzing = false
    @State private var candidates: [ParsedCandidate] = []
    @State private var showIgnored = false
    @State private var confirmError: String?
    @State private var showDeleteConfirm = false
    @State private var newlyAddedIndex: Int?
    @State private var aiExtracting = false
    @State private var autoAIAttempted = Set<UUID>()
    @State private var previewTab: PreviewTab?
    @State private var showInlineOriginal = false
    @State private var inlineOriginalData: Data?
    @State private var showNormalObs = false
    @State private var archiveChoice: ArchiveTarget = .newEncounter
    @State private var showCustomOrganize = false
    @State private var showDocMetaEdit = false
    @State private var showEncounterPicker = false
    @State private var isDocEncryptedPDF = false
    @State private var pdfPassword = ""
    @State private var pdfUnlocking = false
    @State private var pdfUnlockError: String?
    @State private var showPDFUnlockAlert = false

    enum ArchiveTarget: Hashable {
        case newEncounter
        case existingEncounter(UUID)
        case leaveInInbox
    }

    init(session: ReviewSession,
         onSingleFinished: (() -> Void)? = nil) {
        self.session = session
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

    private func isAbnormal(_ cand: ParsedCandidate) -> Bool {
        ObservationAbnormality.isAbnormal(cand)
    }

    /// 手动补录或刚新增的条目必须固定在显眼位置展开，绝不吞进「正常指标」折叠区
    private func shouldPin(_ idx: Int) -> Bool {
        idx == newlyAddedIndex || candidates[idx].provider == "manual_add"
    }

    /// 关键信息（类型/日期/医院/费用）、手动新增、异常指标、用药与诊断优先展示。
    /// 各段条件严格互斥：指标类（手动新增/异常）与非指标类（用药/诊断）分开收集，避免同一 idx 重复进入 ForEach。
    private var prioritizedIndices: [Int] {
        let keyKinds: [CandidateKind] = [.documentType, .date, .hospital, .expense]
        var out: [Int] = []
        for kind in keyKinds {
            out.append(contentsOf: visibleCandidateIndices.filter { candidates[$0].kind == kind })
        }
        out.append(contentsOf: visibleCandidateIndices.filter {
            candidates[$0].kind == .observation && (shouldPin($0) || isAbnormal(candidates[$0]))
        })
        let nonObservations = visibleCandidateIndices.filter {
            !keyKinds.contains(candidates[$0].kind) && candidates[$0].kind != .observation
        }
        out.append(contentsOf: nonObservations.filter { shouldPin($0) })
        out.append(contentsOf: nonObservations.filter { !shouldPin($0) })
        return out
    }

    private var normalObservationIndices: [Int] {
        visibleCandidateIndices.filter {
            candidates[$0].kind == .observation && !shouldPin($0) && !isAbnormal(candidates[$0])
        }
    }

    private var memberEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var unfiledSessionDocs: [MedicalDocument] {
        session.docs.filter { !deletedIDs.contains($0.id) && $0.encounter == nil }
    }

    private var currentBatchSummary: ArchiveRepository.BatchSummary {
        ArchiveRepository(context: context).summarizeBatch(unfiledSessionDocs)
    }

    /// 候选确认前 doc.documentDate / doc.hospital 尚未写入，回退读取未忽略的日期/医院候选用于预览
    private var currentCandidateDate: Date? {
        if let d = currentDoc.documentDate { return d }
        return candidates.indices
            .first(where: { !currentDoc.rejectedIndices.contains($0) && candidates[$0].kind == .date })
            .flatMap { candidates[$0].dateString }
            .flatMap(ArchiveRepository.parseISODate)
    }

    private var currentCandidateHospital: String? {
        if let h = currentDoc.hospital, !h.isEmpty { return h }
        return candidates.indices
            .first(where: { !currentDoc.rejectedIndices.contains($0) && candidates[$0].kind == .hospital })
            .flatMap { candidates[$0].hospital?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private var archiveTargetTitle: String {
        let summary = currentBatchSummary
        switch archiveChoice {
        case .newEncounter:
            let dateStr = (summary.date ?? currentCandidateDate)?.medicalDateString
            let hospital = summary.hospital ?? currentCandidateHospital
            let parts = [dateStr, hospital].compactMap { $0 }
            return parts.isEmpty ? "新建一次看病" : "新建看病 · \(parts.joined(separator: " · "))"
        case .existingEncounter(let id):
            guard let enc = memberEncounters.first(where: { $0.id == id }) else { return "选择已有看病记录" }
            return "并入：\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")"
        case .leaveInInbox:
            return "留在待整理（稍后归档）"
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
                return "确认本张（还剩 \(remainingBatchCount) 张）"
            }
            if session.isBatchImport {
                switch archiveChoice {
                case .newEncounter: return "确认并记为一次看病"
                case .existingEncounter: return "确认并并入看病记录"
                case .leaveInInbox: return "确认保存（留在待整理）"
                }
            }
            return "确认保存"
        }
        if hasMoreInBatch { return "前往下一张 →" }
        return session.isBatchImport ? "完成核对并归档" : "完成核对 ✓"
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
                        Spacer(minLength: 8)
                        if canMergeWithPrevious {
                            Button {
                                mergeWithPrevious()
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

                List {
                    // 1. 原件条：整行单一动作（页内展开/收起原图对照），全屏与原文收进右上角「···」避免图标拥挤
                    Section {
                        Button {
                            withAnimation(.easeInOut(duration: 0.22)) { showInlineOriginal.toggle() }
                        } label: {
                            HStack(spacing: 10) {
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 38, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(2)
                                    Text(showInlineOriginal ? "收起原图" : "展开原图对照")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: showInlineOriginal ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)

                        if showInlineOriginal {
                            if let inlineOriginalData {
                                DocumentPreview(data: inlineOriginalData, mimeType: doc.mimeType)
                                    .frame(height: 300)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .padding(.top, 6)
                            } else {
                                ProgressView("正在加载原图…")
                                    .frame(maxWidth: .infinity, minHeight: 120)
                            }
                        }

                        if isDocEncryptedPDF && doc.recognitionError == nil {
                            Button {
                                pdfUnlockError = nil
                                showPDFUnlockAlert = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: pdfUnlocking ? "hourglass" : "lock.fill")
                                    Text(pdfUnlocking ? "正在解锁识别 PDF…" : "PDF 已加密，点这里输入密码解锁查看与识别")
                                        .font(.caption.weight(.medium))
                                }
                                .foregroundStyle(AppTheme.primary)
                            }
                            .buttonStyle(.plain)
                            .disabled(pdfUnlocking)
                            .accessibilityIdentifier("review_unlock_encrypted_pdf")
                            if let pdfUnlockError, doc.recognitionError == nil {
                                Text(pdfUnlockError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }

                    if let error = doc.recognitionError {
                        Section("识别未完成") {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            if isDocEncryptedPDF {
                                SecureField("PDF 打开密码（如身份证后6位或手机号）", text: $pdfPassword)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .accessibilityIdentifier("pdf_password_field")
                                if let pdfUnlockError {
                                    Text(pdfUnlockError).font(.caption).foregroundStyle(.red)
                                }
                                Button {
                                    unlockCurrentPDF()
                                } label: {
                                    HStack {
                                        if pdfUnlocking { ProgressView().controlSize(.small) }
                                        Text(pdfUnlocking ? "正在解锁识别…" : "解锁并识别 PDF")
                                    }
                                }
                                .disabled(pdfPassword.isEmpty || pdfUnlocking)
                                .accessibilityIdentifier("unlock_pdf_button")
                            } else {
                                Button("重新识别", action: runAnalysis).disabled(analyzing)
                            }
                            Button("查看原件后手动补录") {
                                guard Persistence.update(context, {
                                    doc.isReady = true
                                    doc.recognitionError = nil
                                }) else { return }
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
                        // 2. 识别结果清单：关键信息与异常置顶，正常指标默认折叠
                        Section {
                            if visibleCandidateIndices.isEmpty {
                                // 手写病历、CT/B超胶片等无文字字段的单据：直接给出三行基本信息简表，免去连开三次「手动补一条」
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("未自动读出文字字段，补一下基本信息即可归档留底（也可点下方「手动补一条」记指标或费用）")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)

                                    HStack {
                                        Text("单据类型").font(.subheadline)
                                        Spacer()
                                        Picker("单据类型", selection: Binding(
                                            get: { doc.kind ?? .outpatientRecord },
                                            set: { doc.kind = $0; _ = Persistence.save(context) }
                                        )) {
                                            ForEach(DocumentKind.allCases) { Text($0.label).tag($0) }
                                        }
                                        .labelsHidden()
                                        .accessibilityIdentifier("empty_doc_kind_picker")
                                    }
                                    Divider()
                                    DatePicker(
                                        "单据日期",
                                        selection: Binding(
                                            get: { doc.documentDate ?? Date() },
                                            set: { doc.documentDate = $0; _ = Persistence.save(context) }
                                        ),
                                        displayedComponents: .date
                                    )
                                    .font(.subheadline)
                                    Divider()
                                    SmartSuggestField(
                                        placeholder: "医院或机构（可选）",
                                        text: Binding(
                                            get: { doc.hospital ?? "" },
                                            set: { doc.hospital = $0.nilIfEmpty; _ = Persistence.save(context) }
                                        ),
                                        kind: .hospital,
                                        history: hospitalHist
                                    )
                                    .accessibilityIdentifier("empty_doc_hospital_field")
                                }
                                .padding(.vertical, 4)
                            } else {
                                ForEach(prioritizedIndices, id: \.self) { idx in
                                    candidateRow(for: idx, doc: doc)
                                }
                                if !normalObservationIndices.isEmpty {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.2)) { showNormalObs.toggle() }
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                                .font(.subheadline)
                                            Text(showNormalObs ? "收起 \(normalObservationIndices.count) 项正常指标" : "另有 \(normalObservationIndices.count) 项正常指标")
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(AppTheme.ink)
                                            Spacer()
                                            Text(showNormalObs ? "收起" : "展开查看")
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.primary)
                                            Image(systemName: showNormalObs ? "chevron.up" : "chevron.down")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.secondary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("toggle_normal_observations")

                                    if showNormalObs {
                                        ForEach(normalObservationIndices, id: \.self) { idx in
                                            candidateRow(for: idx, doc: doc)
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text(visibleCandidateIndices.isEmpty ? "识别结果" : "识别结果（点任意项可修改）")
                        }

                        // 3. 轻量辅助行：仅在已配置 AI 时展示「AI 帮我重读」，避免向普通用户暴露极客配置
                        Section {
                            HStack(spacing: 10) {
                                if AISettingsStore.shared.isAPIReady && !(doc.ocrText ?? "").isEmpty {
                                    Button {
                                        runAIExtraction()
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
                                    .accessibilityHint("用已配置的 AI 模型补充提取")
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
                            if session.isBatchImport {
                                inlineArchiveBar
                            }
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
                            .accessibilityIdentifier("confirm_review_button")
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
                        Button { previewTab = .image } label: {
                            Label("全屏 / 原文对照", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .accessibilityIdentifier("open_compare_preview")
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
            .alert("解锁加密 PDF", isPresented: $showPDFUnlockAlert) {
                SecureField("PDF 打开密码（如身份证后6位）", text: $pdfPassword)
                Button("取消", role: .cancel) {}
                Button("解锁并识别") { unlockCurrentPDF() }
                    .disabled(pdfPassword.isEmpty)
            } message: {
                Text("密码仅在本机用于解密这份 PDF，不会上传。")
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
            .sheet(isPresented: $showDocMetaEdit, onDismiss: {
                loadCandidatesForCurrent()
            }) {
                DocumentMetaEditSheet(doc: currentDoc) { showDocMetaEdit = false }
            }
            .sheet(isPresented: $showEncounterPicker) {
                EncounterPickerSheet(
                    title: "并入哪次看病？",
                    encounters: memberEncounters,
                    onPick: { enc in
                        archiveChoice = .existingEncounter(enc.id)
                        showEncounterPicker = false
                    },
                    onCancel: { showEncounterPicker = false }
                )
            }
            .sheet(isPresented: $showCustomOrganize) {
                if let member = unfiledSessionDocs.first?.member ?? currentDoc.member {
                    OrganizeSheet(
                        member: member, docs: unfiledSessionDocs,
                        isAutoPresented: true,
                        onDone: {
                            showCustomOrganize = false
                            state.selectedTab = .records
                            state.recordsSubTab = .encounters
                            state.recordsPath = []
                            dismiss()
                        },
                        onCancel: { showCustomOrganize = false }
                    )
                }
            }
            .task(id: "\(doc.id.uuidString)-\(doc.storedFileName)") {
                let stored = doc.storedFileName
                let mime = doc.mimeType
                inlineOriginalData = nil
                pdfPassword = ""
                pdfUnlockError = nil
                let loaded = await Task.detached(priority: .userInitiated) {
                    DocumentStore().data(for: stored)
                }.value
                guard !Task.isCancelled else { return }
                inlineOriginalData = loaded
                if let loaded, mime == "application/pdf" {
                    isDocEncryptedPDF = OCRService.isLockedPDF(data: loaded)
                } else {
                    isDocEncryptedPDF = false
                }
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
            .onDisappear {
                saveDraftsOnDisappear()
            }
        }
    }

    @ViewBuilder
    private func candidateRow(for idx: Int, doc: MedicalDocument) -> some View {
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
                    state.toastMessage = "已记入用药记录，可在对应看病记录中查看"
                case .date, .hospital, .documentType:
                    showDocMetaEdit = true
                default:
                    state.toastMessage = "已确认保存"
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

    /// 内嵌「保存到」归档行：核对与归档一步完成，默认按单据日期/医院新建看病，也可并入已有记录或留在待整理
    private var inlineArchiveBar: some View {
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
                    Button { archiveChoice = .newEncounter } label: {
                        Label("新建一次看病", systemImage: archiveChoice == .newEncounter ? "checkmark" : "plus.circle")
                    }
                    if !memberEncounters.isEmpty {
                        Divider()
                        ForEach(memberEncounters.prefix(5)) { enc in
                            Button { archiveChoice = .existingEncounter(enc.id) } label: {
                                Label(
                                    "\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")",
                                    systemImage: archiveChoice == .existingEncounter(enc.id) ? "checkmark" : "calendar"
                                )
                            }
                        }
                        if memberEncounters.count > 5 {
                            Button("搜索全部 \(memberEncounters.count) 次看病记录…") {
                                showEncounterPicker = true
                            }
                            .accessibilityIdentifier("search_all_encounters_for_archive")
                        }
                    }
                    Divider()
                    Button { openCustomOrganize() } label: {
                        Label("修改日期 / 医院后归档…", systemImage: "pencil")
                    }
                    Button { archiveChoice = .leaveInInbox } label: {
                        Label("先放一边，留在待整理", systemImage: archiveChoice == .leaveInInbox ? "checkmark" : "tray")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(archiveTargetTitle)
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
            if summary.hasConflict {
                Text("本批单据日期或医院不一致，如非同一次看病，建议先放一边后分批归档")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 修改日期/医院后归档：先把当前页未确认候选写入正式档案（校验失败则留在核对页提示），绝不跳过确认直接归档
    private func openCustomOrganize() {
        let repo = ArchiveRepository(context: context)
        if !pendingIndices.isEmpty {
            guard saveDrafts() else { return }
            var overrides: [Int: ParsedCandidate] = [:]
            for idx in candidates.indices { overrides[idx] = candidates[idx] }
            let errors = repo.confirmAll(on: currentDoc, overrides: overrides)
            if !errors.isEmpty {
                confirmError = "\(errors.count) 项信息不完整：\(errors.values.first ?? "请点开补填或点 × 忽略")"
                return
            }
            confirmError = nil
            newlyAddedIndex = nil
        }
        let otherUnreviewed = unfiledSessionDocs.filter { $0.id != currentDoc.id && !repo.isReviewComplete($0) }
        guard otherUnreviewed.isEmpty else {
            confirmError = "本批还有 \(otherUnreviewed.count) 张未核对单据，请先逐张确认后再修改日期/医院归档"
            return
        }
        showCustomOrganize = true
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
            _ = Persistence.update(context) {
                currentDoc.rejectedIndices.append(contentsOf: legacyTodoIndices)
                currentDoc.rejectedIndices.sort()
            }
        }
        confirmError = nil
        newlyAddedIndex = nil
        showIgnored = false
        showNormalObs = false
    }

    private func saveDrafts() -> Bool {
        guard currentDoc.isReady else { return true }
        return Persistence.perform(context) {
            try ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: currentDoc)
        }
    }

    /// 手势下拉关闭弹窗时也保存未收起的编辑草稿；若当前张刚被删除并正在关闭则直接跳过，避免访问已删除对象
    private func saveDraftsOnDisappear() {
        guard !closingAfterDeletingCurrent, session.docs.indices.contains(currentIndex) else { return }
        let doc = session.docs[currentIndex]
        guard !deletedIDs.contains(doc.id), doc.modelContext != nil else { return }
        _ = saveDrafts()
    }

    private func setIgnored(_ idx: Int, _ ignored: Bool) {
        guard saveDrafts() else { return }
        guard Persistence.update(context, {
            if ignored {
                if !currentDoc.rejectedIndices.contains(idx) { currentDoc.rejectedIndices.append(idx) }
            } else {
                currentDoc.rejectedIndices.removeAll { $0 == idx }
            }
        }) else { return }
    }

    private func unlockCurrentPDF() {
        guard !pdfPassword.isEmpty, !pdfUnlocking else { return }
        pdfUnlocking = true
        pdfUnlockError = nil
        let target = currentDoc
        let targetID = target.id
        let password = pdfPassword
        DocumentIngestService.unlockAndRecognize(
            target, password: password, context: context,
            onResult: { ok, err in
                pdfUnlocking = false
                // 替换原件成功时 storedFileName 变化会触发 .task 后台重算锁定状态并清空密码；
                // 同哈希未替换原件时保留 isDocEncryptedPDF 与已输入密码，OCR 若失败可直接重试
                if !ok, currentDoc.id == targetID {
                    pdfUnlockError = err
                }
            },
            onReady: { _ in state.toastMessage = "PDF 已解锁并完成识别" }
        )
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
                let guardState = ContextChangeGuard(context)
                do {
                    try ArchiveRepository(context: context).saveCandidates(merged, on: currentDoc)
                } catch {
                    guardState.undo(on: context)
                    throw error
                }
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

    private var canMergeWithPrevious: Bool {
        guard session.docs.count > 1, currentIndex > 0, !analyzing, !aiExtracting, currentDoc.isReady else { return false }
        let prevDoc = session.docs[currentIndex - 1]
        guard prevDoc.isReady && !deletedIDs.contains(prevDoc.id) && !deletedIDs.contains(currentDoc.id) else { return false }
        if let pm = prevDoc.member, let cm = currentDoc.member, pm.id != cm.id { return false }
        if let pe = prevDoc.encounter, let ce = currentDoc.encounter, pe.id != ce.id { return false }
        return true
    }

    /// 同一份多页报告：把当前张并入上一张，候选合并后只需核对一次即可整批归档
    private func mergeWithPrevious() {
        guard canMergeWithPrevious, saveDrafts() else { return }
        let source = currentDoc
        let target = session.docs[currentIndex - 1]
        let sourceID = source.id
        let targetID = target.id
        let targetIndex = currentIndex - 1
        if Persistence.perform(context, {
            try ArchiveRepository(context: context).mergeDocument(source, into: target)
        }) {
            deletedIDs.insert(sourceID)
            autoAIAttempted.remove(targetID)
            currentIndex = targetIndex
            loadCandidatesForCurrent()
            state.toastMessage = "已与上一张合并为同一份单据"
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
        closingAfterDeletingCurrent = true
        let remaining = unfiledSessionDocs
        if session.isBatchImport && !remaining.isEmpty {
            finishBatchArchive(unfiled: remaining, deletedLastDoc: true)
        } else {
            state.toastMessage = "单据已删除"
            dismiss()
        }
    }

    /// 当前张核对完成：同批还有下一张则原位切换；最后一张按内嵌「保存到」选择一步完成归档，不再二次弹窗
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
        let unfiled = unfiledSessionDocs
        guard session.isBatchImport, !unfiled.isEmpty else {
            dismiss()
            if !session.isBatchImport {
                state.toastMessage = "单据已保存"
                onSingleFinished?()
            }
            return
        }
        finishBatchArchive(unfiled: unfiled, deletedLastDoc: false)
    }

    private func finishBatchArchive(unfiled: [MedicalDocument], deletedLastDoc: Bool) {
        let repo = ArchiveRepository(context: context)
        guard let member = unfiled.first?.member else {
            dismiss()
            return
        }
        let summary = repo.summarizeBatch(unfiled)
        let prefix = deletedLastDoc ? "单据已删除，其余已核对单据" : "已确认并"
        switch archiveChoice {
        case .newEncounter:
            let draft = OrganizeDraft(
                date: summary.date ?? unfiled.compactMap(\.documentDate).first ?? Date(),
                hospital: summary.hospital ?? unfiled.compactMap(\.hospital).first,
                diagnosis: summary.diagnosis
            )
            if Persistence.perform(context, { _ = try repo.organize(documents: unfiled, member: member, draft: draft) }) {
                state.toastMessage = "\(prefix)记为一次看病"
                state.selectedTab = .records
                state.recordsSubTab = .encounters
                state.recordsPath = []
                dismiss()
            }
        case .existingEncounter(let encID):
            if Persistence.perform(context, { _ = try repo.organize(documents: unfiled, member: member, draft: OrganizeDraft(encounterID: encID)) }) {
                state.toastMessage = "\(prefix)并入看病记录"
                state.selectedTab = .records
                state.recordsSubTab = .encounters
                state.recordsPath = []
                dismiss()
            }
        case .leaveInInbox:
            state.toastMessage = deletedLastDoc ? "单据已删除，其余已核对单据留在待整理" : "已保存，留在待整理可随时归档"
            dismiss()
        }
    }
}

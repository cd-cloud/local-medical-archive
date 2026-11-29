import SwiftData
import SwiftUI

struct ReviewSession: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    /// 本次刚导入的一批单据:核对完最后一张后由用户选择如何归档;手动点开单张复查则不弹归档
    let isBatchImport: Bool
}

struct DocumentReviewSheet: View {
    let session: ReviewSession
    var onBatchFinished: (([MedicalDocument]) -> Void)? = nil
    var onSingleFinished: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @State private var currentIndex: Int
    @State private var tab = 0
    @State private var analyzing = false
    @State private var candidates: [ParsedCandidate] = []
    @State private var showIgnored = false
    @State private var showInlinePreview = true
    @State private var confirmError: String?
    @State private var showDeleteConfirm = false
    @State private var newlyAddedIndex: Int?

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
                        Text("核对完自动切下一张")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                Picker("查看方式", selection: $tab) {
                    Text("识别候选(\(pendingIndices.count))").tag(0)
                    Text("原件预览").tag(1)
                    Text("识别原文").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(12)

                if tab == 0 {
                    List {
                        Section {
                            DisclosureGroup("原件对照（点这里展开/收起）", isExpanded: $showInlinePreview) {
                                VStack(spacing: 6) {
                                    DocumentPreview(data: DocumentStore().data(for: doc.storedFileName), mimeType: doc.mimeType)
                                        .frame(height: 210)
                                    Button("全屏查看原件 ↗") { tab = 1 }
                                        .buttonStyle(.plain)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.primary)
                                }
                                .padding(.vertical, 4)
                            }
                            .font(.caption)
                        }

                        if !doc.isReady {
                            Section {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text("正在本机识别第 \(currentIndex + 1) 张单据…")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                .padding(.vertical, 8)
                            }
                        } else {
                            Section {
                                HStack {
                                    Button(analyzing ? "识别中…" : "重新识别") { runAnalysis() }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(AppTheme.primary)
                                        .disabled(analyzing)
                                    Spacer()
                                    if !pendingIndices.isEmpty {
                                        Button("全部确认(\(pendingIndices.count))") { confirmAll() }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            .disabled(analyzing)
                                    }
                                }
                            } footer: {
                                Text("点「修改」改正识别偏差，点「忽略」跳过无关项；漏掉的内容可在下方手动补充。")
                            }

                            Section {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("有遗漏？手动补充：")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 8) {
                                            addButton("指标", kind: .observation)
                                            addButton("费用", kind: .expense)
                                            addButton("疾病", kind: .conditionLink)
                                            addButton("单据类型", kind: .documentType)
                                            addButton("日期", kind: .date)
                                            addButton("医院", kind: .hospital)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            if let confirmError {
                                Text(confirmError).font(.caption).foregroundStyle(.red)
                            }

                            if candidates.isEmpty {
                                Text("未能自动提取到字段。可点上方「+ 指标 / 费用」等手动补充，或直接关闭后归入就诊存档。")
                                    .font(.subheadline).foregroundStyle(AppTheme.secondary)
                            }

                            ForEach(candidates.indices, id: \.self) { idx in
                                if !doc.rejectedIndices.contains(idx) {
                                    CandidateRow(
                                        candidate: $candidates[idx],
                                        isConfirmed: doc.confirmedIndices.contains(idx),
                                        isRejected: false,
                                        startEditing: newlyAddedIndex == idx,
                                        onSaveDraft: saveDrafts,
                                        onConfirm: { confirm(at: idx) },
                                        onReject: { setIgnored(idx, true) },
                                        onRestore: {}
                                    )
                                }
                            }
                        }

                        if !doc.rejectedIndices.isEmpty {
                            Section {
                                Button {
                                    withAnimation { showIgnored.toggle() }
                                } label: {
                                    HStack {
                                        Text("已忽略 \(doc.rejectedIndices.count) 项")
                                            .foregroundStyle(AppTheme.ink)
                                        Spacer()
                                        Image(systemName: showIgnored ? "chevron.up" : "chevron.down")
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                if showIgnored {
                                    ForEach(doc.rejectedIndices.sorted(), id: \.self) { idx in
                                        if candidates.indices.contains(idx) {
                                            HStack {
                                                Text(candidates[idx].displaySummary)
                                                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                                Spacer()
                                                Button("恢复") { setIgnored(idx, false) }
                                                    .buttonStyle(.plain)
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.primary)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if doc.isReady && pendingIndices.isEmpty && !candidates.isEmpty {
                            Section {
                                Button(currentIndex + 1 < session.docs.count ? "本张已核对完，前往下一张 →" : "完成本批核对 ✓") {
                                    handleCurrentDocCompleted()
                                }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .appListBackground()
                } else if tab == 1 {
                    DocumentPreview(data: DocumentStore().data(for: doc.storedFileName), mimeType: doc.mimeType)
                        .padding(12)
                } else {
                    ScrollView {
                        Text(doc.ocrText?.isEmpty == false ? doc.ocrText! : (doc.isReady ? "暂无识别原文" : "正在识别中…"))
                            .font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
            .background(AppTheme.bg)
            .navigationTitle(doc.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        saveDrafts()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("删除", role: .destructive) {
                        showDeleteConfirm = true
                    }
                }
            }
            .confirmationDialog("确定删除单据「\(doc.title)」吗？本地原件与未归档识别记录将被移除。",
                                isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除单据", role: .destructive) {
                    ArchiveRepository(context: context).deleteDocument(doc)
                    state.toastMessage = "单据已删除"
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .onAppear { loadCandidatesForCurrent() }
            .onChange(of: currentIndex) { _, _ in loadCandidatesForCurrent() }
            .onChange(of: doc.isReady) { _, ready in
                if ready { loadCandidatesForCurrent() }
            }
        }
    }

    private func addButton(_ title: String, kind: CandidateKind) -> some View {
        Button("+ \(title)") {
            addCandidate(of: kind)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func addCandidate(of kind: CandidateKind) {
        saveDrafts()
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
        case .expense:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", amountYuan: "")
        case .conditionLink:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "")
        }
        candidates.append(fresh)
        saveDrafts()
        newlyAddedIndex = candidates.count - 1
    }

    private func loadCandidatesForCurrent() {
        candidates = ArchiveRepository(context: context).candidates(of: currentDoc)
        confirmError = nil
        newlyAddedIndex = nil
    }

    private func saveDrafts() {
        guard currentDoc.isReady else { return }
        ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: currentDoc)
    }

    private func setIgnored(_ idx: Int, _ ignored: Bool) {
        saveDrafts()
        if ignored {
            if !currentDoc.rejectedIndices.contains(idx) { currentDoc.rejectedIndices.append(idx) }
        } else {
            currentDoc.rejectedIndices.removeAll { $0 == idx }
        }
        try? context.save()
        if currentDoc.isReady && pendingIndices.isEmpty {
            handleCurrentDocCompleted()
        }
    }

    private func runAnalysis() {
        guard let data = DocumentStore().data(for: currentDoc.storedFileName) else { return }
        saveDrafts()
        analyzing = true
        confirmError = nil
        let mime = currentDoc.mimeType
        let service = OCRService()
        let parser = MedicalTextParser()
        Task {
            let result = await Task.detached { () -> (String, String, [ParsedCandidate]) in
                if let (text, engine) = try? await service.recognize(data: data, mimeType: mime) {
                    return (text, engine, parser.parse(text: text))
                }
                return ("", "failed", [])
            }.value
            await MainActor.run {
                currentDoc.ocrText = result.0
                currentDoc.ocrEngine = result.1
                currentDoc.isReady = true
                ArchiveRepository(context: context).saveCandidates(result.2, on: currentDoc)
                candidates = result.2
                newlyAddedIndex = nil
                analyzing = false
                state.toastMessage = "识别完成，待核对 \(pendingIndices.count) 项（已保留此前的确认与忽略）"
            }
        }
    }

    private func confirm(at idx: Int) {
        do {
            confirmError = nil
            newlyAddedIndex = nil
            try ArchiveRepository(context: context).confirmCandidate(on: currentDoc, at: idx, override: candidates[idx])
            if pendingIndices.isEmpty {
                handleCurrentDocCompleted()
            }
        } catch {
            confirmError = error.localizedDescription
        }
    }

    private func confirmAll() {
        saveDrafts()
        var overrides: [Int: ParsedCandidate] = [:]
        for idx in pendingIndices { overrides[idx] = candidates[idx] }
        let errors = ArchiveRepository(context: context).confirmAll(on: currentDoc, overrides: overrides)
        if errors.isEmpty {
            confirmError = nil
            newlyAddedIndex = nil
            handleCurrentDocCompleted()
        } else {
            confirmError = "\(errors.count) 项确认失败：\(errors.values.first ?? "请检查字段")"
        }
    }

    /// 当前张核对完成:同批还有下一张则原位切换(不退出弹窗),全部完成才关闭并交由用户决定如何归档本批单据
    private func handleCurrentDocCompleted() {
        let repo = ArchiveRepository(context: context)
        if let nextIdx = session.docs.indices.first(where: { $0 > currentIndex && !repo.isReviewComplete(session.docs[$0]) }) {
            let finishedNo = currentIndex + 1
            tab = 0
            currentIndex = nextIdx
            state.toastMessage = "第 \(finishedNo) 张已核对，请核对第 \(nextIdx + 1) / \(session.docs.count) 张"
            return
        }
        dismiss()
        if session.isBatchImport {
            let unfiled = session.docs.filter { $0.encounter == nil }
            onBatchFinished?(unfiled)
        } else {
            state.toastMessage = "本张单据已核对完成"
            onSingleFinished?()
        }
    }
}

struct CandidateRow: View {
    @Binding var candidate: ParsedCandidate
    let isConfirmed: Bool
    let isRejected: Bool
    var startEditing: Bool = false
    let onSaveDraft: () -> Void
    let onConfirm: () -> Void
    let onReject: () -> Void
    let onRestore: () -> Void

    @State private var editing: Bool

    init(candidate: Binding<ParsedCandidate>, isConfirmed: Bool, isRejected: Bool,
         startEditing: Bool = false, onSaveDraft: @escaping () -> Void,
         onConfirm: @escaping () -> Void, onReject: @escaping () -> Void, onRestore: @escaping () -> Void) {
        self._candidate = candidate
        self.isConfirmed = isConfirmed
        self.isRejected = isRejected
        self.startEditing = startEditing
        self.onSaveDraft = onSaveDraft
        self.onConfirm = onConfirm
        self.onReject = onReject
        self.onRestore = onRestore
        _editing = State(initialValue: startEditing)
    }

    private var kindLabel: String {
        switch candidate.kind {
        case .documentType: "单据类型"
        case .date: "日期"
        case .hospital: "医院"
        case .observation: "指标"
        case .expense: "费用"
        case .conditionLink: "疾病关联"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BadgeView(text: kindLabel, tint: candidate.kind == .observation ? .blue : AppTheme.primary)
                Text(candidate.displaySummary.isEmpty ? "（待填写）" : candidate.displaySummary)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if isConfirmed {
                    BadgeView(text: "已确认", tint: .green)
                }
            }
            if !isConfirmed && !isRejected {
                if editing {
                    editFields
                }
                // List 行内按钮必须显式指定独立 buttonStyle,避免热区合并导致点「修改」误触「忽略」
                HStack(spacing: 16) {
                    Button(editing ? "完成修改" : "修改") {
                        if editing { onSaveDraft() }
                        withAnimation { editing.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.primary)
                    .padding(.vertical, 6)

                    Spacer()

                    Button("忽略", action: onReject)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)

                    Button("确认") {
                        onSaveDraft()
                        onConfirm()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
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
            TextField("指标名称", text: binding(\.name))
            HStack {
                TextField("数值或定性结果", text: observationValueBinding())
                TextField("单位", text: binding(\.unit))
            }
            HStack {
                TextField("参考下限", text: numericBinding(\.referenceLow)).keyboardType(.decimalPad)
                TextField("参考上限", text: numericBinding(\.referenceHigh)).keyboardType(.decimalPad)
            }
        case .expense:
            TextField("总费用(元)", text: binding(\.amountYuan)).keyboardType(.decimalPad)
            HStack {
                TextField("自付(元)", text: binding(\.selfPayYuan)).keyboardType(.decimalPad)
                TextField("医保(元)", text: binding(\.insurancePaidYuan)).keyboardType(.decimalPad)
            }
        case .hospital:
            TextField("医院", text: binding(\.hospital))
        case .conditionLink:
            TextField("疾病名称", text: binding(\.name))
        }
    }

    private func binding(_ keyPath: WritableKeyPath<ParsedCandidate, String?>) -> Binding<String> {
        Binding(get: { candidate[keyPath: keyPath] ?? "" },
                set: { candidate[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }

    private func numericBinding(_ keyPath: WritableKeyPath<ParsedCandidate, Double?>) -> Binding<String> {
        Binding(
            get: { candidate[keyPath: keyPath]?.cleanNumberString ?? "" },
            set: { candidate[keyPath: keyPath] = Double($0) }
        )
    }

    private func observationValueBinding() -> Binding<String> {
        Binding(
            get: { candidate.valueText ?? candidate.valueNumeric?.cleanNumberString ?? "" },
            set: { raw in
                let parsed = ObservationValueParser.parse(raw)
                candidate.valueNumeric = parsed.numeric
                candidate.valueText = parsed.text
            }
        )
    }
}

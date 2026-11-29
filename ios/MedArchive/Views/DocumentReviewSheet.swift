import SwiftData
import SwiftUI

struct DocumentReviewSheet: View {
    @Bindable var doc: MedicalDocument
    var onConfirmedAll: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @State private var tab = 0
    @State private var analyzing = false
    @State private var candidates: [ParsedCandidate] = []
    @State private var showIgnored = false
    @State private var showInlinePreview = true
    @State private var confirmError: String?
    @State private var showDeleteConfirm = false

    private var pendingIndices: [Int] {
        candidates.indices.filter { !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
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
                                        .font(.caption)
                                }
                                .padding(.vertical, 4)
                            }
                            .font(.caption)
                        }

                        Section {
                            HStack {
                                Button(analyzing ? "识别中…" : "重新识别") { runAnalysis() }
                                    .disabled(analyzing)
                                Spacer()
                                if !pendingIndices.isEmpty {
                                    Button("全部确认(\(pendingIndices.count))") { confirmAll() }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(analyzing)
                                }
                            }
                        } footer: {
                            Text("识别有误可点「修改」直接改正；无关项点「忽略」。确认后自动进入下一张待核对单据。")
                        }

                        if let confirmError {
                            Text(confirmError).font(.caption).foregroundStyle(.red)
                        }

                        if candidates.isEmpty && doc.isReady {
                            Text("未能自动提取到字段。原件已保存在收件箱，关闭后可直接点「归入就诊」存档。")
                                .font(.subheadline).foregroundStyle(AppTheme.secondary)
                        }

                        ForEach(candidates.indices, id: \.self) { idx in
                            if !doc.rejectedIndices.contains(idx) {
                                CandidateRow(
                                    candidate: $candidates[idx],
                                    isConfirmed: doc.confirmedIndices.contains(idx),
                                    isRejected: false,
                                    onSaveDraft: saveDrafts,
                                    onConfirm: { confirm(at: idx) },
                                    onReject: { setIgnored(idx, true) },
                                    onRestore: {}
                                )
                            }
                        }

                        if !doc.rejectedIndices.isEmpty {
                            Section {
                                Button {
                                    withAnimation { showIgnored.toggle() }
                                } label: {
                                    HStack {
                                        Text("已忽略 \(doc.rejectedIndices.count) 项")
                                        Spacer()
                                        Image(systemName: showIgnored ? "chevron.up" : "chevron.down")
                                    }
                                }
                                if showIgnored {
                                    ForEach(doc.rejectedIndices.sorted(), id: \.self) { idx in
                                        if candidates.indices.contains(idx) {
                                            HStack {
                                                Text(candidates[idx].displaySummary)
                                                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                                Spacer()
                                                Button("恢复") { setIgnored(idx, false) }.font(.caption)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .appListBackground()
                } else if tab == 1 {
                    DocumentPreview(data: DocumentStore().data(for: doc.storedFileName), mimeType: doc.mimeType)
                        .padding(12)
                } else {
                    ScrollView {
                        Text(doc.ocrText?.isEmpty == false ? doc.ocrText! : "暂无识别原文")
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
            .onAppear { candidates = ArchiveRepository(context: context).candidates(of: doc) }
        }
    }

    private func saveDrafts() {
        ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: doc)
    }

    private func setIgnored(_ idx: Int, _ ignored: Bool) {
        saveDrafts()
        if ignored {
            if !doc.rejectedIndices.contains(idx) { doc.rejectedIndices.append(idx) }
        } else {
            doc.rejectedIndices.removeAll { $0 == idx }
        }
        try? context.save()
        if pendingIndices.isEmpty {
            dismiss()
            onConfirmedAll?()
        }
    }

    private func runAnalysis() {
        guard let data = DocumentStore().data(for: doc.storedFileName) else { return }
        saveDrafts()
        analyzing = true
        confirmError = nil
        let mime = doc.mimeType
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
                doc.ocrText = result.0
                doc.ocrEngine = result.1
                doc.isReady = true
                ArchiveRepository(context: context).saveCandidates(result.2, on: doc)
                candidates = result.2
                analyzing = false
                state.toastMessage = "识别完成，待核对 \(pendingIndices.count) 项（已保留此前的确认与忽略）"
            }
        }
    }

    private func confirm(at idx: Int) {
        do {
            confirmError = nil
            try ArchiveRepository(context: context).confirmCandidate(on: doc, at: idx, override: candidates[idx])
            if pendingIndices.isEmpty {
                state.toastMessage = "本张单据已核对完成"
                dismiss()
                onConfirmedAll?()
            }
        } catch {
            confirmError = error.localizedDescription
        }
    }

    private func confirmAll() {
        saveDrafts()
        var overrides: [Int: ParsedCandidate] = [:]
        for idx in pendingIndices { overrides[idx] = candidates[idx] }
        let errors = ArchiveRepository(context: context).confirmAll(on: doc, overrides: overrides)
        if errors.isEmpty {
            confirmError = nil
            state.toastMessage = "已全部确认"
            dismiss()
            onConfirmedAll?()
        } else {
            confirmError = "\(errors.count) 项确认失败：\(errors.values.first ?? "请检查字段")"
        }
    }
}

struct CandidateRow: View {
    @Binding var candidate: ParsedCandidate
    let isConfirmed: Bool
    let isRejected: Bool
    let onSaveDraft: () -> Void
    let onConfirm: () -> Void
    let onReject: () -> Void
    let onRestore: () -> Void

    @State private var editing = false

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
                Text(candidate.displaySummary).font(.subheadline.weight(.medium))
                Spacer()
                if isConfirmed {
                    BadgeView(text: "已确认", tint: .green)
                }
            }
            if !isConfirmed && !isRejected {
                if editing {
                    editFields
                }
                HStack {
                    Button(editing ? "完成修改" : "修改") {
                        if editing { onSaveDraft() }
                        withAnimation { editing.toggle() }
                    }
                    .font(.caption)
                    Spacer()
                    Button("忽略", action: onReject).font(.caption).foregroundStyle(.secondary)
                    Button("确认") {
                        onSaveDraft()
                        onConfirm()
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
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

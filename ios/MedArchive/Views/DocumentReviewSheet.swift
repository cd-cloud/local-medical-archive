import SwiftData
import SwiftUI

struct DocumentReviewSheet: View {
    @Bindable var doc: MedicalDocument
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @State private var tab = 0
    @State private var analyzing = false
    @State private var candidates: [ParsedCandidate] = []

    private var pendingIndices: [Int] {
        candidates.indices.filter { !doc.confirmedIndices.contains($0) && !doc.rejectedIndices.contains($0) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("查看方式", selection: $tab) {
                    Text("识别候选(\(candidates.count))").tag(0)
                    Text("原件预览").tag(1)
                    Text("识别原文").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(12)

                if tab == 0 {
                    List {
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
                            Text("识别引擎:\(engineLabel) · 候选确认后才写入正式档案，重新识别不会重复计入已确认记录。")
                        }

                        ForEach(candidates.indices, id: \.self) { idx in
                            CandidateRow(
                                candidate: $candidates[idx],
                                isConfirmed: doc.confirmedIndices.contains(idx),
                                isRejected: doc.rejectedIndices.contains(idx),
                                onConfirm: { confirm(at: idx) },
                                onReject: {
                                    doc.rejectedIndices.append(idx)
                                    try? context.save()
                                }
                            )
                        }
                    }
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
            .navigationTitle(doc.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("删除", role: .destructive) {
                        ArchiveRepository(context: context).deleteDocument(doc)
                        dismiss()
                    }
                }
            }
            .onAppear { candidates = ArchiveRepository(context: context).candidates(of: doc) }
        }
    }

    private var engineLabel: String {
        switch doc.ocrEngine {
        case "apple_vision": "Apple Vision 本机识别"
        case "pdfkit_native": "PDF 原生文字层"
        case "none": "尚未识别"
        default: doc.ocrEngine
        }
    }

    private func runAnalysis() {
        guard let data = DocumentStore().data(for: doc.storedFileName) else { return }
        analyzing = true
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
                state.toastMessage = "识别完成，共 \(result.2.count) 项候选"
            }
        }
    }

    private func confirm(at idx: Int) {
        do {
            try ArchiveRepository(context: context).confirmCandidate(on: doc, at: idx, override: candidates[idx])
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func confirmAll() {
        var overrides: [Int: ParsedCandidate] = [:]
        for idx in pendingIndices { overrides[idx] = candidates[idx] }
        let errors = ArchiveRepository(context: context).confirmAll(on: doc, overrides: overrides)
        state.toastMessage = errors.isEmpty ? "已全部确认" : "\(errors.count) 项确认失败，请检查字段"
    }
}

struct CandidateRow: View {
    @Binding var candidate: ParsedCandidate
    let isConfirmed: Bool
    let isRejected: Bool
    let onConfirm: () -> Void
    let onReject: () -> Void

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
                } else if isRejected {
                    BadgeView(text: "已驳回", tint: .gray)
                }
            }
            if !isConfirmed && !isRejected {
                if editing {
                    editFields
                }
                HStack {
                    if candidate.kind == .observation || candidate.kind == .expense || candidate.kind == .hospital {
                        Button(editing ? "完成修改" : "修改") { withAnimation { editing.toggle() } }
                            .font(.caption)
                    }
                    Spacer()
                    Button("驳回", action: onReject).font(.caption).foregroundStyle(.secondary)
                    Button("确认", action: onConfirm).buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var editFields: some View {
        switch candidate.kind {
        case .observation:
            TextField("指标名称", text: binding(\.name))
            HStack {
                TextField("数值", text: numericBinding(\.valueNumeric)).keyboardType(.decimalPad)
                TextField("单位", text: binding(\.unit))
            }
            HStack {
                TextField("参考下限", text: numericBinding(\.referenceLow)).keyboardType(.decimalPad)
                TextField("参考上限", text: numericBinding(\.referenceHigh)).keyboardType(.decimalPad)
            }
        case .expense:
            TextField("总费用(元)", text: binding(\.amountYuan)).keyboardType(.decimalPad)
            TextField("自付(元)", text: binding(\.selfPayYuan)).keyboardType(.decimalPad)
        case .hospital:
            TextField("医院", text: binding(\.hospital))
        default:
            EmptyView()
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
}

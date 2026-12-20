import SwiftData
import SwiftUI

struct ObservationEditSheet: View {
    @Bindable var obs: ObservationRecord
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var date: Date
    @State private var value: String
    @State private var unit: String
    @State private var refLow: String
    @State private var refHigh: String
    @State private var validationError: String?
    @State private var showDeleteConfirm = false
    @State private var previewDoc: MedicalDocument?

    init(obs: ObservationRecord, onDone: @escaping () -> Void) {
        self.obs = obs
        self.onDone = onDone
        _date = State(initialValue: obs.observedAt)
        _value = State(initialValue: obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "")
        _unit = State(initialValue: obs.unit ?? "")
        _refLow = State(initialValue: obs.referenceLow?.cleanNumberString ?? "")
        _refHigh = State(initialValue: obs.referenceHigh?.cleanNumberString ?? "")
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("来源") {
                    LabeledContent("医院 / 检验机构", value: obs.hospitalOrLab ?? "未填写")
                    if let document = obs.document {
                        Button {
                            previewDoc = document
                        } label: {
                            Label("查看原始单据：\(document.title)", systemImage: "doc.text")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                    if let encounter = obs.encounter {
                        NavigationLink { EncounterDetailView(encounter: encounter) } label: {
                            Label("查看这次就诊", systemImage: "calendar")
                        }
                    }
                    if obs.document == nil && obs.encounter == nil {
                        Text("手动录入，未关联原件或就诊").foregroundStyle(.secondary)
                    }
                }
                Section(obs.indicator?.canonicalName ?? "指标记录") {
                    DatePicker("检测日期", selection: $date, displayedComponents: .date)
                    TextField("数值或文本结果", text: $value)
                    TextField("单位", text: $unit)
                    TextField("参考下限", text: $refLow).keyboardType(.decimalPad)
                    TextField("参考上限", text: $refHigh).keyboardType(.decimalPad)
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("obs_edit_validation_error")
                    }
                }
                Section {
                    Button("保存修改") {
                        let parsed: (numeric: Double?, text: String?, low: Double?, high: Double?)
                        do {
                            parsed = try ObservationValueParser.validated(value, low: refLow, high: refHigh)
                        } catch {
                            validationError = error.localizedDescription
                            return
                        }
                        validationError = nil
                        guard Persistence.update(context, {
                            let resultChanged = parsed.numeric != obs.valueNumeric || parsed.text != obs.valueText
                            obs.valueNumeric = parsed.numeric
                            obs.valueText = parsed.text
                            obs.observedAt = date
                            obs.unit = unit.trimmingCharacters(in: .whitespaces).isEmpty ? nil : unit.trimmingCharacters(in: .whitespaces)
                            obs.referenceLow = parsed.low
                            obs.referenceHigh = parsed.high
                            if resultChanged { obs.sourceType = "user_picked" }
                        }) else { return }
                        state.toastMessage = "指标记录已更新"
                        onDone()
                    }
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("删除此记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("指标记录与来源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
            .confirmationDialog("确定删除这条指标记录吗？此操作不可恢复。", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    guard Persistence.update(context, { context.delete(obs) }) else { return }
                    state.toastMessage = "记录已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $previewDoc) { doc in
                DocumentReviewSheet(session: ReviewSession(docs: [doc], isBatchImport: false))
            }
        }
    }
}

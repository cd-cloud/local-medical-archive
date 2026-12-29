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
        Group {
            if let doc = previewDoc {
                ObservationOriginalPreviewPane(doc: doc) {
                    previewDoc = nil
                }
            } else {
                editorContent
            }
        }
    }

    private var editorContent: some View {
        @Bindable var state = state
        return NavigationStack {
            Form {
                Section("来源") {
                    LabeledContent("医院 / 检验机构", value: obs.hospitalOrLab ?? "未填写")
                    if let document = obs.document {
                        Button {
                            previewDoc = document
                        } label: {
                            Label("查看原始单据：\(document.title)", systemImage: "doc.text")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if let encounter = obs.encounter {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("这次就诊")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.ink)
                            Text(encounterSummary(encounter))
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                    }
                    if obs.document == nil && obs.encounter == nil {
                        Text("手动录入，未关联原件或就诊").foregroundStyle(AppTheme.secondary)
                    }
                }
                Section(obs.indicator?.canonicalName ?? "指标记录") {
                    DatePicker("检测日期", selection: $date, displayedComponents: .date)
                    TextField("数值或文本结果", text: $value)
                        .accessibilityIdentifier("obs_edit_value_field")
                    TextField("单位", text: $unit)
                        .accessibilityIdentifier("obs_edit_unit_field")
                    TextField("参考下限", text: $refLow).keyboardType(.decimalPad)
                    TextField("参考上限", text: $refHigh).keyboardType(.decimalPad)
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("obs_edit_validation_error")
                    }
                }
                Section {
                    Button("删除此记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("指标记录与来源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存修改", action: saveChanges)
                        .font(.headline)
                        .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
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
        }
    }

    private func encounterSummary(_ enc: Encounter) -> String {
        let dateText = enc.encounterDate?.medicalDateString ?? "未定日期"
        return [dateText, enc.hospital, enc.department].compactMap { item -> String? in
            guard let item, !item.isEmpty else { return nil }
            return item
        }.joined(separator: " · ")
    }

    private func saveChanges() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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
}

/// 只读原图对照页：自带根 NavigationStack，与编辑表单在同一 sheet 根 Group 内互斥切换，不叠 modal、无核对/归档入口
private struct ObservationOriginalPreviewPane: View {
    let doc: MedicalDocument
    let onClose: () -> Void

    @State private var data: Data?
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            Group {
                if let data {
                    DocumentPreview(
                        data: data,
                        mimeType: doc.mimeType,
                        pagedPDF: true,
                        cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-obs-edit"
                    )
                } else if didLoad {
                    ContentUnavailableView("无法读取原件", systemImage: "doc.questionmark")
                } else {
                    ProgressView("正在加载原图…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.bg)
            .navigationTitle("原始单据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onClose)
                        .accessibilityIdentifier("close_obs_original_preview")
                }
            }
            .task(id: doc.id) {
                let docID = doc.id
                let fileName = doc.storedFileName
                let loaded = await Task.detached(priority: .userInitiated) {
                    UnlockedPDFSessionStore.data(for: docID) ?? DocumentStore().data(for: fileName)
                }.value
                guard !Task.isCancelled else { return }
                data = loaded
                didLoad = true
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }
}

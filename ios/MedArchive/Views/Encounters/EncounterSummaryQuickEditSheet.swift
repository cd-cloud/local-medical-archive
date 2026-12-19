import SwiftData
import SwiftUI

/// 就诊结果/诊断摘要的轻量速记弹窗：与统一菜单「编辑信息」（完整编辑日期、医院、类型等）职责分开，
/// 只改 `diagnosisText`（检查检验/体检时展示为「检查结果」）与就诊场景下的 `summaryText`。
struct EncounterSummaryQuickEditSheet: View {
    let encounter: Encounter
    let onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var resultText: String
    @State private var summaryText: String
    @State private var saved = false

    private var isExamGroup: Bool {
        encounter.kind == .exam || encounter.kind == .checkup
    }

    private var hasChanges: Bool {
        let newResult = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldResult = (encounter.diagnosisText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if newResult != oldResult { return true }
        if isExamGroup { return false }
        let newSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldSummary = (encounter.summaryText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return newSummary != oldSummary
    }

    init(encounter: Encounter, onDone: @escaping () -> Void) {
        self.encounter = encounter
        self.onDone = onDone
        _resultText = State(initialValue: encounter.diagnosisText ?? "")
        _summaryText = State(initialValue: encounter.summaryText ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isExamGroup {
                        TextField("检查结果", text: $resultText, axis: .vertical)
                            .lineLimit(2...8)
                            .accessibilityIdentifier("quick_summary_result_field")
                    } else {
                        TextField("诊断", text: $resultText, axis: .vertical)
                            .lineLimit(1...4)
                            .accessibilityIdentifier("quick_summary_diag_field")
                        TextField("就诊摘要（可选）", text: $summaryText, axis: .vertical)
                            .lineLimit(2...6)
                            .accessibilityIdentifier("quick_summary_text_field")
                    }
                } header: {
                    Text(isExamGroup ? "检查结果" : "诊断与摘要")
                } footer: {
                    Text(isExamGroup ? "只记录检查结论，不改动日期、机构或类型；改日期或机构请回上一页点「补充检查结果 → 编辑信息」。" : "只补充诊断与摘要，不改动日期、医院或类型；改日期或医院请回上一页点「补充诊断或摘要 → 编辑信息」。")
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isExamGroup ? "记录检查结果" : "记录诊断与摘要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onDone)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                        .disabled(saved || !hasChanges)
                        .accessibilityIdentifier("save_quick_summary")
                }
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button("收起键盘") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .accessibilityIdentifier("keyboard_dismiss_done")
                    }
                }
            }
        }
    }

    private func save() {
        guard !saved, state.guardWritableArchive() else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let newResult = resultText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let newSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let examGroup = isExamGroup
        let ok = Persistence.update(context) {
            encounter.diagnosisText = newResult
            if !examGroup {
                encounter.summaryText = newSummary
            }
        }
        guard ok else { return }
        saved = true
        state.toastMessage = examGroup ? "检查结果已保存" : "诊断与摘要已保存"
        onDone()
    }
}

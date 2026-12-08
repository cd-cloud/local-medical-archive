import SwiftUI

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
            EmptyView()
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

    private var isInvalidDecimal: Bool {
        guard keyboard == .decimalPad else { return false }
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return Double(trimmed)?.isFinite != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField(title, text: $draft)
                .keyboardType(keyboard)
                .focused($focused)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.red.opacity(isInvalidDecimal ? 0.7 : 0), lineWidth: 1)
                )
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
                        } else {
                            // 粘贴了非法字符（如 "1.2.3" / "abc"）时清空旧值，绝不把界面上看不到的旧数值静默提交
                            numeric = nil
                        }
                    } else {
                        let parsed = ObservationValueParser.parse(raw)
                        numeric = parsed.numeric
                        text = parsed.text
                    }
                }
            if isInvalidDecimal {
                Text("请输入有效数字")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }
}

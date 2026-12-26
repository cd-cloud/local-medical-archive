import SwiftUI

/// 精简后的单条候选行：点击整行展开编辑，右侧轻量 × 忽略；整批确认统一由底部主按钮触发。
struct CandidateRow: View {
    @Binding var candidate: ParsedCandidate
    let isConfirmed: Bool
    let isRejected: Bool
    let isEditing: Bool
    let onToggleEdit: () -> Void
    let onCollapseEdit: () -> Void
    let onReject: () -> Void
    var onTapConfirmed: ((CandidateKind) -> Void)? = nil
    var suggestionHistory: [String: SuggestionHistoryStat] = [:]
    var suggestionBarModel: KeyboardSuggestionBarModel? = nil
    var encounterKind: EncounterKind? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(candidate: Binding<ParsedCandidate>, isConfirmed: Bool, isRejected: Bool,
         isEditing: Bool, onToggleEdit: @escaping () -> Void, onCollapseEdit: @escaping () -> Void,
         onReject: @escaping () -> Void,
         onTapConfirmed: ((CandidateKind) -> Void)? = nil,
         suggestionHistory: [String: SuggestionHistoryStat] = [:],
         suggestionBarModel: KeyboardSuggestionBarModel? = nil,
         encounterKind: EncounterKind? = nil) {
        self._candidate = candidate
        self.isConfirmed = isConfirmed
        self.isRejected = isRejected
        self.isEditing = isEditing
        self.onToggleEdit = onToggleEdit
        self.onCollapseEdit = onCollapseEdit
        self.onReject = onReject
        self.suggestionHistory = suggestionHistory
        self.onTapConfirmed = onTapConfirmed
        self.suggestionBarModel = suggestionBarModel
        self.encounterKind = encounterKind
    }

    private var kindLabel: String {
        switch candidate.kind {
        case .documentType: "类型"
        case .date: "日期"
        case .hospital: "医院"
        case .observation: "指标"
        case .expense: "费用"
        case .conditionLink: "诊断"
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
                        onToggleEdit()
                    }
                } label: {
                    HStack(spacing: 8) {
                        BadgeView(
                            text: kindLabel,
                            tint: isAbnormal ? AppTheme.abnormal : (candidate.kind == .observation ? AppTheme.info : AppTheme.primary)
                        )
                        Text(candidate.displaySummary.isEmpty ? "点击填写内容" : candidate.displaySummary)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(candidate.displaySummary.isEmpty ? AppTheme.secondary : (isAbnormal ? AppTheme.abnormal : AppTheme.ink))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isConfirmed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppTheme.positive)
                } else {
                    Button {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        onReject()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(
                                minWidth: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 36,
                                minHeight: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 32
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("忽略此项")
                }
            }

            if !isConfirmed && !isRejected && isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    editFields
                    HStack {
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            onReject()
                        } label: {
                            Text(candidate.provider == "manual_add" ? "取消添加" : "忽略此项")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button(action: onCollapseEdit) {
                            Text("收起")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
            let currentKind = DocumentKind(rawValue: candidate.documentType ?? "")
            Picker("单据类型", selection: Binding<DocumentKind?>(
                get: { candidate.documentType.flatMap(DocumentKind.init(rawValue:)) },
                set: { newKind in
                    let raw = newKind?.rawValue
                    if candidate.documentType != raw {
                        candidate.documentType = raw
                        if candidate.provider != "manual_add" { candidate.provider = "user_picked" }
                    }
                }
            )) {
                Text("未分类").tag(DocumentKind?.none)
                Section("常用类型") {
                    ForEach(DocumentKindMenuOptions.primaryKinds(encounterKind: encounterKind, current: currentKind)) { kind in
                        Text(kind.label).tag(kind as DocumentKind?)
                    }
                }
                let more = DocumentKindMenuOptions.moreKinds(encounterKind: encounterKind, current: currentKind)
                if !more.isEmpty {
                    Section("更多类型") {
                        ForEach(more) { kind in
                            Text(kind.label).tag(kind as DocumentKind?)
                        }
                    }
                }
            }
            .pickerStyle(.navigationLink)
        case .date:
            Toggle("已知单据日期", isOn: Binding(
                get: { candidate.dateString?.isEmpty == false },
                set: { known in
                    if known {
                        candidate.dateString = Date().medicalDateString
                    } else {
                        candidate.dateString = nil
                    }
                    if candidate.provider != "manual_add" { candidate.provider = "user_picked" }
                }
            ))
            .font(.subheadline)
            if candidate.dateString?.isEmpty == false {
                DatePicker(
                    "单据日期",
                    selection: Binding(
                        get: { candidate.dateString.flatMap(ArchiveRepository.parseISODate) ?? Date() },
                        set: { newDate in
                            let s = newDate.medicalDateString
                            if candidate.dateString != s {
                                candidate.dateString = s
                                if candidate.provider != "manual_add" { candidate.provider = "user_picked" }
                            }
                        }
                    ),
                    displayedComponents: .date
                )
            }
        case .observation:
            labeledField("指标名称") {
                SmartSuggestField(placeholder: "如 空腹血糖 / HbA1c", text: binding(\.name), kind: .indicator, history: suggestionHistory, barModel: suggestionBarModel)
                    .appInputField()
            }
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("检测结果") {
                        ObservationValueTextField(title: "数值或 <0.01 / 阴性", numeric: binding(\.valueNumeric), text: binding(\.valueText))
                    }
                    labeledField("单位") {
                        TextField("如 mmol/L", text: binding(\.unit))
                            .appInputField()
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("参考下限（可选）") {
                        ObservationValueTextField(title: "最低参考值", numeric: binding(\.referenceLow), text: .constant(nil), keyboard: .decimalPad)
                    }
                    labeledField("参考上限（可选）") {
                        ObservationValueTextField(title: "最高参考值", numeric: binding(\.referenceHigh), text: .constant(nil), keyboard: .decimalPad)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    labeledField("检测结果") {
                        ObservationValueTextField(title: "数值或 <0.01 / 阴性", numeric: binding(\.valueNumeric), text: binding(\.valueText))
                    }
                    labeledField("单位") {
                        TextField("如 mmol/L", text: binding(\.unit))
                            .appInputField()
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    labeledField("参考下限（可选）") {
                        ObservationValueTextField(title: "最低参考值", numeric: binding(\.referenceLow), text: .constant(nil), keyboard: .decimalPad)
                    }
                    labeledField("参考上限（可选）") {
                        ObservationValueTextField(title: "最高参考值", numeric: binding(\.referenceHigh), text: .constant(nil), keyboard: .decimalPad)
                    }
                }
            }
        case .expense:
            labeledField("总费用（元）") {
                TextField("0.00", text: binding(\.amountYuan))
                    .keyboardType(.decimalPad)
                    .appInputField()
            }
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("个人自付（元，可选）") {
                        TextField("0.00", text: binding(\.selfPayYuan))
                            .keyboardType(.decimalPad)
                            .appInputField()
                    }
                    labeledField("医保支付（元，可选）") {
                        TextField("0.00", text: binding(\.insurancePaidYuan))
                            .keyboardType(.decimalPad)
                            .appInputField()
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    labeledField("个人自付（元，可选）") {
                        TextField("0.00", text: binding(\.selfPayYuan))
                            .keyboardType(.decimalPad)
                            .appInputField()
                    }
                    labeledField("医保支付（元，可选）") {
                        TextField("0.00", text: binding(\.insurancePaidYuan))
                            .keyboardType(.decimalPad)
                            .appInputField()
                    }
                }
            }
        case .hospital:
            labeledField("医院") {
                SmartSuggestField(placeholder: "如 北京大学第三医院", text: binding(\.hospital), kind: .hospital, history: suggestionHistory, barModel: suggestionBarModel)
                    .appInputField()
            }
        case .conditionLink:
            labeledField("疾病名称") {
                SmartSuggestField(placeholder: "如 2型糖尿病", text: binding(\.name), kind: .condition, history: suggestionHistory, barModel: suggestionBarModel)
                    .appInputField()
            }
        case .medication:
            labeledField("药品名称") {
                TextField("如 盐酸二甲双胍缓释片", text: binding(\.name))
                    .appInputField()
            }
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("每次剂量") {
                        TextField("如 0.5g / 1片", text: binding(\.dosage))
                            .appInputField()
                    }
                    labeledField("频次与用法") {
                        TextField("如 每日2次 口服", text: binding(\.frequency))
                            .appInputField()
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    labeledField("每次剂量") {
                        TextField("如 0.5g / 1片", text: binding(\.dosage))
                            .appInputField()
                    }
                    labeledField("频次与用法") {
                        TextField("如 每日2次 口服", text: binding(\.frequency))
                            .appInputField()
                    }
                }
            }
            labeledField("疗程（可选）") {
                TextField("如 7天 / 长期", text: binding(\.durationText))
                    .appInputField()
            }
        }
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binding(_ keyPath: WritableKeyPath<ParsedCandidate, String?>) -> Binding<String> {
        Binding(get: { candidate[keyPath: keyPath] ?? "" },
                set: {
                    let newVal = $0.isEmpty ? nil : $0
                    if candidate[keyPath: keyPath] != newVal {
                        candidate[keyPath: keyPath] = newVal
                        if candidate.provider != "manual_add" { candidate.provider = "user_picked" }
                    }
                })
    }

    private func binding<T: Equatable>(_ keyPath: WritableKeyPath<ParsedCandidate, T?>) -> Binding<T?> {
        Binding(get: { candidate[keyPath: keyPath] },
                set: {
                    if candidate[keyPath: keyPath] != $0 {
                        candidate[keyPath: keyPath] = $0
                        if candidate.provider != "manual_add" { candidate.provider = "user_picked" }
                    }
                })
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
                .appInputField()
                .accessibilityLabel(title)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.red.opacity(isInvalidDecimal ? 0.8 : 0), lineWidth: 1)
                )
                .onAppear { draft = upstream }
                .onChange(of: upstream) { _, newValue in
                    if !focused { draft = newValue }
                }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { draft = upstream }
                }
                .onChange(of: draft) { _, raw in
                    guard focused else { return }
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

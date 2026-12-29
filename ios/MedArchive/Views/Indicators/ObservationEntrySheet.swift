import SwiftData
import SwiftUI

struct ObservationEntrySheet: View {
    let member: FamilyMember
    let indicators: [IndicatorDefinition]
    var encounter: Encounter? = nil
    var onSaved: (IndicatorDefinition, String) -> Void

    @Environment(\.modelContext) private var context
    @Query private var memberObservations: [ObservationRecord]

    @State private var showPicker = false
    @State private var pickerSearch = ""
    @State private var indicatorID: UUID?
    @State private var customIndicatorName: String?
    @State private var date: Date
    @State private var value = ""
    @State private var unit = ""
    @State private var refLow = ""
    @State private var refHigh = ""
    @State private var autoUnit: String?
    @State private var autoLow: String?
    @State private var autoHigh: String?
    @State private var validationError: String?

    init(member: FamilyMember, indicators: [IndicatorDefinition], encounter: Encounter? = nil,
         onSaved: @escaping (IndicatorDefinition, String) -> Void) {
        self.member = member
        self.indicators = indicators
        self.encounter = encounter
        self.onSaved = onSaved
        let mid = member.id
        _memberObservations = Query(
            filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed },
            sort: \ObservationRecord.observedAt, order: .reverse
        )
        _date = State(initialValue: encounter?.encounterDate ?? Date())
    }

    private var selectedIndicator: IndicatorDefinition? {
        indicators.first { $0.id == indicatorID }
    }

    private var selectedTitle: String {
        if let customIndicatorName, !customIndicatorName.isEmpty { return customIndicatorName }
        return selectedIndicator?.canonicalName ?? "请选择"
    }

    private var canSave: Bool {
        let hasIndicator = selectedIndicator != nil || !(customIndicatorName ?? "").isEmpty
        return hasIndicator && !value.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            if showPicker {
                IndicatorPickerContent(
                    indicators: indicators,
                    recentIndicators: recentMemberIndicators,
                    search: $pickerSearch,
                    onPick: { ind in
                        dismissPickerKeyboard()
                        pickIndicator(ind)
                    },
                    onCreateCustom: { name in
                        dismissPickerKeyboard()
                        indicatorID = nil
                        customIndicatorName = name
                        applyAutoDefaults(unit: "", low: "", high: "")
                        pickerSearch = ""
                        showPicker = false
                    },
                    onCancel: {
                        dismissPickerKeyboard()
                        pickerSearch = ""
                        showPicker = false
                    }
                )
            } else {
                entryForm
            }
        }
    }

    private var entryForm: some View {
        Form {
            Section {
                Button {
                    pickerSearch = ""
                    showPicker = true
                } label: {
                    HStack {
                        Text("指标").foregroundStyle(AppTheme.ink)
                        Spacer()
                        Text(selectedTitle)
                            .foregroundStyle(selectedIndicator == nil && customIndicatorName == nil ? AppTheme.secondary : AppTheme.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("obs_indicator_selector")
                DatePicker("检测日期", selection: $date, displayedComponents: .date)
            }

            Section {
                TextField("数值或文本结果（如 7.2 / <0.01 / 阴性）", text: $value)
                TextField("单位（如 mmol/L）", text: manualBinding($unit, clearing: $autoUnit))
                    .accessibilityIdentifier("obs_unit_field")
                HStack(spacing: 12) {
                    TextField("参考下限", text: manualBinding($refLow, clearing: $autoLow))
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("obs_ref_low_field")
                    TextField("参考上限", text: manualBinding($refHigh, clearing: $autoHigh))
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("obs_ref_high_field")
                }
            } footer: {
                if selectedIndicator != nil {
                    Text("已填入常用单位与参考范围，可按报告修改")
                } else if customIndicatorName != nil {
                    Text("保存后自动新建该指标")
                }
            }

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(AppTheme.abnormal)
                    .accessibilityIdentifier("obs_entry_validation_error")
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("录入指标")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { onSavedCancel() }
                    .accessibilityIdentifier("cancel_manual_observation")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    save()
                }
                .font(.headline)
                .disabled(!canSave)
                .accessibilityIdentifier("save_manual_observation")
            }
            KeyboardBarToolbar.dismissItem()
        }
    }

    @Environment(\.dismiss) private var dismiss
    private func onSavedCancel() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        dismiss()
    }

    private func dismissPickerKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var recentMemberIndicators: [IndicatorDefinition] {
        var seen = Set<UUID>()
        var result: [IndicatorDefinition] = []
        for obs in memberObservations {
            guard let ind = obs.indicator, ind.isActive, seen.insert(ind.id).inserted else { continue }
            result.append(ind)
            if result.count >= 12 { break }
        }
        return result
    }

    private func manualBinding(_ value: Binding<String>, clearing auto: Binding<String?>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue },
            set: { newValue in
                value.wrappedValue = newValue
                if newValue != auto.wrappedValue { auto.wrappedValue = nil }
            }
        )
    }

    private func pickIndicator(_ ind: IndicatorDefinition) {
        indicatorID = ind.id
        customIndicatorName = nil
        let latest = memberObservations.first { $0.indicator?.id == ind.id }
        applyAutoDefaults(
            unit: latest?.unit ?? ind.commonUnits.first ?? "",
            low: latest?.referenceLow?.cleanNumberString ?? "",
            high: latest?.referenceHigh?.cleanNumberString ?? ""
        )
        pickerSearch = ""
        showPicker = false
    }

    /// 仅当当前值为空或仍是上一次自动带出的值（用户未手动修改）时才随指标切换更新，避免串用上一条指标的单位/参考范围
    private func applyAutoDefaults(unit newUnit: String, low newLow: String, high newHigh: String) {
        if unit.isEmpty || unit == autoUnit {
            unit = newUnit
            autoUnit = newUnit.isEmpty ? nil : newUnit
        }
        if refLow.isEmpty || refLow == autoLow {
            refLow = newLow
            autoLow = newLow.isEmpty ? nil : newLow
        }
        if refHigh.isEmpty || refHigh == autoHigh {
            refHigh = newHigh
            autoHigh = newHigh.isEmpty ? nil : newHigh
        }
    }

    private func save() {
        let parsed: (numeric: Double?, text: String?, low: Double?, high: Double?)
        do {
            parsed = try ObservationValueParser.validated(value, low: refLow, high: refHigh)
        } catch {
            validationError = error.localizedDescription
            return
        }
        let trimmedUnit = unit.trimmingCharacters(in: .whitespaces)
        let customName = customIndicatorName?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            var summary = ""
            let savedInd = try Persistence.transaction(context) { () throws -> IndicatorDefinition in
                let ind: IndicatorDefinition
                if let selectedIndicator {
                    ind = selectedIndicator
                } else if let customName, !customName.isEmpty {
                    ind = try ArchiveRepository(context: context).findOrCreateIndicator(name: customName)
                } else {
                    throw ObservationInputError.invalidValue
                }
                let displayValue = parsed.numeric?.cleanNumberString ?? parsed.text ?? ""
                summary = [displayValue, trimmedUnit].filter { !$0.isEmpty }.joined(separator: " ")
                context.insert(ObservationRecord(
                    member: member, indicator: ind, observedAt: date,
                    valueNumeric: parsed.numeric, valueText: parsed.text,
                    unit: trimmedUnit.isEmpty ? nil : trimmedUnit,
                    referenceLow: parsed.low, referenceHigh: parsed.high,
                    encounter: encounter
                ))
                return ind
            }
            validationError = nil
            onSaved(savedInd, summary)
        } catch {
            validationError = "保存未完成：\(error.localizedDescription)"
        }
    }
}

/// 可搜索的指标选择内容（不带内层 NavigationStack，嵌入 ObservationEntrySheet 外层栈内原地切换）
private struct IndicatorPickerContent: View {
    let indicators: [IndicatorDefinition]
    let recentIndicators: [IndicatorDefinition]
    @Binding var search: String
    let onPick: (IndicatorDefinition) -> Void
    let onCreateCustom: (String) -> Void
    let onCancel: () -> Void

    private var trimmed: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [IndicatorDefinition] {
        guard !trimmed.isEmpty else {
            let recentIDs = Set(recentIndicators.map(\.id))
            return indicators
                .filter { !recentIDs.contains($0.id) }
                .sorted { $0.canonicalName.localizedStandardCompare($1.canonicalName) == .orderedAscending }
        }
        let q = trimmed.lowercased()
        let matched = indicators.filter { ind in
            ind.canonicalName.lowercased().contains(q)
                || ind.aliases.contains { $0.lowercased().contains(q) }
        }
        return matched.sorted { lhs, rhs in
            let lp = lhs.canonicalName.lowercased().hasPrefix(q)
            let rp = rhs.canonicalName.lowercased().hasPrefix(q)
            if lp != rp { return lp }
            if lhs.canonicalName.count != rhs.canonicalName.count {
                return lhs.canonicalName.count < rhs.canonicalName.count
            }
            return lhs.canonicalName.localizedStandardCompare(rhs.canonicalName) == .orderedAscending
        }
    }

    private var hasExactMatch: Bool {
        indicators.contains { $0.canonicalName.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        List {
            if !trimmed.isEmpty && !hasExactMatch {
                Section {
                    Button {
                        onCreateCustom(trimmed)
                    } label: {
                        Label("新建指标「\(trimmed)」", systemImage: "plus.circle.fill")
                            .foregroundStyle(AppTheme.primary)
                    }
                    .accessibilityIdentifier("create_custom_indicator")
                }
            }

            if trimmed.isEmpty && !recentIndicators.isEmpty {
                Section("我的指标（最近记录）") {
                    ForEach(recentIndicators, id: \.id) { ind in
                        indicatorRow(ind)
                    }
                }
            }

            Section(trimmed.isEmpty ? "指标词典（共 \(indicators.count) 项）" : "匹配指标（\(filtered.count)）") {
                ForEach(filtered, id: \.id) { ind in
                    indicatorRow(ind)
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索指标名称或别名")
        .navigationTitle("选择指标")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onCancel) }
            KeyboardBarToolbar.dismissItem()
        }
    }

    private func indicatorRow(_ ind: IndicatorDefinition) -> some View {
        Button {
            onPick(ind)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ind.canonicalName).foregroundStyle(AppTheme.ink)
                    if let unit = ind.commonUnits.first, !unit.isEmpty {
                        Text("常用单位：\(unit)").font(.caption2).foregroundStyle(AppTheme.secondary)
                    }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ind.canonicalName)
        .accessibilityHint(ind.commonUnits.first.map { "常用单位：\($0)" } ?? "")
        .accessibilityAddTraits(.isButton)
    }
}

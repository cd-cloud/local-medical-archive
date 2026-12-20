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
            Form {
                Section {
                    Button {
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
                    }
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
                        .foregroundStyle(.red)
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
                // 主「保存」放导航栏，键盘弹出时不被底部悬浮键盘工具栏胶囊遮挡，一键即可保存关闭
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
            .sheet(isPresented: $showPicker) {
                IndicatorPickerSheet(
                    indicators: indicators,
                    recentIndicators: recentMemberIndicators,
                    onPick: { pickIndicator($0) },
                    onCreateCustom: { name in
                        indicatorID = nil
                        customIndicatorName = name
                        applyAutoDefaults(unit: "", low: "", high: "")
                        showPicker = false
                    },
                    onCancel: { showPicker = false }
                )
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    private func onSavedCancel() { dismiss() }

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

/// 可搜索的指标选择器：优先展示本人已记录的指标，支持按名称/别名检索词典，未收录时可一键新建
private struct IndicatorPickerSheet: View {
    let indicators: [IndicatorDefinition]
    let recentIndicators: [IndicatorDefinition]
    let onPick: (IndicatorDefinition) -> Void
    let onCreateCustom: (String) -> Void
    let onCancel: () -> Void

    @State private var search = ""

    private var trimmed: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [IndicatorDefinition] {
        guard !trimmed.isEmpty else {
            let recentIDs = Set(recentIndicators.map(\.id))
            return Array(indicators.filter { !recentIDs.contains($0.id) }.prefix(40))
        }
        let q = trimmed.lowercased()
        let matched = indicators.filter { ind in
            ind.canonicalName.lowercased().contains(q)
                || ind.aliases.contains { $0.lowercased().contains(q) }
        }
        return Array(matched.sorted { lhs, rhs in
            let lp = lhs.canonicalName.lowercased().hasPrefix(q)
            let rp = rhs.canonicalName.lowercased().hasPrefix(q)
            if lp != rp { return lp }
            return lhs.canonicalName.count < rhs.canonicalName.count
        }.prefix(50))
    }

    private var hasExactMatch: Bool {
        indicators.contains { $0.canonicalName.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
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

                Section(trimmed.isEmpty ? "指标词典（可搜索全部 \(indicators.count) 项）" : "匹配指标（\(filtered.count)）") {
                    ForEach(filtered, id: \.id) { ind in
                        indicatorRow(ind)
                    }
                }
            }
            .appListBackground()
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索指标名称或别名")
            .navigationTitle("选择指标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onCancel) }
            }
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
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ind.canonicalName)
        .accessibilityHint(ind.commonUnits.first.map { "常用单位：\($0)" } ?? "")
        .accessibilityAddTraits(.isButton)
    }
}

import SwiftData
import SwiftUI

struct ObservationEntrySheet: View {
    let member: FamilyMember
    let indicators: [IndicatorDefinition]
    var encounter: Encounter? = nil
    var onDone: () -> Void
    @Environment(\.modelContext) private var context

    @State private var saved = false
    @State private var indicatorID: UUID?
    @State private var date: Date

    init(member: FamilyMember, indicators: [IndicatorDefinition], encounter: Encounter? = nil, onDone: @escaping () -> Void) {
        self.member = member
        self.indicators = indicators
        self.encounter = encounter
        self.onDone = onDone
        _date = State(initialValue: encounter?.encounterDate ?? Date())
    }
    @State private var value = ""
    @State private var unit = ""
    @State private var refLow = ""
    @State private var refHigh = ""
    @State private var validationError: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("指标", selection: $indicatorID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(indicators) { Text($0.canonicalName).tag(UUID?.some($0.id)) }
                }
                DatePicker("检测日期", selection: $date, displayedComponents: .date)
                TextField("数值或文本结果（如 7.2 / <0.01 / 阴性）", text: $value)
                TextField("单位", text: $unit)
                TextField("参考下限", text: $refLow).keyboardType(.decimalPad)
                TextField("参考上限", text: $refHigh).keyboardType(.decimalPad)
                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("obs_entry_validation_error")
                }
                Button("保存") {
                    guard !saved else { return }
                    guard let ind = indicators.first(where: { $0.id == indicatorID }) else { return }
                    let parsed: (numeric: Double?, text: String?, low: Double?, high: Double?)
                    do {
                        parsed = try ObservationValueParser.validated(value, low: refLow, high: refHigh)
                    } catch {
                        validationError = error.localizedDescription
                        return
                    }
                    validationError = nil
                    guard Persistence.update(context, {
                        context.insert(ObservationRecord(
                            member: member, indicator: ind, observedAt: date,
                            valueNumeric: parsed.numeric, valueText: parsed.text,
                            unit: unit.isEmpty ? nil : unit,
                            referenceLow: parsed.low, referenceHigh: parsed.high,
                            encounter: encounter
                        ))
                    }) else { return }
                    saved = true
                    onDone()
                }
                .disabled(indicatorID == nil || value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .appListBackground()
            .navigationTitle("录入指标")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
        }
    }
}

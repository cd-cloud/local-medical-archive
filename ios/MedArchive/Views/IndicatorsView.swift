import Charts
import SwiftData
import SwiftUI

struct IndicatorsView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \IndicatorDefinition.canonicalName) private var indicators: [IndicatorDefinition]
    @Query(sort: \ObservationRecord.observedAt) private var allObservations: [ObservationRecord]
    @State private var selectedIndicatorID: UUID?
    @State private var showEntry = false
    @State private var editingObs: ObservationRecord?

    private var memberIndicators: [IndicatorDefinition] {
        let usedIDs = Set(allObservations.filter { $0.member?.id == member?.id && $0.isConfirmed }.compactMap(\.indicator?.id))
        return indicators.filter { usedIDs.contains($0.id) && $0.isActive }
    }
    private var selected: IndicatorDefinition? {
        memberIndicators.first(where: { $0.id == selectedIndicatorID }) ?? memberIndicators.first
    }
    private var points: [ObservationRecord] {
        guard let ind = selected else { return [] }
        return allObservations.filter {
            $0.member?.id == member?.id && $0.indicator?.id == ind.id && $0.isConfirmed && $0.valueNumeric != nil
        }.sorted { $0.observedAt < $1.observedAt }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("选择指标", selection: $selectedIndicatorID) {
                    Text("请选择指标").tag(UUID?.none)
                    ForEach(memberIndicators) { ind in
                        Text(ind.canonicalName).tag(UUID?.some(ind.id))
                    }
                }
                .pickerStyle(.menu)
                .padding(12)
                .appCardBackground(cornerRadius: 12)

                if let ind = selected {
                    SectionCard(title: "\(ind.canonicalName) 趋势", actionTitle: "仅含已确认记录") {
                        if points.isEmpty {
                            Text("暂无已确认的数值记录").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
                        } else {
                            Chart {
                                if let low = points.compactMap(\.referenceLow).first,
                                   let high = points.compactMap(\.referenceHigh).first, low < high {
                                    RectangleMark(
                                        xStart: nil, xEnd: nil,
                                        yStart: .value("下限", low), yEnd: .value("上限", high)
                                    )
                                    .foregroundStyle(AppTheme.primary.opacity(0.08))
                                }
                                ForEach(points) { p in
                                    LineMark(
                                        x: .value("日期", p.observedAt),
                                        y: .value("数值", p.valueNumeric ?? 0)
                                    )
                                    .foregroundStyle(AppTheme.primary)
                                    .interpolationMethod(.catmullRom)
                                    PointMark(
                                        x: .value("日期", p.observedAt),
                                        y: .value("数值", p.valueNumeric ?? 0)
                                    )
                                    .foregroundStyle(AppTheme.primary)
                                    .symbolSize(50)
                                }
                            }
                            .chartYAxisLabel(ind.commonUnits.first ?? "")
                            .chartYScale(domain: .automatic(includesZero: false))
                            .chartXAxis {
                                AxisMarks(values: points.map(\.observedAt)) { _ in
                                    AxisGridLine()
                                    AxisValueLabel(format: .dateTime.year().month(.twoDigits).day(.twoDigits), centered: true)
                                }
                            }
                            .frame(height: 210)
                        }

                        ForEach(points.reversed()) { p in
                            Button {
                                editingObs = p
                            } label: {
                                HStack {
                                    Text(p.observedAt.medicalDateString).font(.caption).monospacedDigit()
                                    Spacer()
                                    Text("\(p.valueNumeric?.cleanNumberString ?? "") \(p.unit ?? "")").font(.subheadline.weight(.semibold))
                                    Text(refLabel(p)).font(.caption2).foregroundStyle(.secondary)
                                    Image(systemName: "pencil.circle").font(.caption).foregroundStyle(AppTheme.primary)
                                }
                                .foregroundStyle(AppTheme.ink)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    EmptyStateView(icon: "chart.line.uptrend.xyaxis", title: "暂无指标记录",
                                   hint: "识别化验单并确认候选后会自动生成趋势，也可手动录入。")
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("指标趋势")
        .onAppear {
            if selectedIndicatorID == nil { selectedIndicatorID = memberIndicators.first?.id }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showEntry = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showEntry) {
            if let member {
                ObservationEntrySheet(member: member, indicators: indicators.filter(\.isActive)) {
                    showEntry = false
                }
            }
        }
        .sheet(item: $editingObs) { obs in
            ObservationEditSheet(obs: obs) { editingObs = nil }
        }
    }

    private func refLabel(_ p: ObservationRecord) -> String {
        if let l = p.referenceLow, let h = p.referenceHigh {
            return "参考 \(l.cleanNumberString)–\(h.cleanNumberString)"
        }
        return ""
    }
}

struct ObservationEntrySheet: View {
    let member: FamilyMember
    let indicators: [IndicatorDefinition]
    var onDone: () -> Void
    @Environment(\.modelContext) private var context

    @State private var indicatorID: UUID?
    @State private var date = Date()
    @State private var value = ""
    @State private var unit = ""
    @State private var refLow = ""
    @State private var refHigh = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("指标", selection: $indicatorID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(indicators) { Text($0.canonicalName).tag(UUID?.some($0.id)) }
                }
                DatePicker("检测日期", selection: $date, displayedComponents: .date)
                TextField("数值", text: $value).keyboardType(.decimalPad)
                TextField("单位", text: $unit)
                TextField("参考下限", text: $refLow).keyboardType(.decimalPad)
                TextField("参考上限", text: $refHigh).keyboardType(.decimalPad)
                Button("保存") {
                    guard let ind = indicators.first(where: { $0.id == indicatorID }), let v = Double(value) else { return }
                    context.insert(ObservationRecord(
                        member: member, indicator: ind, observedAt: date,
                        valueNumeric: v, unit: unit.isEmpty ? nil : unit,
                        referenceLow: Double(refLow), referenceHigh: Double(refHigh)
                    ))
                    try? context.save()
                    onDone()
                }
                .disabled(indicatorID == nil || Double(value) == nil)
            }
            .appListBackground()
            .navigationTitle("录入指标")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
        }
    }
}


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
    @State private var showDeleteConfirm = false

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
        NavigationStack {
            Form {
                Section(obs.indicator?.canonicalName ?? "指标记录") {
                    DatePicker("检测日期", selection: $date, displayedComponents: .date)
                    TextField("数值", text: $value).keyboardType(.decimalPad)
                    TextField("单位", text: $unit)
                    TextField("参考下限", text: $refLow).keyboardType(.decimalPad)
                    TextField("参考上限", text: $refHigh).keyboardType(.decimalPad)
                }
                Section {
                    Button("保存修改") {
                        let trimmed = value.trimmingCharacters(in: .whitespaces)
                        if let num = Double(trimmed) {
                            obs.valueNumeric = num
                            obs.valueText = nil
                        } else {
                            obs.valueNumeric = nil
                            obs.valueText = trimmed.isEmpty ? nil : trimmed
                        }
                        obs.observedAt = date
                        obs.unit = unit.trimmingCharacters(in: .whitespaces).isEmpty ? nil : unit.trimmingCharacters(in: .whitespaces)
                        obs.referenceLow = Double(refLow)
                        obs.referenceHigh = Double(refHigh)
                        try? context.save()
                        state.toastMessage = "指标记录已更新"
                        onDone()
                    }
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("删除此记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .navigationTitle("编辑指标记录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
            .confirmationDialog("确定删除这条指标记录吗？此操作不可恢复。", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    context.delete(obs)
                    try? context.save()
                    state.toastMessage = "记录已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

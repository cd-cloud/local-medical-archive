import Charts
import SwiftData
import SwiftUI

struct IndicatorsView: View {
    let member: FamilyMember?
    @State private var initialIndicatorID: UUID?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \IndicatorDefinition.canonicalName) private var indicators: [IndicatorDefinition]
    @Query private var allObservations: [ObservationRecord]
    @State private var showEntry = false
    @State private var editingObs: ObservationRecord?
    @State private var managingIndicator: IndicatorDefinition?

    init(member: FamilyMember?, initialIndicatorID: UUID? = nil) {
        self.member = member
        _initialIndicatorID = State(initialValue: initialIndicatorID)
        let mid: UUID = (member?.id).orUnmatchable
        _allObservations = Query(
            filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed },
            sort: \ObservationRecord.observedAt
        )
    }

    private var memberObservations: [ObservationRecord] { allObservations }

    /// 单遍按指标分组（已按检测日期升序），避免默认指标与下拉计数按 O(指标数² × 记录数) 反复过滤
    private var observationsByIndicator: [UUID: [ObservationRecord]] {
        var map: [UUID: [ObservationRecord]] = [:]
        for obs in allObservations {
            if let iid = obs.indicator?.id { map[iid, default: []].append(obs) }
        }
        return map
    }
    private var memberIndicators: [IndicatorDefinition] {
        let byID = observationsByIndicator
        return indicators.filter { byID[$0.id] != nil && $0.isActive }
    }
    private var selected: IndicatorDefinition? {
        memberIndicators.first(where: { $0.id == state.selectedIndicatorID }) ?? defaultIndicator
    }
    /// 默认选中已确认记录最多(并列时取最近有记录)的指标,避免落在只有单个点的指标上看不出趋势
    private var defaultIndicator: IndicatorDefinition? {
        let byID = observationsByIndicator
        return memberIndicators.max { a, b in
            let ra = byID[a.id] ?? []
            let rb = byID[b.id] ?? []
            if ra.count != rb.count { return ra.count < rb.count }
            return (ra.last?.observedAt ?? .distantPast) < (rb.last?.observedAt ?? .distantPast)
        }
    }
    private var selectedRecords: [ObservationRecord] {
        guard let ind = selected else { return [] }
        return observationsByIndicator[ind.id] ?? []
    }
    /// 数值记录按单位分组,绝不静默合并不同量纲
    private var unitGroups: [(unit: String, points: [ObservationRecord])] {
        let numeric = selectedRecords.filter { $0.valueNumeric != nil }
        let grouped = Dictionary(grouping: numeric) { ($0.unit?.isEmpty == false ? $0.unit! : "(无单位)") }
        return grouped.keys.sorted().map { ($0, grouped[$0]!.sorted { $0.observedAt < $1.observedAt }) }
    }
    private var textRecords: [ObservationRecord] {
        selectedRecords.filter { $0.valueNumeric == nil && !($0.valueText ?? "").isEmpty }
    }

    @State private var showChartDetail = false

    /// 最新一次结果异常的指标（数值超参考范围，或文字结果提示异常且已排除「未见明显异常/正常/阴性」）
    private var abnormalIndicators: [IndicatorDefinition] {
        let byID = observationsByIndicator
        return memberIndicators.filter { ind in
            guard let latest = byID[ind.id]?.last else { return false }
            return ObservationAbnormality.isAbnormal(latest)
        }
    }

    var body: some View {
        @Bindable var state = state
        let byIndicator = observationsByIndicator
        let useOverview = memberIndicators.count > 3 && !showChartDetail && initialIndicatorID == nil
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if !useOverview && memberIndicators.count > 3 {
                        Button {
                            initialIndicatorID = nil
                            withAnimation { showChartDetail = false }
                        } label: {
                            Label("全部指标 (\(memberIndicators.count))", systemImage: "chevron.left")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("back_to_indicator_list")
                    }
                    Spacer()
                    Button {
                        showEntry = true
                    } label: {
                        Label("手动记一项", systemImage: "plus")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(AppTheme.primarySoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    if !useOverview, let ind = selected {
                        Menu {
                            Button {
                                managingIndicator = ind
                            } label: {
                                Label("合并指标 / 添加别名…", systemImage: "arrow.triangle.merge")
                            }
                            .accessibilityIdentifier("open_indicator_manage")
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                                .foregroundStyle(AppTheme.secondary)
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("指标管理")
                        .accessibilityIdentifier("manage_indicator_menu")
                    }
                }

                if useOverview {
                    indicatorOverview(byIndicator: byIndicator)
                } else {
                    if memberIndicators.count > 1 && memberIndicators.count <= 3 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(memberIndicators) { ind in
                                    let active = selected?.id == ind.id
                                    Button {
                                        state.selectedIndicatorID = ind.id
                                    } label: {
                                        Text(ind.canonicalName)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(active ? .white : AppTheme.primary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(active ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if let ind = selected {
                        SectionCard(title: "\(ind.canonicalName) 趋势") {
                            if unitGroups.count > 1 {
                                Label("不同单位的结果已分开展示，未做自动换算。", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }

                            if unitGroups.isEmpty && textRecords.isEmpty {
                                Text("暂无已确认的检测记录").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
                            }

                            ForEach(unitGroups, id: \.unit) { group in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("单位：\(group.unit)（\(group.points.count) 条）")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.secondary)
                                        Spacer()
                                        if let delta = deltaText(for: group.points, unit: group.unit) {
                                            BadgeView(text: delta.text, tint: delta.tint)
                                        }
                                    }
                                    if group.points.count == 1 {
                                        HStack(spacing: 8) {
                                            Image(systemName: "chart.line.uptrend.xyaxis")
                                                .foregroundStyle(AppTheme.primary)
                                            Text("已记录 1 次结果，下次复查录入后即可看到变化趋势")
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.secondary)
                                        }
                                        .padding(.vertical, 10)
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(AppTheme.primarySoft.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                                    } else {
                                        IndicatorUnitChart(unit: group.unit, points: group.points)
                                    }
                                    ForEach(group.points.reversed()) { p in
                                        observationRow(p)
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            if !textRecords.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("文字结果（\(textRecords.count) 条）")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.secondary)
                                    ForEach(textRecords.reversed()) { p in
                                        observationRow(p)
                                    }
                                }
                                .padding(.top, 6)
                            }
                        }
                    } else {
                        EmptyStateView(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "还没有指标趋势",
                            hint: "拍一张化验单确认后会自动绘制变化曲线，也可点上方「+ 手动记一项」补充。"
                        )
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .onAppear {
            if let initialIndicatorID {
                state.selectedIndicatorID = initialIndicatorID
                showChartDetail = true
            }
            if state.selectedIndicatorID == nil || !memberIndicators.contains(where: { $0.id == state.selectedIndicatorID }) {
                state.selectedIndicatorID = defaultIndicator?.id
            }
        }
        .onChange(of: member?.id) { _, _ in
            initialIndicatorID = nil
            state.selectedIndicatorID = defaultIndicator?.id
            showChartDetail = false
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
        .sheet(item: $managingIndicator) { ind in
            IndicatorManageSheet(
                source: ind,
                otherIndicators: memberIndicators.filter { $0.id != ind.id },
                onMerged: { target in
                    state.selectedIndicatorID = target.id
                    managingIndicator = nil
                },
                onDone: { managingIndicator = nil }
            )
        }
    }

    /// 指标总览：异常指标置顶 + 全部指标最新值列表，点哪一项进哪一项的趋势详情
    @ViewBuilder
    private func indicatorOverview(byIndicator: [UUID: [ObservationRecord]]) -> some View {
        let abnormal = abnormalIndicators
        if !abnormal.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("需要关注（\(abnormal.count) 项异常）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                VStack(spacing: 0) {
                    ForEach(Array(abnormal.enumerated()), id: \.element.id) { idx, ind in
                        indicatorOverviewRow(ind, records: byIndicator[ind.id] ?? [])
                        if idx < abnormal.count - 1 { Divider().padding(.leading, 4) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .appCardBackground(cornerRadius: 14)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            Text("全部指标（\(memberIndicators.count) 项）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondary)
            VStack(spacing: 0) {
                ForEach(Array(memberIndicators.enumerated()), id: \.element.id) { idx, ind in
                    indicatorOverviewRow(ind, records: byIndicator[ind.id] ?? [])
                    if idx < memberIndicators.count - 1 { Divider().padding(.leading, 4) }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .appCardBackground(cornerRadius: 14)
        }
    }

    private func indicatorOverviewRow(_ ind: IndicatorDefinition, records: [ObservationRecord]) -> some View {
        let latest = records.last
        let status = latest.map { abnormalStatus($0) } ?? .normal
        let abnormal = status != .normal
        return Button {
            state.selectedIndicatorID = ind.id
            withAnimation { showChartDetail = true }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(ind.canonicalName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(abnormal ? .red : AppTheme.ink)
                    Text("\(ind.categoryName) · \(records.count) 次记录\(latest.map { " · 最近 \($0.observedAt.medicalDateString)" } ?? "")")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                }
                Spacer(minLength: 4)
                if let latest {
                    Text("\(latest.valueText ?? latest.valueNumeric?.cleanNumberString ?? "") \(latest.unit ?? "")\(status.suffix)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(status.tint)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func observationRow(_ p: ObservationRecord) -> some View {
        let status = abnormalStatus(p)
        return Button {
            editingObs = p
        } label: {
            HStack {
                Text(p.observedAt.medicalDateString).font(.caption).monospacedDigit()
                Spacer()
                Text("\(p.valueText ?? p.valueNumeric?.cleanNumberString ?? "") \(p.unit ?? "")\(status.suffix)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.tint)
                Text(refLabel(p)).font(.caption2).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.primary)
            }
            .foregroundStyle(AppTheme.ink)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看原始单据、对应就诊和编辑记录")
    }

    private enum AbnormalState {
        case normal, high, low, text

        var suffix: String {
            switch self {
            case .normal: ""
            case .high: " ↑"
            case .low: " ↓"
            case .text: " !"
            }
        }

        var tint: Color {
            switch self {
            case .normal: AppTheme.ink
            case .high, .text: .red
            case .low: .orange
            }
        }
    }

    private func abnormalStatus(_ p: ObservationRecord) -> AbnormalState {
        switch ObservationAbnormality.flag(
            valueNumeric: p.valueNumeric, valueText: p.valueText,
            referenceLow: p.referenceLow, referenceHigh: p.referenceHigh
        ) {
        case "↑": .high
        case "↓": .low
        case "!": .text
        default: .normal
        }
    }

    private func deltaText(for pts: [ObservationRecord], unit: String) -> (text: String, tint: Color)? {
        guard pts.count >= 2, let last = pts.last?.valueNumeric, let prev = pts[pts.count - 2].valueNumeric else { return nil }
        let diff = last - prev
        if abs(diff) < 1e-9 { return ("较上次持平", AppTheme.secondary) }
        let sign = diff > 0 ? "+" : ""
        let arrow = diff > 0 ? "↑" : "↓"
        let formatted = String(format: "%.2f", diff).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        let u = unit == "(无单位)" ? "" : " \(unit)"
        // 涨跌方向本身不代表好坏（下降往往是好转），变化徽标保持中性色，红色仅用于标识当前值异常
        return ("较上次 \(arrow) \(sign)\(formatted)\(u)", AppTheme.secondary)
    }

    private func refLabel(_ p: ObservationRecord) -> String {
        if let l = p.referenceLow, let h = p.referenceHigh {
            return "参考 \(l.cleanNumberString)–\(h.cleanNumberString)"
        }
        if let h = p.referenceHigh { return "参考 <\(h.cleanNumberString)" }
        if let l = p.referenceLow { return "参考 >\(l.cleanNumberString)" }
        if let t = p.referenceText, !t.isEmpty { return "参考 \(t)" }
        return ""
    }
}

private struct IndicatorUnitChart: View {
    let unit: String
    let points: [ObservationRecord]
    @State private var selectedDate: Date?

    private var uniformReference: (low: Double?, high: Double?)? {
        // 支持单侧参考界限（如 肌钙蛋白 <0.04、HBV-DNA <100）：已填写口径一致即展示；历史口径变化则取最近一次有效界限
        let withRef = points.filter { $0.referenceLow != nil || $0.referenceHigh != nil }
        guard let first = withRef.first else { return nil }
        let l = first.referenceLow, h = first.referenceHigh
        if let l, let h, l >= h { return nil }
        if withRef.allSatisfy({ $0.referenceLow == l && $0.referenceHigh == h }) {
            return (l, h)
        }
        guard let latest = withRef.max(by: { $0.observedAt < $1.observedAt }) else { return nil }
        if let rl = latest.referenceLow, let rh = latest.referenceHigh, rl >= rh { return nil }
        return (latest.referenceLow, latest.referenceHigh)
    }

    private var selectedPoint: ObservationRecord? {
        guard let selectedDate else { return nil }
        return points.min { abs($0.observedAt.timeIntervalSince(selectedDate)) < abs($1.observedAt.timeIntervalSince(selectedDate)) }
    }

    private func pointColor(_ p: ObservationRecord) -> Color {
        guard let v = p.valueNumeric else { return AppTheme.primary }
        if let h = p.referenceHigh, v > h { return .red }
        if let l = p.referenceLow, v < l { return .orange }
        return AppTheme.primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let sp = selectedPoint {
                HStack(spacing: 8) {
                    Text(sp.observedAt.medicalDateString).font(.caption).monospacedDigit().foregroundStyle(AppTheme.secondary)
                    Text("\(sp.valueText ?? sp.valueNumeric?.cleanNumberString ?? "") \(unit == "(无单位)" ? "" : unit)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(pointColor(sp))
                    if let h = sp.hospitalOrLab, !h.isEmpty {
                        Text(h).font(.caption2).foregroundStyle(AppTheme.secondary).lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(AppTheme.primarySoft, in: Capsule())
            }
            Chart {
                if let ref = uniformReference {
                    if let low = ref.low, let high = ref.high {
                        RectangleMark(
                            xStart: nil, xEnd: nil,
                            yStart: .value("下限", low), yEnd: .value("上限", high)
                        )
                        .foregroundStyle(AppTheme.primary.opacity(0.14))
                    } else if let high = ref.high {
                        RuleMark(y: .value("参考上限", high))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(AppTheme.primary.opacity(0.55))
                    } else if let low = ref.low {
                        RuleMark(y: .value("参考下限", low))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(AppTheme.primary.opacity(0.55))
                    }
                }
                ForEach(points) { p in
                    LineMark(
                        x: .value("日期", p.observedAt),
                        y: .value("数值", p.valueNumeric ?? 0)
                    )
                    .foregroundStyle(AppTheme.primary)
                    .interpolationMethod(.linear)
                    PointMark(
                        x: .value("日期", p.observedAt),
                        y: .value("数值", p.valueNumeric ?? 0)
                    )
                    .foregroundStyle(pointColor(p))
                    .symbolSize(55)
                }
                if let sp = selectedPoint {
                    RuleMark(x: .value("选中日期", sp.observedAt))
                        .foregroundStyle(AppTheme.secondary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                }
            }
            .chartYAxisLabel(unit == "(无单位)" ? "" : unit)
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                if points.count <= 4 {
                    AxisMarks(values: points.map(\.observedAt)) { value in
                        AxisGridLine()
                        if let date = value.as(Date.self) {
                            AxisValueLabel(date.medicalDateString, centered: true)
                                .font(.system(size: 9))
                        }
                    }
                } else {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        if let date = value.as(Date.self) {
                            AxisValueLabel(date.medicalDateString, centered: true)
                                .font(.system(size: 9))
                        }
                    }
                }
            }
            .chartXSelection(value: $selectedDate)
            .frame(height: 210)
        }
    }
}

/// 统一不同医院对同一项指标的叫法：合并重复指标曲线，或为当前指标添加别名
struct IndicatorManageSheet: View {
    let source: IndicatorDefinition
    let otherIndicators: [IndicatorDefinition]
    var onMerged: (IndicatorDefinition) -> Void
    var onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var aliasInput = ""
    @State private var mergeSearch = ""
    @State private var inlineError: String?
    @State private var pendingTarget: IndicatorDefinition?

    /// 默认只列出名称有重合的相近指标，避免把完全不相关的指标平铺出来误点合并；其余需主动搜索确认
    private var suggestedTargets: [IndicatorDefinition] {
        let query = mergeSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            return otherIndicators.filter {
                $0.canonicalName.lowercased().contains(query)
                    || $0.aliases.contains { $0.lowercased().contains(query) }
            }
        }
        let sourceLetters = Set(source.canonicalName.filter { $0.isLetter || $0.isNumber })
        return otherIndicators.filter { cand in
            let candLetters = Set(cand.canonicalName.filter { $0.isLetter || $0.isNumber })
            let shared = sourceLetters.intersection(candLetters).count
            let aliasRelated = cand.aliases.contains { alias in
                alias.count >= 2 && (source.canonicalName.localizedStandardContains(alias)
                                     || alias.localizedStandardContains(source.canonicalName))
            }
            return shared >= 2 || aliasRelated
        }
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                if !source.aliases.isEmpty {
                    Section {
                        ForEach(source.aliases, id: \.self) { alias in
                            HStack {
                                Text(alias).font(.subheadline).foregroundStyle(AppTheme.ink)
                                Spacer()
                            }
                            .swipeActions(edge: .trailing) {
                                Button("移除", role: .destructive) {
                                    if Persistence.update(context, { source.aliases.removeAll { $0 == alias } }) {
                                        state.toastMessage = "已移除别名「\(alias)」"
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("当前已识别的其他叫法（左滑可移除误加的别名）")
                    }
                }

                Section {
                    TextField("输入其他医院报告上的名称（如 HbA1c）", text: $aliasInput)
                        .accessibilityIdentifier("indicator_alias_input")
                    if let inlineError {
                        Text(inlineError).font(.caption).foregroundStyle(.red)
                    }
                    Button("添加别名") {
                        do {
                            let moved = try ArchiveRepository(context: context).addIndicatorAlias(aliasInput, to: source)
                            state.toastMessage = moved > 0
                                ? "已合并同名指标（迁移 \(moved) 条记录），今后会自动归入本曲线"
                                : "别名已添加，今后识别到该名称会自动归入本曲线"
                            aliasInput = ""
                            inlineError = nil
                        } catch {
                            inlineError = error.localizedDescription
                        }
                    }
                    .disabled(aliasInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("add_indicator_alias_button")
                } header: {
                    Text("添加别名")
                } footer: {
                    Text("添加后，今后拍照识别到这种写法会自动归入「\(source.canonicalName)」；若已存在同名指标会自动合并。")
                }

                if !otherIndicators.isEmpty {
                    Section {
                        TextField("搜索要并入的指标名称", text: $mergeSearch)
                            .accessibilityIdentifier("indicator_merge_search")
                        if suggestedTargets.isEmpty {
                            Text(mergeSearch.isEmpty
                                 ? "未发现名称相近的其他指标。通常用上方「添加别名」即可；确需合并时可在上方搜索名称。"
                                 : "没有匹配该名称的指标")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        } else {
                            ForEach(suggestedTargets) { target in
                                Button {
                                    pendingTarget = target
                                } label: {
                                    HStack {
                                        Text(target.canonicalName).foregroundStyle(AppTheme.ink)
                                        Spacer()
                                        Image(systemName: "arrow.triangle.merge").foregroundStyle(AppTheme.primary)
                                    }
                                }
                                .accessibilityIdentifier("merge_indicator_target_\(target.id.uuidString)")
                            }
                        }
                    } header: {
                        Text("或把「\(source.canonicalName)」合并到已有指标")
                    } footer: {
                        Text("仅适用于同一项检查被误建成了两个指标：合并后历史记录会归入所选指标，当前名称会保留为别名。")
                    }
                }
            }
            .appListBackground()
            .navigationTitle("合并与别名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: onDone) }
            }
            .toast($state.toastMessage)
            .alert("合并指标", isPresented: Binding(
                get: { pendingTarget != nil },
                set: { if !$0 { pendingTarget = nil } }
            )) {
                Button("取消", role: .cancel) { pendingTarget = nil }
                if let target = pendingTarget {
                    Button("合并到「\(target.canonicalName)」") {
                        let ok = Persistence.update(context) {
                            let moved = try ArchiveRepository(context: context).mergeIndicator(source, into: target)
                            state.toastMessage = "已合并到「\(target.canonicalName)」（迁移 \(moved) 条记录）"
                        }
                        if ok { onMerged(target) }
                    }
                }
            } message: {
                if let target = pendingTarget {
                    Text("「\(source.canonicalName)」的全部检测记录将并入「\(target.canonicalName)」，此操作不可撤销。")
                }
            }
        }
    }
}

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
                            obs.valueNumeric = parsed.numeric
                            obs.valueText = parsed.text
                            obs.observedAt = date
                            obs.unit = unit.trimmingCharacters(in: .whitespaces).isEmpty ? nil : unit.trimmingCharacters(in: .whitespaces)
                            obs.referenceLow = parsed.low
                            obs.referenceHigh = parsed.high
                        }) else { return }
                        state.toastMessage = "指标记录已更新"
                        onDone()
                    }
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("删除此记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .navigationTitle("指标记录与来源")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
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

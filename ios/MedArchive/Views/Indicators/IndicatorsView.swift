import Charts
import SwiftData
import SwiftUI

struct IndicatorsView: View {
    let member: FamilyMember?
    @State private var initialIndicatorID: UUID?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(sort: \IndicatorDefinition.canonicalName) private var indicators: [IndicatorDefinition]
    @Query private var allObservations: [ObservationRecord]
    @State private var showEntry = false
    @State private var editingObs: ObservationRecord?
    @State private var managingIndicator: IndicatorDefinition?
    @State private var overviewSearch = ""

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

    private func isPlausible(_ obs: ObservationRecord) -> Bool {
        ObservationValueParser.isVisibleInIndicatorList(
            sourceType: obs.sourceType, numeric: obs.valueNumeric, text: obs.valueText, indicatorName: obs.indicator?.canonicalName
        )
    }

    /// 未读出有效数值的疑似误识记录（如把手写备注当成定量指标结果）：不混入趋势与总览，单独放入待核对区
    private var suspectObservations: [ObservationRecord] {
        allObservations.filter { !isPlausible($0) }
    }

    /// 单遍按指标分组（已按检测日期升序），避免默认指标与下拉计数按 O(指标数² × 记录数) 反复过滤
    private var observationsByIndicator: [UUID: [ObservationRecord]] {
        var map: [UUID: [ObservationRecord]] = [:]
        for obs in allObservations where isPlausible(obs) {
            if let iid = obs.indicator?.id { map[iid, default: []].append(obs) }
        }
        return map
    }
    /// 总览排序：最新结果异常优先，其次最近有记录优先，再按本地化名称序
    private var memberIndicators: [IndicatorDefinition] {
        let byID = observationsByIndicator
        return indicators.filter { byID[$0.id] != nil && $0.isActive }.sorted { a, b in
            let ra = byID[a.id] ?? []
            let rb = byID[b.id] ?? []
            let abnA = ra.last.map { ObservationAbnormality.isAbnormal($0) } ?? false
            let abnB = rb.last.map { ObservationAbnormality.isAbnormal($0) } ?? false
            if abnA != abnB { return abnA }
            let da = ra.last?.observedAt ?? .distantPast
            let db = rb.last?.observedAt ?? .distantPast
            if da != db { return da > db }
            return a.canonicalName.localizedStandardCompare(b.canonicalName) == .orderedAscending
        }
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
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !useOverview, let ind = selected {
                        Button {
                            managingIndicator = ind
                        } label: {
                            Label("合并/别名", systemImage: "arrow.triangle.merge")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(AppTheme.primarySoft, in: Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("指标管理：合并指标 / 添加别名")
                        .accessibilityIdentifier("manage_indicator_menu")
                    }
                }

                if useOverview {
                    indicatorOverview(byIndicator: byIndicator)
                } else {
                    if memberIndicators.count > 1 && memberIndicators.count <= 3 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(memberIndicators, id: \.id) { ind in
                                    let active = selected?.id == ind.id
                                    Button {
                                        state.selectedIndicatorID = ind.id
                                    } label: {
                                        Text(ind.canonicalName)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(active ? AppTheme.onPrimary : AppTheme.primary)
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
                                    .foregroundStyle(AppTheme.warning)
                            }

                            if unitGroups.isEmpty && textRecords.isEmpty {
                                Text("暂无已确认的检测记录").font(.subheadline).foregroundStyle(AppTheme.secondary).padding(.vertical, 20)
                            }

                            ForEach(unitGroups, id: \.unit) { group in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("单位：\(group.unit)（\(group.points.count) 条）")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.secondary)
                                        Spacer()
                                        if let delta = deltaText(for: group.points, unit: group.unit) {
                                            Text(delta)
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.secondary)
                                        }
                                    }
                                    if group.points.count == 1 {
                                        Text("再记录 1 次可查看趋势")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .padding(.vertical, 8)
                                    } else {
                                        IndicatorUnitChart(unit: group.unit, points: group.points)
                                    }
                                    let reversedPoints = Array(group.points.reversed())
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text("历史记录（\(reversedPoints.count) 次）")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .padding(.bottom, 4)
                                        ForEach(Array(reversedPoints.enumerated()), id: \.element.id) { idx, p in
                                            observationRow(p)
                                            if idx < reversedPoints.count - 1 { Divider() }
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            if !textRecords.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("文字结果（\(textRecords.count) 条）")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.secondary)
                                    ForEach(textRecords.reversed(), id: \.id) { p in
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
                            hint: "拍一张化验单并确认指标后会自动生成变化曲线，也可手动补录。"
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
            overviewSearch = ""
            state.selectedIndicatorID = defaultIndicator?.id
            showChartDetail = false
        }
        .sheet(isPresented: $showEntry) {
            if let member {
                ObservationEntrySheet(member: member, indicators: indicators.filter(\.isActive)) { ind, summary in
                    initialIndicatorID = nil
                    state.selectedIndicatorID = ind.id
                    withAnimation { showChartDetail = true }
                    state.toastMessage = summary.isEmpty ? "已记录「\(ind.canonicalName)」" : "已记录「\(ind.canonicalName) \(summary)」"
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

    /// 指标总览：单份完整指标列表（异常项置顶且数值标色，不重复画两份全行列表），点哪一项进哪一项的趋势详情
    @ViewBuilder
    private func indicatorOverview(byIndicator: [UUID: [ObservationRecord]]) -> some View {
        if memberIndicators.count >= 8 {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityHidden(true)
                TextField("搜索指标名称", text: $overviewSearch)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)
                    .accessibilityIdentifier("indicator_overview_search")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        }

        let abnormalCount = abnormalIndicators.count
        let query = overviewSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visibleIndicators = query.isEmpty ? memberIndicators : memberIndicators.filter {
            $0.canonicalName.lowercased().contains(query) || $0.aliases.contains { $0.lowercased().contains(query) }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("全部指标（\(memberIndicators.count) 项）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.secondary)
                Spacer()
                if abnormalCount > 0 {
                    Text("\(abnormalCount) 项需关注")
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                }
            }
            VStack(spacing: 0) {
                if visibleIndicators.isEmpty {
                    Text("没有匹配的指标")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                } else {
                    ForEach(Array(visibleIndicators.enumerated()), id: \.element.id) { idx, ind in
                        indicatorOverviewRow(ind, records: byIndicator[ind.id] ?? [])
                        if idx < visibleIndicators.count - 1 { Divider().padding(.leading, 4) }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .appCardBackground(cornerRadius: 14)
        }

        let suspects = suspectObservations
        if !suspects.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("待核对（\(suspects.count) 条未读出有效结果）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)
                VStack(spacing: 0) {
                    ForEach(Array(suspects.enumerated()), id: \.element.id) { idx, obs in
                        Button { editingObs = obs } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(obs.indicator?.canonicalName ?? "指标")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                    Text(obs.observedAt.medicalDateString)
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Spacer()
                                Text("待补结果")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("suspect_obs_row_\(obs.id.uuidString)")
                        if idx < suspects.count - 1 { Divider().padding(.leading, 4) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .appCardBackground(cornerRadius: 14)
            }
        }
    }

    private func indicatorOverviewRow(_ ind: IndicatorDefinition, records: [ObservationRecord]) -> some View {
        let latest = records.last
        let status = latest.map { abnormalStatus($0) } ?? .normal
        return Button {
            state.selectedIndicatorID = ind.id
            withAnimation { showChartDetail = true }
        } label: {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ind.canonicalName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                        Text("\(ind.categoryName) · \(records.count) 次记录\(latest.map { " · 最近 \($0.observedAt.medicalDateString)" } ?? "")")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        if let latest {
                            Text("\(latest.valueText ?? latest.valueNumeric?.cleanNumberString ?? "") \(latest.unit ?? "")\(status.suffix)")
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(status.tint)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ind.canonicalName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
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
        }
        .buttonStyle(.plain)
    }

    private func observationRow(_ p: ObservationRecord) -> some View {
        let status = abnormalStatus(p)
        return Button {
            editingObs = p
        } label: {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(p.observedAt.medicalDateString).font(.subheadline).monospacedDigit()
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(p.valueText ?? p.valueNumeric?.cleanNumberString ?? "") \(p.unit ?? "")\(status.suffix)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(status.tint)
                        Text(refLabel(p)).font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            } else {
                HStack {
                    Text(p.observedAt.medicalDateString).font(.subheadline).monospacedDigit()
                    Spacer()
                    Text("\(p.valueText ?? p.valueNumeric?.cleanNumberString ?? "") \(p.unit ?? "")\(status.suffix)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(status.tint)
                    Text(refLabel(p)).font(.caption2).foregroundStyle(AppTheme.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.secondary)
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("observation_row_\(p.id.uuidString)")
        .accessibilityHint("查看原始单据、来源就诊信息和编辑记录")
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
            case .high, .text: AppTheme.abnormal
            case .low: AppTheme.warning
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

    private func deltaText(for pts: [ObservationRecord], unit: String) -> String? {
        guard pts.count >= 2, let last = pts.last?.valueNumeric, let prev = pts[pts.count - 2].valueNumeric else { return nil }
        let diff = last - prev
        if abs(diff) < 1e-9 { return "较上次持平" }
        let arrow = diff > 0 ? "↑" : "↓"
        let formatted = String(format: "%.2f", abs(diff)).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        let u = unit == "(无单位)" ? "" : " \(unit)"
        // 涨跌方向本身不代表好坏（下降往往是好转），变化读数保持中性次要色，红色仅用于标识当前值异常
        return "较上次 \(arrow) \(formatted)\(u)"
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

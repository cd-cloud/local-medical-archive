import SwiftData
import SwiftUI

/// 体检对比：把两次体检（或任意两次检查）的指标数值、文字结论与就诊摘要放在一起对照，变化与异常置顶。
struct CheckupComparisonView: View {
    let member: FamilyMember?
    var initialCurrentID: UUID? = nil

    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var observations: [ObservationRecord]
    @State private var scope: Scope = .checkup
    @State private var currentID: UUID?
    @State private var previousID: UUID?
    @State private var showStable = false
    @State private var showSingleSide = false

    private enum Scope: String, CaseIterable {
        case checkup, all
        var label: String { self == .checkup ? "体检记录" : "有指标的就诊" }
    }

    init(member: FamilyMember?, initialCurrentID: UUID? = nil) {
        self.member = member
        self.initialCurrentID = initialCurrentID
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
    }

    private var candidates: [Encounter] {
        let encIDsWithObs = Set(observations.compactMap(\.encounter?.id))
        return encounters
            .filter { encIDsWithObs.contains($0.id) && (scope == .all || $0.kind == .checkup) }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var checkupCount: Int {
        let encIDsWithObs = Set(observations.compactMap(\.encounter?.id))
        return encounters.filter { encIDsWithObs.contains($0.id) && $0.kind == .checkup }.count
    }

    private var currentEncounter: Encounter? {
        candidates.first(where: { $0.id == currentID }) ?? candidates.first
    }

    private var previousEncounter: Encounter? {
        if let pid = previousID, let found = candidates.first(where: { $0.id == pid && $0.id != currentEncounter?.id }) {
            return found
        }
        guard let curr = currentEncounter else { return nil }
        let currDate = curr.encounterDate ?? curr.createdAt
        return candidates.first(where: {
            $0.id != curr.id && ($0.encounterDate ?? $0.createdAt) <= currDate
        }) ?? candidates.first(where: { $0.id != curr.id })
    }

    private func snapshot(for enc: Encounter) -> CheckupSideSnapshot {
        let encID = enc.id
        let items = observations.filter { $0.encounter?.id == encID && $0.indicator != nil }.map { obs in
            CheckupSideSnapshot.Item(
                indicatorID: obs.indicator!.id,
                indicatorName: obs.indicator!.canonicalName,
                valueNumeric: obs.valueNumeric,
                valueText: obs.valueText,
                unit: obs.unit,
                referenceLow: obs.referenceLow,
                referenceHigh: obs.referenceHigh,
                referenceText: obs.referenceText,
                observedAt: obs.observedAt
            )
        }
        return CheckupSideSnapshot(
            encounterID: enc.id, date: enc.encounterDate, hospital: enc.hospital,
            diagnosisText: enc.diagnosisText, summaryText: enc.summaryText, items: items
        )
    }

    private enum ComparePickerTarget: String, Identifiable {
        case current, previous
        var id: String { rawValue }
    }

    @State private var comparePickerTarget: ComparePickerTarget?

    private func comparePickerButton(title: String, value: String, target: ComparePickerTarget) -> some View {
        Button {
            comparePickerTarget = target
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)
                Spacer(minLength: 8)
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(target == .previous ? "checkup_compare_previous_picker" : "checkup_compare_current_picker")
    }

    private var comparePickerSheet: some View {
        OptionListSheet(
            title: comparePickerTarget == .current ? "选择本次记录" : "选择上次记录",
            items: candidates
                .filter { enc in comparePickerTarget == .current || enc.id != currentEncounter?.id }
                .map { enc in
                    OptionListItem(
                        id: enc.id.uuidString,
                        title: "\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")",
                        icon: "calendar",
                        isSelected: comparePickerTarget == .current ? enc.id == currentEncounter?.id : enc.id == previousEncounter?.id,
                        action: {
                            guard let target = comparePickerTarget else { return }
                            if target == .current {
                                currentID = enc.id
                                if previousID == enc.id { previousID = nil }
                            } else {
                                previousID = enc.id
                            }
                        }
                    )
                }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("范围", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                if candidates.count < 2 {
                    EmptyStateView(
                        icon: "arrow.left.arrow.right",
                        title: "还没有可对比的两次记录",
                        hint: scope == .checkup
                            ? "录入至少两次体检报告（类型选「检查检验 › 体检中心」）并确认指标后，即可对照各项指标与结论的前后变化。"
                            : "录入至少两次带化验指标的看病记录并确认后，即可在这里对照前后变化。",
                        buttonTitle: "去添加单据",
                        action: { state.showCaptureSheet = true }
                    )
                    .padding(.top, 24)
                } else if let curr = currentEncounter, let prev = previousEncounter {
                    SectionCard(title: "选择对比记录") {
                        Group {
                            comparePickerButton(
                                title: "本次记录",
                                value: "\(curr.encounterDate?.medicalDateString ?? "未定") · \(curr.hospital ?? "未知医院")",
                                target: .current
                            )
                            comparePickerButton(
                                title: "上次记录",
                                value: "\(prev.encounterDate?.medicalDateString ?? "未定") · \(prev.hospital ?? "未知医院")",
                                target: .previous
                            )
                        }
                        .sheet(item: $comparePickerTarget) { _ in comparePickerSheet }
                    }

                    let result = CheckupComparisonEngine.compare(previous: snapshot(for: prev), current: snapshot(for: curr))

                    if !result.highlighted.isEmpty {
                        SectionCard(title: "需要关注的变化（\(result.highlighted.count) 项）") {
                            VStack(spacing: 0) {
                                ForEach(Array(result.highlighted.enumerated()), id: \.element.id) { idx, row in
                                    comparisonRow(row)
                                    if idx < result.highlighted.count - 1 { Divider().padding(.vertical, 4) }
                                }
                            }
                        }
                    }

                    if !result.stable.isEmpty {
                        disclosureRow(
                            title: "另有 \(result.stable.count) 项共有指标基本稳定",
                            isExpanded: showStable
                        ) {
                            withAnimation { showStable.toggle() }
                        }
                        if showStable {
                            SectionCard(title: "稳定指标") {
                                ForEach(Array(result.stable.enumerated()), id: \.element.id) { idx, row in
                                    comparisonRow(row)
                                    if idx < result.stable.count - 1 { Divider().padding(.vertical, 4) }
                                }
                            }
                        }
                    }

                    if !result.onlyCurrent.isEmpty || !result.onlyPrevious.isEmpty {
                        disclosureRow(
                            title: "仅单次检查的项目（本次新增 \(result.onlyCurrent.count) · 本次未查 \(result.onlyPrevious.count)）",
                            isExpanded: showSingleSide
                        ) {
                            withAnimation { showSingleSide.toggle() }
                        }
                        if showSingleSide {
                            SectionCard(title: "仅单次检查") {
                                let singleSide = result.onlyCurrent + result.onlyPrevious
                                ForEach(Array(singleSide.enumerated()), id: \.element.id) { idx, row in
                                    comparisonRow(row)
                                    if idx < singleSide.count - 1 { Divider().padding(.vertical, 4) }
                                }
                            }
                        }
                    }

                    if result.previousSummary != nil || result.currentSummary != nil {
                        SectionCard(title: "结论与摘要对照") {
                            summaryBlock(title: "上次（\(prev.encounterDate?.medicalDateString ?? "未定")）", text: result.previousSummary)
                            Divider()
                            summaryBlock(title: "本次（\(curr.encounterDate?.medicalDateString ?? "未定")）", text: result.currentSummary)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("体检对比")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if checkupCount < 2 { scope = .all }
            currentID = initialCurrentID ?? currentID ?? candidates.first?.id
        }
        .onChange(of: scope) { _, _ in
            if !candidates.contains(where: { $0.id == currentID }) {
                currentID = candidates.first?.id
                previousID = nil
            }
        }
        .onChange(of: member?.id) { _, _ in
            currentID = nil
            previousID = nil
        }
    }

    private func disclosureRow(title: String, isExpanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.ink)
                Spacer()
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
            .padding(14)
            .contentShape(Rectangle())
            .appCardBackground(cornerRadius: 14)
        }
        .buttonStyle(.plain)
    }

    private func summaryBlock(title: String, text: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondary)
            Text(text ?? "（未填写结论摘要）")
                .font(.subheadline)
                .foregroundStyle(text == nil ? AppTheme.secondary : AppTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func comparisonRow(_ row: CheckupComparisonRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(row.name).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                Spacer()
                changeStatusView(row)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("上次").font(.caption2).foregroundStyle(AppTheme.secondary)
                    Text(row.previous?.displayValue ?? "未查")
                        .font(.caption)
                        .foregroundStyle(row.previous == nil ? AppTheme.secondary : AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(AppTheme.secondary).padding(.top, 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("本次").font(.caption2).foregroundStyle(AppTheme.secondary)
                    Text(row.current.map { $0.displayValue + (row.currentFlag ?? "") } ?? "未查")
                        .font(.caption.weight(row.currentFlag != nil ? .semibold : .regular))
                        .foregroundStyle(row.current == nil ? AppTheme.secondary : (row.currentFlag != nil ? AppTheme.abnormal : AppTheme.ink))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if row.hasUnitMismatch {
                Label("两次单位不同，未直接比较数值涨跌，请对照各自参考范围", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.warning)
            }
        }
        .padding(.vertical, 5)
    }

    /// 仅异常/需注意状态用醒目 BadgeView；已恢复、平稳读数、数值涨跌与单边未查均用普通文字诚实表达
    @ViewBuilder
    private func changeStatusView(_ row: CheckupComparisonRow) -> some View {
        if row.hasUnitMismatch && !row.canCompareAcrossUnits {
            BadgeView(text: "单位不同", tint: AppTheme.warning)
        } else {
            switch row.changeKind {
            case .newlyAbnormal:
                BadgeView(text: row.previous == nil ? "本次新增异常" : "新出现异常", tint: AppTheme.abnormal)
            case .abnormalChanged:
                BadgeView(text: row.deltaDescription ?? "持续异常", tint: AppTheme.abnormal)
            case .resolvedAbnormal:
                Text("已恢复正常")
                    .font(.caption)
                    .foregroundStyle(AppTheme.positive)
            case .changed:
                if row.deltaDescription == "结论有变化" {
                    BadgeView(text: "结论有变化", tint: AppTheme.warning)
                } else if let delta = row.deltaDescription {
                    Text(delta)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                } else if row.current == nil {
                    Text("本次未查")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                } else {
                    Text("仅本次有")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            case .stable:
                if let delta = row.deltaDescription {
                    Text(delta)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
        }
    }
}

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
        var label: String { self == .checkup ? "体检记录" : "全部看病记录" }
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
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $0.createdAt) }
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
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.primary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(target == .previous ? "checkup_compare_previous_picker" : "checkup_compare_current_picker")
    }

    private var comparePickerSheet: some View {
        OptionListSheet(
            title: comparePickerTarget == .current ? "选择本次记录" : "选择对比记录",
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
                if checkupCount < 2 {
                    Picker("范围", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                if candidates.count < 2 {
                    EmptyStateView(
                        icon: "arrow.left.arrow.right",
                        title: "还没有可对比的两次记录",
                        hint: scope == .checkup
                            ? "录入至少两次体检报告（类型选「体检」）并确认指标后，即可对照各项指标与结论的前后变化。"
                            : "录入至少两次带化验指标的看病记录并确认后，即可在这里对照前后变化。",
                        buttonTitle: "去添加单据",
                        action: { state.showCaptureSheet = true }
                    )
                    .padding(.top, 24)
                } else if let curr = currentEncounter, let prev = previousEncounter {
                    SectionCard(title: "对比时间") {
                        Group {
                        comparePickerButton(
                            title: "本次",
                            value: "\(curr.encounterDate?.medicalDateString ?? "未定") · \(curr.hospital ?? "未知医院")",
                            target: .current
                        )
                        comparePickerButton(
                            title: "对比上次",
                            value: "\(prev.encounterDate?.medicalDateString ?? "未定") · \(prev.hospital ?? "未知医院")",
                            target: .previous
                        )
                        }
                        .sheet(item: $comparePickerTarget) { _ in comparePickerSheet }
                    }

                    let result = CheckupComparisonEngine.compare(previous: snapshot(for: prev), current: snapshot(for: curr))

                    if result.previousSummary != nil || result.currentSummary != nil {
                        SectionCard(title: "结论与摘要对照") {
                            summaryBlock(title: "上次（\(prev.encounterDate?.medicalDateString ?? "未定")）", text: result.previousSummary)
                            Divider()
                            summaryBlock(title: "本次（\(curr.encounterDate?.medicalDateString ?? "未定")）", text: result.currentSummary)
                        }
                    }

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
                        Button {
                            withAnimation { showStable.toggle() }
                        } label: {
                            HStack {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                Text("另有 \(result.stable.count) 项共有指标基本稳定")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                Spacer()
                                Text(showStable ? "收起" : "展开").font(.caption).foregroundStyle(AppTheme.primary)
                            }
                            .padding(14)
                            .appCardBackground(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                        if showStable {
                            SectionCard(title: "稳定指标") {
                                ForEach(result.stable) { comparisonRow($0) }
                            }
                        }
                    }

                    if !result.onlyCurrent.isEmpty || !result.onlyPrevious.isEmpty {
                        Button {
                            withAnimation { showSingleSide.toggle() }
                        } label: {
                            HStack {
                                Text("仅单次检查的项目（本次新增 \(result.onlyCurrent.count) · 本次未查 \(result.onlyPrevious.count)）")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.secondary)
                                Spacer()
                                Image(systemName: showSingleSide ? "chevron.up" : "chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)
                        if showSingleSide {
                            SectionCard(title: "仅单次检查") {
                                ForEach(result.onlyCurrent + result.onlyPrevious) { comparisonRow($0) }
                            }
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
                if let badge = changeBadge(row) {
                                    BadgeView(text: badge.text, tint: badge.tint)
                }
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
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary).padding(.top, 12)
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

    private func changeBadge(_ row: CheckupComparisonRow) -> (text: String, tint: Color)? {
        if row.hasUnitMismatch && !row.canCompareAcrossUnits {
            return ("单位不同", .orange)
        }
        switch row.changeKind {
        case .newlyAbnormal:
            return (row.previous == nil ? "本次新增异常" : "新出现异常", AppTheme.abnormal)
        case .resolvedAbnormal:
            return ("已恢复正常", .green)
        case .abnormalChanged:
            return (row.deltaDescription ?? "持续异常", AppTheme.abnormal)
        case .changed:
            if let d = row.deltaDescription {
                return (d, d == "结论有变化" ? .orange : AppTheme.primary)
            }
            return ("仅本次", AppTheme.secondary)
        case .stable:
            return row.deltaDescription.map { ($0, AppTheme.secondary) }
        }
    }
}

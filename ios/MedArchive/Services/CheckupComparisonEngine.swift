import Foundation

struct CheckupSideSnapshot: Sendable {
    struct Item: Sendable {
        let indicatorID: UUID
        let indicatorName: String
        let valueNumeric: Double?
        let valueText: String?
        let unit: String?
        let referenceLow: Double?
        let referenceHigh: Double?
        var referenceText: String? = nil
        let observedAt: Date

        var displayValue: String {
            let raw = valueText?.isEmpty == false ? valueText! : (valueNumeric?.cleanNumberString ?? "—")
            return unit?.isEmpty == false ? "\(raw) \(unit!)" : raw
        }
    }

    let encounterID: UUID
    let date: Date?
    let hospital: String?
    let diagnosisText: String?
    let summaryText: String?
    let items: [Item]

    var headerTitle: String {
        let d = date?.medicalDateString ?? "未定日期"
        return hospital?.isEmpty == false ? "\(d) · \(hospital!)" : d
    }
}

struct CheckupComparisonRow: Identifiable, Sendable {
    enum ChangeKind: Sendable {
        case newlyAbnormal, abnormalChanged, resolvedAbnormal, changed, stable
    }

    let id: UUID
    let name: String
    let previous: CheckupSideSnapshot.Item?
    let current: CheckupSideSnapshot.Item?
    let changeKind: ChangeKind

    var currentFlag: String? {
        guard let c = current else { return nil }
        return ObservationAbnormality.flag(
            valueNumeric: c.valueNumeric, valueText: c.valueText,
            referenceLow: c.referenceLow, referenceHigh: c.referenceHigh
        )
    }

    var previousFlag: String? {
        guard let p = previous else { return nil }
        return ObservationAbnormality.flag(
            valueNumeric: p.valueNumeric, valueText: p.valueText,
            referenceLow: p.referenceLow, referenceHigh: p.referenceHigh
        )
    }

    /// 如「+0.6 mmol/L」「较上次下降」；文字结论变化则提示「结论有变化」
    var deltaDescription: String? {
        guard let p = previous, let c = current else { return nil }
        if let pv = p.valueNumeric, let cv = c.valueNumeric, (p.unit ?? "") == (c.unit ?? "") {
            let diff = cv - pv
            if abs(diff) < 1e-9 { return "持平" }
            let sign = diff > 0 ? "+" : ""
            let formatted = String(format: "%.2f", diff).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
            let u = c.unit?.isEmpty == false ? " \(c.unit!)" : ""
            return "\(diff > 0 ? "↑" : "↓") \(sign)\(formatted)\(u)"
        }
        let pt = (p.valueText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ct = (c.valueText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !pt.isEmpty && !ct.isEmpty && pt != ct { return "结论有变化" }
        return nil
    }

    /// 两次数值结果的单位口径不一致（如 umol/L 与 mg/dL），不能直接比较数值涨跌
    var hasUnitMismatch: Bool {
        guard let p = previous, let c = current, p.valueNumeric != nil, c.valueNumeric != nil else { return false }
        return (p.unit ?? "").trimmingCharacters(in: .whitespaces) != (c.unit ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// 单位不同时，只有双方都写明单位且各自带有参考范围，才能各自对照参考范围判断是否异常
    var canCompareAcrossUnits: Bool {
        guard hasUnitMismatch, let p = previous, let c = current else { return true }
        let hasPU = !(p.unit ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let hasCU = !(c.unit ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let hasPRef = p.referenceLow != nil || p.referenceHigh != nil || !(p.referenceText ?? "").isEmpty
        let hasCRef = c.referenceLow != nil || c.referenceHigh != nil || !(c.referenceText ?? "").isEmpty
        return hasPU && hasCU && hasPRef && hasCRef
    }
}

struct CheckupComparisonResult: Sendable {
    /// 需要重点关注：本次异常、新增异常、数值/结论发生变化的共有项目
    var highlighted: [CheckupComparisonRow] = []
    /// 两次均有且基本持平正常的项目（默认折叠）
    var stable: [CheckupComparisonRow] = []
    /// 仅本次检查才有的项目
    var onlyCurrent: [CheckupComparisonRow] = []
    /// 上次查过、本次未查的项目
    var onlyPrevious: [CheckupComparisonRow] = []
    var previousSummary: String?
    var currentSummary: String?

    var isEmpty: Bool {
        highlighted.isEmpty && stable.isEmpty && onlyCurrent.isEmpty && onlyPrevious.isEmpty
            && previousSummary == nil && currentSummary == nil
    }
}

/// 两次体检 / 检查对照引擎：按指标 ID 对齐（合并过别名的指标天然对齐），异常与变化项置顶，正常稳定项折叠
enum CheckupComparisonEngine {
    static func compare(previous: CheckupSideSnapshot, current: CheckupSideSnapshot) -> CheckupComparisonResult {
        var result = CheckupComparisonResult()
        result.previousSummary = [previous.diagnosisText, previous.summaryText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            .joined(separator: "\n").nilIfEmpty
        result.currentSummary = [current.diagnosisText, current.summaryText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            .joined(separator: "\n").nilIfEmpty

        // 同一次体检中若同一指标有多次记录，取最近一次
        func latestByIndicator(_ items: [CheckupSideSnapshot.Item]) -> [UUID: CheckupSideSnapshot.Item] {
            var map: [UUID: CheckupSideSnapshot.Item] = [:]
            for item in items {
                if let existing = map[item.indicatorID], existing.observedAt > item.observedAt { continue }
                map[item.indicatorID] = item
            }
            return map
        }
        let prevMap = latestByIndicator(previous.items)
        let currMap = latestByIndicator(current.items)
        let allIDs = Set(prevMap.keys).union(currMap.keys)
        let sortedIDs = allIDs.sorted { lhs, rhs in
            let ln = currMap[lhs]?.indicatorName ?? prevMap[lhs]?.indicatorName ?? ""
            let rn = currMap[rhs]?.indicatorName ?? prevMap[rhs]?.indicatorName ?? ""
            return ln.localizedStandardCompare(rn) == .orderedAscending
        }

        for id in sortedIDs {
            let p = prevMap[id]
            let c = currMap[id]
            let name = c?.indicatorName ?? p?.indicatorName ?? "指标"
            switch (p, c) {
            case let (.some(p), .some(c)):
                let row = CheckupComparisonRow(id: id, name: name, previous: p, current: c, changeKind: .stable)
                let pAbn = row.previousFlag != nil
                let cAbn = row.currentFlag != nil
                let textChanged = p.valueNumeric == nil && c.valueNumeric == nil
                    && (p.valueText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        != (c.valueText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let kind: CheckupComparisonRow.ChangeKind
                if row.hasUnitMismatch && !row.canCompareAcrossUnits {
                    kind = .changed
                } else if !pAbn && cAbn { kind = .newlyAbnormal }
                else if pAbn && !cAbn { kind = .resolvedAbnormal }
                else if cAbn { kind = .abnormalChanged }
                else if textChanged { kind = .changed }
                else { kind = .stable }

                let classified = CheckupComparisonRow(id: id, name: name, previous: p, current: c, changeKind: kind)
                if kind == .stable {
                    result.stable.append(classified)
                } else {
                    result.highlighted.append(classified)
                }
            case (nil, .some(let c)):
                let kind: CheckupComparisonRow.ChangeKind = ObservationAbnormality.flag(
                    valueNumeric: c.valueNumeric, valueText: c.valueText,
                    referenceLow: c.referenceLow, referenceHigh: c.referenceHigh
                ) != nil ? .newlyAbnormal : .changed
                let row = CheckupComparisonRow(id: id, name: name, previous: nil, current: c, changeKind: kind)
                if kind == .newlyAbnormal { result.highlighted.append(row) }
                else { result.onlyCurrent.append(row) }
            case (.some(let p), nil):
                result.onlyPrevious.append(CheckupComparisonRow(id: id, name: name, previous: p, current: nil, changeKind: .changed))
            case (nil, nil):
                break
            }
        }

        // 置顶区优先展示：本次异常（尤其新增异常）→ 已恢复正常 → 其他变化
        result.highlighted.sort { a, b in
            func rank(_ r: CheckupComparisonRow) -> Int {
                switch r.changeKind {
                case .newlyAbnormal: 0
                case .abnormalChanged: 1
                case .resolvedAbnormal: 2
                case .changed: 3
                case .stable: 4
                }
            }
            return rank(a) < rank(b)
        }
        return result
    }
}

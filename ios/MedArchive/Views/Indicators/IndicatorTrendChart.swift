import Charts
import SwiftData
import SwiftUI

struct IndicatorUnitChart: View {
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

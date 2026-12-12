import SwiftUI

/// 可搜索的全部看病记录选择器：打破快捷菜单只列最近几条的上限，支持按日期、医院、科室或诊断检索历史看病
struct EncounterPickerSheet: View {
    let title: String
    let encounters: [Encounter]
    var onPick: (Encounter) -> Void
    var onCancel: () -> Void

    @State private var query = ""

    private var filtered: [Encounter] {
        let sorted = encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $0.createdAt) }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter { enc in
            (enc.encounterDate?.medicalDateString ?? "").localizedStandardContains(q)
                || (enc.hospital ?? "").localizedStandardContains(q)
                || (enc.department ?? "").localizedStandardContains(q)
                || (enc.diagnosisText ?? "").localizedStandardContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(filtered, id: \.id) { enc in
                        Button {
                            onPick(enc)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                    BadgeView(text: enc.kind.label)
                                }
                                Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                if let diag = enc.diagnosisText, !diag.isEmpty {
                                    Text(diag.medicalDiagnosisDisplay).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("encounter_picker_row_\(enc.id.uuidString)")
                    }
                }
            }
            .appListBackground()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索日期、医院、科室或诊断")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
            }
        }
    }
}

import SwiftUI

/// 可搜索的看病记录选择器：按日期倒序，支持按日期、医院、科室或诊断检索；
/// 传入 `onNewEncounter` 时显示「新建就诊」入口（无记录时突出显示），不传则保持原有纯选择行为。
struct EncounterPickerSheet: View {
    let title: String
    let encounters: [Encounter]
    var onNewEncounter: (() -> Void)? = nil
    var onPick: (Encounter) -> Void
    var onCancel: () -> Void

    @State private var query = ""

    private var sortedEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var filtered: [Encounter] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sortedEncounters }
        return sortedEncounters.filter { enc in
            (enc.encounterDate?.medicalDateString ?? "").localizedStandardContains(q)
                || EncounterFormatting.shortDay(enc.encounterDate).localizedStandardContains(q)
                || (enc.hospital ?? "").localizedStandardContains(q)
                || (enc.department ?? "").localizedStandardContains(q)
                || (enc.diagnosisText ?? "").localizedStandardContains(q)
                || (enc.summaryText ?? "").localizedStandardContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Section {
                            VStack(spacing: 8) {
                                Text(encounters.isEmpty ? "还没有就诊记录" : "没有可选的就诊记录")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    Section {
                        ForEach(filtered, id: \.id) { enc in
                            Button {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                onPick(enc)
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(AppTheme.ink)
                                            Text(enc.kind.label)
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.secondary)
                                        }
                                        Text([enc.hospital ?? "未知医院", enc.department].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                                            .font(.subheadline)
                                            .foregroundStyle(enc.department?.isEmpty == false ? AppTheme.primary : AppTheme.secondary)
                                        if let diag = enc.diagnosisText, !diag.isEmpty {
                                            Text(diag.medicalDiagnosisDisplay).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                        } else if let sum = enc.summaryText, !sum.isEmpty {
                                            Text(sum).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .accessibilityHidden(true)
                                }
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("encounter_picker_row_\(enc.id.uuidString)")
                        }
                    }
                }

                if onNewEncounter != nil, !sortedEncounters.isEmpty {
                    Section {
                        Button(action: {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            onNewEncounter?()
                        }) {
                            Label("新建就诊", systemImage: "plus.circle")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("picker_new_encounter")
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索日期、医院、科室或诊断")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
            }
            .safeAreaInset(edge: .bottom) {
                if let onNewEncounter, sortedEncounters.isEmpty {
                    Button(action: onNewEncounter) {
                        Label("新建就诊", systemImage: "plus.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("picker_new_encounter")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial)
                }
            }
        }
    }
}

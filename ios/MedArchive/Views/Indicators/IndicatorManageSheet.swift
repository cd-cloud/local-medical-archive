import SwiftData
import SwiftUI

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
                                Button {
                                    removeAlias(alias)
                                } label: {
                                    Text("移除")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除别名 \(alias)")
                            }
                            .swipeActions(edge: .trailing) {
                                Button("移除", role: .destructive) {
                                    removeAlias(alias)
                                }
                            }
                        }
                    } header: {
                        Text("已添加的其他叫法")
                    }
                }

                Section {
                    TextField("输入其他医院报告上的名称（如 HbA1c）", text: $aliasInput)
                        .accessibilityIdentifier("indicator_alias_input")
                    if let inlineError {
                        Text(inlineError).font(.caption).foregroundStyle(AppTheme.abnormal)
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
                    .buttonStyle(.plain)
                    .disabled(aliasInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("add_indicator_alias_button")
                } footer: {
                    Text("今后识别到该叫法，会自动归入「\(source.canonicalName)」")
                }

                if !otherIndicators.isEmpty {
                    Section {
                        TextField("搜索要并入的指标名称", text: $mergeSearch)
                            .accessibilityIdentifier("indicator_merge_search")
                        if suggestedTargets.isEmpty {
                            Text(mergeSearch.isEmpty
                                 ? "没有名称相近的其他指标，可直接搜索名称"
                                 : "没有匹配该名称的指标")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        } else {
                            ForEach(suggestedTargets, id: \.id) { target in
                                Button {
                                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                    pendingTarget = pendingTarget?.id == target.id ? nil : target
                                } label: {
                                    HStack {
                                        Text(target.canonicalName)
                                            .foregroundStyle(pendingTarget?.id == target.id ? AppTheme.primary : AppTheme.ink)
                                        Spacer()
                                        Image(systemName: pendingTarget?.id == target.id ? "checkmark.circle.fill" : "arrow.triangle.merge")
                                            .foregroundStyle(pendingTarget?.id == target.id ? AppTheme.primary : AppTheme.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("merge_indicator_target_\(target.id.uuidString)")
                            }
                        }
                    } header: {
                        Text("合并到已有指标")
                    } footer: {
                        Text("同一项检查被拆成两条曲线时，可合并为一条")
                    }

                    if let target = pendingTarget {
                        Section {
                            Text("「\(source.canonicalName)」的全部检测记录将并入「\(target.canonicalName)」，此操作不可撤销。")
                                .font(.caption)
                                .foregroundStyle(AppTheme.warning)
                            Button {
                                confirmMerge(into: target)
                            } label: {
                                Text("合并到「\(target.canonicalName)」")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primary)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("confirm_merge_indicator")
                            Button {
                                pendingTarget = nil
                            } label: {
                                Text("取消")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.secondary)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("cancel_merge_indicator")
                        } header: {
                            Text("确认合并")
                        }
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("合并与别名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: onDone) }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
        }
    }

    private func removeAlias(_ alias: String) {
        if Persistence.update(context, { source.aliases.removeAll { $0 == alias } }) {
            state.toastMessage = "已移除别名「\(alias)」"
        }
    }

    private func confirmMerge(into target: IndicatorDefinition) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let ok = Persistence.update(context) {
            let moved = try ArchiveRepository(context: context).mergeIndicator(source, into: target)
            state.toastMessage = "已合并到「\(target.canonicalName)」（迁移 \(moved) 条记录）"
        }
        if ok {
            pendingTarget = nil
            onMerged(target)
        }
    }
}

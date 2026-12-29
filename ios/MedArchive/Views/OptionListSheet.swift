import SwiftUI

struct OptionListItem: Identifiable {
    let id: String
    let title: String
    let icon: String?
    let subtitle: String?
    let isSelected: Bool
    let accessibilityID: String?
    let isEnabled: Bool
    let isDestructive: Bool
    let closesSheet: Bool
    let dismissFirst: Bool
    let action: () -> Void

    init(
        id: String, title: String, icon: String? = nil, subtitle: String? = nil,
        isSelected: Bool = false, accessibilityID: String? = nil,
        isEnabled: Bool = true, isDestructive: Bool = false,
        closesSheet: Bool = true, dismissFirst: Bool = false,
        action: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.accessibilityID = accessibilityID
        self.isEnabled = isEnabled
        self.isDestructive = isDestructive
        self.closesSheet = closesSheet
        self.dismissFirst = dismissFirst
        self.action = action
    }
}

struct OptionListSection: Identifiable {
    let id: String
    var header: String? = nil
    let items: [OptionListItem]
}

/// 底部列表选择/动作弹层：从屏幕底部标准滑出替代所有 iOS 气泡 Menu（无按钮旁缩放弹簧气泡）。
/// - 值选择项（dismissFirst=false）：立即执行 action 并关闭弹层；
/// - 后续还要打开另一弹窗/页面/Alert 的动作（dismissFirst=true）：先关闭本弹层，在 onDisappear 同步执行 action；
/// - closesSheet=false：同页展开/收起不关闭弹层（如「更多单据类型」）；
/// - closeOverride != nil：作为宿主页内嵌子页渲染（不弹 modal），关闭动作改调 closeOverride 且不执行 pendingAction/onDisappear 队列。
struct OptionListSheet: View {
    let title: String
    let sections: [OptionListSection]
    var showsSearch: Bool = false
    var searchPrompt: String = "搜索"
    var initialLarge: Bool = false
    var closeOverride: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var detent: PresentationDetent
    @State private var pendingAction: (() -> Void)?

    init(title: String, items: [OptionListItem], showsSearch: Bool = false, searchPrompt: String = "搜索", initialLarge: Bool = false, closeOverride: (() -> Void)? = nil) {
        self.title = title
        self.sections = [OptionListSection(id: "main", header: nil, items: items)]
        self.showsSearch = showsSearch
        self.searchPrompt = searchPrompt
        self.initialLarge = initialLarge
        self.closeOverride = closeOverride
        _detent = State(initialValue: initialLarge || showsSearch || items.count > 6 ? .large : .medium)
        _pendingAction = State(initialValue: nil)
    }

    init(title: String, sections: [OptionListSection], showsSearch: Bool = false, searchPrompt: String = "搜索", initialLarge: Bool = false, closeOverride: (() -> Void)? = nil) {
        self.title = title
        self.sections = sections
        self.showsSearch = showsSearch
        self.searchPrompt = searchPrompt
        self.initialLarge = initialLarge
        self.closeOverride = closeOverride
        _detent = State(initialValue: initialLarge || showsSearch || sections.reduce(0) { $0 + $1.items.count } > 6 ? .large : .medium)
        _pendingAction = State(initialValue: nil)
    }

    private func closeCurrent() {
        if let closeOverride {
            closeOverride()
        } else {
            dismiss()
        }
    }

    private var visibleSections: [OptionListSection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sections.compactMap { sec in
            let filtered = q.isEmpty ? sec.items : sec.items.filter {
                $0.title.localizedStandardContains(q) || ($0.subtitle?.localizedStandardContains(q) ?? false)
            }
            return filtered.isEmpty ? nil : OptionListSection(id: sec.id, header: sec.header, items: filtered)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if showsSearch {
                    optionList.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: searchPrompt)
                } else {
                    optionList
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        pendingAction = nil
                        closeCurrent()
                    }
                }
                KeyboardBarToolbar.dismissItem()
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onDisappear {
            if let work = pendingAction {
                pendingAction = nil
                work()
            }
        }
    }

    private var optionList: some View {
        List {
            if visibleSections.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "暂无可选项" : "没有匹配「\(query)」的选项")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("option_sheet_empty_hint")
                        if !query.isEmpty {
                            Button("清除搜索") { query = "" }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .buttonStyle(.plain)
                                .padding(.vertical, 4)
                                .accessibilityIdentifier("option_sheet_clear_search")
                        }
                    }
                    .padding(.vertical, 6)
                }
            } else {
                ForEach(visibleSections) { sec in
                    Section {
                        ForEach(sec.items) { item in
                            row(item)
                        }
                    } header: {
                        if let h = sec.header, !h.isEmpty {
                            Text(h)
                        }
                    }
                }
            }
        }
        .appListBackground()
    }

    private func row(_ item: OptionListItem) -> some View {
        Button {
            guard item.isEnabled else { return }
            if closeOverride != nil {
                if item.closesSheet { closeCurrent() }
                item.action()
            } else if !item.closesSheet {
                item.action()
            } else if item.dismissFirst {
                pendingAction = item.action
                dismiss()
            } else {
                item.action()
                dismiss()
            }
        } label: {
            HStack(spacing: 10) {
                if let icon = item.icon {
                    Image(systemName: icon)
                        .font(.subheadline)
                        .foregroundStyle(item.isDestructive ? AppTheme.abnormal : (item.isSelected ? AppTheme.primary : AppTheme.secondary))
                        .frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.body.weight(item.isSelected ? .semibold : .regular))
                        .foregroundStyle(item.isDestructive ? AppTheme.abnormal : AppTheme.ink)
                        .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 4 : 2)
                        .layoutPriority(1)
                    if let sub = item.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 3 : 2)
                    }
                }
                Spacer(minLength: 8)
                if item.isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier(item.accessibilityID ?? item.title)
        .accessibilityAddTraits(item.isSelected ? .isSelected : [])
    }
}

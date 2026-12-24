import SwiftUI

/// 键盘工具栏内的联想建议承载模型：建议直接放在键盘输入附件视图（键盘按键正上方最顶层），
/// 不依赖 Form 的 ScrollViewReader 滚动（Form 对动态行内子视图 scrollTo 不可靠），也不会被键盘工具栏遮挡。
@Observable
final class KeyboardSuggestionBarModel {
    var ownerID: UUID?
    var kindRaw: String = ""
    var items: [SmartSuggestion] = []
    var onSelect: ((SmartSuggestion) -> Void)?

    func clear() {
        ownerID = nil
        items = []
        onSelect = nil
    }
}

/// 键盘栏内可点项：用普通 View + onTapGesture 渲染（避免 SwiftUI Button 在 iOS 26 .keyboard 工具栏中被自动套内层玻璃胶囊），
/// 同时完整暴露 Button 无障碍 trait、默认激活动作（VoiceOver/辅助技术双击可用）与标识，XCUITest `app.buttons` 照常识别与点击。
private struct KeyboardBarTapItem<Content: View>: View {
    let accessibilityID: String
    let accessibilityText: String
    let onTap: () -> Void
    let content: Content

    init(accessibilityID: String, accessibilityText: String, onTap: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.accessibilityID = accessibilityID
        self.accessibilityText = accessibilityText
        self.onTap = onTap
        self.content = content()
    }

    var body: some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(accessibilityID)
            .accessibilityLabel(accessibilityText)
            .accessibilityAction(.default) {
                onTap()
            }
    }
}

@MainActor private func resignKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// 键盘上方统一的「收起键盘」项：键盘下箭头图标 + 文字，融入外层单层工具栏玻璃容器，标识 keyboard_dismiss_done；可点高度 ≥40pt
struct KeyboardDismissButton: View {
    var body: some View {
        KeyboardBarTapItem(accessibilityID: "keyboard_dismiss_done", accessibilityText: "收起键盘", onTap: resignKeyboard) {
            HStack(spacing: 5) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 13, weight: .semibold))
                Text("收起键盘")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
        }
        .fixedSize()
    }
}

/// 键盘上方工具栏内容：左侧建议文字项（可横滑、右缘渐隐）+ 竖向分隔线 + 右侧「收起键盘」
struct KeyboardSuggestionToolbarContent: View {
    let model: KeyboardSuggestionBarModel

    var body: some View {
        HStack(spacing: 4) {
            if !model.items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(model.items) { item in
                            KeyboardBarTapItem(
                                accessibilityID: "suggest_\(model.kindRaw)_\(item.title)",
                                accessibilityText: item.title,
                                onTap: { model.onSelect?(item) }
                            ) {
                                HStack(spacing: 4) {
                                    if item.isFromHistory {
                                        Image(systemName: "clock")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(AppTheme.ink)
                                .padding(.horizontal, 8)
                                .frame(minHeight: 40)
                            }
                        }
                    }
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.85),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                Divider()
                    .frame(height: 18)
                    .padding(.horizontal, 2)
            }
            KeyboardDismissButton()
        }
    }
}

enum KeyboardBarToolbar {
    @MainActor
    static func dismissItem() -> some ToolbarContent {
        ToolbarItem(placement: .keyboard) { KeyboardDismissButton() }
    }

    @MainActor
    static func suggestionItem(model: KeyboardSuggestionBarModel) -> some ToolbarContent {
        ToolbarItem(placement: .keyboard) { KeyboardSuggestionToolbarContent(model: model) }
    }
}

/// 带本地智能联想的输入框:聚焦且为空时展示最近/高频选项,输入时实时匹配个人历史与内置医疗词库(支持拼音首字母)。
/// 默认在 Form/List 行内展开下拉列表；传入 `barModel` 时改为把建议发布到所属表单统一的键盘工具栏，避免行内列表被键盘遮挡。
struct SmartSuggestField: View {
    let placeholder: String
    @Binding var text: String
    let kind: SuggestionKind
    let history: [String: SuggestionHistoryStat]
    var service: SmartSuggestionService = .shared
    var onPick: (() -> Void)? = nil
    var barModel: KeyboardSuggestionBarModel? = nil
    /// 多值输入（如检查项目「胃镜、验血」、多项检查结果）：联想只看最后分隔符后的尾段，点选只替换尾段保留已选前段
    var allowsMultiple: Bool = false
    var axis: Axis = .horizontal
    var accessibilityID: String? = nil

    private nonisolated static let multiSeparators = CharacterSet(charactersIn: "、,，;；/ \n\t")

    nonisolated static func querySegment(from raw: String, allowsMultiple: Bool) -> String {
        guard allowsMultiple else { return raw }
        guard let range = raw.rangeOfCharacter(from: Self.multiSeparators, options: .backwards) else { return raw }
        return String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func replacingSelection(in raw: String, with title: String, allowsMultiple: Bool) -> String {
        guard allowsMultiple else { return title }
        guard let range = raw.rangeOfCharacter(from: Self.multiSeparators, options: .backwards) else { return title }
        let prefix = String(raw[..<range.lowerBound]).trimmingCharacters(in: Self.multiSeparators)
        return prefix.isEmpty ? title : "\(prefix)、\(title)"
    }

    @FocusState private var isFocused: Bool
    @State private var dismissed = false
    @State private var fieldID = UUID()

    private var items: [SmartSuggestion] {
        guard isFocused, !dismissed else { return [] }
        return service.suggestions(for: kind, query: Self.querySegment(from: text, allowsMultiple: allowsMultiple), history: history, limit: 5)
    }

    private func applyPick(_ item: SmartSuggestion) {
        text = Self.replacingSelection(in: text, with: item.title, allowsMultiple: allowsMultiple)
        dismissed = true
        isFocused = false
        onPick?()
    }

    var body: some View {
        let suggestions = items
        return VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $text, axis: axis)
                .lineLimit(axis == .vertical ? 5 : 1)
                .accessibilityIdentifier(accessibilityID ?? placeholder)
                .focused($isFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit {
                    isFocused = false
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .onChange(of: text) { _, _ in dismissed = false }
                .onChange(of: isFocused) { _, focused in
                    if !focused { dismissed = false }
                }

            if barModel == nil, !suggestions.isEmpty {
                inlineSuggestions(suggestions)
            }
        }
        .onChange(of: isFocused) { _, _ in syncToBar(items) }
        .onChange(of: suggestions) { _, _ in syncToBar(items) }
        .onAppear { syncToBar(items) }
        .onDisappear { clearBarIfOwner() }
    }

    private func inlineSuggestions(_ suggestions: [SmartSuggestion]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { idx, item in
                Button {
                    applyPick(item)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.isFromHistory ? "clock.arrow.circlepath" : "text.badge.checkmark")
                            .font(.caption)
                            .foregroundStyle(item.isFromHistory ? AppTheme.secondary : AppTheme.primary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                            if let alias = item.matchedAlias {
                                Text("别名：\(alias)")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Text(trailingLabel(for: item))
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("suggest_\(kind.rawValue)_\(item.title)")

                if idx < suggestions.count - 1 {
                    Divider().padding(.leading, 34)
                }
            }
        }
        .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
    }

    private func syncToBar(_ suggestions: [SmartSuggestion]) {
        guard let barModel else { return }
        if isFocused, !suggestions.isEmpty {
            barModel.ownerID = fieldID
            barModel.kindRaw = kind.rawValue
            barModel.items = suggestions
            barModel.onSelect = { item in
                applyPick(item)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        } else if barModel.ownerID == fieldID {
            barModel.clear()
        }
    }

    private func clearBarIfOwner() {
        if barModel?.ownerID == fieldID {
            barModel?.clear()
        }
    }

    private func trailingLabel(for item: SmartSuggestion) -> String {
        if item.isFromHistory {
            return item.count > 1 ? "用过 \(item.count) 次" : kind.historyBadge
        }
        return kind.catalogBadge
    }
}

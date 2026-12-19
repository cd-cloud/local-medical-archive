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

    @FocusState private var isFocused: Bool
    @State private var dismissed = false
    @State private var fieldID = UUID()

    private var items: [SmartSuggestion] {
        guard isFocused, !dismissed else { return [] }
        return service.suggestions(for: kind, query: text, history: history, limit: 5)
    }

    var body: some View {
        let suggestions = items
        return VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $text)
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
                    text = item.title
                    dismissed = true
                    isFocused = false
                    onPick?()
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
                text = item.title
                dismissed = true
                isFocused = false
                onPick?()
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

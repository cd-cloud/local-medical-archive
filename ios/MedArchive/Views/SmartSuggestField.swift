import SwiftUI

/// 带本地智能联想的输入框:聚焦且为空时展示最近/高频选项,输入时实时匹配个人历史与内置医疗词库(支持拼音首字母)。
/// 下拉列表内嵌在 Form/List 行内展开,不遮挡键盘与其他输入框。
struct SmartSuggestField: View {
    let placeholder: String
    @Binding var text: String
    let kind: SuggestionKind
    let history: [String: SuggestionHistoryStat]
    var service: SmartSuggestionService = .shared
    var onPick: (() -> Void)? = nil
    var scrollProxy: ScrollViewProxy? = nil

    @FocusState private var isFocused: Bool
    @State private var dismissed = false

    private var items: [SmartSuggestion] {
        guard isFocused, !dismissed else { return [] }
        return service.suggestions(for: kind, query: text, history: history, limit: 5)
    }

    private var suggestionBoxID: String {
        "smart_suggest_box_\(kind.rawValue)_\(placeholder)"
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

            if !suggestions.isEmpty {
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

                        if idx < items.count - 1 {
                            Divider().padding(.leading, 34)
                        }
                    }
                }
                .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
                .id(suggestionBoxID)
                .task(id: suggestions.map(\.title)) {
                    guard !suggestions.isEmpty, let scrollProxy else { return }
                    try? await Task.sleep(for: .seconds(0.12))
                    guard !Task.isCancelled else { return }
                    scrollProxy.scrollTo(suggestionBoxID, anchor: .bottom)
                }
            }
        }
    }

    private func trailingLabel(for item: SmartSuggestion) -> String {
        if item.isFromHistory {
            return item.count > 1 ? "用过 \(item.count) 次" : kind.historyBadge
        }
        return kind.catalogBadge
    }
}

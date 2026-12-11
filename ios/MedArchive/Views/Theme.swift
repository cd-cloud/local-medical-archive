import SwiftUI
import UIKit

private extension Color {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { trait in trait.userInterfaceStyle == .dark ? dark : light })
    }
}

enum AppTheme {
    static let primary = Color.adaptive(
        light: UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 1),
        dark: UIColor(red: 0.200, green: 0.780, blue: 0.690, alpha: 1)
    )
    static let primarySoft = Color.adaptive(
        light: UIColor(red: 0.941, green: 0.992, blue: 0.980, alpha: 1),
        dark: UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 0.24)
    )
    static let bg = Color(UIColor.systemGroupedBackground)
    static let surface = Color(UIColor.secondarySystemGroupedBackground)
    static let ink = Color(UIColor.label)
    static let secondary = Color(UIColor.secondaryLabel)
    static let line = Color(UIColor.separator)
}

struct AdaptiveListBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .scrollContentBackground(.hidden)
                .background(AppTheme.bg)
        } else {
            content.background(AppTheme.bg)
        }
    }
}


struct BadgeView: View {
    let text: String
    var tint: Color = AppTheme.primary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(tint)
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var icon: String? = nil
    var tint: Color = AppTheme.ink
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    if let icon {
                        Image(systemName: icon).font(.caption).foregroundStyle(tint.opacity(0.85))
                    }
                    Text(title).font(.caption).foregroundStyle(AppTheme.secondary)
                }
                Text(value).font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.line.opacity(0.5)))
        }
        .buttonStyle(.plain)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    var hint: String? = nil
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(AppTheme.primary.opacity(0.7))
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(AppTheme.secondary).multilineTextAlignment(.center)
            }
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.primary)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(AppTheme.line.opacity(0.6)))
    }
}

struct ToastModifier: ViewModifier {
    @Binding var message: String?
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message {
                Text(message)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.primary.opacity(0.3)))
                    .shadow(radius: 6)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2.5))
                        if self.message == message {
                            withAnimation { self.message = nil }
                        }
                    }
            }
        }
        .animation(.spring(duration: 0.25), value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message))
    }

    func appListBackground() -> some View {
        modifier(AdaptiveListBackground())
    }

    func appCardBackground(cornerRadius: CGFloat = 14) -> some View {
        background(AppTheme.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(AppTheme.line.opacity(0.4)))
    }

    /// 列表行内展开编辑时的轻量输入框底：让无边框的 List TextField 也有清晰的可编辑边界
    func appInputField() -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
    }
}

import SwiftUI
import UIKit

private extension Color {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { trait in trait.userInterfaceStyle == .dark ? dark : light })
    }
}

enum AppTheme {
    /// 警示说明文字专用色（浅色深琥珀白底 ≥6:1、深色亮琥珀深底 ≥8:1），替代对比度不足的纯 .orange 小字
    static let warning = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.72, blue: 0.29, alpha: 1.0)
            : UIColor(red: 0.54, green: 0.29, blue: 0.0, alpha: 1.0)
    })

    static let primary = Color.adaptive(
        light: UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 1),
        dark: UIColor(red: 0.200, green: 0.780, blue: 0.690, alpha: 1)
    )
    static let primarySoft = Color.adaptive(
        light: UIColor(red: 0.941, green: 0.992, blue: 0.980, alpha: 1),
        dark: UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 0.24)
    )
    /// 实心主按钮上的文字/图标色：浅色纯白，深色亮薄荷绿底配深墨绿，避免深色模式白字发虚
    static let onPrimary = Color.adaptive(
        light: .white,
        dark: UIColor(red: 0.024, green: 0.141, blue: 0.125, alpha: 1)
    )
    /// 医疗异常专用红：浅色稳重深红，深色高对比珊瑚红，保证深灰卡片上清晰易读
    static let abnormal = Color.adaptive(
        light: UIColor(red: 0.780, green: 0.157, blue: 0.157, alpha: 1),
        dark: UIColor(red: 1.000, green: 0.460, blue: 0.410, alpha: 1)
    )
    static let positive = Color.adaptive(
        light: UIColor(red: 0.11, green: 0.42, blue: 0.20, alpha: 1),
        dark: UIColor(red: 0.45, green: 0.88, blue: 0.55, alpha: 1)
    )
    static let info = Color.adaptive(
        light: UIColor(red: 0.12, green: 0.34, blue: 0.68, alpha: 1),
        dark: UIColor(red: 0.48, green: 0.74, blue: 1.0, alpha: 1)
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
    var serial: Int = 0

    private func duration(for text: String) -> Double {
        if text.count <= 16 { return 3.0 }
        if text.count <= 40 { return 5.0 }
        return 8.0
    }

    func body(content: Content) -> some View {
        let seconds = message.map(duration) ?? 3.0
        let toastKey = "\(serial)#\(message ?? "")"
        return content.overlay(alignment: .top) {
            if let message {
                Text(message)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(maxWidth: 340)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.primary.opacity(0.3)))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .allowsHitTesting(false)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    .task(id: toastKey) {
                        try? await Task.sleep(for: .seconds(seconds))
                        if !Task.isCancelled, self.message != nil {
                            withAnimation(.easeOut(duration: 0.2)) { self.message = nil }
                        }
                    }
            }
        }
        .animation(.easeOut(duration: 0.22), value: message)
        .animation(.easeOut(duration: 0.22), value: serial)
        .onChange(of: message) { _, newValue in
            if let newValue {
                UIAccessibility.post(notification: .announcement, argument: newValue)
            }
        }
    }
}

extension View {
    func toast(_ message: Binding<String?>, serial: Int = 0) -> some View {
        modifier(ToastModifier(message: message, serial: serial))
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

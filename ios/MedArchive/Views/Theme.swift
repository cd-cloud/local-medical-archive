import SwiftUI
import UIKit

private extension Color {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { trait in trait.userInterfaceStyle == .dark ? dark : light })
    }
}

/// 返回布局分支应使用的动态字号：测试强制参数（-UITestDynamicTypeRaw / -UITestAccessibilityM）优先，否则用视图环境值。
/// 解决 iOS `.sheet` hosting controller 重置 `dynamicTypeSize` 环境导致「字体放大但 isAccessibilitySize 分支未触发」的不一致。
func effectiveDynamicTypeSize(_ environmentValue: DynamicTypeSize) -> DynamicTypeSize {
    #if DEBUG
    let map: [String: DynamicTypeSize] = [
        "xSmall": .xSmall, "small": .small, "medium": .medium, "large": .large,
        "xLarge": .xLarge, "xxLarge": .xxLarge, "xxxLarge": .xxxLarge,
        "accessibility1": .accessibility1, "accessibility2": .accessibility2, "accessibility3": .accessibility3,
        "accessibility4": .accessibility4, "accessibility5": .accessibility5,
    ]
    let args = ProcessInfo.processInfo.arguments
    if let idx = args.firstIndex(of: "-UITestDynamicTypeRaw"), args.indices.contains(idx + 1),
       let size = map[args[idx + 1]] { return size }
    if let inline = args.first(where: { $0.hasPrefix("-UITestDynamicTypeRaw=") }) {
        if let size = map[String(inline.dropFirst("-UITestDynamicTypeRaw=".count))] { return size }
    }
    if args.contains("-UITestAccessibilityM") { return .accessibility1 }
    #endif
    return environmentValue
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
        dark: UIColor(red: 0.06, green: 0.19, blue: 0.16, alpha: 1)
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
    static let secondary = Color.adaptive(light: UIColor(red: 0.38, green: 0.39, blue: 0.42, alpha: 1), dark: UIColor.secondaryLabel)
    static let line = Color(UIColor.separator)

    /// WCAG 2.x 相对亮度对比度（输入会先按 sRGB 解析，alpha 由调用方预先合成到实色背景）
    static func contrastRatio(_ lhs: UIColor, _ rhs: UIColor) -> Double {
        func luminance(_ c: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            func lin(_ v: CGFloat) -> Double {
                let x = Double(v)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        let l1 = luminance(lhs), l2 = luminance(rhs)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// 徽标文字专用高对比前景：把传入 tint 归到最近的语义色锚点，避免 `.orange`/`.green`/`.blue`/`secondary` 在 15% 浅底上对比度不足
    static func badgeForeground(for tint: Color, colorScheme: ColorScheme) -> Color {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let trait = UITraitCollection(userInterfaceStyle: style)
        func rgb(_ c: UIColor) -> (CGFloat, CGFloat, CGFloat) {
            let r = c.resolvedColor(with: trait)
            var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
            r.getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
            return (rr, gg, bb)
        }
        func distSq(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
            let dr = a.0 - b.0, dg = a.1 - b.1, db = a.2 - b.2
            return dr * dr + dg * dg + db * db
        }
        let target = rgb(UIColor(tint))
        let anchors: [(key: String, colors: [UIColor])] = [
            ("primary", [UIColor(AppTheme.primary)]),
            ("warning", [UIColor(AppTheme.warning), UIColor.systemOrange]),
            ("positive", [UIColor(AppTheme.positive), UIColor.systemGreen]),
            ("info", [UIColor(AppTheme.info), UIColor.systemBlue]),
            ("abnormal", [UIColor(AppTheme.abnormal), UIColor.systemRed]),
            ("gray", [UIColor(AppTheme.secondary), UIColor.gray, UIColor.secondaryLabel]),
        ]
        var bestKey = "primary"
        var bestDist = CGFloat.greatestFiniteMagnitude
        for anchor in anchors {
            for candidate in anchor.colors {
                let d = distSq(target, rgb(candidate))
                if d < bestDist {
                    bestDist = d
                    bestKey = anchor.key
                }
            }
        }
        switch bestKey {
        case "warning":
            return AppTheme.warning
        case "positive":
            return Color(UIColor { t in t.userInterfaceStyle == .dark
                ? UIColor(red: 0.45, green: 0.88, blue: 0.55, alpha: 1)
                : UIColor(red: 0.08, green: 0.38, blue: 0.15, alpha: 1) })
        case "info":
            return Color(UIColor { t in t.userInterfaceStyle == .dark
                ? UIColor(red: 0.40, green: 0.70, blue: 1.0, alpha: 1)
                : UIColor(red: 0.12, green: 0.34, blue: 0.68, alpha: 1) })
        case "abnormal":
            return Color(UIColor { t in t.userInterfaceStyle == .dark
                ? UIColor(red: 1.0, green: 0.46, blue: 0.41, alpha: 1)
                : UIColor(red: 0.68, green: 0.12, blue: 0.12, alpha: 1) })
        case "gray":
            return Color(UIColor { t in t.userInterfaceStyle == .dark
                ? UIColor(red: 0.88, green: 0.89, blue: 0.92, alpha: 1)
                : UIColor(red: 0.28, green: 0.29, blue: 0.32, alpha: 1) })
        default:
            return Color(UIColor { t in t.userInterfaceStyle == .dark
                ? UIColor(red: 0.200, green: 0.780, blue: 0.690, alpha: 1)
                : UIColor(red: 0.05, green: 0.42, blue: 0.37, alpha: 1) })
        }
    }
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(AppTheme.badgeForeground(for: tint, colorScheme: colorScheme))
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

nonisolated enum ToastTiming {
    static let undoDuration: Double = 6.0

    static func duration(for text: String) -> Double {
        if text.count <= 16 { return 2.0 }
        if text.count <= 40 { return 3.0 }
        return 4.0
    }
}

struct ToastModifier: ViewModifier {
    @Binding var message: String?
    var serial: Int = 0
    var undoAction: ToastUndoAction? = nil
    var onClearUndo: (() -> Void)? = nil

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.18)) { self.message = nil }
        onClearUndo?()
    }

    func body(content: Content) -> some View {
        let seconds = message.map { undoAction != nil ? ToastTiming.undoDuration : ToastTiming.duration(for: $0) } ?? 2.0
        let toastKey = "\(serial)#\(message ?? "")#\(undoAction?.id.uuidString ?? "none")"
        return content.overlay(alignment: .top) {
            if let message {
                HStack(alignment: .center, spacing: 10) {
                    Text(message)
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            dismiss()
                        }
                        .accessibilityAction(named: "关闭提示", dismiss)
                    if let undoAction {
                        Button {
                            let op = undoAction.perform
                            dismiss()
                            op()
                        } label: {
                            Text(undoAction.label)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppTheme.primarySoft, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("toast_undo_button")
                    }
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
                    .accessibilityIdentifier("toast_close_button")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: 340)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.primary.opacity(0.3)))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                .task(id: toastKey) {
                    try? await Task.sleep(for: .seconds(seconds))
                    if !Task.isCancelled, self.message != nil {
                        dismiss()
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: message)
        .animation(.easeOut(duration: 0.2), value: serial)
        .onChange(of: message) { _, newValue in
            if let newValue {
                UIAccessibility.post(notification: .announcement, argument: newValue)
            }
        }
    }
}

extension View {
    /// 测试强制动态字号（仅测试参数存在时挂 `.dynamicTypeSize` 使子树文字同步缩放；布局分支统一读 `effectiveDynamicTypeSize`）
    @ViewBuilder
    func testForcedDynamicTypeSizeIfNeeded() -> some View {
        #if DEBUG
        if Self.hasForcedTestDynamicType() {
            self.dynamicTypeSize(effectiveDynamicTypeSize(.large))
        } else {
            self
        }
        #else
        self
        #endif
    }

    #if DEBUG
    private static func hasForcedTestDynamicType() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-UITestAccessibilityM") || args.contains("-UITestDynamicTypeRaw") || args.contains(where: { $0.hasPrefix("-UITestDynamicTypeRaw=") })
    }
    #endif

    func toast(
        _ message: Binding<String?>,
        serial: Int = 0,
        undoAction: ToastUndoAction? = nil,
        onClearUndo: (() -> Void)? = nil
    ) -> some View {
        modifier(ToastModifier(
            message: message, serial: serial, undoAction: undoAction, onClearUndo: onClearUndo
        ))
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

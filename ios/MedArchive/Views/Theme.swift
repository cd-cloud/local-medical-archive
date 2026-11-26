import SwiftUI

enum AppTheme {
    static let primary = Color(red: 0.059, green: 0.463, blue: 0.412)
    static let primarySoft = Color(red: 0.941, green: 0.992, blue: 0.980)
    static let bg = Color(red: 0.965, green: 0.969, blue: 0.972)
    static let ink = Color(red: 0.122, green: 0.161, blue: 0.216)
    static let secondary = Color(red: 0.420, green: 0.451, blue: 0.502)
}

extension Date {
    var medicalDateString: String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: self)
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
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(tint)
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var tint: Color = AppTheme.ink
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.caption).foregroundStyle(AppTheme.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.white, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.gray.opacity(0.15)))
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
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(Color.gray.opacity(0.3)))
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
}

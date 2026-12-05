import SwiftUI

/// 与系统 UILaunchScreen 无缝衔接的启动加载层:
/// 首帧保持与系统启动屏完全一致的底色与居中 Logo,随后 Logo 轻柔上移,淡入开源/隐私/使用小贴士与加载进度。
/// 待本地数据库初始化完成且达到最短展示时间后淡出,避免白屏等待与突兀跳变。
struct LaunchLoadingView: View {
    let isReady: Bool
    var minimumDuration: TimeInterval = 1.0
    let onFinished: () -> Void

    private let tips = [
        ("checkmark.shield.fill", "100% 开源 · 不收集任何用户信息"),
        ("lock.shield.fill", "所有病历与原件仅保存在本机"),
        ("doc.viewfinder", "本机 OCR 识别，断网也能正常使用"),
        ("person.2.fill", "家人档案独立管理，指标趋势一目了然"),
    ]

    @State private var appeared = false
    @State private var tipIndex = 0
    @State private var didNotifyFinished = false
    private let startedAt = Date()

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Image("LaunchLogo")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                    .shadow(color: AppTheme.primary.opacity(appeared ? 0.16 : 0), radius: 14, y: 6)

                VStack(spacing: 10) {
                    Text("就诊档案")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                    Text("把化验单和病历，整理成家人的健康时间线")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 8)
                .padding(.top, 20)

                Spacer().frame(height: 40)

                HStack(spacing: 8) {
                    Image(systemName: tips[tipIndex].0)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                    Text(tips[tipIndex].1)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                }
                .id(tipIndex)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .frame(height: 24)
                .opacity(appeared ? 1 : 0)

                Spacer().frame(height: 28)

                ProgressView()
                    .tint(AppTheme.primary)
                    .opacity(appeared ? 1 : 0)
                Text("正在准备本地档案…")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .padding(.top, 8)
                    .opacity(appeared ? 1 : 0)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, appeared ? max(64, geo.size.height * 0.18) : max(0, geo.size.height / 2 - 60))
        }
        .background(
            Color(UIColor { trait in
                trait.userInterfaceStyle == .dark
                    ? UIColor(red: 0.07, green: 0.08, blue: 0.09, alpha: 1)
                    : UIColor(red: 0.965, green: 0.969, blue: 0.972, alpha: 1)
            })
            .ignoresSafeArea()
        )
        .onAppear {
            withAnimation(.easeOut(duration: 0.45).delay(0.15)) {
                appeared = true
            }
            Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1100))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.3)) {
                        tipIndex = (tipIndex + 1) % tips.count
                    }
                }
            }
        }
        .onChange(of: isReady, initial: true) { _, ready in
            guard ready, !didNotifyFinished else { return }
            didNotifyFinished = true
            let elapsed = Date().timeIntervalSince(startedAt)
            let remaining = max(0, minimumDuration - elapsed)
            Task { @MainActor in
                if remaining > 0 {
                    do {
                        try await Task.sleep(for: .seconds(remaining))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                onFinished()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launch_loading_overlay")
    }
}

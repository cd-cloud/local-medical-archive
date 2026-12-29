import SwiftUI

/// 与系统 UILaunchScreen 底色一致的启动加载层：Logo 位置固定不位移，
/// 待本地数据库初始化完成且达到最短展示时间后由外层淡出。
struct LaunchLoadingView: View {
    let isReady: Bool
    var minimumDuration: TimeInterval = 1.0
    let onFinished: () -> Void

    private let tips = [
        ("checkmark.shield.fill", "代码公开 · 不收集用户信息"),
        ("lock.shield.fill", "所有病历与原件仅保存在本机"),
        ("doc.viewfinder", "本机 OCR 识别，断网可用"),
        ("person.2.fill", "家人档案独立管理、分开存放"),
    ]

    @State private var tipIndex = 0
    @State private var startedAt = Date()

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    Image("LaunchLogo")
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                        .shadow(color: AppTheme.primary.opacity(0.12), radius: 14, y: 6)

                    Text("就诊档案")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                        .padding(.top, 20)

                    Spacer().frame(height: 48)

                    HStack(spacing: 8) {
                        Image(systemName: tips[tipIndex].0)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                        Text(tips[tipIndex].1)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                    }
                    .multilineTextAlignment(.center)
                    .id(tipIndex)
                    .transition(.opacity)
                    .frame(minHeight: 24)

                    Spacer().frame(height: 28)

                    ProgressView()
                        .tint(AppTheme.primary)
                    Text("正在准备本地档案…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, min(max(48, geo.size.height * 0.16), 110))
            }
            .padding(.bottom, 32)
        }
        .background(AppTheme.bg.ignoresSafeArea())
        .task(id: isReady) {
            guard !isReady else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(1100))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    tipIndex = (tipIndex + 1) % tips.count
                }
            }
        }
        .task(id: isReady) {
            guard isReady else { return }
            let elapsed = Date().timeIntervalSince(startedAt)
            let remaining = max(0, minimumDuration - elapsed)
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launch_loading_overlay")
    }
}

import SwiftUI
import UIKit

/// 将锁屏页与后台防偷窥遮罩挂在独立的 UIWindow(windowLevel = .alert + 1) 上。
/// SwiftUI 的 .overlay 层级低于 .sheet,无法遮挡已打开的核对/录入弹窗;
/// 独立高层级 Window 与主界面同属一个 UIWindowScene,既盖住所有模态 sheet,也会进入多任务切换器快照。
@MainActor
final class PrivacyOverlayWindowController {
    static let shared = PrivacyOverlayWindowController()

    private weak var scene: UIWindowScene?
    private var overlayWindow: UIWindow?

    func update(scene: UIWindowScene?, isLocked: Bool, showShield: Bool, isSceneActive: Bool, lockService: AppLockService) {
        if let scene, scene.activationState != .unattached,
           self.scene !== scene || overlayWindow?.windowScene !== scene {
            overlayWindow?.isHidden = true
            overlayWindow?.rootViewController = nil
            overlayWindow = nil
            self.scene = scene
        }
        let shouldShow = isLocked || showShield
        guard shouldShow, let activeScene = self.scene else {
            hide()
            return
        }

        let window = overlayWindow ?? UIWindow(windowScene: activeScene)
        overlayWindow = window
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear

        let root = AnyView(Group {
            if isLocked {
                AppLockScreen(autoUnlock: isSceneActive).environment(lockService)
            } else {
                PrivacyShieldView()
            }
        })
        if let host = window.rootViewController as? UIHostingController<AnyView> {
            host.rootView = root
        } else {
            let host = UIHostingController(rootView: root)
            host.view.backgroundColor = .clear
            window.rootViewController = host
        }
        // 后台/多任务遮罩不拦截触摸(避免返回时吞掉首次点击);锁屏时拦截全部触摸并接管 key window
        window.isUserInteractionEnabled = isLocked
        window.isHidden = false
        if isLocked {
            window.makeKeyAndVisible()
        }
    }

    func hide() {
        guard let window = overlayWindow else { return }
        let wasKey = window.isKeyWindow
        if !window.isHidden {
            window.isHidden = true
        }
        window.rootViewController = nil
        if wasKey, let mainWindow = scene?.windows.first(where: { $0 !== window && $0.windowLevel == .normal && !$0.isHidden }) {
            mainWindow.makeKey()
        }
    }
}

final class WindowSceneAnchorView: UIView {
    var onUpdate: ((UIWindowScene?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onUpdate?(window?.windowScene)
    }
}

/// 放置在根视图背景中的零尺寸锚点,用于获取 UIWindowScene 并同步隐私遮罩 Window 状态。
struct PrivacyOverlayHost: UIViewRepresentable {
    let isLocked: Bool
    let showShield: Bool
    var isSceneActive: Bool = true
    let lockService: AppLockService

    func makeUIView(context: Context) -> WindowSceneAnchorView {
        let view = WindowSceneAnchorView(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onUpdate = { scene in
            PrivacyOverlayWindowController.shared.update(
                scene: scene, isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService
            )
        }
        return view
    }

    func updateUIView(_ uiView: WindowSceneAnchorView, context: Context) {
        uiView.onUpdate = { scene in
            PrivacyOverlayWindowController.shared.update(
                scene: scene, isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService
            )
        }
        PrivacyOverlayWindowController.shared.update(
            scene: uiView.window?.windowScene,
            isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService
        )
    }

    static func dismantleUIView(_ uiView: WindowSceneAnchorView, coordinator: ()) {
        uiView.onUpdate = nil
        PrivacyOverlayWindowController.shared.hide()
    }
}

/// 纯静态后台防偷窥遮罩(无论是否开启面容锁,离开前台均遮挡病历内容)
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            AppTheme.bg.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(AppTheme.primary)
                Text("就诊档案")
                    .font(.title3.weight(.semibold))
                Text("病历隐私已保护")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("privacy_shield_view")
    }
}

struct AppLockScreen: View {
    var autoUnlock: Bool = true
    @Environment(AppLockService.self) private var lockService
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            AppTheme.bg.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(AppTheme.primary)
                Text("就诊档案已锁定")
                    .font(.title2.weight(.semibold))
                Text("病历资料仅保存在本机，验证身份后继续")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                Button {
                    lockService.unlock()
                } label: {
                    Label("使用面容 / 密码解锁", systemImage: "faceid")
                        .font(.headline)
                        .foregroundStyle(AppTheme.onPrimary)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(AppTheme.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("unlock_app_button")
                if let msg = lockService.errorMessage {
                    Text(msg).font(.caption).foregroundStyle(AppTheme.abnormal)
                }
            }
            .padding()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app_lock_screen")
        .onAppear {
            // 独立 UIWindow 的 scenePhase 与主窗口不完全同步，仅按主场景传入的 autoUnlock 触发，避免后台误弹面容验证
            if autoUnlock { lockService.unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            if autoUnlock && phase == .active { lockService.unlock() }
        }
        .onChange(of: autoUnlock) { _, active in
            if active { lockService.unlock() }
        }
    }
}

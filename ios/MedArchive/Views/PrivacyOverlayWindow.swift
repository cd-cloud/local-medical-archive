import SwiftUI
import UIKit

/// 将锁屏页与后台防偷窥遮罩挂在独立的 UIWindow(windowLevel = .alert + 1) 上。
/// SwiftUI 的 .overlay 层级低于 .sheet,无法遮挡已打开的核对/录入弹窗;
/// 独立高层级 Window 与主界面同属一个 UIWindowScene,既盖住所有模态 sheet,也会进入多任务切换器快照。
@MainActor
final class PrivacyOverlayWindowController: NSObject {
    static let shared = PrivacyOverlayWindowController()

    private weak var scene: UIWindowScene?
    private var overlayWindow: UIWindow?
    private weak var lockService: AppLockService?
    private var lastIsLocked = false
    private var lastForcedColorScheme: ColorScheme?
    private var lastForcedDynamicTypeSize: DynamicTypeSize?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleSceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(handleSceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
    }

    @objc private func handleSceneWillDeactivate(_ note: Notification) {
        handleWillDeactivate(note)
    }

    @objc private func handleSceneDidActivate(_ note: Notification) {
        handleDidActivate(note)
    }

    private func relevantScene(for note: Notification) -> UIWindowScene? {
        guard let noteScene = note.object as? UIWindowScene else { return nil }
        if let current = scene, current !== noteScene { return nil }
        if noteScene.activationState == .unattached { return nil }
        scene = noteScene
        return noteScene
    }

    private func handleWillDeactivate(_ note: Notification) {
        guard let scene = relevantScene(for: note) else { return }
        let service = lockService
        let showLockScreen = (service?.isLocked ?? false) || (service?.isEnabled ?? false)
        // 退后台/多任务快照前同步盖屏，绝不在这里 makeKey 或触发 unlock（避免抢 key 与后台弹验证）
        present(on: scene, lockScreen: showLockScreen, autoUnlock: false, makeKey: false, lockService: service)
    }

    private func handleDidActivate(_ note: Notification) {
        guard let scene = relevantScene(for: note) else { return }
        if lockService?.isLocked ?? lastIsLocked {
            present(on: scene, lockScreen: true, autoUnlock: true, makeKey: true, lockService: lockService)
        } else {
            hide()
        }
    }

    func update(
        scene: UIWindowScene?, isLocked: Bool, showShield: Bool, isSceneActive: Bool, lockService: AppLockService,
        forcedColorScheme: ColorScheme? = nil, forcedDynamicTypeSize: DynamicTypeSize? = nil
    ) {
        self.lockService = lockService
        self.lastIsLocked = isLocked
        self.lastForcedColorScheme = forcedColorScheme
        self.lastForcedDynamicTypeSize = forcedDynamicTypeSize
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
        present(on: activeScene, lockScreen: isLocked, autoUnlock: isSceneActive, makeKey: isLocked, lockService: lockService)
    }

    private func present(on activeScene: UIWindowScene, lockScreen: Bool, autoUnlock: Bool, makeKey: Bool, lockService: AppLockService?) {
        let showsLockScreen = lockScreen && lockService != nil
        lastIsLocked = showsLockScreen
        if let existing = overlayWindow, existing.windowScene !== activeScene {
            existing.isHidden = true
            existing.rootViewController = nil
            overlayWindow = nil
        }

        let window = overlayWindow ?? UIWindow(windowScene: activeScene)
        overlayWindow = window
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.tintColor = UIColor(AppTheme.primary)
        let mainWindow = activeScene.windows.first(where: { $0 !== window && $0.windowLevel == .normal && !$0.isHidden })
        if let forced = lastForcedColorScheme {
            window.overrideUserInterfaceStyle = forced == .dark ? .dark : .light
        } else if let mainWindow, mainWindow.overrideUserInterfaceStyle != .unspecified {
            window.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        } else if activeScene.traitCollection.userInterfaceStyle != .unspecified {
            window.overrideUserInterfaceStyle = activeScene.traitCollection.userInterfaceStyle
        }

        let baseRoot = Group {
            if showsLockScreen, let lockService {
                AppLockScreen(autoUnlock: autoUnlock).environment(lockService)
            } else {
                PrivacyShieldView()
            }
        }
        .tint(AppTheme.primary)
        let root: AnyView
        if let size = lastForcedDynamicTypeSize {
            root = AnyView(baseRoot.dynamicTypeSize(size))
        } else {
            root = AnyView(baseRoot)
        }

        if let host = window.rootViewController as? UIHostingController<AnyView> {
            host.rootView = root
        } else {
            let host = UIHostingController(rootView: root)
            host.view.backgroundColor = .clear
            window.rootViewController = host
        }
        // 显示期间（含 shield）一律拦截触摸，杜绝穿透点击下层删除/分享；hide() 已同步隐藏并归还 key window
        window.isUserInteractionEnabled = true
        if makeKey {
            window.makeKeyAndVisible()
        } else {
            window.isHidden = false
        }
    }

    func hide() {
        lastIsLocked = false
        guard let window = overlayWindow else { return }
        let wasKey = window.isKeyWindow
        window.isUserInteractionEnabled = false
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
    var forcedColorScheme: ColorScheme? = nil
    var forcedDynamicTypeSize: DynamicTypeSize? = nil

    func makeUIView(context: Context) -> WindowSceneAnchorView {
        let view = WindowSceneAnchorView(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onUpdate = { scene in
            PrivacyOverlayWindowController.shared.update(
                scene: scene, isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService,
                forcedColorScheme: forcedColorScheme, forcedDynamicTypeSize: forcedDynamicTypeSize
            )
        }
        return view
    }

    func updateUIView(_ uiView: WindowSceneAnchorView, context: Context) {
        uiView.onUpdate = { scene in
            PrivacyOverlayWindowController.shared.update(
                scene: scene, isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService,
                forcedColorScheme: forcedColorScheme, forcedDynamicTypeSize: forcedDynamicTypeSize
            )
        }
        PrivacyOverlayWindowController.shared.update(
            scene: uiView.window?.windowScene,
            isLocked: isLocked, showShield: showShield, isSceneActive: isSceneActive, lockService: lockService,
            forcedColorScheme: forcedColorScheme, forcedDynamicTypeSize: forcedDynamicTypeSize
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
                        .multilineTextAlignment(.center)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .frame(minHeight: 44)
                        .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("unlock_app_button")
                if let msg = lockService.errorMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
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

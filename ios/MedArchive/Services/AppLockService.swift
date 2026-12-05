import Foundation
import LocalAuthentication
import SwiftUI

@MainActor
@Observable
final class AppLockService {
    private static let enabledKey = "medarchive.applock.enabled"

    var isLocked: Bool = true
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { isLocked = false }
        }
    }
    var errorMessage: String?
    /// 设备未设置锁屏密码导致面容锁不可用时,向设置页与锁屏页说明原因,避免开关显示开启却未设防
    var availabilityMessage: String?

    private var isAuthenticating = false
    private let bypassForUITesting: Bool

    init() {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        // 仅自动化测试/预览显式传参时跳过;正常模拟器调试同样启用面容锁,便于实测 Face ID
        bypassForUITesting = args.contains("-DisableAppLock") || args.contains("-InMemoryStore")
        #else
        bypassForUITesting = false
        #endif
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        self.isLocked = self.isEnabled && !bypassForUITesting
    }

    /// 供设置页开关调用:设备支持锁屏验证(已设密码)才允许开启,否则返回 false 并给出引导说明。
    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        guard enabled else {
            isEnabled = false
            availabilityMessage = nil
            return true
        }
        if bypassForUITesting {
            isEnabled = true
            availabilityMessage = nil
            return true
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isEnabled = false
            availabilityMessage = "设备尚未设置锁屏密码。请先在 iOS「设置 → 面容 ID 与密码」中设置锁屏密码并录入面容，再开启应用锁。"
            return false
        }
        isEnabled = true
        availabilityMessage = nil
        return true
    }

    func lock() {
        guard !bypassForUITesting else {
            isLocked = false
            return
        }
        if isEnabled {
            isLocked = true
            errorMessage = nil
        }
    }

    func unlock() {
        guard isEnabled else {
            isLocked = false
            return
        }
        guard isLocked, !bypassForUITesting, !isAuthenticating else { return }

        let context = LAContext()
        context.localizedCancelTitle = "取消"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // 未设置锁屏密码的设备无法启用应用锁:诚实关闭开关并说明原因,不制造「已保护」假象
            availabilityMessage = "设备未设置锁屏密码，面容锁暂不可用。请先在 iOS「设置 → 面容 ID 与密码」中设置锁屏密码。"
            isEnabled = false
            self.isLocked = false
            self.errorMessage = nil
            return
        }

        isAuthenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁就诊档案以保护家人病历隐私") { [weak self] success, authError in
            Task { @MainActor in
                guard let self else { return }
                self.isAuthenticating = false
                if success {
                    self.isLocked = false
                    self.errorMessage = nil
                    return
                }
                switch (authError as? LAError)?.code {
                case .userCancel, .systemCancel, .appCancel:
                    self.errorMessage = nil
                case .authenticationFailed:
                    self.errorMessage = "验证未通过，请重试或使用锁屏密码解锁"
                case .biometryLockout:
                    self.errorMessage = "面容 ID 已暂时锁定，请输入锁屏密码解锁"
                default:
                    self.errorMessage = "验证未完成，请点下方按钮重试"
                }
            }
        }
    }
}

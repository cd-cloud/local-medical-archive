import Foundation
import LocalAuthentication
import SwiftUI

@MainActor
@Observable
final class AppLockService {
    private static let enabledKey = "medarchive.applock.enabled"

    var isLocked: Bool = true
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    var errorMessage: String?

    init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        self.isLocked = self.isEnabled
        // 模拟器无生物识别硬件或未录入 Face ID 时,允许直接进入以便预览与测试
        #if targetEnvironment(simulator)
        self.isLocked = false
        #endif
    }

    func lock() {
        #if targetEnvironment(simulator)
        // 模拟器无生物识别硬件且无法设置系统锁屏密码,前后台切换不锁定,避免自动化测试与预览卡死
        isLocked = false
        #else
        if isEnabled { isLocked = true }
        #endif
    }

    func unlock() {
        guard isEnabled else {
            isLocked = false
            return
        }
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁就诊档案以保护家人病历隐私") { [weak self] success, authError in
                Task { @MainActor in
                    guard let self else { return }
                    if success {
                        self.isLocked = false
                        self.errorMessage = nil
                    } else {
                        self.errorMessage = authError?.localizedDescription ?? "验证未通过"
                    }
                }
            }
        } else {
            // 未设置锁屏密码的设备不阻断使用
            self.isLocked = false
        }
    }
}

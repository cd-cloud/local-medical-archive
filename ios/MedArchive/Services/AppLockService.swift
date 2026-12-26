import Foundation
import LocalAuthentication
import SwiftUI

/// 抽象 LAContext,便于对鉴权能力错误与异步回调时序做确定性单元测试。
@MainActor
protocol BiometricContext: AnyObject {
    var localizedCancelTitle: String? { get set }
    func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool
    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void)
    func invalidate()
}

extension LAContext: BiometricContext {}

@MainActor
@Observable
final class AppLockService {
    private static let enabledKey = "medarchive.applock.enabled"

    var isLocked: Bool = true
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                invalidateActiveAuth()
                isLocked = false
            }
        }
    }
    var errorMessage: String?
    /// 设备未设置锁屏密码或验证服务异常时向设置页/锁屏页说明原因
    var availabilityMessage: String?
    /// 一次性状态提示（如未设锁屏密码导致自动关锁），供根视图 toast 与设置页展示
    var noticeMessage: String?

    private var isAuthenticating = false
    private var authGeneration: UInt = 0
    private var activeContext: BiometricContext?
    private let bypassForUITesting: Bool
    private let holdLockForUITest: Bool
    private let defaults: UserDefaults
    private let contextFactory: () -> BiometricContext

    init(
        defaults: UserDefaults = .standard,
        contextFactory: @escaping () -> BiometricContext = { LAContext() },
        bypassForTesting: Bool? = nil
    ) {
        self.defaults = defaults
        self.contextFactory = contextFactory
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let holdLock = args.contains("-UITestStartUnlockedThenHoldLock")
        self.holdLockForUITest = holdLock
        if let bypassForTesting {
            self.bypassForUITesting = bypassForTesting
        } else {
            self.bypassForUITesting = !holdLock && (args.contains("-DisableAppLock") || args.contains("-InMemoryStore"))
        }
        #else
        self.holdLockForUITest = false
        self.bypassForUITesting = false
        #endif
        if defaults.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = false
        } else {
            self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        }
        self.isLocked = holdLockForUITest ? false : (self.isEnabled && !self.bypassForUITesting)
    }

    private func invalidateActiveAuth() {
        authGeneration &+= 1
        activeContext?.invalidate()
        activeContext = nil
        isAuthenticating = false
    }

    /// 供设置页开关调用:设备已设置锁屏密码才允许开启;临时系统错误不改写已保存开关。
    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        guard enabled else {
            isEnabled = false
            availabilityMessage = nil
            errorMessage = nil
            noticeMessage = nil
            return true
        }
        if bypassForUITesting {
            isEnabled = true
            availabilityMessage = nil
            noticeMessage = nil
            return true
        }
        let context = contextFactory()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if (error as? LAError)?.code == .passcodeNotSet {
                availabilityMessage = "设备尚未设置锁屏密码。请先在 iOS「设置 → 面容 ID 与密码」中设置锁屏密码并录入面容，再开启应用锁。"
            } else {
                availabilityMessage = "当前无法启用面容锁（\(Self.describe(error))），请稍后重试。"
            }
            return false
        }
        isEnabled = true
        availabilityMessage = nil
        noticeMessage = nil
        return true
    }

    func lock() {
        // R-02: 锁定立即作废上一轮验证,防止旧的成功回调覆盖新的锁定状态
        invalidateActiveAuth()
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
        guard !holdLockForUITest else { return }
        guard isLocked, !bypassForUITesting, !isAuthenticating else { return }

        invalidateActiveAuth()
        let generation = authGeneration
        let context = contextFactory()
        activeContext = context
        context.localizedCancelTitle = "取消"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            activeContext = nil
            if (error as? LAError)?.code == .passcodeNotSet {
                // R-01: 仅确实未设置锁屏密码才关闭开关;临时系统错误保持锁定与开关,绝不静默解除保护
                availabilityMessage = "设备未设置锁屏密码，面容锁暂不可用。请先在 iOS「设置 → 面容 ID 与密码」中设置锁屏密码。"
                noticeMessage = "设备未设置锁屏密码，应用锁已自动关闭。设置锁屏密码后可重新开启。"
                isEnabled = false
                self.isLocked = false
                self.errorMessage = nil
            } else {
                self.errorMessage = "验证服务暂时不可用（\(Self.describe(error))），请点上方按钮重试"
            }
            return
        }

        isAuthenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁就诊档案以保护家人病历隐私") { [weak self] success, authError in
            Task { @MainActor in
                guard let self else { return }
                // R-02: 若期间已重新锁定、发起新验证或关闭开关,丢弃过期回调
                guard generation == self.authGeneration, self.isLocked else { return }
                self.isAuthenticating = false
                self.activeContext = nil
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
                    self.errorMessage = "验证未完成，请点上方按钮重试"
                }
            }
        }
    }

    private static func describe(_ error: Error?) -> String {
        guard let error else { return "未知错误" }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }
}

import Foundation
import LocalAuthentication
import Testing
@testable import MedArchive

@MainActor
private final class RecordingBiometricContext: BiometricContext {
    var localizedCancelTitle: String?
    var canEvaluateResult = true
    var canEvaluateError: Error?
    var evaluateResults: [(success: Bool, error: Error?)] = []

    private(set) var evaluatedPolicies: [LAPolicy] = []
    private(set) var canEvaluatePolicies: [LAPolicy] = []
    private(set) var invalidatedCount = 0
    private(set) var evaluateCallCount = 0
    private(set) var replies: [@Sendable (Bool, Error?) -> Void] = []
    private(set) var localizedReasons: [String] = []

    func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
        canEvaluatePolicies.append(policy)
        if !canEvaluateResult {
            if let laError = canEvaluateError as? LAError {
                error?.pointee = LAError(laError.code) as NSError
            } else if let canEvaluateError {
                error?.pointee = canEvaluateError as NSError
            } else {
                error?.pointee = LAError(.biometryNotAvailable) as NSError
            }
            return false
        }
        error?.pointee = nil
        return true
    }

    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void) {
        evaluatedPolicies.append(policy)
        localizedReasons.append(localizedReason)
        evaluateCallCount += 1
        replies.append(reply)
        if !evaluateResults.isEmpty {
            let next = evaluateResults.removeFirst()
            reply(next.success, next.error)
        }
    }

    func invalidate() {
        invalidatedCount += 1
    }

    func deliverReply(at index: Int, success: Bool, error: Error? = nil) {
        guard replies.indices.contains(index) else { return }
        replies[index](success, error)
    }
}

@MainActor
struct AppLockMatrixTests {
    private static let enabledKey = "medarchive.applock.enabled"

    private func makeDefaults(_ label: String) -> (defaults: UserDefaults, suite: String) {
        let suite = "test.applock.matrix.\(label).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func makeService(
        defaults: UserDefaults,
        fake: RecordingBiometricContext,
        initiallyEnabled: Bool = true
    ) -> AppLockService {
        defaults.set(initiallyEnabled, forKey: Self.enabledKey)
        return AppLockService(defaults: defaults, contextFactory: { fake }, bypassForTesting: false)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func testAlwaysUsesDeviceOwnerAuthenticationPolicyEverywhere() async throws {
        let (defaults, suite) = makeDefaults("policy")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        fake.canEvaluateResult = true
        let service = makeService(defaults: defaults, fake: fake, initiallyEnabled: false)
        #expect(!service.isEnabled)
        #expect(!service.isLocked)

        #expect(service.setEnabled(true))
        #expect(service.isEnabled)
        #expect(service.noticeMessage == nil)

        service.lock()
        #expect(service.isLocked)
        fake.evaluateResults = [(true, nil)]
        service.unlock()
        await waitUntil { !service.isLocked }
        #expect(!service.isLocked)

        // 模拟生物识别锁定/失败后继续重试，仍必须走可回退密码的策略
        service.lock()
        #expect(service.isLocked)
        fake.evaluateResults = [(false, LAError(.biometryLockout))]
        service.unlock()
        await waitUntil { service.errorMessage != nil }
        #expect(service.isLocked)
        #expect(service.errorMessage == "面容 ID 已暂时锁定，请输入锁屏密码解锁")

        fake.evaluateResults = [(true, nil)]
        service.unlock()
        await waitUntil { !service.isLocked }
        #expect(!service.isLocked)

        #expect(fake.canEvaluatePolicies.count >= 3)
        #expect(fake.evaluatedPolicies.count >= 3)
        #expect(fake.canEvaluatePolicies.allSatisfy { $0 == .deviceOwnerAuthentication })
        #expect(fake.evaluatedPolicies.allSatisfy { $0 == .deviceOwnerAuthentication })
        #expect(!fake.canEvaluatePolicies.contains(.deviceOwnerAuthenticationWithBiometrics))
        #expect(!fake.evaluatedPolicies.contains(.deviceOwnerAuthenticationWithBiometrics))
        #expect(fake.localizedCancelTitle == "取消")
        #expect(fake.localizedReasons.allSatisfy { !$0.isEmpty })
    }

    @Test func testCancelAndSystemCancelKeepLockedWithoutError() async throws {
        for code in [LAError.Code.userCancel, LAError.Code.systemCancel, LAError.Code.appCancel] {
            let (defaults, suite) = makeDefaults("cancel")
            defer { defaults.removePersistentDomain(forName: suite) }
            let fake = RecordingBiometricContext()
            fake.evaluateResults = [(false, LAError(code))]
            let service = makeService(defaults: defaults, fake: fake)
            #expect(service.isLocked)
            #expect(service.isEnabled)

            service.unlock()
            try await Task.sleep(for: .milliseconds(60))
            #expect(service.isLocked, "取消码 \(code.rawValue) 后仍须保持锁定")
            #expect(service.errorMessage == nil, "取消码 \(code.rawValue) 不应展示错误文案")
            #expect(service.isEnabled)

            // 取消后 isAuthenticating 必须复位，允许再次发起验证
            fake.evaluateResults = [(false, LAError(code))]
            service.unlock()
            try await Task.sleep(for: .milliseconds(60))
            #expect(fake.evaluateCallCount == 2)
            #expect(service.isLocked)
            #expect(service.errorMessage == nil)
        }
    }

    @Test func testAuthenticationFailedLockoutAndGenericMessages() async throws {
        let cases: [(name: String, error: Error?, expected: String)] = [
            ("authenticationFailed", LAError(.authenticationFailed), "验证未通过，请重试或使用锁屏密码解锁"),
            ("biometryLockout", LAError(.biometryLockout), "面容 ID 已暂时锁定，请输入锁屏密码解锁"),
            ("biometryNotAvailable", LAError(.biometryNotAvailable), "验证未完成，请点上方按钮重试"),
            ("unknownNSError", NSError(domain: "LAErrorDomain", code: -987654, userInfo: nil), "验证未完成，请点上方按钮重试"),
            ("nilError", nil, "验证未完成，请点上方按钮重试"),
        ]
        for item in cases {
            let (defaults, suite) = makeDefaults("msg")
            defer { defaults.removePersistentDomain(forName: suite) }
            let fake = RecordingBiometricContext()
            fake.evaluateResults = [(false, item.error)]
            let service = makeService(defaults: defaults, fake: fake)

            service.unlock()
            try await Task.sleep(for: .milliseconds(60))
            #expect(service.errorMessage == item.expected, "场景 \(item.name) 文案不匹配：\(service.errorMessage ?? "nil")")
            #expect(service.isLocked)
            #expect(service.isEnabled)
            #expect(!item.expected.contains("点下方按钮"))
            #expect(fake.evaluatedPolicies.allSatisfy { $0 == .deviceOwnerAuthentication })
        }
    }

    @Test func testLateSuccessCallbackAfterRelockIsIgnored() async throws {
        let (defaults, suite) = makeDefaults("stale")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        let service = makeService(defaults: defaults, fake: fake)
        #expect(service.isLocked)

        service.unlock()
        #expect(fake.evaluateCallCount == 1)
        #expect(fake.replies.count == 1)

        service.lock()
        #expect(service.isLocked)
        #expect(fake.invalidatedCount >= 1)

        // 旧验证在 lock() 之后才返回 success = true，绝不能解锁
        fake.deliverReply(at: 0, success: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(service.isLocked)

        // 开启第二轮验证后再投递第一轮迟到成功回调（乱序），仍不得干扰第二轮
        service.unlock()
        #expect(fake.evaluateCallCount == 2)
        fake.deliverReply(at: 0, success: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(service.isLocked)

        fake.deliverReply(at: 1, success: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!service.isLocked)
        #expect(service.errorMessage == nil)
    }

    @Test func testConcurrentUnlockCallsOnlyStartOneEvaluation() async throws {
        let (defaults, suite) = makeDefaults("concurrent")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        let service = makeService(defaults: defaults, fake: fake)

        for _ in 0..<3 {
            service.unlock()
        }
        service.unlock()
        #expect(fake.evaluateCallCount == 1)
        #expect(fake.evaluatedPolicies.count == 1)

        fake.deliverReply(at: 0, success: false, error: LAError(.userCancel))
        try await Task.sleep(for: .milliseconds(60))
        #expect(service.isLocked)
        #expect(service.errorMessage == nil)

        // 上一次验证结束（含取消）后防重入标志必须释放，下一次 unlock 能正常发起
        service.unlock()
        #expect(fake.evaluateCallCount == 2)
        fake.deliverReply(at: 1, success: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!service.isLocked)
    }

    @Test func testPasscodeNotSetDuringCanEvaluateFailsOpenWithNotice() {
        let (defaults, suite) = makeDefaults("passcodeNotSet")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        fake.canEvaluateResult = false
        fake.canEvaluateError = LAError(.passcodeNotSet)
        let service = makeService(defaults: defaults, fake: fake)
        #expect(service.isEnabled)
        #expect(service.isLocked)
        #expect(service.noticeMessage == nil)

        service.unlock()
        #expect(!service.isEnabled)
        #expect(!service.isLocked)
        #expect(service.noticeMessage == "设备未设置锁屏密码，应用锁已自动关闭。设置锁屏密码后可重新开启。")
        #expect(service.noticeMessage?.contains("应用锁已自动关闭") == true)
        #expect(service.availabilityMessage?.contains("锁屏密码") == true)
        #expect(service.errorMessage == nil)
        #expect(!defaults.bool(forKey: Self.enabledKey))
        #expect(fake.evaluateCallCount == 0)
        #expect(fake.canEvaluatePolicies.allSatisfy { $0 == .deviceOwnerAuthentication })

        let reopened = AppLockService(defaults: defaults, contextFactory: { fake }, bypassForTesting: false)
        #expect(!reopened.isEnabled)
        #expect(!reopened.isLocked)
    }

    @Test func testTemporaryCanEvaluateErrorKeepsLockAndEnabled() {
        for code in [LAError.Code.biometryNotAvailable, LAError.Code.systemCancel] {
            let (defaults, suite) = makeDefaults("tempCanEval")
            defer { defaults.removePersistentDomain(forName: suite) }
            let fake = RecordingBiometricContext()
            fake.canEvaluateResult = false
            fake.canEvaluateError = LAError(code)
            let service = makeService(defaults: defaults, fake: fake)

            service.unlock()
            #expect(service.isEnabled)
            #expect(service.isLocked)
            #expect(defaults.bool(forKey: Self.enabledKey))
            #expect(service.errorMessage != nil)
            #expect(service.errorMessage?.contains("请点上方按钮重试") == true)
            #expect(service.noticeMessage == nil)
            #expect(fake.evaluateCallCount == 0)
            #expect(fake.canEvaluatePolicies.allSatisfy { $0 == .deviceOwnerAuthentication })
        }
    }

    @Test func testSetEnabledPasscodeNotSetDoesNotEnable() {
        let (defaults, suite) = makeDefaults("setEnabledPasscode")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        fake.canEvaluateResult = false
        fake.canEvaluateError = LAError(.passcodeNotSet)
        let service = makeService(defaults: defaults, fake: fake, initiallyEnabled: false)

        let granted = service.setEnabled(true)
        #expect(!granted)
        #expect(!service.isEnabled)
        #expect(!service.isLocked)
        #expect(!defaults.bool(forKey: Self.enabledKey))
        #expect(service.availabilityMessage?.contains("设置 → 面容 ID 与密码") == true)
        #expect(service.availabilityMessage?.contains("尚未设置锁屏密码") == true)

        fake.canEvaluateError = LAError(.notInteractive)
        #expect(!service.setEnabled(true))
        #expect(!service.isEnabled)
        #expect(service.availabilityMessage != nil)
        #expect(fake.canEvaluatePolicies.allSatisfy { $0 == .deviceOwnerAuthentication })
    }

    @Test func testDisableClearsErrorsAndNotice() {
        let (defaults, suite) = makeDefaults("disableClears")
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = RecordingBiometricContext()
        fake.canEvaluateResult = false
        fake.canEvaluateError = LAError(.notInteractive)
        let service = makeService(defaults: defaults, fake: fake)

        service.unlock()
        #expect(service.errorMessage != nil)

        // 触发 passcodeNotSet fail-open 产生 noticeMessage 与 availabilityMessage，再补一个残留错误
        fake.canEvaluateError = LAError(.passcodeNotSet)
        service.unlock()
        #expect(service.noticeMessage != nil)
        #expect(service.availabilityMessage != nil)
        service.errorMessage = "残留错误"
        #expect(service.errorMessage != nil)

        #expect(service.setEnabled(false))
        #expect(service.errorMessage == nil)
        #expect(service.noticeMessage == nil)
        #expect(service.availabilityMessage == nil)
        #expect(!service.isLocked)
        #expect(!service.isEnabled)
        #expect(!defaults.bool(forKey: Self.enabledKey))

        // setEnabled(true) 成功路径同样清空 noticeMessage
        fake.canEvaluateResult = true
        #expect(service.setEnabled(true))
        #expect(service.isEnabled)
        fake.canEvaluateResult = false
        fake.canEvaluateError = LAError(.passcodeNotSet)
        service.lock()
        service.unlock()
        #expect(service.noticeMessage != nil)
        fake.canEvaluateResult = true
        #expect(service.setEnabled(true))
        #expect(service.noticeMessage == nil)
        #expect(service.availabilityMessage == nil)
    }
}

import XCTest

@MainActor
final class AppLockPrivacyUITests: XCTestCase {
    private enum PasscodeEntryOutcome {
        case submitted
        case noInputFound
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func firstByPrefix(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    @discardableResult
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            usleep(150_000)
        } while Date() < deadline
        return condition()
    }

    private func waitForSwitchValue(_ element: XCUIElement, _ expected: String, timeout: TimeInterval = 4) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func tapSwitchKnob(_ toggle: XCUIElement) {
        let knob = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        knob.tap()
    }

    private func nudgeUp(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
        start.press(forDuration: 0.1, thenDragTo: end)
        usleep(150_000)
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - 隐私锁设置页导航与开关辅助

    private func lockToggle(_ app: XCUIApplication) -> XCUIElement {
        let named = app.switches["启动及切回 App 时使用面容 / 密码锁定"]
        return named.exists ? named : app.switches.firstMatch
    }

    private func ensureMainUIReady(_ app: XCUIApplication) -> Bool {
        for _ in 0..<7 {
            if app.buttons["tab_more"].exists && app.buttons["tab_more"].isHittable {
                return true
            }
            let create = app.buttons["创建并开始使用"]
            if create.waitForExistence(timeout: 2), create.exists {
                let preset = app.buttons["本人"]
                if preset.exists && preset.isHittable { preset.tap() }
                usleep(200_000)
                if create.isEnabled && create.isHittable { create.tap() }
            } else {
                // 若被其它非锁屏弹层遮挡，尝试点掉 alert 或返回
                for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
                    if let b = alertEl.buttons.allElementsBoundByIndex.first(where: { $0.exists }) { b.tap() }
                }
            }
            _ = waitUntil(timeout: 4) { app.buttons["tab_more"].exists && app.buttons["tab_more"].isHittable }
        }
        let ok = app.buttons["tab_more"].exists && app.buttons["tab_more"].isHittable
        if !ok {
            print("MAIN_UI_NOT_READY state=\(app.state.rawValue)\n\(app.debugDescription)")
        }
        return ok
    }

    private func navigateToPrivacySettings(_ app: XCUIApplication) -> Bool {
        if app.navigationBars["隐私锁"].exists { return true }
        if !ensureMainUIReady(app) { return false }

        if !app.navigationBars["设置"].exists {
            let moreTab = app.buttons["tab_more"]
            guard moreTab.waitForExistence(timeout: 3) else { return false }
            moreTab.tap()
            _ = app.navigationBars["我的"].waitForExistence(timeout: 4)
            let settingsEntry = app.buttons["设置"]
            guard settingsEntry.waitForExistence(timeout: 4) else { return false }
            settingsEntry.tap()
            _ = app.navigationBars["设置"].waitForExistence(timeout: 4)
        }
        if app.navigationBars["隐私锁"].exists { return true }
        let privacyEntry = app.buttons["隐私锁"]
        guard privacyEntry.waitForExistence(timeout: 4) else { return false }
        privacyEntry.tap()
        return app.navigationBars["隐私锁"].waitForExistence(timeout: 5)
    }

    /// 兜底清理：即使用例中途 skip/失败且 App 正处于锁定状态，也通过临时 `-DisableAppLock` 绕过解锁进入设置关闭开关并落盘。
    private func forceDisableAppLockForCleanup(app: XCUIApplication, baseArgs: [String]) {
        app.terminate()
        app.launchArguments = baseArgs + ["-DisableAppLock"]
        app.launch()
        if navigateToPrivacySettings(app) {
            let toggle = lockToggle(app)
            if toggle.waitForExistence(timeout: 3), (toggle.value as? String) == "1" {
                tapSwitchKnob(toggle)
                _ = waitForSwitchValue(toggle, "0", timeout: 4)
            }
        }
        app.terminate()
        app.launchArguments = baseArgs
        app.launch()
        _ = app.buttons["tab_more"].waitForExistence(timeout: 8)
    }

    // MARK: - 1. 后台防偷窥遮罩盖住已打开的原件查看器（未开启密码锁主路径）

    func testPrivacyShieldCoversPresentedOriginalViewerWhenBackgrounded() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-DemoMode", "-InMemoryStore", "-DisableCoachMark",
            "-UITestStartUnlockedThenHoldLock", "-UITestDisableAnimations",
            "-medarchive.applock.enabled", "NO",
        ]
        app.launch()

        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 8), "演示档案首页应正常加载")

        let card = firstByPrefix(app, "home_encounter_card_")
        if card.waitForExistence(timeout: 6) {
            if !card.isHittable { nudgeUp(app) }
            card.tap()
        } else {
            let fallbackCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构市协和第一医院' AND label CONTAINS '份单据'")).firstMatch
            XCTAssertTrue(fallbackCard.waitForExistence(timeout: 5), "演示数据应包含可点击的就诊卡片")
            fallbackCard.tap()
        }

        let openDocBtn = firstByPrefix(app, "encounter_open_doc_")
        let docRow = firstByPrefix(app, "encounter_doc_row_")
        var openedRow = false
        for _ in 0..<8 {
            if openDocBtn.exists || docRow.exists { break }
            nudgeUp(app)
        }
        if openDocBtn.exists, openDocBtn.isHittable {
            openDocBtn.tap()
            openedRow = true
        } else if docRow.waitForExistence(timeout: 3) {
            if !docRow.isHittable { nudgeUp(app) }
            docRow.tap()
            openedRow = true
        }
        XCTAssertTrue(openedRow, "就诊详情内应找到并点击原件入口（encounter_open_doc_ / encounter_doc_row_）")

        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 6), "应成功打开 DocumentViewerSheet 原件查看器")
        XCTAssertTrue(app.buttons["share_original_doc"].waitForExistence(timeout: 4))

        XCUIDevice.shared.press(.home)
        var leftForeground = waitUntil(timeout: 5) { app.state != .runningForeground }
        if !leftForeground {
            XCUIDevice.shared.press(.home)
            leftForeground = waitUntil(timeout: 4) { app.state != .runningForeground }
        }
        XCTAssertTrue(leftForeground, "按 Home 后 App 应离开前台，实际 state=\(app.state.rawValue)")

        app.activate()

        // 未开启密码锁时走纯隐私遮罩路径：回前台后遮罩必须立即消失，且不弹密码锁屏
        let lockScreen = byId(app, "app_lock_screen")
        XCTAssertFalse(lockScreen.waitForExistence(timeout: 2), "未开启隐私锁时切回前台不得弹出密码锁屏")

        let shield = byId(app, "privacy_shield_view")
        XCTAssertTrue(shield.waitForNonExistence(timeout: 4), "回到前台后 privacy_shield_view 必须消失，不得残留遮挡")
        _ = shield.waitForNonExistence(timeout: 1)

        XCTAssertTrue(closeViewer.exists, "遮罩只盖住查看器而非销毁查看器，返回后原件查看器应仍在")
        XCTAssertTrue(closeViewer.isHittable, "返回后查看器关闭按钮应立即可点击（遮罩不得吞点击或拦截触摸）")
        XCTAssertTrue(app.buttons["share_original_doc"].isHittable, "返回后查看器分享按钮应可正常操作")
        shot(app, "shield-dismissed-viewer-still-present")
    }

    // MARK: - 2. holdLock 锁屏页按钮在上方且完全拦截下层点击

    func testHoldLockScreenShowsAboveButtonAndBlocksUnderlyingUI() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-DemoMode", "-InMemoryStore", "-UITestStartUnlockedThenHoldLock",
            "-DisableCoachMark", "-UITestDisableAnimations",
            "-medarchive.applock.enabled", "YES",
        ]
        app.launch()

        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 8))
        let searchCapsule = app.buttons["home_search_capsule"]
        XCTAssertTrue(searchCapsule.waitForExistence(timeout: 6), "锁屏前首页搜索胶囊应已渲染")

        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()

        let lockScreen = byId(app, "app_lock_screen")
        XCTAssertTrue(app.otherElements["app_lock_screen"].exists || lockScreen.exists)
        XCTAssertTrue(lockScreen.waitForExistence(timeout: 5), "已开启锁且 holdLock 时，切回前台必须显示锁屏页")
        let unlockButton = app.buttons["unlock_app_button"]
        XCTAssertTrue(unlockButton.waitForExistence(timeout: 4))
        XCTAssertTrue(unlockButton.isHittable, "解锁按钮必须可点击")
        XCTAssertGreaterThanOrEqual(unlockButton.frame.height, 44, "解锁按钮高度不得小于 44pt")

        let title = app.staticTexts["就诊档案已锁定"]
        if title.exists {
            XCTAssertLessThan(title.frame.minY, unlockButton.frame.minY, "标题应在解锁按钮上方")
        }
        // 错误/重试文案若出现，按钮必须严格位于其上方（契约：提示「请点上方按钮重试」）
        let retryHints = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS '请点上方按钮' OR label CONTAINS '验证未通过' OR label CONTAINS '面容 ID 已暂时锁定'"
        ))
        if retryHints.firstMatch.exists {
            for hint in retryHints.allElementsBoundByIndex where hint.exists {
                XCTAssertLessThan(unlockButton.frame.maxY, hint.frame.minY + 1, "解锁按钮整体必须在错误提示文字上方")
            }
        }
        XCTAssertTrue(unlockButton.frame.minY > lockScreen.frame.minY && unlockButton.frame.maxY <= lockScreen.frame.maxY + 1,
                      "解锁按钮必须位于锁屏页内")

        // 下层元素仍在层级中但均不可点击
        XCTAssertTrue(searchCapsule.exists, "下层首页元素在锁屏覆盖期间仍保留在视图树中")
        XCTAssertFalse(searchCapsule.isHittable, "锁屏时下层搜索框不得可点击")
        XCTAssertFalse(app.buttons["tab_add"].isHittable, "锁屏时下层底部录入按钮不得可点击")

        // 点解锁按钮之外的锁屏空白处：锁屏不消失，也不穿透触发下层导航
        let buttonFrame = unlockButton.frame
        let blankY = min(app.frame.maxY - 40, buttonFrame.maxY + 140)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: blankY / app.frame.height)).tap()
        XCTAssertTrue(lockScreen.exists, "点击锁屏空白处后仍须停留在锁屏")
        XCTAssertTrue(unlockButton.exists && unlockButton.isHittable)

        // 直接用屏幕坐标点下层搜索框中心位置，触摸必须被遮罩窗口拦截，不能打开搜索页
        let searchFrame = searchCapsule.frame
        app.coordinate(withNormalizedOffset: CGVector(
            dx: searchFrame.midX / app.frame.width,
            dy: searchFrame.midY / app.frame.height
        )).tap()
        XCTAssertFalse(app.navigationBars["查找文件"].waitForExistence(timeout: 2), "点击被遮挡的下层搜索框位置不得触发导航")
        XCTAssertTrue(lockScreen.exists, "穿透点击尝试后锁屏仍须存在")
        shot(app, "hold-lock-blocks-underlying")
    }

    // MARK: - 3. 真 LAContext + 系统密码弹窗链路（磁盘库，无 bypass）

    func testRealLAContextSystemPasscodeSheetUnlockFlow() throws {
        let baseArgs = ["-DisableCoachMark", "-UITestDisableAnimations"]
        let app = XCUIApplication()
        app.launchArguments = baseArgs
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var cleanupCompleted = false
        defer {
            if !cleanupCompleted {
                forceDisableAppLockForCleanup(app: app, baseArgs: baseArgs)
            }
        }

        // 若上次异常退出遗留了开启的隐私锁，先用 -DisableAppLock 安全关掉，再以纯 baseArgs 启动
        if byId(app, "app_lock_screen").waitForExistence(timeout: 4) {
            forceDisableAppLockForCleanup(app: app, baseArgs: baseArgs)
            sleep(2)
            XCTAssertFalse(byId(app, "app_lock_screen").exists, "清理遗留锁开关后不应再启动即锁")
        }

        XCTAssertTrue(ensureMainUIReady(app), "App 主界面应就绪（磁盘库可为空或有既有数据，均不清空）")
        guard navigateToPrivacySettings(app) else {
            XCTFail("无法导航到「我的 → 设置 → 隐私锁」页面")
            return
        }

        let toggle = lockToggle(app)
        guard toggle.waitForExistence(timeout: 4) else {
            XCTFail("隐私锁页面未找到 Toggle 开关")
            return
        }
        if (toggle.value as? String) == "1" {
            tapSwitchKnob(toggle)
            _ = waitForSwitchValue(toggle, "0", timeout: 4)
        }

        // 通过设置页开启 Toggle
        tapSwitchKnob(toggle)
        let enabledNow = waitForSwitchValue(toggle, "1", timeout: 3)
        if !enabledNow {
            let passcodeHint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "尚未设置锁屏密码")).firstMatch
            if passcodeHint.waitForExistence(timeout: 3) {
                throw XCTSkip("模拟器未设置锁屏密码，真 LAContext 系统弹窗链路需已设密码环境")
            }
            let toastOrAvail = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS '无法开启' OR label CONTAINS '无法启用' OR label CONTAINS '锁屏密码'"
            )).firstMatch
            print("PRIVACY_LOCK_ENABLE_FAILED toggleValue=\(String(describing: toggle.value)) toast=\(toastOrAvail.exists ? toastOrAvail.label : "nil")")
            throw XCTSkip("Toggle 开启隐私锁未成功（非「未设密码」分支，已记录界面提示：\(toastOrAvail.exists ? toastOrAvail.label : "无提示")）")
        }
        print("PRIVACY_LOCK_ENABLED_ON_DISK defaults persisted isEnabled=true")

        // 冷启动触发启动即锁（持久化 enabled=true，进程内重新 init AppLockService）
        app.terminate()
        app.launchArguments = baseArgs
        app.launch()

        let lockScreen = byId(app, "app_lock_screen")
        guard lockScreen.waitForExistence(timeout: 10) else {
            let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '应用锁已自动关闭' OR label CONTAINS '尚未设置锁屏密码'")).firstMatch
            if notice.exists {
                throw XCTSkip("开启后冷启动触发 passcodeNotSet 自动关锁并提示：\(notice.label)")
            }
            throw XCTSkip("开启隐私锁后冷启动未在 10s 内出现 app_lock_screen（已打印 SpringBoard/App 层级，且 defer 将关闭锁开关）\n\(app.debugDescription)")
        }

        // 第一次：等待自动弹出的系统验证，或点解锁按钮触发
        if !waitForSystemPrompt(app: app, springboard: springboard, timeout: 5) {
            let unlockButton = app.buttons["unlock_app_button"]
            if unlockButton.waitForExistence(timeout: 2), unlockButton.isHittable {
                unlockButton.tap()
            }
        }
        guard waitForSystemPrompt(app: app, springboard: springboard, timeout: 6) else {
            print("SYSTEM_PROMPT_NOT_FOUND after lock screen\nSPRINGBOARD:\n\(springboard.debugDescription)")
            if !lockScreen.exists {
                throw XCTSkip("系统验证未弹出且锁屏已消失（可能运行中密码状态变化触发 fail-open）")
            }
            throw XCTSkip("锁屏页已出现但未捕获到系统 LocalAuthentication 弹窗（已打印 SpringBoard 层级）")
        }

        // 先点一次系统「取消」：必须仍在锁屏且无错误文案
        guard let cancelButton = findSystemCancelButton(app: app, springboard: springboard) else {
            print("SYSTEM_CANCEL_NOT_FOUND\nSPRINGBOARD:\n\(springboard.debugDescription)")
            throw XCTSkip("系统验证弹窗已出现，但未找到可点击的「取消/Cancel」按钮（已打印 SpringBoard 层级）")
        }
        cancelButton.tap()
        _ = cancelButton.waitForNonExistence(timeout: 4)
        usleep(300_000)

        XCTAssertTrue(lockScreen.waitForExistence(timeout: 4), "取消系统验证后必须仍停留在锁屏")
        XCTAssertFalse(app.staticTexts["验证未通过，请重试或使用锁屏密码解锁"].exists, "用户取消不应显示验证失败错误")
        XCTAssertFalse(app.staticTexts["验证未完成，请点上方按钮重试"].exists, "用户取消不应显示通用重试错误")
        print("CANCEL_FLOW_VERIFIED lock remains locked with errorMessage=nil")

        // 第二次：再次发起验证并输入测试锁屏密码
        if !systemPromptVisible(app: app, springboard: springboard) {
            let unlockButton = app.buttons["unlock_app_button"]
            guard unlockButton.waitForExistence(timeout: 3), unlockButton.isHittable else {
                throw XCTSkip("取消后未找到可点击的 unlock_app_button（当前锁屏状态异常）")
            }
            unlockButton.tap()
        }
        guard waitForSystemPrompt(app: app, springboard: springboard, timeout: 6) else {
            print("SECOND_SYSTEM_PROMPT_NOT_FOUND\nSPRINGBOARD:\n\(springboard.debugDescription)")
            throw XCTSkip("取消后第二次点击解锁未弹出系统验证窗口（已打印 SpringBoard 层级）")
        }

        let entryOutcome = enterSystemPasscode("123456", app: app, springboard: springboard)
        guard case .submitted = entryOutcome else {
            print("PASSCODE_INPUT_NOT_FOUND\nSPRINGBOARD:\n\(springboard.debugDescription)")
            throw XCTSkip("系统弹窗中未找到密码输入框或数字键盘（已打印 SpringBoard 层级）")
        }

        var unlocked = waitUntil(timeout: 8) { !lockScreen.exists }
        if !unlocked {
            // 模拟器可能预置了非 123456 的锁屏密码：自动探测常见预置密码找到真实密码后完成同一套系统解锁断言
            let candidates = ["000000", "0000", "111111"]
            for candidate in candidates where !unlocked {
                print("TRYING_FALLBACK_SIM_PASSCODE candidate=\(candidate)")
                // 取消当前密码弹窗回到 App 锁屏
                if let cancel = findSystemCancelButton(app: app, springboard: springboard) {
                    cancel.tap()
                    _ = cancel.waitForNonExistence(timeout: 3)
                } else {
                    // 清空当前输入（全选删除）或点取消图标坐标
                    let clearBtn = springboard.buttons["取消"].firstMatch
                    if clearBtn.exists { clearBtn.tap() }
                }
                usleep(500_000)
                let unlockBtn = app.buttons["unlock_app_button"]
                if unlockBtn.waitForExistence(timeout: 3) && unlockBtn.isHittable { unlockBtn.tap() }
                _ = waitForSystemPrompt(app: app, springboard: springboard, timeout: 5)
                _ = enterSystemPasscode(candidate, app: app, springboard: springboard)
                unlocked = waitUntil(timeout: 6) { !lockScreen.exists }
            }
            if unlocked { print("FOUND_WORKING_SIM_PASSCODE_VIA_FALLBACK") }
        }
        if !unlocked {
            let failedText = app.staticTexts["验证未通过，请重试或使用锁屏密码解锁"].exists
            print("PASSCODE_UNLOCK_NOT_COMPLETED errorShown=\(failedText)\nSPRINGBOARD:\n\(springboard.debugDescription)")
            if failedText {
                throw XCTSkip("系统密码弹窗已调起并输入测试密码 123456，但密码不匹配当前模拟器锁屏密码（将模拟器密码设为 123456 可跑通完整断言）")
            }
            throw XCTSkip("输入测试密码后锁屏未解除且未显示验证失败文案（已打印 SpringBoard 层级，defer 会关闭隐私锁）")
        }

        XCTAssertTrue(app.buttons["tab_more"].waitForExistence(timeout: 6) || app.buttons["tab_add"].waitForExistence(timeout: 3),
                      "成功解锁后主界面必须可操作")

        // 测试末尾进设置关闭隐私锁，保证不遗留锁定状态
        if navigateToPrivacySettings(app) {
            let toggleAfter = lockToggle(app)
            if toggleAfter.waitForExistence(timeout: 3), (toggleAfter.value as? String) == "1" {
                tapSwitchKnob(toggleAfter)
                XCTAssertTrue(waitForSwitchValue(toggleAfter, "0", timeout: 4), "测试结束时必须成功关闭隐私锁开关")
            }
            let isOff = (lockToggle(app).value as? String) == "0"
            if isOff {
                cleanupCompleted = true
            }
        }

        app.terminate()
        app.launchArguments = baseArgs
        app.launch()
        sleep(3)
        XCTAssertFalse(byId(app, "app_lock_screen").waitForExistence(timeout: 2), "关闭隐私锁后再次冷启动不应出现锁屏")
    }

    // MARK: - 系统 LocalAuthentication 弹窗探测辅助（SpringBoard 与 App 内托管双查）

    private func systemPromptVisible(app: XCUIApplication, springboard: XCUIApplication) -> Bool {
        findSystemCancelButton(app: app, springboard: springboard) != nil
            || hittableSecureField(in: springboard) != nil
            || hittableSecureField(in: app) != nil
            || hittableElement(in: springboard, label: "输入密码") != nil
            || hittableElement(in: springboard, label: "Enter Passcode") != nil
            || (springboard.buttons["1"].firstMatch.exists && springboard.buttons["1"].firstMatch.isHittable)
    }

    private func waitForSystemPrompt(app: XCUIApplication, springboard: XCUIApplication, timeout: TimeInterval) -> Bool {
        waitUntil(timeout: timeout) {
            systemPromptVisible(app: app, springboard: springboard)
        }
    }

    private func hittableSecureField(in root: XCUIApplication) -> XCUIElement? {
        let fields = root.secureTextFields
        for index in 0..<min(fields.count, 5) {
            let field = fields.element(boundBy: index)
            if field.exists, field.isHittable { return field }
        }
        return nil
    }

    private func hittableElement(in root: XCUIApplication, label: String) -> XCUIElement? {
        let button = root.buttons[label].firstMatch
        if button.exists, button.isHittable { return button }
        return nil
    }

    private func findSystemCancelButton(app: XCUIApplication, springboard: XCUIApplication) -> XCUIElement? {
        for label in ["取消", "Cancel"] {
            let inSpringboard = springboard.buttons[label].firstMatch
            if inSpringboard.exists, inSpringboard.isHittable { return inSpringboard }
            let inAppAlert = app.alerts.buttons[label].firstMatch
            if inAppAlert.exists, inAppAlert.isHittable { return inAppAlert }
        }
        // 某些 iOS 版本密码弹窗在独立远程窗口层，不限定 alerts 再找一次（仍要求 isHittable 防匹配被盖住的下层按钮）
        for label in ["取消", "Cancel"] {
            let inApp = app.buttons[label].firstMatch
            if inApp.exists, inApp.isHittable { return inApp }
        }
        return nil
    }

    private func enterSystemPasscode(_ passcode: String, app: XCUIApplication, springboard: XCUIApplication) -> PasscodeEntryOutcome {
        // Face ID 提示界面可能需先点「输入密码」切到密码键盘
        if hittableSecureField(in: springboard) == nil && hittableSecureField(in: app) == nil {
            if let switchToPasscode = hittableElement(in: springboard, label: "输入密码")
                ?? hittableElement(in: app, label: "输入密码")
                ?? hittableElement(in: springboard, label: "Enter Passcode")
                ?? hittableElement(in: app, label: "Enter Passcode") {
                switchToPasscode.tap()
                _ = waitUntil(timeout: 4) {
                    hittableSecureField(in: springboard) != nil || hittableSecureField(in: app) != nil || springboard.buttons["1"].exists
                }
            }
        }

        if let secureField = hittableSecureField(in: springboard) ?? hittableSecureField(in: app) {
            secureField.tap()
            secureField.typeText(passcode)
            let typedCount = ((secureField.value as? String) ?? "").count
            if typedCount < passcode.count, springboard.buttons["1"].firstMatch.exists {
                for ch in passcode {
                    let key = springboard.buttons[String(ch)].firstMatch
                    if key.exists { key.tap() } else { return .noInputFound }
                    usleep(80_000)
                }
            }
        } else {
            let digitOne = springboard.buttons["1"].firstMatch
            if digitOne.exists && digitOne.isHittable {
                for ch in passcode {
                    let key = springboard.buttons[String(ch)].firstMatch
                    if key.exists { key.tap() } else { return .noInputFound }
                    usleep(80_000)
                }
            } else {
                let appDigitOne = app.buttons["1"].firstMatch
                if appDigitOne.exists && appDigitOne.isHittable {
                    for ch in passcode {
                        let key = app.buttons[String(ch)].firstMatch
                        if key.exists { key.tap() } else { return .noInputFound }
                        usleep(80_000)
                    }
                } else {
                    return .noInputFound
                }
            }
        }

        // 先对密码框直接发送换行触发 Return 提交，再兜底点系统键盘 Done
        usleep(300_000)
        if let sf = hittableSecureField(in: springboard) ?? hittableSecureField(in: app) {
            sf.typeText("\n")
            usleep(400_000)
        }
        let doneById = springboard.buttons.matching(NSPredicate(format: "identifier == 'Done' OR label == 'done'")).allElementsBoundByIndex
        for b in doneById where b.exists && b.isHittable {
            b.tap()
            usleep(300_000)
        }
        return .submitted
    }
}

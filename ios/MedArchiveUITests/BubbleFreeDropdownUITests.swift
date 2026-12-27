import XCTest

@MainActor
final class BubbleFreeDropdownUITests: XCTestCase {
    private func launch(extraArgs: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations",
        ] + extraArgs
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func tapHittable(_ el: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<6 where !(el.exists && el.isHittable) {
            usleep(150_000)
            el.swipeUp()
        }
        XCTAssertTrue(el.waitForExistence(timeout: 4) && el.isHittable, "控件应存在且可点：\(el)", file: file, line: line)
        el.tap()
    }

    private func scrollIntoView(_ app: XCUIApplication, _ el: XCUIElement, maxSwipes: Int = 6) {
        for _ in 0..<maxSwipes where !(el.exists && el.isHittable) {
            app.swipeUp()
        }
    }

    func testSearchScopeAndAllThreeFilterChipsOpenBottomSheetsNotBubbles() {
        let app = launch(extraArgs: ["-UITestSeedCollectionsBase"])
        let searchBtn = byId(app, "home_search_capsule")
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 6))
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 4))

        // 成员范围：底部弹层（有导航标题与「关闭」），切换成员后立即收起并刷新胶囊
        let scope = byId(app, "search_member_scope")
        XCTAssertTrue(scope.waitForExistence(timeout: 3) && scope.isHittable)
        scope.tap()
        XCTAssertTrue(app.navigationBars["选择查找成员"].waitForExistence(timeout: 3), "成员范围应打开底部列表弹层而非气泡 Menu")
        XCTAssertTrue(app.buttons["关闭"].exists)
        let dad = app.buttons["爸爸"]
        XCTAssertTrue(dad.waitForExistence(timeout: 2))
        dad.tap()
        XCTAssertTrue(app.navigationBars["选择查找成员"].waitForNonExistence(timeout: 3), "选完成员弹层应立即收起")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '爸爸'")).firstMatch.exists)

        // 时间筛选
        let timeChip = byId(app, "search_filter_time")
        XCTAssertTrue(timeChip.waitForExistence(timeout: 3))
        timeChip.tap()
        XCTAssertTrue(app.navigationBars["按时间查找"].waitForExistence(timeout: 3), "时间筛选应打开底部列表弹层而非气泡")
        let near30 = app.buttons["近30天保存"]
        XCTAssertTrue(near30.waitForExistence(timeout: 3))
        near30.tap()
        XCTAssertTrue(app.navigationBars["按时间查找"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '近30天'")).firstMatch.exists, "选近30天后时间胶囊文案应更新")

        // 医院筛选（带搜索框的底部弹层）
        let hospChip = byId(app, "search_filter_hospital")
        XCTAssertTrue(hospChip.waitForExistence(timeout: 3) && hospChip.isHittable)
        hospChip.tap()
        XCTAssertTrue(app.navigationBars["按医院查找"].waitForExistence(timeout: 3), "医院筛选应打开底部弹层")
        XCTAssertTrue(app.buttons["全部医院"].waitForExistence(timeout: 3))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["按医院查找"].waitForNonExistence(timeout: 3))

        // 类型筛选
        let kindChip = byId(app, "search_filter_kind")
        XCTAssertTrue(kindChip.waitForExistence(timeout: 3) && kindChip.isHittable)
        kindChip.tap()
        XCTAssertTrue(app.navigationBars["按类型查找"].waitForExistence(timeout: 3))
        let labOption = app.buttons["检验报告"]
        for _ in 0..<4 where !(labOption.exists && labOption.isHittable) { app.swipeUp() }
        XCTAssertTrue(labOption.waitForExistence(timeout: 3) && labOption.isHittable)
        labOption.tap()
        XCTAssertTrue(app.navigationBars["按类型查找"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '检验报告'")).firstMatch.exists, "选检验报告后类型胶囊文案应更新")
    }

    func testMemberSwitcherOpensBottomSheetAndSwitchesMember() {
        let app = launch(extraArgs: ["-UITestSeedCollectionsBase"])
        let sw = byId(app, "member_switcher")
        XCTAssertTrue(sw.waitForExistence(timeout: 6))
        sw.tap()
        XCTAssertTrue(app.navigationBars["切换家庭成员"].waitForExistence(timeout: 3), "成员切换应使用底部弹层而非气泡")
        XCTAssertTrue(app.buttons["添加家庭成员"].waitForExistence(timeout: 3), "弹层里保留添加家庭成员入口且为 Button")
        app.buttons["爸爸"].tap()
        XCTAssertTrue(app.navigationBars["切换家庭成员"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(sw.label.contains("爸爸"), "切换后成员切换器显示爸爸，实际：\(sw.label)")

        // 兼容 popoverItem 查找动作项
        sw.tap()
        XCTAssertTrue(app.navigationBars["切换家庭成员"].waitForExistence(timeout: 3))
        XCTAssertTrue(popoverItem(app, label: "添加家庭成员").waitForExistence(timeout: 3))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["切换家庭成员"].waitForNonExistence(timeout: 3))
    }

    func testExpenseStatusFilterRemovedAndNoCommercialInsuranceUI() {
        let app = launch(extraArgs: ["-DemoMode"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        app.staticTexts["费用与报销"].tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        XCTAssertFalse(byId(app, "expense_status_filter").exists, "报销状态筛选入口已下线")
        XCTAssertFalse(app.staticTexts["已报销到账"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '商保'")).firstMatch.exists, "费用列表不再出现商保字样")

        app.buttons["记费用"].firstMatch.tap()
        XCTAssertTrue(app.buttons["save_new_expense_button"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["医保支付（元，可选）"].exists && app.textFields["个人自付（元，可选）"].exists)
        XCTAssertFalse(app.textFields["商保/二次报销（元，可选）"].exists)
        XCTAssertFalse(app.buttons["报销状态"].exists)
        app.buttons["取消"].firstMatch.tap()
    }

    func testDocKindBadgeUsesBottomSheetAndInlineMoreExpansion() {
        let app = launch(extraArgs: ["-UITestSeedPrefillAttach"])
        XCTAssertTrue(app.buttons["saved_attach_encounter"].waitForExistence(timeout: 6))
        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()
        XCTAssertTrue(app.buttons["新建并添加"].waitForExistence(timeout: 4))
        app.buttons["新建并添加"].tap()

        let badge = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch
        for _ in 0..<5 where !(badge.exists && badge.isHittable) { app.swipeUp() }
        XCTAssertTrue(badge.waitForExistence(timeout: 4) && badge.isHittable, "挂接后就诊详情应存在单据类型徽标")
        badge.tap()

        XCTAssertTrue(app.navigationBars["单据类型"].waitForExistence(timeout: 3), "单据类型徽标应打开底部弹层而非气泡")
        let optionsPred = NSPredicate(format: "identifier BEGINSWITH 'doc_kind_option_'")
        let beforeCount = app.buttons.matching(optionsPred).count
        XCTAssertGreaterThanOrEqual(beforeCount, 4, "常用类型项应直接列出")

        let moreBtn = byId(app, "doc_kind_more_menu")
        for _ in 0..<4 where !(moreBtn.exists && moreBtn.isHittable) { app.swipeUp() }
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 3) && moreBtn.isHittable, "「更多单据类型」展开行应存在")
        moreBtn.tap()
        XCTAssertTrue(app.navigationBars["单据类型"].exists, "展开更多类型不应关闭底部弹层")
        let afterCount = app.buttons.matching(optionsPred).count
        XCTAssertGreaterThan(afterCount, beforeCount, "更多单据类型应在同一弹层内就地展开")

        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["单据类型"].waitForNonExistence(timeout: 3))
    }
}

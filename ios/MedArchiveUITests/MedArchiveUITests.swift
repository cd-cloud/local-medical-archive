import XCTest

final class MedArchiveUITests: XCTestCase {
    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableScreenshotSense"] + extraArgs
        app.launch()
        return app
    }

    func testFreshInstallShowsOnboardingSheet() {
        let app = launchApp()
        let welcome = app.navigationBars["欢迎使用就诊档案"]
        XCTAssertTrue(
            welcome.waitForExistence(timeout: 3),
            "全新安装、尚无家庭成员时，应自动弹出「欢迎使用就诊档案」引导页"
        )
    }

    func testManualMemberCreationFromSettings() {
        let app = launchApp()
        if app.navigationBars["欢迎使用就诊档案"].waitForExistence(timeout: 2) {
            let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
            nameField.tap()
            nameField.typeText("爷爷")
            app.buttons["创建并开始使用"].tap()
        } else {
            app.tabBars.buttons["更多"].tap()
            app.buttons["设置与隐私"].tap()
            let nameField = app.textFields["姓名/称呼"]
            XCTAssertTrue(nameField.waitForExistence(timeout: 3))
            nameField.tap()
            nameField.typeText("爷爷")
            app.buttons["添加"].tap()
            app.navigationBars.buttons["全部功能"].tap()
            app.tabBars.buttons["首页"].tap()
        }
        XCTAssertTrue(app.staticTexts["爷爷 的档案"].waitForExistence(timeout: 3))
    }

    func testAllTabsAndBackupShareSheet() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        app.tabBars.buttons["收件箱"].tap()
        XCTAssertTrue(app.navigationBars["收件箱"].waitForExistence(timeout: 3))

        app.tabBars.buttons["就诊"].tap()
        let encountersBar = app.navigationBars.matching(
            NSPredicate(format: "identifier CONTAINS '的就诊'")).firstMatch
        XCTAssertTrue(encountersBar.waitForExistence(timeout: 3))

        app.tabBars.buttons["指标"].tap()
        XCTAssertTrue(app.navigationBars["指标趋势"].waitForExistence(timeout: 3))

        app.tabBars.buttons["更多"].tap()
        XCTAssertTrue(app.navigationBars["全部功能"].waitForExistence(timeout: 3))
        app.buttons["设置与隐私"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))

        let exportButton = app.buttons["导出备份包(AirDrop / 文件 / 电脑)"]
        app.swipeUp()
        XCTAssertTrue(exportButton.waitForExistence(timeout: 3))
        exportButton.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
                      || app.collectionViews.firstMatch.waitForExistence(timeout: 3))
    }

    func testAddAndSwitchMemberAcrossTabsInDarkMode() {
        let app = launchApp(extraArgs: ["-DemoMode", "-uiStyleDark"])
        XCTAssertTrue(app.staticTexts["妈妈(演示) 的档案"].waitForExistence(timeout: 3))

        let switcher = app.buttons["切换家庭成员"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 3))
        switcher.tap()
        app.buttons["添加家庭成员"].tap()
        XCTAssertTrue(app.navigationBars["添加家庭成员"].waitForExistence(timeout: 3))

        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        nameField.tap()
        nameField.typeText("爸爸")
        app.buttons["保存成员"].tap()

        XCTAssertTrue(app.staticTexts["爸爸 的档案"].waitForExistence(timeout: 3))
        app.tabBars.buttons["收件箱"].tap()
        XCTAssertTrue(app.navigationBars["收件箱"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["3 归入就诊"].waitForExistence(timeout: 2)
                      || app.staticTexts["3 归入就诊"].exists)

        app.tabBars.buttons["就诊"].tap()
        XCTAssertTrue(app.navigationBars["爸爸 的就诊"].waitForExistence(timeout: 3))
    }

    func testConditionDetailTodoAndExpenseEditFlows() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        app.tabBars.buttons["更多"].tap()
        XCTAssertTrue(app.navigationBars["全部功能"].waitForExistence(timeout: 3))

        // 1. 疾病详情页可点进关联就诊
        app.buttons["疾病档案"].tap()
        XCTAssertTrue(app.navigationBars["疾病档案"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '2型糖尿病'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["2型糖尿病"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["关联就诊(1)"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构市协和第一医院'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["就诊摘要"].waitForExistence(timeout: 3)
                      || app.staticTexts["医保支付"].exists)
        app.navigationBars.buttons["2型糖尿病"].tap()
        app.navigationBars.buttons["疾病档案"].tap()
        app.navigationBars.buttons["全部功能"].tap()

        // 2. 待办点击可编辑
        app.buttons["待办事项"].tap()
        XCTAssertTrue(app.navigationBars["待办事项"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '3 个月后复查糖化血红蛋白'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑待办"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        app.navigationBars.buttons["全部功能"].tap()

        // 3. 费用汇总与编辑医保/报销
        app.buttons["费用与报销"].tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["合计汇总"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["医保支付"].exists)
        app.buttons["取消"].tap()
    }

    func testHomeQuickLinksNavigateDirectlyToTodosAndExpenses() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        XCTAssertTrue(app.staticTexts["妈妈(演示) 的档案"].waitForExistence(timeout: 3))

        let allTodosBtn = app.buttons["全部待办 →"]
        XCTAssertTrue(allTodosBtn.waitForExistence(timeout: 3))
        allTodosBtn.tap()
        XCTAssertTrue(app.navigationBars["待办事项"].waitForExistence(timeout: 3))

        app.tabBars.buttons["首页"].tap()
        let expenseCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '今年医疗费用'")).firstMatch
        XCTAssertTrue(expenseCard.waitForExistence(timeout: 3))
        expenseCard.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 3))
    }
}

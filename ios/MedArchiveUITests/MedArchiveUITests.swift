import XCTest

final class MedArchiveUITests: XCTestCase {
    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore"] + extraArgs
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
}

import XCTest

@MainActor
final class MedArchiveUITests: XCTestCase {
    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableScreenshotSense"] + extraArgs
        app.launch()
        return app
    }

    private func typeTextReliably(_ text: String, into field: XCUIElement) {
        field.tap()
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true {
            field.tap()
        }
        field.typeText(text)
    }

    func testFreshInstallShowsOnboardingSheetAndEmptyHero() {
        let app = launchApp()
        let welcome = app.navigationBars["欢迎使用就诊档案"]
        XCTAssertTrue(
            welcome.waitForExistence(timeout: 3),
            "全新安装、尚无家庭成员时，应自动弹出「欢迎使用就诊档案」引导页"
        )
        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        typeTextReliably("爷爷", into: nameField)
        app.buttons["创建并开始使用"].tap()

        // 新用户进入后应直接看到极简空态聚焦引导与单一主按钮，而非一堆 0 仪表盘
        XCTAssertTrue(app.buttons["拍第一张单据 / 传报告"].waitForExistence(timeout: 3))
        let manual = app.buttons["empty_manual_visit"]
        XCTAssertTrue(manual.exists)
        manual.tap()
        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
    }

    func testMinimalThreeSlotNavigationAndQuickCaptureSheet() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        // 1. 底部中间「+」弹出极简录入卡片
        let addBtn = app.buttons["tab_add"]
        XCTAssertTrue(addBtn.waitForExistence(timeout: 3))
        addBtn.tap()
        XCTAssertTrue(app.staticTexts["添加就诊或单据"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '拍照扫描单据'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["从相册选图"].exists)
        XCTAssertTrue(app.buttons["导入 PDF"].exists)
        XCTAssertTrue(app.buttons["add_manual_visit"].exists)
        // 等待半屏卡片完全展开后再下滑关闭
        let grabber = app.buttons["表单控制柄"]
        if grabber.waitForExistence(timeout: 2) {
            grabber.tap()
        } else {
            app.staticTexts["添加就诊或单据"].swipeDown()
        }
        XCTAssertTrue(addBtn.waitForExistence(timeout: 3))

        // 2. 顶部轻切「指标」查看趋势
        let indBtn = app.buttons["指标"]
        XCTAssertTrue(indBtn.waitForExistence(timeout: 3))
        indBtn.tap()
        XCTAssertTrue(app.buttons["手动记一项"].waitForExistence(timeout: 3))
        app.buttons["看病"].tap()

        // 3. 点「我的」进入分层设置并导出备份包
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        app.buttons["设置与备份"].tap()
        XCTAssertTrue(app.navigationBars["设置与备份"].waitForExistence(timeout: 3))
        app.buttons["备份与换机"].tap()
        XCTAssertTrue(app.navigationBars["备份与换机"].waitForExistence(timeout: 3))

        let exportButton = app.buttons["导出备份包（AirDrop / 文件 / 电脑）"]
        XCTAssertTrue(exportButton.waitForExistence(timeout: 3))
        exportButton.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
                      || app.collectionViews.firstMatch.waitForExistence(timeout: 3))
    }

    func testAddAndSwitchMemberAcrossTabs() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        let switcher = app.buttons["member_switcher"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        // 等待演示成员加载完成(顶栏出现成员胶囊)
        XCTAssertTrue(switcher.label.contains("切换家庭成员") || switcher.waitForExistence(timeout: 3))
        let recordsTabReady = app.buttons["看病"]
        XCTAssertTrue(recordsTabReady.waitForExistence(timeout: 5))

        switcher.tap()
        XCTAssertTrue(app.buttons["添加家庭成员"].waitForExistence(timeout: 3))
        app.buttons["添加家庭成员"].tap()
        XCTAssertTrue(app.navigationBars["添加家庭成员"].waitForExistence(timeout: 3))

        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        typeTextReliably("爸爸", into: nameField)
        // 先收起键盘避免遮挡底部按钮与后续断言
        app.navigationBars["添加家庭成员"].tap()
        app.buttons["保存成员"].tap()

        // 新成员尚无记录，应展示极简空态聚焦引导
        XCTAssertTrue(app.buttons["拍第一张单据 / 传报告"].waitForExistence(timeout: 5))

        // 切到「我的」确认成员同步生效且数据隔离
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.staticTexts["爸爸 的档案"].waitForExistence(timeout: 5))
    }

    func testConditionDetailTodoAndExpenseEditFlows() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        let condEntry = app.buttons["疾病档案"]
        XCTAssertTrue(condEntry.waitForExistence(timeout: 3))

        // 1. 疾病详情页可点进关联就诊
        condEntry.tap()
        XCTAssertTrue(app.navigationBars["疾病档案"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '2型糖尿病'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["2型糖尿病"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["关联就诊(1)"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构市协和第一医院'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["就诊摘要"].waitForExistence(timeout: 3)
                      || app.staticTexts["医保支付"].exists)
        app.navigationBars.buttons["2型糖尿病"].tap()
        app.navigationBars.buttons["疾病档案"].tap()
        app.navigationBars.buttons["我的"].tap()

        // 2. 待办点击可编辑
        app.buttons.matching(NSPredicate(format: "label CONTAINS '待办事项'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["待办事项"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '3 个月后复查糖化血红蛋白'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑待办"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        app.navigationBars.buttons["我的"].tap()

        // 3. 费用汇总与编辑医保/报销
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["合计汇总"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["医保支付"].exists)
        app.buttons["取消"].tap()
    }

    func testDynamicTodoBannerEncounterDetailAndSearchOnRecordsTab() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        // 1. 有待办时顶部出现轻量动态提醒条，点进待办后返回应直接回到病历页（不跨 Tab 掉进「我的」）
        let todoBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '复查糖化血红蛋白'")).firstMatch
        XCTAssertTrue(todoBanner.waitForExistence(timeout: 3))
        todoBanner.tap()
        XCTAssertTrue(app.navigationBars["待办事项"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["tab_add"].exists, "进入二级页时底部三格导航栏应自动隐藏")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 2. 点进就诊详情页，底栏应自动隐藏，返回后底栏恢复
        let encCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构市协和第一医院'")).firstMatch
        XCTAssertTrue(encCard.waitForExistence(timeout: 3))
        encCard.tap()
        XCTAssertTrue(app.staticTexts["就诊摘要"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["tab_add"].exists, "进入就诊详情页时底部三格导航栏应自动隐藏")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 3))

        // 3. 点右上角搜索直达统一搜索
        let searchBtn = app.buttons["搜索病历"]
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 3))
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["统一搜索"].waitForExistence(timeout: 3))
    }
}

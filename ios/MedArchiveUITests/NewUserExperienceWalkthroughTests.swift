import XCTest

/// 以第一次接触本 App 的普通用户视角完整走查：
/// 真实冷启动（无任何跳过参数）→ 欢迎引导 → 创建成员 → 空态 → 演示数据 → 核对归档 → 各功能页与设置页。
/// 每个关键页面保存全分辨率截图附件，供视觉、文案与易用性审查。
@MainActor
final class NewUserExperienceWalkthroughTests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testFreshInstallFirstRunJourney() async throws {
        let app = XCUIApplication()
        // 纯净内存库，模拟全新未使用过的首启状态（欢迎引导会立即覆盖启动层）
        app.launchArguments = ["-InMemoryStore"]
        app.launch()

        // 1. 欢迎引导第 1 页
        XCTAssertTrue(app.staticTexts["拍一张，自动整理病历"].waitForExistence(timeout: 5))
        shot(app, "02-欢迎引导-第1页")

        // 2. 欢迎引导第 2 页（三步流程）
        app.buttons["onboarding_next"].tap()
        XCTAssertTrue(app.staticTexts["三步，把单据变成健康档案"].waitForExistence(timeout: 5))
        shot(app, "03-欢迎引导-第2页")

        // 3. 创建第一位家庭成员
        app.buttons["onboarding_next"].tap()
        XCTAssertTrue(app.staticTexts["给谁建一份健康档案？"].waitForExistence(timeout: 5))
        shot(app, "04-创建家庭成员")

        // 4. 点预设「妈妈」一键创建，进入空态首页
        app.buttons["妈妈"].tap()
        app.buttons["创建并开始使用"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '拍第一张单据'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "05-新成员空态首页")

        // 6. 手动记一次看病表单
        app.buttons["没有单据？记一次看病"].tap()
        XCTAssertTrue(app.navigationBars["记一次看病"].waitForExistence(timeout: 5))
        shot(app, "06-手动新建就诊")
        app.buttons["取消"].tap()

        // 7. 底部「+」快捷录入面板
        app.buttons["tab_add"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '拍照扫描单据'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "07-底部加号录入面板")
        app.buttons["close_capture_sheet"].tap()

        // 8. 顶栏成员切换菜单
        app.buttons["member_switcher"].firstMatch.tap()
        XCTAssertTrue(app.buttons["添加家庭成员"].waitForExistence(timeout: 5))
        shot(app, "08-成员切换菜单")
        app.tap()
    }

    func testDemoModeAllScreensJourney() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode"]
        app.launch()

        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "10-演示首页-看病时间线")

        // 待整理 → 核对页
        app.buttons.matching(NSPredicate(format: "label CONTAINS '待整理'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["待整理单据"].waitForExistence(timeout: 5))
        shot(app, "11-待整理单据列表")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        shot(app, "12-单据核对页")

        // 展开一条指标编辑
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS '糖化血红蛋白'")).firstMatch.tap()
        try? await Task.sleep(for: .milliseconds(600))
        shot(app, "13-核对页-展开编辑指标")
        app.buttons["收起"].tap()

        // 展开正常指标折叠区
        let normalToggle = app.buttons["toggle_normal_observations"]
        if normalToggle.waitForExistence(timeout: 2) {
            normalToggle.tap()
            shot(app, "13b-核对页-展开正常指标")
        }

        // 核对页内嵌「保存到」归档行：一步确认并记为一次看病，不再二次弹窗
        XCTAssertTrue(app.buttons["inline_archive_target"].waitForExistence(timeout: 3))
        shot(app, "14-核对页-内嵌归档去向")
        app.buttons["confirm_review_button"].tap()
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 4))
        shot(app, "15-归档后的首页")

        // 就诊详情
        app.buttons.matching(NSPredicate(format: "label CONTAINS '内分泌科'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["虚构市协和第一医院 · 内分泌科"].waitForExistence(timeout: 5))
        shot(app, "16-就诊详情")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 指标总览 → 点进空腹血糖查看收紧 Y 轴后的趋势图
        app.buttons["指标"].tap()
        if app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '全部指标'")).firstMatch.waitForExistence(timeout: 3) {
            app.staticTexts["空腹血糖"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '趋势'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "17-指标趋势")

        // 全局搜索
        app.buttons["搜索病历"].tap()
        XCTAssertTrue(app.navigationBars["统一搜索"].waitForExistence(timeout: 5))
        shot(app, "18-全局搜索-初始")
        let searchField = app.searchFields.firstMatch
        searchField.tap()
        searchField.typeText("血糖")
        try? await Task.sleep(for: .milliseconds(500))
        shot(app, "19-全局搜索-血糖结果")
    }

    func testDemoMoreAndSettingsScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode"]
        app.launch()
        XCTAssertTrue(app.buttons["tab_more"].waitForExistence(timeout: 5))

        // 我的
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        shot(app, "20-我的")

        // 独立「在服药清单」已下架，聚焦单据收集与看病记录；处方用药仍在对应看病详情中展示
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '在服药清单'")).firstMatch.exists)

        // 体检对比（演示档案含两次年度体检，开箱即可看到前后变化）
        app.buttons["体检对比"].tap()
        XCTAssertTrue(app.navigationBars["体检对比"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已恢复正常'")).firstMatch.waitForExistence(timeout: 3))
        shot(app, "20b-体检对比")
        app.navigationBars.buttons["我的"].tap()

        // 疾病档案 + 疾病详情
        app.buttons["疾病档案"].tap()
        XCTAssertTrue(app.navigationBars["疾病档案"].waitForExistence(timeout: 5))
        shot(app, "21-疾病档案")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '2型糖尿病'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["2型糖尿病"].waitForExistence(timeout: 5))
        shot(app, "22-疾病详情")
        app.navigationBars.buttons["疾病档案"].tap()
        app.navigationBars.buttons["我的"].tap()

        // 费用与报销
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 5))
        shot(app, "23-费用与报销")
        app.navigationBars.buttons["我的"].tap()

        // 设置与各子页
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        shot(app, "24-设置")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '家庭成员管理'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["家庭成员"].waitForExistence(timeout: 5))
        shot(app, "25-家庭成员管理")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '妈妈(演示)'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑家庭成员"].waitForExistence(timeout: 5))
        shot(app, "26-编辑家庭成员")
        app.buttons["取消"].tap()
        app.navigationBars.buttons["设置"].tap()

        app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI 辅助识别'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["AI 辅助识别"].waitForExistence(timeout: 5))
        shot(app, "27-AI辅助识别设置")
        app.navigationBars.buttons["设置"].tap()

        app.buttons.matching(NSPredicate(format: "label CONTAINS '隐私'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["隐私锁"].waitForExistence(timeout: 5))
        shot(app, "28-隐私锁设置")
        app.navigationBars.buttons["设置"].tap()
        app.navigationBars.buttons["我的"].tap()

        // 常驻新手指引
        app.buttons["open_user_guide"].tap()
        XCTAssertTrue(app.navigationBars["新手指引与隐私说明"].waitForExistence(timeout: 5))
        shot(app, "29-新手指引与隐私说明")
    }

    func testDarkModeKeyScreens() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode"]
        app.launch()
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "30-深色-首页")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '待整理'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        shot(app, "31-深色-核对页")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS '糖化血红蛋白'")).firstMatch.tap()
        try? await Task.sleep(for: .milliseconds(600))
        shot(app, "32-深色-展开编辑指标")
        app.buttons["关闭"].tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["指标"].tap()
        if app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '全部指标'")).firstMatch.waitForExistence(timeout: 3) {
            app.staticTexts["空腹血糖"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '趋势'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "33-深色-指标趋势")

        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        shot(app, "34-深色-我的")
    }
}

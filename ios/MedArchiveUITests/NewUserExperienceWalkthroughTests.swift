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
        app.launchArguments = ["-InMemoryStore", "-UITestDisableAnimations"]
        app.launch()

        // 1. 首屏一步建档：直接询问「这份资料存给谁？」
        XCTAssertTrue(app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 5))
        shot(app, "02-首屏-这份资料存给谁")

        // 2. 可选查看使用指引（两页介绍后置，不阻塞首次保存）
        app.buttons["onboarding_show_intro"].tap()
        XCTAssertTrue(app.staticTexts["拍一张，自动整理病历"].waitForExistence(timeout: 5))
        app.buttons["onboarding_next"].tap()
        XCTAssertTrue(app.staticTexts["三步，把单据变成健康档案"].waitForExistence(timeout: 5))
        shot(app, "03-可选使用指引")
        app.buttons["onboarding_skip"].tap()

        // 3. 回到一步建档页
        XCTAssertTrue(app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 5))
        shot(app, "04-创建家庭成员")

        // 4. 点预设「妈妈」一键创建，进入空态首页
        app.buttons["妈妈"].tap()
        app.buttons["创建并开始使用"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '拍第一张单据'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "05-新成员空态首页")

        // 6. 手动新建就诊表单
        app.buttons["empty_manual_visit"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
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
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode", "-UITestDisableAnimations"]
        app.launch()

        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "10-演示首页-看病时间线")

        // 待整理 → 核对页
        app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 5))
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

        // 核对页内嵌「保存到」归档行：核对与归档解耦，点显式归档按钮才归入就诊
        XCTAssertTrue(app.buttons["inline_archive_target"].waitForExistence(timeout: 3))
        shot(app, "14-核对页-内嵌归档去向")
        XCTAssertTrue(app.buttons["confirm_review_button"].exists)
        app.buttons["explicit_archive_button"].tap()
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 4))
        shot(app, "15-归档后的首页")

        // 就诊详情（点开刚归档生成的 2026-12-01 就诊卡片，限定「1 份单据」避免误点「最近保存」原件行）
        let visitCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '2026-12-01' AND label CONTAINS '1 份单据' AND label CONTAINS '门诊'")).firstMatch
        XCTAssertTrue(visitCard.waitForExistence(timeout: 4))
        if !visitCard.isHittable { app.swipeUp() }
        visitCard.tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（1）"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 5))
        shot(app, "18-全局搜索-初始")
        let searchField = app.searchFields.firstMatch
        searchField.tap()
        searchField.typeText("血糖")
        try? await Task.sleep(for: .milliseconds(500))
        shot(app, "19-全局搜索-血糖结果")
    }

    func testDemoMoreAndSettingsScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode", "-UITestDisableAnimations"]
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
        // 显式强制 SwiftUI 深色外观，确保截图为真实深色渲染（仅依赖模拟器外观设置曾被验证为漏配）
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode", "-UITestDarkMode", "-UITestDisableAnimations"]
        app.launch()
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "30-深色-首页")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        shot(app, "31-深色-核对页")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS '糖化血红蛋白'")).firstMatch.tap()
        try? await Task.sleep(for: .milliseconds(600))
        shot(app, "32-深色-展开编辑指标")
        app.buttons["稍后整理"].tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["指标"].tap()
        if app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '全部指标'")).firstMatch.waitForExistence(timeout: 3) {
            app.staticTexts["空腹血糖"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '趋势'")).firstMatch.waitForExistence(timeout: 5))
        shot(app, "33-深色-指标趋势")

        // 深色下首页「看病」选中胶囊使用 onPrimary 对比色（不出现浅色白字发虚）
        app.buttons["tab_records"].tap()
        XCTAssertTrue(app.buttons["看病"].waitForExistence(timeout: 3))
        app.buttons["看病"].tap()
        shot(app, "30b-深色-首页复查")

        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        shot(app, "34-深色-我的")
    }

    func testRecentFilesCombinedSearchAndDirectOriginalViewer() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-DemoMode", "-UITestDisableAnimations"]
        app.launch()

        // 1. 首页聚焦：搜索胶囊 + 最近保存 + 全部文件入口，点最近保存直接打开原件阅读器而非核对表单
        let capsule = app.buttons["home_search_capsule"]
        XCTAssertTrue(capsule.waitForExistence(timeout: 5))
        let allFiles = app.buttons["home_all_files_link"]
        XCTAssertTrue(allFiles.exists)
        app.staticTexts["最近保存"].firstMatch.tap()
        let pendingRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '内分泌科复查单'")).firstMatch
        XCTAssertTrue(pendingRow.waitForExistence(timeout: 3))
        pendingRow.tap()

        let shareBtn = app.buttons["share_original_doc"]
        XCTAssertTrue(shareBtn.waitForExistence(timeout: 4), "最近保存点按应一步直达全屏原件并保留分享按钮")
        XCTAssertTrue(app.buttons["review_from_viewer"].exists, "阅读器工具栏应保留「核对」入口")
        XCTAssertFalse(app.buttons["confirm_review_button"].exists, "只想看原件时不应强迫进入核对表单")
        shot(app, "35-最近保存直达原件")
        app.buttons["close_document_viewer"].tap()
        XCTAssertTrue(allFiles.waitForExistence(timeout: 3))

        // 2. 全部文件浏览页
        allFiles.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '共 2 份'")).firstMatch.waitForExistence(timeout: 3))
        shot(app, "36-全部文件列表")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 3. 多条件组合搜索（医院 + 医疗关联词）→ 点结果直达原件 → 返回保留搜索词
        XCTAssertTrue(capsule.waitForExistence(timeout: 3))
        capsule.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["search_member_scope"].exists)
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("协和 血糖")
        try? await Task.sleep(for: .milliseconds(700))
        let hitRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '内分泌科检验报告'")).firstMatch
        XCTAssertTrue(hitRow.waitForExistence(timeout: 4), "「协和 血糖」组合词应命中含葡萄糖的协和化验单")
        shot(app, "37-组合搜索结果")
        hitRow.tap()
        XCTAssertTrue(shareBtn.waitForExistence(timeout: 4), "搜索结果点按应直接打开全屏原件")
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 3))
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4), "点关闭后原件阅读器应收起")
        XCTAssertTrue(hitRow.waitForExistence(timeout: 3), "从原件返回后应保留搜索条件与结果列表")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "协和 血糖")

        // 4. 医院同义词不得掩盖项目词不匹配：清空当前词后输入「协和 不存在XYZ」必须零命中
        let clearText = app.buttons["清除文本"]
        XCTAssertTrue(clearText.waitForExistence(timeout: 3))
        clearText.tap()
        let freshField = app.searchFields.firstMatch
        freshField.tap()
        if (freshField.value(forKey: "hasKeyboardFocus") as? Bool) != true {
            freshField.tap()
        }
        freshField.typeText("协和 不存在XYZ")
        let emptyHint = app.staticTexts["没有找到匹配的文件"]
        XCTAssertTrue(emptyHint.waitForExistence(timeout: 4), "医院命中不得让不存在的项目词通过")
        XCTAssertFalse(hitRow.exists, "不存在的项目词不应返回任何报告")
    }

    func testSharedFileNeverLandsInDemoArchiveAndImportsAfterRealMemberCreated() {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestSeedSharedInbox", "-UITestDisableAnimations"]
        app.launch()

        // 1. 首启带有微信分享文件时，第一位明确询问存给谁，并说明演示不会导入真实文件
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '收到 1 份分享文件'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["演示仅展示虚构样本，不会导入或改动您分享的文件"].exists)
        app.buttons["onboarding_try_demo"].tap()

        // 2. 演示档只含 2 份内置样本，绝不接收真实分享文件
        let allFiles = app.buttons["home_all_files_link"]
        XCTAssertTrue(allFiles.waitForExistence(timeout: 5))
        XCTAssertTrue(allFiles.label.contains("共 2 份") || allFiles.label.contains("全部文件（2）"), "演示档不应多出真实文件，实际：\(allFiles.label)")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '微信分享真实化验单'")).firstMatch.exists)

        // 3. 点「建我自己的档案」后取消：演示数据保持原样，不得提前清空
        let exitDemo = app.buttons["exit_demo_create_own"]
        XCTAssertTrue(exitDemo.waitForExistence(timeout: 3))
        exitDemo.tap()
        let cancelAdd = app.buttons["取消"]
        XCTAssertTrue(cancelAdd.waitForExistence(timeout: 3))
        cancelAdd.tap()
        XCTAssertTrue(allFiles.waitForExistence(timeout: 3))
        XCTAssertTrue(exitDemo.exists, "取消建档后仍停留在演示档案，样本未被清除")

        // 4. 正式创建「本人」：自动清理演示样本，并把暂存的真实分享文件存到本人名下
        exitDemo.tap()
        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("本人")
        app.buttons["保存成员"].tap()
        let savedDone = app.buttons["saved_confirm_done"]
        XCTAssertTrue(savedDone.waitForExistence(timeout: 6), "建档后应自动接收暂存分享文件并弹出保存确认")
        let sheetTexts = app.staticTexts.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(app.staticTexts["已保存到本人的档案"].exists, "确认页实际文案：\(sheetTexts)")
        XCTAssertTrue(app.buttons["saved_attach_encounter"].exists)
        XCTAssertFalse(app.buttons["saved_confirm_review"].exists, "纯成功页不再放大核对指标主按钮")
        savedDone.tap()
        let realFileRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '微信分享真实化验单'")).firstMatch
        XCTAssertTrue(realFileRow.waitForExistence(timeout: 4), "真实分享文件应出现在本人首页最近保存中；当前按钮：\(app.buttons.allElementsBoundByIndex.map(\.label))")
        XCTAssertFalse(exitDemo.exists, "正式建档后演示入口应已退出")
    }
}

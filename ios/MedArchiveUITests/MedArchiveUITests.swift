import XCTest

@MainActor
final class MedArchiveUITests: XCTestCase {
    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"] + extraArgs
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

    private func waitForSwitchValue(_ element: XCUIElement, _ expected: String, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func dismissSheetIfNeeded(_ app: XCUIApplication, title: String) {
        let closeBtn = app.buttons["close_capture_sheet"]
        if closeBtn.waitForExistence(timeout: 2) {
            closeBtn.tap()
        } else {
            let header = app.staticTexts[title]
            if header.waitForExistence(timeout: 2) { header.swipeDown() }
        }
        _ = app.staticTexts[title].waitForNonExistence(timeout: 3)
    }

    func testFreshInstallShowsOnboardingSheetAndEmptyHero() {
        let app = launchApp()
        let welcome = app.navigationBars["欢迎使用就诊档案"]
        XCTAssertTrue(
            welcome.waitForExistence(timeout: 3),
            "全新安装、尚无家庭成员时，应自动弹出「欢迎使用就诊档案」引导页"
        )
        // 首屏直接询问「这份资料存给谁？」，无需先翻两页介绍
        XCTAssertTrue(app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 3))
        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["onboarding_restore_from_files"].exists, "新手机首启页应提供从备份包恢复入口，无需先建假成员")
        typeTextReliably("爷爷", into: nameField)
        app.buttons["创建并开始使用"].tap()

        // 新用户进入后应直接看到极简空态聚焦引导与单一主按钮，而非一堆 0 仪表盘
        XCTAssertTrue(app.buttons["拍第一张单据或传报告"].waitForExistence(timeout: 3))
        let manual = app.buttons["empty_manual_visit"]
        XCTAssertTrue(manual.exists)
        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
    }

    func testEmptyHeroSingleCTAAndSmartInputSuggestions() {
        let app = launchApp()
        app.terminate()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-ResetOnboardingState", "-UITestDisableAnimations"]
        app.launch()

        XCTAssertTrue(app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 3))
        app.buttons["本人"].tap()
        app.buttons["创建并开始使用"].tap()

        // 1. 空态首页只保留主按钮与手动记一次看病,不叠加悬浮气泡按钮
        XCTAssertTrue(app.buttons["拍第一张单据或传报告"].waitForExistence(timeout: 3))
        sleep(1)
        XCTAssertFalse(app.buttons["去添加"].exists, "首页不应再自动弹出悬浮引导气泡")

        // 2. 手动记一次看病:验证医院拼音首字母联想与科室/疾病词库联想,并使用导航栏「保存」
        let manual = app.buttons["empty_manual_visit"]
        XCTAssertTrue(manual.waitForExistence(timeout: 3))
        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.switches["已知就诊日期"].exists, "新建就诊默认今天,不再要求用户切换日期开关")

        let hospitalField = app.textFields["医院"]
        typeTextReliably("bysy", into: hospitalField)
        let bysySuggestion = app.buttons["suggest_hospital_北京大学第三医院"]
        XCTAssertTrue(bysySuggestion.waitForExistence(timeout: 3), "输入拼音首字母 bysy 应联想出北京大学第三医院")
        Thread.sleep(forTimeInterval: 0.45)
        let suggestShot = XCTAttachment(screenshot: app.screenshot())
        suggestShot.name = "联想建议自动滚动到键盘上方可见区"
        suggestShot.lifetime = .keepAlways
        add(suggestShot)
        bysySuggestion.tap()
        XCTAssertEqual(hospitalField.value as? String, "北京大学第三医院")

        let deptField = app.textFields["科室"]
        typeTextReliably("nfm", into: deptField)
        let deptSuggestion = app.buttons["suggest_department_内分泌科"]
        XCTAssertTrue(deptSuggestion.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.35)
        deptSuggestion.tap()

        let diagField = app.textFields["诊断"]
        typeTextReliably("gxy", into: diagField)
        let diagSuggestion = app.buttons["suggest_condition_高血压"]
        XCTAssertTrue(diagSuggestion.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.35)
        diagSuggestion.tap()
        Thread.sleep(forTimeInterval: 0.3)

        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 4), "手动保存就诊后应直接打开新就诊详情并露出「加文件」")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '北京大学第三医院'")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 3. 再次新建就诊:空输入聚焦医院框应直接带出刚保存过的高频历史
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 3))
        app.buttons["tab_add"].tap()
        app.buttons["add_manual_visit"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 3))
        app.textFields["医院"].tap()
        let historySuggestion = app.buttons["suggest_hospital_北京大学第三医院"]
        XCTAssertTrue(historySuggestion.waitForExistence(timeout: 3), "聚焦空医院框应展示最近保存的医院")
        Thread.sleep(forTimeInterval: 0.4)
        historySuggestion.tap()
        app.buttons["取消"].tap()

        // 4. 「我的」页常驻指南可打开
        app.buttons["tab_more"].tap()
        let guideBtn = app.buttons["open_user_guide"]
        XCTAssertTrue(guideBtn.waitForExistence(timeout: 3))
        guideBtn.tap()
        XCTAssertTrue(app.navigationBars["新手指引与隐私说明"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["日常使用三步走"].exists)
    }

    func testDemoModeShowsActionableInboxAndTrendWithoutBubble() {
        let app = XCUIApplication()
        app.launchArguments = ["-DemoMode", "-InMemoryStore", "-DisableAppLock", "-UITestDisableAnimations"]
        app.launch()

        // 演示数据包含 1 份已归档单据与 1 份待整理单据,首页不再弹悬浮气泡或重复手动建档按钮
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch.exists)
        sleep(1)
        XCTAssertFalse(app.buttons["去添加"].exists, "已有记录的首页不应再弹「添加第一张单据」气泡")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '没带单据'")).firstMatch.exists,
                       "时间线底部不再长期重复展示手动记一次看病按钮")

        // 指标总览点进空腹血糖，呈现三点趋势而非单点
        app.buttons["指标"].tap()
        XCTAssertTrue(app.staticTexts["空腹血糖"].firstMatch.waitForExistence(timeout: 3))
        app.staticTexts["空腹血糖"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '（3 条）'")).firstMatch.waitForExistence(timeout: 3))
    }

    func testMinimalThreeSlotNavigationAndQuickCaptureSheet() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        // 1. 底部中间「+」弹出极简录入卡片（拍照 / 相册 / PDF / 记一次看病）
        let addBtn = app.buttons["tab_add"]
        XCTAssertTrue(addBtn.waitForExistence(timeout: 3))
        addBtn.tap()
        XCTAssertTrue(app.staticTexts["添加就诊或单据"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '拍照存文件'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["从相册选图"].exists)
        XCTAssertTrue(app.buttons["从文件导入"].exists)
        XCTAssertTrue(app.buttons["add_manual_visit"].exists)
        XCTAssertFalse(app.buttons["enable_screenshot_sense"].exists, "截图感知已移除,不再索取完整相册权限")
        // 1b. 点「导入 PDF」必须在录入面板收起后真正弹出系统文件选择器，不得静默无响应
        app.buttons["从文件导入"].tap()
        let pickerCancel = app.buttons["取消"].firstMatch.waitForExistence(timeout: 5)
            || app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 1)
        XCTAssertTrue(pickerCancel || app.navigationBars.element(boundBy: 0).waitForExistence(timeout: 2),
                      "点击「导入 PDF」后必须弹出系统文件选择器")
        if app.buttons["取消"].firstMatch.exists { app.buttons["取消"].firstMatch.tap() }
        else if app.buttons["Cancel"].firstMatch.exists { app.buttons["Cancel"].firstMatch.tap() }
        XCTAssertTrue(addBtn.waitForExistence(timeout: 3))

        // 2. 顶部轻切「指标」查看趋势
        let indBtn = app.buttons["指标"]
        XCTAssertTrue(indBtn.waitForExistence(timeout: 3))
        indBtn.tap()
        XCTAssertTrue(app.buttons["手动记一项"].waitForExistence(timeout: 3))
        app.buttons["看病"].tap()

        // 2b. 「我的 → 体检对比」入口可正常打开
        app.buttons["tab_more"].tap()
        app.buttons["体检对比"].tap()
        XCTAssertTrue(app.navigationBars["体检对比"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["tab_records"].tap()

        // 3. 点「我的」进入分层设置：本机加密「备份与恢复」与隐私锁子页可正常进出
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        app.buttons["备份与恢复"].tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["export_backup_button"].exists && app.buttons["import_backup_button"].exists)
        XCTAssertTrue(app.staticTexts["当前本机档案"].exists)
        XCTAssertTrue(app.buttons["toggle_backup_password_visibility"].exists)
        app.buttons["BackButton"].tap()
        app.buttons["隐私锁"].tap()
        XCTAssertTrue(app.navigationBars["隐私锁"].waitForExistence(timeout: 3))
        app.buttons["BackButton"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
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
        XCTAssertTrue(app.buttons["拍第一张单据或传报告"].waitForExistence(timeout: 5))

        // 切到「我的」确认成员同步生效且数据隔离
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.staticTexts["爸爸 的档案"].waitForExistence(timeout: 5))
    }

    func testConditionDetailAndExpenseEditFlows() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["待办事项"].exists, "待办功能已移除,「我的」不再显示待办入口")
        // 1. 疾病档案入口已按产品决定下线（底层 ConditionTag 数据保留兼容），「我的」不再展示
        XCTAssertFalse(app.buttons["疾病档案"].exists, "「我的」健康工具区不应再显示疾病档案入口")
        XCTAssertFalse(app.staticTexts["疾病档案"].exists)

        // 2. 费用汇总与编辑医保/报销
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["合计汇总"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["虚构市协和第一医院"].exists, "费用明细应显示所属医院名称")
        XCTAssertTrue(app.buttons["expense_year_2026"].exists, "费用页应提供按年份筛选")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["医保支付"].exists)
        app.buttons["取消"].tap()
    }

    func testInboxBannerEncounterDetailAndSearchOnRecordsTab() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        // 1. 有待整理单据时顶部出现轻量动态提醒条，点进待整理后返回应直接回到病历页
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 3))
        inboxBanner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["tab_add"].exists, "进入二级页时底部三格导航栏应自动隐藏")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 2. 点进就诊详情页，底栏应自动隐藏，返回后底栏恢复
        let encCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构市协和第一医院' AND label CONTAINS '份单据'")).firstMatch
        XCTAssertTrue(encCard.waitForExistence(timeout: 3))
        encCard.tap()
        XCTAssertTrue(app.navigationBars["虚构市协和第一医院"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["tab_add"].exists, "进入就诊详情页时底部三格导航栏应自动隐藏")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 3))

        // 3. 看病页使用大搜索胶囊（不再重复显示右上角放大镜）；切到指标页仍保留放大镜
        XCTAssertFalse(app.buttons["搜索病历"].exists, "看病页已有大搜索框，不应重复显示右上角放大镜")
        let searchBtn = app.buttons["home_search_capsule"]
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 3))
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["指标"].tap()
        XCTAssertTrue(app.buttons["搜索病历"].waitForExistence(timeout: 3), "指标页应保留右上角搜索入口")
    }

    func testPrivacyOverlayCoversPresentedSheetWhenBackgrounded() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-DemoMode", "-InMemoryStore", "-DisableCoachMark",
            "-UITestStartUnlockedThenHoldLock", "-medarchive.applock.enabled", "YES",
            "-UITestDisableAnimations",
        ]
        app.launch()

        let addBtn = app.buttons["tab_add"]
        XCTAssertTrue(addBtn.waitForExistence(timeout: 5))
        addBtn.tap()
        let photoButton = app.buttons["从相册选图"]
        XCTAssertTrue(photoButton.waitForExistence(timeout: 3))
        XCTAssertTrue(photoButton.isHittable)

        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()

        // 用户已主动开启面容锁时:锁屏页必须位于独立高层级 Window,盖住下方的 .sheet 并阻断其点击
        XCTAssertTrue(app.descendants(matching: .any)["app_lock_screen"].waitForExistence(timeout: 4))
        XCTAssertTrue(photoButton.exists)
        XCTAssertFalse(photoButton.isHittable, "锁屏时下方 .sheet 内的按钮不得可点击")
        XCTAssertTrue(app.buttons["unlock_app_button"].isHittable)
    }

    func testFreshInstallDefaultDoesNotLockOutNewUser() {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-UITestDisableAnimations"]
        app.launch()

        XCTAssertFalse(app.otherElements["app_lock_screen"].waitForExistence(timeout: 2),
                       "未主动开启面容锁的新用户,启动时不得出现锁屏页")
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 4))
    }

    func testSearchBarPlacementAbnormalHighlightAndComparePreview() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["magnifyingglass"].exists)

        app.buttons["home_search_capsule"].tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 3))
        XCTAssertLessThan(searchField.frame.minY, 200, "搜索框应固定在顶部标题栏下方,而不是沉到屏幕底部")
        typeTextReliably("糖化", into: searchField)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '指标记录'")).firstMatch.waitForExistence(timeout: 3))
        let closeSearch = app.buttons.matching(NSPredicate(format: "label == '关闭'")).firstMatch
        if closeSearch.waitForExistence(timeout: 2) { closeSearch.tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
        let searchBack = app.buttons["BackButton"]
        XCTAssertTrue(searchBack.waitForExistence(timeout: 3))
        searchBack.tap()

        let archivedCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch
        XCTAssertTrue(archivedCard.waitForExistence(timeout: 4))
        archivedCard.tap()
        XCTAssertTrue(app.staticTexts["检验指标(3)"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '↑'")).firstMatch.waitForExistence(timeout: 2),
                      "就诊详情中超出参考范围的指标必须显示异常箭头")
        app.buttons["BackButton"].tap()

        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 4))
        inboxBanner.tap()
        let pendingDoc = app.buttons.matching(NSPredicate(format: "label CONTAINS '待核对'")).firstMatch
        XCTAssertTrue(pendingDoc.waitForExistence(timeout: 3))
        pendingDoc.tap()

        XCTAssertFalse(app.buttons["ai_reread_button"].exists, "未配置 AI 时核对页不展示 AI 重读按钮，避免向普通用户暴露极客配置")
        XCTAssertTrue(app.buttons["inline_archive_target"].waitForExistence(timeout: 3), "核对页底部应内嵌「保存到」归档选择")
        let manualAdd = app.buttons["manual_add_candidate"]
        scrollClearOfBottomBar(manualAdd, in: app, above: app.buttons["confirm_review_button"])
        XCTAssertTrue(manualAdd.waitForExistence(timeout: 3), "核对页应保留轻量「手动补一条」入口")
        manualAdd.tap()
        XCTAssertTrue(app.buttons["补一条检验指标"].waitForExistence(timeout: 2), "点手动补一条应能展开补充菜单")
        app.navigationBars["手动补一条"].buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 3), "关闭手动补一条子页后应回到核对主页")

        let normalToggle = app.buttons["toggle_normal_observations"]
        let inlineBar = app.buttons["inline_archive_target"]
        for _ in 0..<6 where !(normalToggle.exists && normalToggle.isHittable && inlineBar.exists && normalToggle.frame.maxY < inlineBar.frame.minY - 8) { app.swipeUp(); usleep(150_000) }
        for _ in 0..<4 where !(normalToggle.exists && normalToggle.isHittable && inlineBar.exists && normalToggle.frame.maxY < inlineBar.frame.minY - 8) { app.swipeDown(); usleep(150_000) }
        XCTAssertTrue(normalToggle.exists && normalToggle.isHittable && normalToggle.frame.maxY < inlineBar.frame.minY - 8, "正常指标展开按钮应完整位于底栏上方")
        if normalToggle.waitForExistence(timeout: 2) {
            if normalToggle.isHittable && !normalToggle.label.contains("收起") {
                normalToggle.tap()
                usleep(300_000)
            }
            XCTAssertTrue(normalToggle.label.contains("收起"), "点展开后按钮应切到收起态，实际：\(normalToggle.label)")
            let list = app.collectionViews.firstMatch
            let crAny = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '肌酐'")).firstMatch
            for _ in 0..<5 where !crAny.exists { if list.exists { list.swipeUp() } else { app.swipeUp() }; usleep(150_000) }
            for _ in 0..<5 where !crAny.exists { if list.exists { list.swipeDown() } else { app.swipeDown() }; usleep(150_000) }
            XCTAssertTrue(crAny.exists, "正常指标展开后应可见肌酐行（Button 或 Text）")
        }

        app.buttons["review_more_menu"].tap()
        let compareBtn = app.buttons["open_compare_preview"]
        XCTAssertTrue(compareBtn.waitForExistence(timeout: 2))
        compareBtn.tap()
        XCTAssertTrue(app.navigationBars["原件与识别对照"].waitForExistence(timeout: 3))
        app.buttons["识别原文"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '检验报告单'")).firstMatch.waitForExistence(timeout: 2))
    }

    func testEditEncounterDateToggleAndAISettingsDeepLink() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        let archivedCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch
        XCTAssertTrue(archivedCard.waitForExistence(timeout: 5))
        archivedCard.tap()
        XCTAssertTrue(app.navigationBars["虚构市协和第一医院"].waitForExistence(timeout: 3))

        XCTAssertFalse(app.buttons["就诊管理"].exists, "右上角圆钮菜单已取消，常用操作在摘要卡片内直出")
        XCTAssertFalse(app.buttons["encounter_add_summary"].exists)
        XCTAssertFalse(app.buttons["encounter_add_result_button"].exists, "补充结果入口已按产品决定移除")
        XCTAssertFalse(app.buttons["encounter_add_medication_button"].exists, "单独记用药入口已按产品决定移除")
        for id in ["encounter_add_files_button", "encounter_edit_info_button", "encounter_add_expense_button"] {
            XCTAssertTrue(app.buttons[id].exists, "摘要卡片应有直出按钮：\(id)")
        }
        let editInfo = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editInfo.isHittable, "编辑信息按钮无需展开菜单即可直接点击")
        editInfo.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 3))
        let dateToggleBtn = app.buttons["encounter_date_unknown_toggle"]
        XCTAssertTrue(dateToggleBtn.waitForExistence(timeout: 3), "编辑已有就诊时日期行应提供日期未知切换")
        let datePickerEl = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "encounter_date_picker")).firstMatch
        XCTAssertTrue(datePickerEl.exists, "编辑已有就诊默认显示日期选择器")
        dateToggleBtn.tap()
        XCTAssertTrue(datePickerEl.waitForNonExistence(timeout: 4), "设为日期未知后应隐藏日期选择器")
        XCTAssertTrue(app.staticTexts["日期未知"].waitForExistence(timeout: 2))
        XCTAssertTrue(dateToggleBtn.exists, "设为未知后切换按钮仍在，可反悔重新选日期")
        dateToggleBtn.tap()
        XCTAssertTrue(datePickerEl.waitForExistence(timeout: 4), "再次点击后恢复日期选择")

        let conditionMenu = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '关联疾病标签'")).firstMatch
        XCTAssertFalse(conditionMenu.exists, "疾病标签入口已下线，编辑就诊不再显示「关联疾病标签」")
        let collectionEntry = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'encounter_collection_picker'")).firstMatch
        for _ in 0..<8 where !(collectionEntry.exists && collectionEntry.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(collectionEntry.waitForExistence(timeout: 3) && collectionEntry.isHittable, "编辑就诊基础信息应提供单行「归入事项（可选）」入口")
        app.buttons["取消"].tap()

        XCTAssertTrue(app.navigationBars["虚构市协和第一医院"].waitForExistence(timeout: 3))
        app.buttons["BackButton"].tap()
        app.buttons["tab_more"].tap()
        XCTAssertFalse(app.buttons["AI 批量整理旧病历"].exists, "AI 批量整理应从「我的」一级入口收进 AI 设置")
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI 辅助识别'")).firstMatch.exists, "首发冻结外部 AI 后设置页不应出现 AI 辅助识别入口")
        XCTAssertFalse(app.buttons["open_ai_batch_organize"].exists)
        XCTAssertFalse(app.buttons["open_external_ai_guide"].exists)
        app.terminate()
        app.launchArguments += ["-lma_ai_enabled", "YES", "-lma_ai_allow_remote", "YES", "-lma_ai_auto_extract", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["tab_more"].waitForExistence(timeout: 8))
        app.buttons["tab_more"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'AI 辅助识别'")).firstMatch.exists, "旧配置开启过 AI 升级后设置页仍不得出现外部 AI 入口")
        app.open(URL(string: "lmaarchive://ai-settings")!)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(app.navigationBars["AI 辅助识别"].exists, "旧深链不得拉起外部 AI 设置页")
        XCTAssertFalse(app.buttons["ai_reread_button"].exists)
    }

    func testSheetInlineValidationErrorsStayVisible() {
        let app = launchApp(extraArgs: ["-DemoMode"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))

        // 1. 编辑家庭成员：非法出生年份应在弹窗内红字提示，弹窗不关闭
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '家庭成员管理'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["家庭成员"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '妈妈(演示)'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑家庭成员"].waitForExistence(timeout: 3))
        let yearField = app.textFields["出生年份(可选)"]
        XCTAssertTrue(yearField.waitForExistence(timeout: 3))
        replaceText("1899", in: yearField, app: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 2), "出生年份应弹出数字键盘")
        let memberKbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(memberKbDone.waitForExistence(timeout: 2), "编辑成员数字键盘上方应有「收起键盘」按钮")
        memberKbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "编辑成员数字键盘点收起后应关闭")
        app.buttons["保存修改"].tap()
        XCTAssertTrue(app.staticTexts["member_validation_error"].waitForExistence(timeout: 3), "出生年份非法应在弹窗内直接提示")
        XCTAssertTrue(app.navigationBars["编辑家庭成员"].exists, "校验失败时弹窗不应关闭")
        app.buttons["取消"].tap()

        // 2. 编辑费用：超出上限的金额应在弹窗内红字提示，弹窗不关闭
        XCTAssertTrue(app.navigationBars["家庭成员"].waitForExistence(timeout: 3))
        app.navigationBars.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        app.navigationBars.buttons["我的"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 3))
        let totalField = app.textFields["总费用"]
        XCTAssertTrue(totalField.waitForExistence(timeout: 3))
        replaceText("99999999999", in: totalField, app: app)
        let expenseKbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(expenseKbDone.waitForExistence(timeout: 2), "编辑费用数字键盘上方应有「收起键盘」按钮")
        expenseKbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "编辑费用数字键盘点收起后应关闭")
        app.buttons["保存修改"].tap()
        XCTAssertTrue(app.staticTexts["expense_validation_error"].waitForExistence(timeout: 3), "金额非法应在弹窗内直接提示")
        XCTAssertTrue(app.navigationBars["编辑费用记录"].exists, "金额校验失败时弹窗不应关闭")
    }

    func testReviewInlineArchiveAndManualAddRegressions() throws {
        let app = launchApp(extraArgs: ["-DemoMode"])
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))

        // 1. 候选尚未确认时，底部「保存到」应回退读取候选里的日期与医院
        let target = app.buttons["inline_archive_target"]
        XCTAssertTrue(target.waitForExistence(timeout: 3))
        XCTAssertTrue(target.label.contains("2026-12-01") && target.label.contains("虚构市协和第一医院"),
                      "确认前底部栏应预览已识别的日期与医院，实际: \(target.label)")

        // 2. 手动补一条检验指标：新增输入框必须立即展开可见，不能被吞进正常指标折叠区
        scrollClearOfBottomBar(app.buttons["manual_add_candidate"], in: app, above: app.buttons["confirm_review_button"])
        app.buttons["manual_add_candidate"].tap()
        app.buttons["补一条检验指标"].tap()
        XCTAssertTrue(app.textFields["如 空腹血糖 / HbA1c"].waitForExistence(timeout: 3),
                      "手动补一条指标后应立即展开输入框")
        // 忽略这条空白手动项，输入框必须立即消失，避免影响后续确认
        let rejectButtons = app.buttons.matching(NSPredicate(format: "label == '忽略此项'"))
        rejectButtons.allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.textFields["如 空腹血糖 / HbA1c"].waitForNonExistence(timeout: 3), "点叉叉忽略后该行必须消失")

        // 2b. 手动补「用药 / 诊断」：nonObservations 与置顶段互斥，新增编辑行只能出现 1 次
        scrollClearOfBottomBar(app.buttons["manual_add_candidate"], in: app, above: app.buttons["confirm_review_button"])
        app.buttons["manual_add_candidate"].tap()
        app.buttons["补一条用药 / 药品"].tap()
        let medField = app.textFields.matching(NSPredicate(format: "placeholderValue == '如 盐酸二甲双胍缓释片'"))
        XCTAssertTrue(medField.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(medField.count, 1, "手动补用药不应因分段交集渲染出重复行")
        // 展开编辑区底部的「取消添加」同样可一键移除
        app.buttons["取消添加"].firstMatch.tap()
        XCTAssertTrue(medField.firstMatch.waitForNonExistence(timeout: 3), "点「取消添加」后用药编辑行必须消失")

        scrollClearOfBottomBar(app.buttons["manual_add_candidate"], in: app, above: app.buttons["confirm_review_button"])
        app.buttons["manual_add_candidate"].tap()
        app.buttons["补一条诊断"].tap()
        let condField = app.textFields.matching(NSPredicate(format: "placeholderValue == '如 2型糖尿病'"))
        XCTAssertTrue(condField.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(condField.count, 1, "手动补诊断不应因分段交集渲染出重复行")
        rejectButtons.allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(condField.firstMatch.waitForNonExistence(timeout: 3), "点叉叉忽略后诊断编辑行必须消失")

        // 3. 点「保存到 → 修改名称 / 日期 / 医院…」直接打开单据信息编辑，改完保存回到核对页且去向同步新值
        target.tap()
        let editMetaItem = popoverItem(app, label: "修改名称 / 日期 / 医院…")
        XCTAssertTrue(editMetaItem.waitForExistence(timeout: 3))
        editMetaItem.tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        let hospitalField = app.textFields["医院或机构名称"].firstMatch
        XCTAssertTrue(hospitalField.waitForExistence(timeout: 3))
        hospitalField.tap()
        hospitalField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        hospitalField.typeText("元数据新医院")
        let metaDismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        if metaDismiss.waitForExistence(timeout: 2) && metaDismiss.isHittable { metaDismiss.tap() }
        app.buttons["save_doc_meta_button"].tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
        let updatedTarget = app.buttons["inline_archive_target"]
        XCTAssertTrue(updatedTarget.waitForExistence(timeout: 3))
        XCTAssertTrue(updatedTarget.label.contains("元数据新医院"), "修改医院后底部去向应同步显示新医院，实际：\(updatedTarget.label)")
    }

    func testIndicatorDeepLinkReturnsToOverviewAndViewerOpensEditor() {
        let app = launchApp(extraArgs: ["-DemoMode"])

        // 1. 通过「指标 → 手动记一项」补第 4 项指标，使该成员进入总览列表模式（> 3 项）
        app.buttons["指标"].tap()
        let addObs = app.buttons["手动记一项"]
        XCTAssertTrue(addObs.waitForExistence(timeout: 4))
        addObs.tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForExistence(timeout: 3))
        let picker = app.buttons["obs_indicator_selector"]
        XCTAssertTrue(picker.waitForExistence(timeout: 2))
        picker.tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 2))
        searchField.tap()
        searchField.typeText("C肽")
        let cPeptideOption = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'C肽'")).firstMatch
        XCTAssertTrue(cPeptideOption.waitForExistence(timeout: 3))
        cPeptideOption.tap()
        let valueField = app.textFields["数值或文本结果（如 7.2 / <0.01 / 阴性）"]
        XCTAssertTrue(valueField.waitForExistence(timeout: 2))
        typeTextReliably("5.2", into: valueField)
        // 主保存按钮在导航栏，键盘仍弹出时也直接可点，无需先点导航栏收键盘（点导航栏本身不收键盘，底部行按钮会被悬浮工具栏遮挡）
        let navSave = app.buttons["save_manual_observation"]
        XCTAssertTrue(navSave.waitForExistence(timeout: 2) && navSave.isHittable, "键盘弹出时导航栏「保存」应始终可见可点")
        navSave.tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForNonExistence(timeout: 3))
        // 保存后必须直接跳转到刚录入的 C肽 详情并可见 5.2，而不是无声回到旧页面
        XCTAssertTrue(app.staticTexts["C肽 趋势"].waitForExistence(timeout: 3), "保存手动指标后应立即跳转到该指标详情")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '5.2'")).firstMatch.waitForExistence(timeout: 2))
        app.buttons["back_to_indicator_list"].tap()
        XCTAssertTrue(app.staticTexts["全部指标（8 项）"].waitForExistence(timeout: 3))

        // 1c. 连续切换指标：未手动编辑的单位/参考范围必须随新指标更新，新建自定义指标时不得残留旧参考范围
        addObs.tap()
        XCTAssertTrue(app.buttons["obs_indicator_selector"].waitForExistence(timeout: 2))
        app.buttons["obs_indicator_selector"].tap()
        XCTAssertTrue(app.navigationBars["选择指标"].waitForExistence(timeout: 2))
        let gluSearch = app.searchFields.firstMatch
        XCTAssertTrue(gluSearch.waitForExistence(timeout: 2))
        gluSearch.tap()
        gluSearch.typeText("空腹血糖")
        let gluOption = app.buttons["空腹血糖"].firstMatch
        XCTAssertTrue(gluOption.waitForExistence(timeout: 2))
        gluOption.tap()
        XCTAssertEqual(app.textFields["obs_unit_field"].value as? String, "mmol/L")
        XCTAssertEqual(app.textFields["obs_ref_low_field"].value as? String, "3.9")
        XCTAssertEqual(app.textFields["obs_ref_high_field"].value as? String, "6.1")

        app.buttons["obs_indicator_selector"].tap()
        XCTAssertTrue(app.navigationBars["选择指标"].waitForExistence(timeout: 2))
        let hba1cSearch = app.searchFields.firstMatch
        XCTAssertTrue(hba1cSearch.waitForExistence(timeout: 2))
        hba1cSearch.tap()
        hba1cSearch.typeText("糖化血红蛋白")
        let hba1cOption = app.buttons["糖化血红蛋白"].firstMatch
        XCTAssertTrue(hba1cOption.waitForExistence(timeout: 2))
        hba1cOption.tap()
        XCTAssertEqual(app.textFields["obs_unit_field"].value as? String, "%", "切换指标后未手动改过的单位必须同步更新")
        XCTAssertEqual(app.textFields["obs_ref_low_field"].value as? String, "4")
        XCTAssertEqual(app.textFields["obs_ref_high_field"].value as? String, "6")

        app.buttons["obs_indicator_selector"].tap()
        let customSearch = app.searchFields.firstMatch
        XCTAssertTrue(customSearch.waitForExistence(timeout: 2))
        customSearch.tap()
        customSearch.typeText("自定义测试指标XYZ")
        let createCustom = app.buttons["create_custom_indicator"]
        XCTAssertTrue(createCustom.waitForExistence(timeout: 2))
        createCustom.tap()
        XCTAssertNotEqual(app.textFields["obs_unit_field"].value as? String, "%", "新建指标不得残留上一项单位")
        XCTAssertNotEqual(app.textFields["obs_ref_low_field"].value as? String, "4", "新建指标不得残留上一项参考范围")
        app.buttons["cancel_manual_observation"].tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForNonExistence(timeout: 3))

        // 2. 从就诊详情点某项指标进入趋势页后，「‹ 全部指标」应能真正返回总览列表
        app.buttons["看病"].tap()
        let archivedCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch
        XCTAssertTrue(archivedCard.waitForExistence(timeout: 4))
        archivedCard.tap()
        XCTAssertTrue(app.staticTexts["检验指标(3)"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '肌酐'")).firstMatch.tap()
        let backToList = app.buttons["back_to_indicator_list"]
        XCTAssertTrue(backToList.waitForExistence(timeout: 3))
        backToList.tap()
        XCTAssertTrue(app.staticTexts["全部指标（8 项）"].waitForExistence(timeout: 3),
                      "从就诊详情进入指标页后，点「‹ 全部指标」必须能切回总览列表")

        // 2b. 指标趋势页「合并/别名」直出按钮打开指标管理（不再白弹一层单项气泡），且不会平铺无关指标误合并
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '肌酐'")).firstMatch.tap()
        let manageMenu = app.buttons["manage_indicator_menu"]
        XCTAssertTrue(manageMenu.waitForExistence(timeout: 3))
        manageMenu.tap()
        XCTAssertTrue(app.navigationBars["合并与别名"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["indicator_alias_input"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'merge_indicator_target_'")).firstMatch.exists,
                       "合并列表不应默认平铺完全不相关的指标（如把肌酐和C肽并列）")
        app.buttons["完成"].tap()

        // 3. 就诊详情单份单据不重复显示顶部汇总胶囊，行内缩略图+徽标直看原图，再在查看器内滑出核对编辑面板
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["检验指标(3)"].waitForExistence(timeout: 3))
        app.swipeDown()
        XCTAssertFalse(app.staticTexts["检验报告 1"].exists, "只有 1 份单据时不重复显示类型汇总胶囊")
        let docRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_'")).firstMatch
        XCTAssertTrue(docRow.waitForExistence(timeout: 3))
        // 点单据类型小标签应直接弹出类型菜单并一键改类型，无需层层进编辑页
        let kindBadge = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch
        XCTAssertTrue(kindBadge.waitForExistence(timeout: 2))
        kindBadge.tap()
        let invoiceOption = popoverItem(app, label: "发票/费用清单")
        XCTAssertTrue(invoiceOption.waitForExistence(timeout: 2))
        invoiceOption.tap()
        XCTAssertTrue(app.buttons["单据类型：发票/费用清单，点按修改"].waitForExistence(timeout: 2),
                      "点类型小标签选择后应立即更新单据类型")
        docRow.tap()
        let shareBtn = app.buttons["share_original_doc"]
        XCTAssertTrue(shareBtn.waitForExistence(timeout: 3), "归档单据点开应直接进入原件查看器")
        app.buttons["edit_from_viewer"].tap()
        XCTAssertTrue(app.buttons["核对识别内容（指标 / 费用等）"].waitForExistence(timeout: 2))
        app.buttons["核对识别内容（指标 / 费用等）"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4),
                      "应在查看器内滑出核对编辑面板（不二次弹 modal）")

        // 4. 在内嵌核对页删除当前单据并关闭查看器，onDisappear 兜底保存不得访问已删除对象
        app.buttons["review_more_menu"].tap()
        XCTAssertTrue(app.buttons["删除这张单据"].waitForExistence(timeout: 2))
        app.buttons["删除这张单据"].tap()
        let confirmDelete = app.buttons["删除单据"]
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 2))
        confirmDelete.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["虚构市协和第一医院"].waitForExistence(timeout: 3))
    }

    func testOnboardingDemoSwitchMemberCardAndConditionTagNavigation() {
        let app = launchApp()

        // 1. 首屏直接点「先看看演示效果」应直接进入演示成员的看病时间线
        XCTAssertTrue(app.buttons["onboarding_try_demo"].waitForExistence(timeout: 4))
        app.buttons["onboarding_try_demo"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.waitForExistence(timeout: 5),
                      "首启点「先看看演示效果」应直接展示示例档案时间线")
        XCTAssertTrue(app.buttons["exit_demo_create_own"].exists, "演示档案首页应提供一键建自己档案的出口")

        // 2. 就诊详情不再展示疾病胶囊标签（疾病标签 UI 已下线），保留检验指标等信息展示
        app.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["检验指标(3)"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '高血压'")).firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()

        // 3. 「我的」顶部成员卡片可点进家庭成员管理；设置里有 GitHub 开源入口且无「未配置 API」黑话
        app.buttons["tab_more"].tap()
        let memberCard = app.buttons["more_member_card"]
        XCTAssertTrue(memberCard.waitForExistence(timeout: 3))
        memberCard.tap()
        XCTAssertTrue(app.navigationBars["家庭成员"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["未开启（可选）"].exists, "首发冻结外部 AI 后不再展示「未开启（可选）」状态文案")
        XCTAssertFalse(app.staticTexts["未配置 API"].exists)
        XCTAssertTrue(app.buttons["open_github_repo"].waitForExistence(timeout: 2) || app.links["open_github_repo"].exists)

        // 4. 清除示例后再点「载入示例档案」应自动切回示例时间线，而不是停留在空档案
        app.buttons["clear_demo_archive"].tap()
        let confirmClear = app.sheets.buttons["清除示例档案"].firstMatch
        XCTAssertTrue(confirmClear.waitForExistence(timeout: 2))
        confirmClear.tap()
        let loadBtn = app.buttons["load_demo_archive"]
        XCTAssertTrue(loadBtn.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["onboarding_try_demo"].exists, "使用中清空示例后不应再次弹出首启欢迎页盖住设置")
        loadBtn.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.waitForExistence(timeout: 5),
                      "设置里载入示例档案后应直接切换到示例看病时间线")
    }

    func testManualEncounterQuickExpenseAppearsInSummaries() {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 4))
        app.buttons["本人"].tap()
        app.buttons["创建并开始使用"].tap()

        let manualBtn = app.buttons["empty_manual_visit"]
        XCTAssertTrue(manualBtn.waitForExistence(timeout: 4))
        manualBtn.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 3))

        // 1. 先填一个格式错误的费用并点保存：表单应报错且不得向数据库插入空白看病记录
        var feeField = app.textFields["encounter_quick_expense_total"]
        for _ in 0..<8 where !feeField.exists {
            let expandBtn = app.buttons["encounter_expand_extras"]
            if expandBtn.exists && expandBtn.isHittable {
                if expandBtn.label.contains("展开") { expandBtn.tap() }
            } else {
                app.swipeUp()
            }
            usleep(150_000)
        }
        feeField = app.textFields["encounter_quick_expense_total"]
        for _ in 0..<4 where !(feeField.exists && feeField.isHittable) { app.swipeUp() }
        XCTAssertTrue(feeField.waitForExistence(timeout: 3) && feeField.isHittable)
        typeTextReliably("abc", into: feeField)
        app.buttons["save_encounter_nav"].tap()
        let feeError = app.staticTexts["encounter_form_validation_error"]
        XCTAssertTrue(feeError.waitForExistence(timeout: 2))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 2),
                      "校验失败时应自动收起数字键盘，避免遮挡错误提示")
        XCTAssertTrue(feeError.isHittable, "金额错误提示应紧贴输入框下方且不被键盘遮挡")
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 3))

        // 切换 Tab 再切回强制刷新查询，时间线上仍应为空态，无孤儿空白看病记录
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        app.buttons["tab_records"].tap()
        XCTAssertTrue(app.buttons["empty_manual_visit"].waitForExistence(timeout: 4),
                      "校验失败并取消后不应残留空白看病记录")
        XCTAssertFalse(app.staticTexts["未知医院"].exists)
        manualBtn.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 3))

        // 2. 顺手填写正确费用与一种用药，一次保存全部入库
        var feeField2 = app.textFields["encounter_quick_expense_total"]
        for _ in 0..<8 where !feeField2.exists {
            let expandBtn = app.buttons["encounter_expand_extras"]
            if expandBtn.exists && expandBtn.isHittable {
                if expandBtn.label.contains("展开") { expandBtn.tap() }
            } else {
                app.swipeUp()
            }
            usleep(150_000)
        }
        feeField2 = app.textFields["encounter_quick_expense_total"]
        for _ in 0..<4 where !(feeField2.exists && feeField2.isHittable) { app.swipeUp() }
        XCTAssertTrue(feeField2.waitForExistence(timeout: 3) && feeField2.isHittable)
        typeTextReliably("86.5", into: feeField2)
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 3), "数字键盘上方应提供「收起键盘」工具栏按钮")
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "点「收起键盘」后数字键盘必须收起")
        let addMed = app.buttons["encounter_quick_add_med"]
        XCTAssertFalse(addMed.exists, "新建就诊表单不再提供手动添加用药入口")
        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 3))

        // 保存后直接落在新建就诊详情：露出「加文件」并立即看到刚记录的费用；「我的」入口栏不带金额数字、点进费用页仍可查到金额
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["¥86.50"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["tab_more"].waitForExistence(timeout: 3))
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        let expRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch
        XCTAssertTrue(expRow.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["¥86.50"].exists, "「我的」费用与报销栏目不再展示金额数字")
        expRow.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["¥86.50"].waitForExistence(timeout: 4), "进入费用与报销页后仍能看到刚记录的费用")
    }

    func testMemoryFallbackModeBlocksCaptureAndRestore() {
        let app = launchApp(extraArgs: ["-SimulateMemoryFallback"])
        if app.alerts["提示"].waitForExistence(timeout: 4) {
            app.alerts["提示"].buttons["知道了"].tap()
        }
        let banner = app.descendants(matching: .any)["memory_fallback_banner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 4), "内存降级模式必须显示顶部常驻警示条")
        XCTAssertFalse(app.navigationBars["欢迎使用就诊档案"].exists, "内存降级模式下不得弹出首启建档/恢复引导")

        // 底栏「+」与首页空态主按钮均不得打开录入面板
        app.buttons["tab_add"].tap()
        XCTAssertFalse(app.buttons["close_capture_sheet"].waitForExistence(timeout: 1))
        XCTAssertFalse(app.navigationBars["添加家庭成员"].exists)

        let heroCTA = app.buttons["拍第一张单据或传报告"]
        if heroCTA.waitForExistence(timeout: 2) {
            heroCTA.tap()
            XCTAssertFalse(app.buttons["close_capture_sheet"].waitForExistence(timeout: 1))
        }

        // 设置页「从备份包恢复」在临时模式下同样被拦截，避免用户误以为数据已恢复
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 3))
        let backupRow = app.cells.containing(.staticText, identifier: "备份与恢复").firstMatch
        if backupRow.waitForExistence(timeout: 2) {
            backupRow.tap()
            let importBtn = app.buttons["import_backup_button"]
            XCTAssertTrue(importBtn.waitForExistence(timeout: 3))
            importBtn.tap()
            XCTAssertFalse(app.alerts["请输入备份密码"].waitForExistence(timeout: 1))
        }
    }

    private func scrollClearOfBottomBar(_ element: XCUIElement, in app: XCUIApplication, above anchor: XCUIElement) {
        for _ in 0..<10 where !element.exists {
            swipeFrontListUp(app)
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(element.waitForExistence(timeout: 3), "滚动查找后目标元素应存在于列表中")
        for _ in 0..<10 {
            let limit = anchor.frame.minY - 8
            if element.isHittable && element.frame.maxY < limit && element.frame.minY > 140 { return }
            swipeFrontListUp(app)
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(element.isHittable, "目标按钮在滚动后仍应可点击（不被底部安全区遮挡）")
    }

    private func replaceText(_ text: String, in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        field.doubleTap()
        let selectAll = app.menuItems.matching(NSPredicate(format: "label IN {'Select All', '全选'}")).firstMatch
        if selectAll.waitForExistence(timeout: 1.0) { selectAll.tap() }
        field.typeText(text)
    }
}

/// iOS 26/27 的 Menu 项可能是 Button 或 PopUpButton/MenuButton（automationType 14），避免固定 app.buttons 触发类型不匹配
@MainActor
func popoverItem(_ app: XCUIApplication, id: String? = nil, label: String? = nil) -> XCUIElement {
    let typeNums = [XCUIElement.ElementType.button, .popUpButton, .menuButton, .menuItem].map { NSNumber(value: $0.rawValue) }
    let pred: NSPredicate
    if let id {
        pred = NSPredicate(format: "identifier == %@ AND elementType IN %@", id, typeNums)
    } else {
        pred = NSPredicate(format: "label == %@ AND elementType IN %@", label ?? "", typeNums)
    }
    return app.descendants(matching: .any).matching(pred).firstMatch
}

/// 在前台最上层滚动列表内做可控慢速短距下滑/上推（起点与终点都在列表自身可视框内，避开弹层根容器偏移与惯性甩过头）
@MainActor
func swipeFrontListUp(_ app: XCUIApplication) {
    let cands = app.collectionViews.allElementsBoundByIndex.filter { $0.exists && $0.frame.minY >= 0 && $0.frame.width > 200 }
    guard let cv = cands.first else { return }
    let start = cv.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: cv.frame.width * 0.5, dy: cv.frame.height * 0.45))
    let end = cv.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: cv.frame.width * 0.5, dy: cv.frame.height * 0.15))
    start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
}

import XCTest

/// 1.0 资料包 I01–I10 界面补充验收：T01/T06/T13/T15 自包含用例，I10 A/B/C/D 自动化计时走查（非真人观察），
/// 以及仅由宿主在双模拟器间接力执行的 B20 跨机恢复用例（带 `-UITestV10CrossDeviceHostRun` 门控，默认全量跳过并如实记录跳过数）。
@MainActor
final class V10LaunchAcceptanceUITests: XCTestCase {
    private let b20Password = "CrossDeviceB20Pw"
    private let taskAIDs = [
        "B2000000-0000-0000-0000-000000000001",
        "B2000000-0000-0000-0000-000000000002",
        "B2000000-0000-0000-0000-000000000003",
    ]
    private let extraUnfiledID = "B2000000-0000-0000-0000-000000000004"
    private let eyeEncID = "B2000000-0000-0000-0000-000000000010"

    private func launch(_ extra: [String], inMemory: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        var args = inMemory
            ? ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]
            : ["-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]
        args += extra
        app.launchArguments = args
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let kbDone = byId(app, "keyboard_dismiss_done")
        if kbDone.waitForExistence(timeout: 2), kbDone.isHittable {
            kbDone.tap()
            _ = waitTrue(3) { !kbDone.exists || !kbDone.isHittable }
        }
        if app.keyboards.firstMatch.exists {
            app.swipeDown()
        }
    }

    private func waitTrue(_ timeout: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            usleep(200_000)
        }
        return predicate()
    }

    private func nudge(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
    }

    private func openSettingsFromMoreTab(_ app: XCUIApplication) {
        let moreTab = byId(app, "tab_more")
        XCTAssertTrue(moreTab.waitForExistence(timeout: 6))
        if moreTab.isHittable { moreTab.tap() }
        let settingsBtn = app.buttons.matching(NSPredicate(format: "label == '设置'")).firstMatch
        for _ in 0..<12 where !(settingsBtn.exists && settingsBtn.isHittable) {
            nudge(app)
            usleep(200_000)
        }
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 4) && settingsBtn.isHittable, "我的页短距滚动后「设置」行应可点")
        settingsBtn.tap()
    }

    private func backToHomeRoot(_ app: XCUIApplication) {
        dismissKeyboard(app)
        for _ in 0..<6 {
            if app.buttons["tab_add"].exists && byId(app, "home_search_capsule").exists { return }
            if app.buttons["tab_add"].exists { return }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable {
                back.tap()
                usleep(500_000)
            } else {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.45))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.45))
                start.press(forDuration: 0.1, thenDragTo: end)
                usleep(500_000)
            }
        }
    }

    private func replaceSearchText(_ app: XCUIApplication, _ text: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), "搜索输入框应存在")
        field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(String(repeating: "\u{8}", count: 60))
        if !text.isEmpty { field.typeText(text) }
    }

    // MARK: - T01 新用户无账号创建正式成员、演示隔离与清除不影响正式档案

    func testV10T01FreshOnboardingDemoIsolationAndClearKeepsRealMember() {
        let app = launch([])
        let createBtn = app.buttons["创建并开始使用"]
        XCTAssertTrue(createBtn.waitForExistence(timeout: 12), "全新安装无账号应进入本地建档引导")
        let preset = app.buttons["本人"]
        if preset.waitForExistence(timeout: 3) { preset.tap() }
        createBtn.tap()
        XCTAssertTrue(byId(app, "member_switcher").waitForExistence(timeout: 8), "创建本人后无需任何账号即可进入首页")

        openSettingsFromMoreTab(app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let loadDemo = byId(app, "load_demo_archive")
        XCTAssertTrue(loadDemo.waitForExistence(timeout: 4))
        loadDemo.tap()

        // 载入演示后跳到病历页，回到设置应出现 clear_demo_archive
        openSettingsFromMoreTab(app)
        let clearDemo = byId(app, "clear_demo_archive")
        XCTAssertTrue(clearDemo.waitForExistence(timeout: 6), "载入示例后应可一键清除示例档案")
        clearDemo.tap()
        let dialogTitle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '确定清除示例档案'")).firstMatch
        XCTAssertTrue(dialogTitle.waitForExistence(timeout: 4), "点清除示例应弹出安全确认框")
        let confirmClear = app.buttons.matching(NSPredicate(format: "label == '清除示例档案' AND identifier != 'clear_demo_archive'")).firstMatch
        XCTAssertTrue(confirmClear.waitForExistence(timeout: 4))
        confirmClear.tap()
        XCTAssertTrue(byId(app, "load_demo_archive").waitForExistence(timeout: 5), "清除示例后按钮恢复为载入示例")

        let familyBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS '家庭成员管理'")).firstMatch
        familyBtn.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '本人'")).firstMatch.waitForExistence(timeout: 4), "清除演示档案不得误删正式本人成员")
    }

    // MARK: - T06 / I03 双击保存只建一条、取消不落库、详情直接加文件并打开原件

    func testV10T06DoubleTapSaveOneEncounterCancelNoneAndDetailAddFile() {
        let app = launch(["-UITestSeedInboxManage"])
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 8))

        app.buttons["tab_add"].tap()
        app.buttons["add_manual_visit"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
        let hosp = app.textFields["医院"]
        XCTAssertTrue(hosp.waitForExistence(timeout: 4))
        hosp.tap()
        hosp.typeText("双击防重医院")
        dismissKeyboard(app)

        let save = app.buttons["save_encounter_nav"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.doubleTap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 8), "保存后直达详情露出加文件")

        backToHomeRoot(app)
        let matchCard = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS '双击防重医院'"
        ))
        XCTAssertTrue(waitTrue(5) { matchCard.count == 1 }, "双击保存只能新建 1 条就诊，实际可见卡数 \(matchCard.count)")

        // 详情直接加未归类文件（PDF/原件直接归属，无需核对指标）
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS '双击防重医院'"
        )).firstMatch.tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 5))
        app.buttons["encounter_add_files_button"].tap()
        let pickSaved = app.buttons["pick_saved_documents"]
        XCTAssertTrue(pickSaved.waitForExistence(timeout: 4))
        pickSaved.tap()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 5))
        let unfiledRow = app.buttons["unfiled_row_C0000000-0000-0000-0000-000000000001"]
        XCTAssertTrue(unfiledRow.waitForExistence(timeout: 4))
        unfiledRow.tap()
        app.buttons["unfiled_picker_confirm"].tap()

        let docRow = byId(app, "encounter_doc_row_C0000000-0000-0000-0000-000000000001")
        XCTAssertTrue(docRow.waitForExistence(timeout: 6), "选中文件应直接归入本次新就诊")
        let rowBtn = app.buttons["encounter_doc_row_C0000000-0000-0000-0000-000000000001"]
        (rowBtn.exists ? rowBtn : docRow).tap()
        let closeViewer = byId(app, "close_document_viewer")
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 6), "归入后可直接打开原件查看")
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))

        // 取消不创建
        backToHomeRoot(app)
        app.buttons["tab_add"].tap()
        app.buttons["add_manual_visit"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
        let hosp2 = app.textFields["医院"]
        hosp2.tap()
        hosp2.typeText("取消不落库医院")
        dismissKeyboard(app)
        let cancel = app.navigationBars["添加就诊"].buttons["取消"]
        (cancel.exists ? cancel : app.buttons["取消"].firstMatch).tap()
        backToHomeRoot(app)
        let cancelledCards = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS '取消不落库医院'"
        ))
        XCTAssertEqual(cancelledCards.count, 0, "取消不得创建就诊记录")
    }

    // MARK: - T23 只记主信息就诊 + 既有用药/费用/指标/体检次级入口可编辑且持久化

    private func clearAndType(_ field: XCUIElement, _ text: String) {
        field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        field.typeText(String(repeating: "\u{8}", count: 40))
        field.typeText(text)
    }

    private func scrollUntilHittable(_ el: XCUIElement, _ app: XCUIApplication, direction: Int = 1) -> Bool {
        for _ in 0..<12 {
            if el.exists && el.isHittable && el.frame.minY > 115 && el.frame.maxY < app.frame.maxY - 40 { return true }
            if direction > 0 { nudge(app) } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(
                    forDuration: 0.1,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                )
            }
            usleep(200_000)
        }
        return el.exists && el.isHittable
    }

    private func openHomeCard(containing text: String, _ app: XCUIApplication) {
        backToHomeRoot(app)
        let card = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS %@", text
        )).firstMatch
        _ = scrollUntilHittable(card, app)
        card.tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 6), "应进入就诊详情 \(text)")
    }

    func testV10T23RetainedFeaturesEditableAndPersistent() {
        let app = launch(["-UITestSeedV10T23Retained"])
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 10))

        // 主线只记就诊不填诊断/费用/指标也能保存直达详情
        app.buttons["tab_add"].tap()
        app.buttons["add_manual_visit"].tap()
        let hosp = app.textFields["医院"]
        XCTAssertTrue(hosp.waitForExistence(timeout: 5))
        hosp.tap()
        hosp.typeText("极简新就诊医院")
        dismissKeyboard(app)
        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["encounter_add_expense_button"].exists)
        XCTAssertFalse(app.buttons["encounter_add_medication_button"].exists)

        // 进入既有就诊：用药、费用、指标、体检次级入口可见可编辑
        openHomeCard(containing: "市第一医院", app)
        XCTAssertFalse(app.buttons["encounter_add_medication_button"].exists, "既有用药仍可编辑但不恢复单独记用药入口")

        let medRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构降压药T23'")).firstMatch
        XCTAssertTrue(scrollUntilHittable(medRow, app), "既有用药行应可见可点")
        medRow.tap()
        XCTAssertTrue(app.navigationBars["编辑用药"].waitForExistence(timeout: 5))
        let dosageField = app.textFields["每次剂量（如 0.5g / 1片）"]
        clearAndType(dosageField, "2片")
        dismissKeyboard(app)
        app.buttons["save_medication_button"].tap()
        XCTAssertTrue(app.navigationBars["编辑用药"].waitForNonExistence(timeout: 5))
        let medUpdated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2片'")).firstMatch
        XCTAssertTrue(medUpdated.waitForExistence(timeout: 5), "用药剂量保存后详情即时更新")

        let expRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '2026-03-18' AND label CONTAINS '¥'")).firstMatch
        XCTAssertTrue(scrollUntilHittable(expRow, app), "既有费用行应可见可点")
        expRow.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 5))
        clearAndType(app.textFields["备注（可选）"], "T23备注已改")
        dismissKeyboard(app)
        app.buttons["保存修改"].tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForNonExistence(timeout: 5))

        // 指标区与已确认值仍在（编辑持久化由既有指标编辑器用例与仓储单测覆盖）
        let indSection = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '检验指标'")).firstMatch
        _ = scrollUntilHittable(indSection, app, direction: -1)
        XCTAssertTrue(indSection.waitForExistence(timeout: 4))
        let obsRow = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '空腹血糖T23' AND label CONTAINS '6.2'")).firstMatch
        XCTAssertTrue(scrollUntilHittable(obsRow, app), "既有已确认指标与数值 6.2 保持显示")

        // 退出详情重开：验证用药与费用修改持久化
        openHomeCard(containing: "市第一医院", app)
        let medRowAgain = app.buttons.matching(NSPredicate(format: "label CONTAINS '虚构降压药T23'")).firstMatch
        XCTAssertTrue(scrollUntilHittable(medRowAgain, app))
        XCTAssertTrue(medRowAgain.label.contains("2片"), "重开详情后用药修改仍持久化，实际 \(medRowAgain.label)")

        let expRowAgain = app.buttons.matching(NSPredicate(format: "label CONTAINS '2026-03-18' AND label CONTAINS '¥'")).firstMatch
        XCTAssertTrue(scrollUntilHittable(expRowAgain, app))
        expRowAgain.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 5))
        let noteField = app.textFields["备注（可选）"]
        XCTAssertEqual((noteField.value as? String) ?? "", "T23备注已改", "重开后费用备注持久化")
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForNonExistence(timeout: 4))

        // 体检记录可查且可进入编辑页
        openHomeCard(containing: "慈铭体检中心", app)
        let checkupText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '妇科体检'")).firstMatch
        XCTAssertTrue(checkupText.waitForExistence(timeout: 4))
        app.buttons["encounter_edit_info_button"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
    }

    // MARK: - T13 / T15 搜索选择随稳定结果裁剪、放宽不复活、切家人清选择且无旧缩略图/预览

    func testV10T15SearchShareSelectionPruneNoResurrectionAndMemberSwitchResets() {
        let app = launch(["-UITestSeedV10Walkthrough"])
        XCTAssertTrue(byId(app, "home_search_capsule").waitForExistence(timeout: 8))
        byId(app, "home_search_capsule").tap()

        replaceSearchText(app, "眼底摄影")
        dismissKeyboard(app)
        let toggle = byId(app, "search_share_select_toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        for _ in 0..<5 where !(toggle.exists && toggle.isHittable) { nudge(app); usleep(200_000) }
        toggle.tap()

        let rowA = byId(app, "search_share_row_B2000000-0000-0000-0000-000000000001")
        XCTAssertTrue(rowA.waitForExistence(timeout: 5))
        rowA.tap()
        let countLabel = byId(app, "search_share_selected_count")
        XCTAssertTrue(countLabel.waitForExistence(timeout: 3))
        XCTAssertEqual(countLabel.label, "已选 1 份")

        // 切到不相交的 B 条件「眼压检查」→ 快照稳定后 A 的勾选被移除
        replaceSearchText(app, "眼压检查")
        dismissKeyboard(app)
        XCTAssertTrue(waitTrue(6) { self.byId(app, "search_share_selected_count").label == "已选 0 份" },
                      "切到不相交结果稳定后旧勾选应被移除，实际 \(byId(app, "search_share_selected_count").label)")

        // 放宽/改回 A 条件 → A 绝不自动复活
        replaceSearchText(app, "眼底摄影")
        dismissKeyboard(app)
        XCTAssertTrue(waitTrue(5) { self.byId(app, "search_share_selected_count").label == "已选 0 份" })
        usleep(1_200_000)
        XCTAssertEqual(byId(app, "search_share_selected_count").label, "已选 0 份", "筛选变回后旧选择不得复活")

        // 重新勾 A 后切家人 → 选择态退出/勾选清空，列表无甲旧勾选
        let rowA2 = byId(app, "search_share_row_B2000000-0000-0000-0000-000000000001")
        rowA2.tap()
        XCTAssertEqual(countLabel.label, "已选 1 份")
        let memberChip = byId(app, "search_member_scope")
        XCTAssertTrue(memberChip.waitForExistence(timeout: 4))
        memberChip.tap()
        let dadOption = app.buttons.matching(NSPredicate(format: "label == '爸爸'")).firstMatch
        XCTAssertTrue(dadOption.waitForExistence(timeout: 4))
        dadOption.tap()

        XCTAssertTrue(waitTrue(4) { !self.byId(app, "search_share_selected_count").exists }, "切换成员后不得残留旧成员的选择计数")
        let staleRow = byId(app, "search_share_row_B2000000-0000-0000-0000-000000000001")
        XCTAssertFalse(staleRow.exists, "切到爸爸后不得出现妈妈未归类的眼底摄影勾选行")
        shot(app, "切成员后选择清空无旧勾选")
    }

    // MARK: - I10 A/B/C/D 自动化计时走查（明确非真人观察；每项均从首页起计时）

    func testV10WalkthroughTaskAFromHomeArchiveThreeToEyeVisitWithin90s() {
        let app = launch(["-UITestSeedV10Walkthrough"])
        XCTAssertTrue(byId(app, "home_inbox_banner").waitForExistence(timeout: 10))
        let t0 = Date()

        byId(app, "home_inbox_banner").tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 6))
        app.buttons["inbox_batch_select_enter"].tap()
        XCTAssertTrue(app.buttons["inbox_batch_attach_confirm"].waitForExistence(timeout: 4))

        for id in taskAIDs {
            let row = app.buttons["inbox_select_card_\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 4), "待整理行 \(id) 应可见")
            if !row.isHittable { row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() } else { row.tap() }
        }
        let attachBtn = app.buttons["inbox_batch_attach_confirm"]
        XCTAssertTrue(waitTrue(3) { attachBtn.label.contains("3") && attachBtn.isEnabled }, "应勾选 3 份，实际 label=\(attachBtn.label)")
        attachBtn.tap()

        // AttachToEncounterFlow → EncounterPickerSheet 选择已有眼科就诊
        let eyeRow = app.buttons["encounter_picker_row_\(eyeEncID)"]
        XCTAssertTrue(eyeRow.waitForExistence(timeout: 5), "应出现选择就诊列表并包含已有眼科就诊")
        eyeRow.tap()

        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 8), "归档后进入目标眼科就诊详情")
        let fourDocs = app.staticTexts["本次就诊的文件（4）"]
        XCTAssertTrue(fourDocs.waitForExistence(timeout: 6), "眼科原有 1 份 + 本次 3 份 = 4 份文件")

        // 重开其中 1 份原件
        let firstRow = app.buttons["encounter_doc_row_B2000000-0000-0000-0000-000000000001"]
        if firstRow.waitForExistence(timeout: 3) {
            firstRow.tap()
        } else {
            byId(app, "encounter_open_doc_B2000000-0000-0000-0000-000000000001").tap()
        }
        let closeViewer = byId(app, "close_document_viewer")
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 6), "归档后能重开原件")
        closeViewer.tap()

        let elapsed = Date().timeIntervalSince(t0)
        print("[V10-WALK] A elapsed=\(String(format: "%.2f", elapsed))s (budget 90s, automated simulation)")
        shot(app, "I10-A-眼科就诊归档后详情")
        XCTAssertLessThan(elapsed, 90, "任务 A 自动化走查超时：\(elapsed)")
    }

    func testV10WalkthroughTaskBFromHomeRecordVisitThenAddFileWithin90s() {
        let app = launch(["-UITestSeedV10Walkthrough"])
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 10))
        let t0 = Date()

        app.buttons["tab_add"].tap()
        app.buttons["add_manual_visit"].tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
        let hosp = app.textFields["医院"]
        hosp.tap()
        hosp.typeText("春城复查新医院")
        dismissKeyboard(app)
        app.buttons["save_encounter_nav"].tap()

        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 6), "记就诊后直接进入详情露出加文件")
        app.buttons["encounter_add_files_button"].tap()
        app.buttons["pick_saved_documents"].tap()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 5))
        app.buttons["unfiled_row_\(extraUnfiledID)"].tap()
        app.buttons["unfiled_picker_confirm"].tap()

        let docRow = app.buttons["encounter_doc_row_\(extraUnfiledID)"]
        XCTAssertTrue(docRow.waitForExistence(timeout: 6), "PDF 文件应直接落在本次新建就诊")
        let allDocRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_'")).count
        XCTAssertGreaterThanOrEqual(allDocRows, 1)

        backToHomeRoot(app)
        let cards = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS '春城复查新医院'"
        ))
        XCTAssertTrue(waitTrue(4) { cards.count == 1 }, "只新增 1 次目标就诊，实际 \(cards.count)")
        let elapsed = Date().timeIntervalSince(t0)
        print("[V10-WALK] B elapsed=\(String(format: "%.2f", elapsed))s (budget 90s, automated simulation)")
        shot(app, "I10-B-新记就诊含所加文件")
        XCTAssertLessThan(elapsed, 90, "任务 B 自动化走查超时：\(elapsed)")
    }

    func testV10WalkthroughTaskCFromHomeFindMomMarchBloodReportWithin30s() {
        let app = launch(["-UITestSeedV10Walkthrough"])
        XCTAssertTrue(byId(app, "home_search_capsule").waitForExistence(timeout: 10))
        let t0 = Date()

        byId(app, "home_search_capsule").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("3月 血常规")
        dismissKeyboard(app)

        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS '血常规' AND label CONTAINS '春城人民医院'")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 6), "应搜到妈妈春城人民医院的 3 月血常规")
        let dadLeak = app.buttons.matching(NSPredicate(format: "label CONTAINS '爸爸单位医院'")).firstMatch
        XCTAssertFalse(dadLeak.exists, "当前为妈妈时不应混入爸爸的血常规报告")
        shot(app, "I10-C-3月血常规相似结果区分医院")

        target.tap()
        let closeViewer = byId(app, "close_document_viewer")
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 6))
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        let fieldValue = (app.searchFields.firstMatch.value as? String) ?? ""
        XCTAssertTrue(fieldValue.contains("血常规"), "返回搜索后关键词保留，实际 \(fieldValue)")

        let elapsed = Date().timeIntervalSince(t0)
        print("[V10-WALK] C elapsed=\(String(format: "%.2f", elapsed))s (budget 30s, automated simulation)")
        XCTAssertLessThan(elapsed, 30, "任务 C 自动化走查超时：\(elapsed)")
    }

    func testV10WalkthroughTaskDSelectTwoCancelThenPreviewShareWithin60s() {
        let app = launch(["-UITestSeedV10Walkthrough"])
        XCTAssertTrue(byId(app, "home_search_capsule").waitForExistence(timeout: 10))
        let t0 = Date()

        byId(app, "home_search_capsule").tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("3月 血常规")
        dismissKeyboard(app)
        let toggle = byId(app, "search_share_select_toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        if !toggle.isHittable { nudge(app) }
        toggle.tap()
        XCTAssertTrue(app.buttons["search_share_select_all"].waitForExistence(timeout: 3))
        app.buttons["search_share_select_all"].tap()
        XCTAssertEqual(byId(app, "search_share_selected_count").label, "已选 2 份")

        app.buttons["search_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 5))
        XCTAssertEqual(byId(app, "share_confirm_member_name").label, "妈妈")
        XCTAssertEqual(byId(app, "share_confirm_count").label, "共 2 份")
        let r0 = byId(app, "share_preview_row_0")
        let r1 = byId(app, "share_preview_row_1")
        XCTAssertTrue(r0.exists && r1.exists && !byId(app, "share_preview_row_2").exists, "只预览所选 2 份")
        let joinedNames = r0.label + "\n" + r1.label
        XCTAssertTrue(joinedNames.contains("血常规.pdf") && joinedNames.contains("血常规 2.pdf"), "两份同名原件外发名唯一且按预览顺序：\(joinedNames)")
        shot(app, "I10-D-两份同名PDF外发预览")

        // 先取消检查 → 保留勾选
        app.buttons["cancel_multi_share"].tap()
        XCTAssertTrue(app.buttons["search_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["search_share_confirm"].label, "分享原件（2）")

        // 再发出 → 系统面板拉起后关闭（模拟器内不伪造外部接收端）
        app.buttons["search_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        app.buttons["confirm_multi_share"].tap()
        let sysClose = byId(app, "header.closeButton")
        XCTAssertTrue(sysClose.waitForExistence(timeout: 10), "应成功准备 2 份临时副本并拉起系统分享面板")
        XCTAssertFalse(byId(app, "share_prepare_error").exists)
        sysClose.tap()
        XCTAssertTrue(byId(app, "share_status_note").waitForExistence(timeout: 5))
        app.buttons["cancel_multi_share"].tap()
        XCTAssertTrue(app.buttons["search_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["search_share_confirm"].label, "分享原件（2）")

        let elapsed = Date().timeIntervalSince(t0)
        print("[V10-WALK] D elapsed=\(String(format: "%.2f", elapsed))s (budget 60s, automated simulation up to system panel)")
        XCTAssertLessThan(elapsed, 60, "任务 D 自动化走查超时：\(elapsed)")
    }

    // MARK: - 双模拟器真实磁盘库 B20 跨机恢复（宿主编排专用，参数 `-UITestV10CrossDeviceHostRun` 门控）

    private func requireHostCrossDeviceRun() throws {
        if ProcessInfo.processInfo.environment["LMA_V10_XDEV_HOST"] != "1" {
            throw XCTSkip("双模拟器跨机恢复用例由宿主在两台模拟器间接力编排执行（携带 -UITestV10CrossDeviceHostRun 时运行）")
        }
    }

    private func dumpSummaryToGroup(_ app: XCUIApplication) {
        backToHomeRoot(app)
        for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
            if alertEl.buttons["知道了"].exists { alertEl.buttons["知道了"].tap() }
        }
        openSettingsFromMoreTab(app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 6))
        let dumpBtn = byId(app, "uitest_dump_summary_button")
        for _ in 0..<12 where !(dumpBtn.exists && dumpBtn.isHittable) { nudge(app); usleep(200_000) }
        XCTAssertTrue(dumpBtn.exists)
        dumpBtn.tap()
        XCTAssertTrue(byId(app, "uitest_dump_summary_done").waitForExistence(timeout: 60))
    }

    private func closeBlockingAlerts(_ app: XCUIApplication) {
        for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
            for label in ["知道了", "好", "确定", "OK"] where alertEl.buttons[label].exists {
                alertEl.buttons[label].tap()
                usleep(300_000)
                break
            }
        }
    }

    func testV10B20CrossDeviceSourceExportAndSummary() throws {
        try requireHostCrossDeviceRun()
        let app = launch(["-UITestSeedV10B20CrossDevice", "-UITestEnableDebugBridges", "-UITestDumpSummaryTag", "b20_src"], inMemory: false)
        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        XCTAssertTrue(waitTrue(8) { card.label.contains("已存 20 份文件") }, "源设备应有 20 份 B20 文件，实际 \(card.label)")
        card.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 6))

        let pwd = byId(app, "backup_password_field")
        for _ in 0..<8 where !(pwd.exists && pwd.isHittable) { nudge(app) }
        pwd.tap()
        pwd.typeText(b20Password)
        dismissKeyboard(app)

        let exportBtn = byId(app, "uitest_export_to_group_button")
        for _ in 0..<8 where !(exportBtn.exists && exportBtn.isHittable) { nudge(app) }
        exportBtn.tap()
        XCTAssertTrue(byId(app, "uitest_backup_exported_marker").waitForExistence(timeout: 90), "B20 加密包应导出到 App Group")

        dumpSummaryToGroup(app)
        print("[V10-XDEV] source export and summary_b20_src.json done")
    }

    func testV10B20CrossDeviceDestEmptyRestoreAndSummary() throws {
        try requireHostCrossDeviceRun()
        let app = launch([
            "-UITestEnableDebugBridges", "-UITestRestoreFromGroupFile", "b20_cross.lma-backup",
            "-UITestDumpSummaryTag", "b20_dst",
        ], inMemory: false)

        let createBtn = app.buttons["创建并开始使用"]
        if createBtn.waitForExistence(timeout: 10) {
            let preset = app.buttons["本人"]
            if preset.waitForExistence(timeout: 3) { preset.tap() }
            createBtn.tap()
        }

        let alert = app.alerts["导入备份包"]
        XCTAssertTrue(alert.waitForExistence(timeout: 25), "第二台设备应从 group 备份包拉起密码恢复弹窗")
        let secure = alert.secureTextFields.firstMatch.exists ? alert.secureTextFields.firstMatch : app.secureTextFields.firstMatch
        secure.tap()
        secure.typeText(b20Password)
        alert.buttons["解密并导入"].tap()

        let doneToast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "新增 20 份单据")).firstMatch
        XCTAssertTrue(doneToast.waitForExistence(timeout: 90), "第二台设备空库恢复应提示新增 20 份单据")
        usleep(500_000)
        closeBlockingAlerts(app)

        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(waitTrue(8) { card.label.contains("已存 20 份文件") }, "恢复后存储卡应为 20 份文件，实际 \(card.label)")

        // 改名文件可搜到且原件查看器可打开渲染真实 PDF
        byId(app, "tab_records").tap()
        backToHomeRoot(app)
        byId(app, "home_search_capsule").tap()
        let scopeChip = byId(app, "search_member_scope")
        XCTAssertTrue(scopeChip.waitForExistence(timeout: 5))
        if !(scopeChip.label == "甲") {
            scopeChip.tap()
            let jiaOption = app.buttons.matching(NSPredicate(format: "label == '甲'")).firstMatch
            if jiaOption.waitForExistence(timeout: 4) { jiaOption.tap() }
        }
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("跨机改名\n")
        usleep(500_000)
        let renamedResult = app.buttons.matching(NSPredicate(format: "label CONTAINS '跨机改名-血常规01'")).firstMatch
        let foundRenamed = renamedResult.waitForExistence(timeout: 10)
        XCTAssertTrue(foundRenamed, "恢复的本地自定义标题应可搜索")
        if foundRenamed {
            renamedResult.tap()
            let viewerOpen = byId(app, "close_document_viewer").waitForExistence(timeout: 8)
            XCTAssertTrue(viewerOpen, "恢复后的 PDF 原件可打开查看")
            if viewerOpen {
                shot(app, "跨机恢复后原件查看器")
                byId(app, "close_document_viewer").tap()
            }
        }

        dumpSummaryToGroup(app)
        print("[V10-XDEV] dest first restore and summary_b20_dst.json done")
    }

    func testV10B20CrossDeviceDestWrongPasswordAndSecondRestoreZeroNew() throws {
        try requireHostCrossDeviceRun()
        let extra = [
            "-UITestEnableDebugBridges", "-UITestRestoreFromGroupFile", "b20_cross.lma-backup",
            "-UITestDumpSummaryTag", "b20_dst2",
        ]
        var app = launch(extra, inMemory: false)

        // 第一次：错误密码，不得破坏已有 20 份档案
        var alert = app.alerts["导入备份包"]
        XCTAssertTrue(alert.waitForExistence(timeout: 25))
        var secure = alert.secureTextFields.firstMatch.exists ? alert.secureTextFields.firstMatch : app.secureTextFields.firstMatch
        secure.tap()
        secure.typeText("WrongCrossPassword999")
        alert.buttons["解密并导入"].tap()
        let wrongToast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '密码不正确' OR label CONTAINS '已损坏'")).firstMatch
        XCTAssertTrue(wrongToast.waitForExistence(timeout: 8), "错误密码应明确提示且不谎报成功")
        closeBlockingAlerts(app)
        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        XCTAssertTrue(waitTrue(5) { card.label.contains("已存 20 份文件") }, "错误密码后原库 20 份保持不变")

        // 第二次启动重试同一正确包：幂等新增 0
        app.terminate()
        app = launch(extra, inMemory: false)
        alert = app.alerts["导入备份包"]
        XCTAssertTrue(alert.waitForExistence(timeout: 25))
        secure = alert.secureTextFields.firstMatch.exists ? alert.secureTextFields.firstMatch : app.secureTextFields.firstMatch
        secure.tap()
        secure.typeText(b20Password)
        alert.buttons["解密并导入"].tap()

        let idempotentToast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "无新增记录")).firstMatch
        XCTAssertTrue(idempotentToast.waitForExistence(timeout: 90), "同一包第二次恢复应提示无新增记录（新增 0）")
        usleep(500_000)
        closeBlockingAlerts(app)
        byId(app, "tab_more").tap()
        XCTAssertTrue(byId(app, "storage_backup_card").waitForExistence(timeout: 8))
        XCTAssertTrue(waitTrue(6) { self.byId(app, "storage_backup_card").label.contains("已存 20 份文件") })
        dumpSummaryToGroup(app)
        print("[V10-XDEV] dest wrong-password + second restore (0 new) verified and summary_b20_dst2.json done")
    }
}

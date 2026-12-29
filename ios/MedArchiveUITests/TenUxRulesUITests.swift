import XCTest

@MainActor
final class TenUxRulesUITests: XCTestCase {
    private func launch(seed: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", seed,
        ] + extra
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func scrollUntilHittable(_ app: XCUIApplication, _ el: XCUIElement, maxSwipes: Int = 6) {
        for _ in 0..<maxSwipes where !(el.exists && el.isHittable) {
            app.swipeUp()
            usleep(150_000)
        }
    }

    private func scrollInBottomSheetUntilHittable(_ app: XCUIApplication, _ el: XCUIElement, maxSwipes: Int = 8) {
        for _ in 0..<maxSwipes where !(el.exists && el.isHittable) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
            start.press(forDuration: 0.05, thenDragTo: end)
            usleep(250_000)
        }
    }

    func testReviewChildSubpagesSwitchInPlaceWithoutStackingModal() {
        let app = launch(seed: "-UITestSeedBatchReview4")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        let mainConfirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(mainConfirm.waitForExistence(timeout: 4))

        func assertSubpageSwitchedInPlace(_ navTitle: String, step: String) {
            XCTAssertTrue(app.navigationBars[navTitle].waitForExistence(timeout: 4), "\(step)：子页导航栏 \(navTitle) 应出现")
            XCTAssertFalse(mainConfirm.exists, "\(step)：子页挂载时底层核对主页应卸载（同容器互斥切换而非叠 modal）")
            XCTAssertFalse(app.buttons["close_review"].exists, "\(step)：子页挂载时底层 close_review 不应残留")
        }

        func closeSubpage(_ navTitle: String) {
            app.navigationBars[navTitle].buttons["关闭"].tap()
            XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
            XCTAssertTrue(mainConfirm.waitForExistence(timeout: 4) && mainConfirm.isHittable, "关闭子页后应恢复可交互的核对主页")
        }

        let targetRow = app.buttons["inline_archive_target"]
        XCTAssertTrue(targetRow.waitForExistence(timeout: 4))
        targetRow.tap()
        assertSubpageSwitchedInPlace("选择去向", step: "选择去向")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '留在待整理'")).firstMatch.exists)
        shot(app, "rule3_inline_archive_target_subpage")
        closeSubpage("选择去向")

        targetRow.tap()
        XCTAssertTrue(app.navigationBars["选择去向"].waitForExistence(timeout: 4))
        let editMeta = popoverItem(app, label: "修改名称 / 日期 / 医院…")
        XCTAssertTrue(editMeta.waitForExistence(timeout: 3))
        editMeta.tap()
        assertSubpageSwitchedInPlace("修改单据信息", step: "核对页内修改单据信息")
        shot(app, "rule3_inline_meta_edit_subpage")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
        XCTAssertTrue(mainConfirm.waitForExistence(timeout: 4) && mainConfirm.isHittable)

        let moreBtn = app.buttons["review_more_menu"]
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 3))
        moreBtn.tap()
        assertSubpageSwitchedInPlace("更多操作", step: "更多操作")
        closeSubpage("更多操作")

        let manualBtn = app.buttons["manual_add_candidate"]
        scrollUntilHittable(app, manualBtn)
        XCTAssertTrue(manualBtn.exists && manualBtn.isHittable)
        manualBtn.tap()
        assertSubpageSwitchedInPlace("手动补一条", step: "手动补一条")
        XCTAssertTrue(app.buttons["补一条检验指标"].exists)
        closeSubpage("手动补一条")

        let zoomBtn = app.buttons["review_zoom_original_button"]
        for _ in 0..<4 where !(zoomBtn.exists && zoomBtn.isHittable) { app.swipeDown() }
        XCTAssertTrue(zoomBtn.exists && zoomBtn.isHittable, "原图工具行放大对照按钮应可点")
        zoomBtn.tap()
        XCTAssertTrue(app.navigationBars["原件与识别对照"].waitForExistence(timeout: 4))
        XCTAssertFalse(mainConfirm.exists, "原件与识别对照应为同容器子页")
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
        XCTAssertTrue(mainConfirm.waitForExistence(timeout: 4) && mainConfirm.isHittable)
    }

    func testWeChatGuideInlineInsideCaptureReplacesMenu() {
        let app = launch(seed: "-UITestSeedVisitAttachBase")
        app.buttons["tab_add"].tap()
        let menuFromFiles = app.buttons["从文件导入"]
        XCTAssertTrue(menuFromFiles.waitForExistence(timeout: 5))
        let guideEntry = app.buttons["open_wechat_guide_from_capture"]
        XCTAssertTrue(guideEntry.waitForExistence(timeout: 5))

        guideEntry.tap()
        XCTAssertTrue(app.navigationBars["从微信聊天导入"].waitForExistence(timeout: 4))
        XCTAssertFalse(menuFromFiles.exists, "微信指引打开时底层录入菜单应卸载（同容器原地切换而非叠 sheet）")
        shot(app, "rule3_wechat_guide_inline_capture")

        app.buttons["wechat_guide_close"].tap()
        XCTAssertTrue(menuFromFiles.waitForExistence(timeout: 4), "关闭指引后应回到原录入面板")
        XCTAssertTrue(menuFromFiles.isHittable)
    }

    func testViewerMetaEditInlineReplacesViewerContentAndReturns() {
        let app = launch(seed: "-UITestSeedVisitAttachBase")
        let allFiles = app.buttons["home_unfiled_files_link"]
        XCTAssertTrue(allFiles.waitForExistence(timeout: 5))
        allFiles.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '已存血糖报告A'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.tap()
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 5))

        app.buttons["edit_from_viewer"].tap()
        let metaItem = popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型")
        XCTAssertTrue(metaItem.waitForExistence(timeout: 4))
        XCTAssertFalse(closeViewer.exists, "查看器动作选择列表打开时底层查看器主页不应同时挂载")
        metaItem.tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        XCTAssertFalse(closeViewer.exists, "修改单据信息内嵌时底层查看器主页不应同时挂载")
        shot(app, "rule3_viewer_inline_meta_edit")

        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["edit_from_viewer"].waitForExistence(timeout: 4))
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 4), "取消修改后应回到原查看器大图")
    }

    func testEncounterDetailDropsRepeatedInstructionsAndSavesInNavBar() {
        let app = launch(seed: "-UITestSeedCollectionsBase")
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home_encounter_card_'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.buttons["encounter_edit_info_button"].waitForExistence(timeout: 5))

        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_'"))
        let firstRow = rows.firstMatch
        scrollUntilHittable(app, firstRow)
        XCTAssertTrue(firstRow.waitForExistence(timeout: 3))
        for r in rows.allElementsBoundByIndex where r.exists {
            XCTAssertFalse(r.label.contains("点击查看原图"), "文件行不应重复查看原图教学文字：\(r.label)")
        }
        for header in app.staticTexts.allElementsBoundByIndex where header.exists && header.label.contains("费用汇总") {
            XCTAssertFalse(header.label.contains("点击可编辑"))
        }

        app.buttons["encounter_edit_info_button"].tap()
        let save = app.buttons["save_encounter_nav"]
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons.matching(identifier: "save_encounter_nav").count, 1, "编辑就诊表单主保存应只在导航栏一处")
        XCTAssertTrue(app.textFields["诊断"].exists, "门诊诊断输入框保留")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["encounter_edit_info_button"].waitForExistence(timeout: 4))
    }

    func testExpenseInlineDeleteConfirmationExpandsAndCancelsWithoutDialog() {
        let app = launch(seed: "-DemoMode")
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        app.buttons["费用与报销"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 4))

        let del = app.buttons.matching(NSPredicate(format: "label == '删除此费用记录'")).firstMatch
        scrollInBottomSheetUntilHittable(app, del)
        XCTAssertTrue(del.exists && del.isHittable, "半屏编辑费用弹窗内滑动后应能找到删除此费用记录按钮")
        del.tap()
        let confirmBtn = app.buttons["expense_delete_confirm_button"]
        XCTAssertTrue(confirmBtn.waitForExistence(timeout: 3), "点删除后应在表单内展开内联确认")
        XCTAssertTrue(app.navigationBars["编辑费用记录"].exists)
        XCTAssertEqual(app.alerts.count, 0, "内联删除确认不得弹 alert")
        XCTAssertTrue(app.staticTexts["确定删除这条费用记录吗？此操作不可恢复。"].exists)
        shot(app, "rule3_expense_inline_delete_confirm")

        let cancelInline = app.buttons["expense_delete_cancel_button"]
        scrollInBottomSheetUntilHittable(app, cancelInline, maxSwipes: 3)
        cancelInline.tap()
        XCTAssertFalse(confirmBtn.exists, "取消内联确认后应收起确认区")
        app.navigationBars["编辑费用记录"].buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '486.50'")).firstMatch.waitForExistence(timeout: 3), "取消删除不得删掉原费用")
    }

    func testObservationOriginalPreviewIsReadOnlyAndKeepsDraft() {
        let app = launch(seed: "-DemoMode")
        let indTab = app.buttons["指标"].firstMatch
        XCTAssertTrue(indTab.waitForExistence(timeout: 5))
        indTab.tap()
        let glucose = app.buttons.matching(NSPredicate(format: "label CONTAINS '空腹血糖'")).firstMatch
        XCTAssertTrue(glucose.waitForExistence(timeout: 4))
        glucose.tap()

        let histRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'observation_row_'"))
        XCTAssertTrue(histRows.firstMatch.waitForExistence(timeout: 5), "指标详情应有历史记录行")

        var openedEdit = false
        for idx in 0..<min(3, histRows.count) {
            let r = histRows.element(boundBy: idx)
            scrollUntilHittable(app, r, maxSwipes: 4)
            if r.exists && r.isHittable {
                r.tap()
                if app.navigationBars["指标记录与来源"].waitForExistence(timeout: 3) {
                    openedEdit = true
                    break
                }
            }
        }
        XCTAssertTrue(openedEdit, "点击历史行应打开指标记录编辑弹窗")

        let srcBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '查看原始单据'")).firstMatch
        if srcBtn.waitForExistence(timeout: 2) {
            let valueField = app.textFields["obs_edit_value_field"]
            if valueField.exists {
                valueField.tap()
                let cur = valueField.value as? String ?? ""
                valueField.typeText(String(repeating: "\u{8}", count: cur.count + 2) + "6.6")
                let kbDone = app.buttons["keyboard_dismiss_done"]
                if kbDone.waitForExistence(timeout: 2) && kbDone.isHittable { kbDone.tap() }
            }
            scrollInBottomSheetUntilHittable(app, srcBtn)
            srcBtn.tap()
            XCTAssertTrue(app.navigationBars["原始单据"].waitForExistence(timeout: 4))
            XCTAssertFalse(app.navigationBars["指标记录与来源"].exists, "原图预览打开时编辑表单卸载（同容器内嵌切换）")
            XCTAssertFalse(app.buttons["confirm_review_button"].exists, "编辑指标看原图不得弹出可确认归档的核对页")
            XCTAssertFalse(app.buttons["close_document_viewer"].exists)
            shot(app, "rule3_observation_readonly_original_preview")

            app.buttons["close_obs_original_preview"].tap()
            XCTAssertTrue(app.navigationBars["指标记录与来源"].waitForExistence(timeout: 4))
            if valueField.exists {
                XCTAssertEqual(valueField.value as? String, "6.6", "看完原图返回后未保存的输入草稿必须保留")
            }
        }
    }
}

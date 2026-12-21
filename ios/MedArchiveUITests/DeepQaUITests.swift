import XCTest

/// Goal 模式深查 UI 测试：嵌套弹窗跳转可靠性、核对草稿与元数据表单交叉覆盖、跨成员转移不混批。
@MainActor
final class DeepQaUITests: XCTestCase {
    private func launch(seedArgument: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", seedArgument,
        ]
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testGroupPlanDialogPeekOriginalReliablyOpensAndReturns() {
        let app = launch(seedArgument: "-UITestSeedMixedBatch20")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        app.buttons["open_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["分组归档总览"].waitForExistence(timeout: 5))

        // 点第一张可见单据卡片 -> confirmationDialog -> 「查看原图」
        let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cluster_doc_menu_'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 4) && chip.isHittable)
        chip.tap()

        let peekItem = app.buttons["查看原图"].firstMatch.exists ? app.buttons["查看原图"].firstMatch : app.descendants(matching: .any).matching(NSPredicate(format: "label == '查看原图' AND elementType == %@", NSNumber(value: XCUIElement.ElementType.button.rawValue))).firstMatch
        XCTAssertTrue(peekItem.waitForExistence(timeout: 4), "点单据卡片应弹出包含「查看原图」的操作面板")
        peekItem.tap()

        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 6), "从操作面板点「查看原图」必须真正打开全屏原件查看器，不能被弹窗关闭吞掉")
        shot(app, "QA-分组总览操作面板查看原图全屏打开")
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["分组归档总览"].waitForExistence(timeout: 4), "关闭原件后应回到分组归档总览")

        app.buttons["close_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
    }

    func testReviewTitleDraftThenMetaSheetEditKeepsLatestSavedTitle() {
        let app = launch(seedArgument: "-UITestSeedPrefillAttach")
        XCTAssertTrue(app.buttons["saved_confirm_review"].waitForExistence(timeout: 6))
        app.buttons["saved_confirm_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))

        let titleField = app.textFields["review_doc_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4))
        titleField.tap()
        titleField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        titleField.typeText("核对框草稿名")
        let kbDone = app.buttons["keyboard_dismiss_done"].firstMatch
        if kbDone.waitForExistence(timeout: 3) && kbDone.isHittable { kbDone.tap() }
        usleep(300_000)

        let target = app.buttons["inline_archive_target"]
        target.tap()
        let editItem = popoverItem(app, label: "修改名称 / 日期 / 医院…")
        XCTAssertTrue(editItem.waitForExistence(timeout: 3))
        editItem.tap()

        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        let metaTitle = app.textFields["doc_meta_title_field"]
        XCTAssertTrue(metaTitle.waitForExistence(timeout: 3))
        XCTAssertEqual(metaTitle.value as? String, "核对框草稿名", "打开修改信息表单前应先把核对框草稿落库，表单应看到最新草稿名")

        metaTitle.tap()
        metaTitle.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        metaTitle.typeText("表单保存的新名")
        let metaKbDone = app.buttons["keyboard_dismiss_done"].firstMatch
        if metaKbDone.waitForExistence(timeout: 2) && metaKbDone.isHittable { metaKbDone.tap() }
        app.buttons["save_doc_meta_button"].tap()

        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
        let backValue = app.textFields["review_doc_title_field"].value as? String
        XCTAssertEqual(backValue, "表单保存的新名", "从元数据表单返回后核对框不得残留旧草稿名，实际：\(String(describing: backValue))")

        app.buttons["confirm_review_button"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 8) || app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 3))
    }
}

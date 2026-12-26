import XCTest

@MainActor
final class SavedConfirmationRecheckUITests: XCTestCase {
    private func launchSeed(_ seed: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", seed,
        ]
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    func testConflictSavedMultiTitlesTrackSelectionAndPreviewDoesNotWrite() {
        let app = launchSeed("-UITestSeedSavedMultiConflict")
        let groupBtn = app.buttons["saved_group_organize"]
        let reviewBtn = app.buttons["saved_confirm_review"]
        let attachBtn = app.buttons["saved_attach_encounter"]
        XCTAssertTrue(groupBtn.waitForExistence(timeout: 6))

        // 初始 0 勾选：主按钮明示预览全部份数；核对指标为下方固定次级按钮且禁用
        XCTAssertEqual(groupBtn.label, "预览全部 2 份分组")
        XCTAssertTrue(groupBtn.isEnabled)
        XCTAssertEqual(reviewBtn.label, "核对指标")
        XCTAssertFalse(reviewBtn.isEnabled)
        XCTAssertFalse(attachBtn.isEnabled)
        XCTAssertTrue(groupBtn.frame.minY < reviewBtn.frame.minY, "文件去向主按钮必须在核对指标上方")

        let rowA = app.buttons["saved_attach_select_A0000001-0000-0000-0000-000000000031"]
        let rowB = app.buttons["saved_attach_select_A0000001-0000-0000-0000-000000000032"]
        XCTAssertTrue(rowA.exists && rowB.exists)

        rowA.tap()
        XCTAssertEqual(groupBtn.label, "预览所选 1 份分组", "勾选 1 份后主按钮明确只预览分组")
        XCTAssertTrue(reviewBtn.isEnabled)
        XCTAssertEqual(attachBtn.label, "添加到就诊")

        rowB.tap()
        XCTAssertEqual(groupBtn.label, "预览这 2 份分组", "全选 2 份后主按钮明确只预览分组")
        XCTAssertEqual(attachBtn.label, "添加到就诊（2 份）")

        rowA.tap()
        XCTAssertEqual(groupBtn.label, "预览所选 1 份分组")
        rowB.tap()
        XCTAssertEqual(groupBtn.label, "预览全部 2 份分组")
        XCTAssertFalse(reviewBtn.isEnabled, "退回零勾选后核对指标必须重新禁用，绝不回退整批")

        // 零勾选点「预览全部 2 份分组」：只打开分组预览，不写库、不弹撤销横幅
        groupBtn.tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["archive_plan_confirm_note"].label, "指标确认状态保持不变")
        app.buttons["close_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForNonExistence(timeout: 4))
        XCTAssertFalse(byId(app, "undo_attachment").exists, "仅预览未点「按分组添加」绝不能写入文件归属或产生撤销横幅")
    }

    func testNonConflictSavedMultiPrimaryIsOrganizeAndReviewIsSecondary() {
        let app = launchSeed("-UITestSeedPrefillAttach")
        let groupBtn = app.buttons["saved_group_organize"]
        let reviewBtn = app.buttons["saved_confirm_review"]
        XCTAssertTrue(groupBtn.waitForExistence(timeout: 6))
        XCTAssertEqual(groupBtn.label, "预览这 2 份分组", "多份非冲突默认全选时主按钮同样围绕预览分组命名")
        XCTAssertEqual(reviewBtn.label, "核对指标")
        XCTAssertTrue(reviewBtn.isEnabled)
        XCTAssertTrue(groupBtn.frame.minY < reviewBtn.frame.minY)

        let firstRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'saved_attach_select_'")).firstMatch
        XCTAssertTrue(firstRow.exists)
        firstRow.tap()
        XCTAssertEqual(groupBtn.label, "预览所选 1 份分组")
        XCTAssertTrue(reviewBtn.isEnabled, "选中 1 份后核对指标作用于所选 1 份且保持可点")
        XCTAssertTrue(app.buttons["saved_attach_encounter"].exists)
    }
}

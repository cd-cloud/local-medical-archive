import XCTest

/// 对照 docs/reviews/ios-test-plan-v0.2.66.md 的 TS-02 / TS-04 新增 UI 用例：
/// 使用 DEBUG 启动参数注入确定性数据场景，验证跨成员归属确认、混合导入摘要、连续分享队列与 4 张批量核对。
@MainActor
final class TestPlanFunctionalUITests: XCTestCase {
    private func launch(seedArgument: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", seedArgument,
        ]
        app.launch()
        return app
    }

    func testCrossMemberDuplicateDefaultsToOpenAndCorrectionRequiresConfirmation() {
        let app = launch(seedArgument: "-UITestSeedCrossMemberDuplicate")

        // 1. 跨成员重复默认展示归属说明与「查看已有原件」，纠正归属藏在次级菜单
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '这份文件已存在于「爸爸」的档案，本次未存到妈妈'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["saved_dup_open_owner_0"].exists, "默认应提供查看已有原件")
        XCTAssertTrue(app.buttons["saved_dup_correct_menu_0"].exists, "纠正归属应为次级入口")

        // 2. 打开纠正归属菜单并取消：原归属不变，确认页仍在
        app.buttons["saved_dup_correct_menu_0"].tap()
        let moveItem = app.buttons["saved_dup_move_0"]
        XCTAssertTrue(moveItem.waitForExistence(timeout: 3))
        moveItem.tap()
        let moveConfirm = app.buttons["saved_dup_move_confirm"].firstMatch
        XCTAssertTrue(moveConfirm.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '从「爸爸」移到「妈妈」'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '将一并转移指标 1 项、用药 1 项、费用 1 笔'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '原就诊关联将解除，需要重新关联就诊'")).firstMatch.exists)
        let cancelButtons = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'取消', 'Cancel'}"))
            .allElementsBoundByIndex
        if let cancel = cancelButtons.last, cancel.exists, cancel.isHittable {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        }
        XCTAssertTrue(moveConfirm.waitForNonExistence(timeout: 4), "取消后归属确认弹窗应关闭")
        XCTAssertTrue(done.waitForExistence(timeout: 3), "取消转移后确认页应保留且未发生移动")
        XCTAssertTrue(app.buttons["saved_dup_correct_menu_0"].exists)

        // 3. 再次进入并确认转移：切到妈妈名下并打开原件，首页出现妈妈待整理提醒
        app.buttons["saved_dup_correct_menu_0"].tap()
        XCTAssertTrue(moveItem.waitForExistence(timeout: 3))
        moveItem.tap()
        XCTAssertTrue(moveConfirm.waitForExistence(timeout: 3))
        moveConfirm.tap()
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 5), "转移成功后应打开原件查看器")
        XCTAssertTrue(app.navigationBars["共同化验单"].waitForExistence(timeout: 3))
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        let switcher = app.buttons["member_switcher"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 4))
        XCTAssertTrue(switcher.label.contains("妈妈"), "转移后应切到妈妈名下，实际：\(switcher.label)")
        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 4), "转移后的单据应进入妈妈的待整理")
    }

    func testMixedImportOutcomeShowsIssuesFirstAndHonestHeadline() {
        let app = launch(seedArgument: "-UITestSeedMixedOutcome")
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))

        // 1. 标题如实说明「已保存 + 未保存 + 已存在于他人档案」，不伪装整批成功
        XCTAssertTrue(app.staticTexts["妈妈已保存 1 份，另 1 份未保存，1 份已在爸爸档案"].exists)
        XCTAssertTrue(app.staticTexts["已存好的文件已在档案中；请先处理下方未保存或归属冲突的项目。"].exists)

        // 2. 失败与归属冲突明细置顶且可操作
        let failureText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '第 2 张照片：读取失败'")).firstMatch
        XCTAssertTrue(failureText.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["saved_retry_failed"].exists, "失败项应提供重新选择入口")
        let crossDupText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '本次未存到妈妈'")).firstMatch
        XCTAssertTrue(crossDupText.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["saved_dup_open_owner_0"].exists)
        XCTAssertTrue(app.buttons["saved_dup_correct_menu_0"].exists)
        XCTAssertLessThan(failureText.frame.minY, crossDupText.frame.minY, "失败项应排在归属冲突之前")

        // 3. 完成退出后首页最近保存只显示真正新增的那一份
        done.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '新增化验单'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testStitchedImportHeadlineReportsCombinedScreenshots() {
        let app = launch(seedArgument: "-UITestSeedStitchedOutcome")
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["3 张截图已合成 1 份，已保存到妈妈"].exists)
        XCTAssertTrue(app.staticTexts["原件已存好，可随时退出；稍后在首页「最近保存」查看。"].exists)
        XCTAssertTrue(app.buttons["saved_confirm_view"].exists)
        XCTAssertTrue(app.buttons["saved_confirm_review"].exists)
        XCTAssertFalse(app.buttons["saved_retry_failed"].exists, "纯成功批次不应显示失败重试入口")
        done.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '拼接长报告'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testConsecutiveShareBatchesQueueUntilPreviousSheetAndViewerClose() {
        let app = launch(seedArgument: "-UITestSeedQueuedShareBatches")
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))

        // 1. 第一批结果正常展示
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案 · 1 份"].exists)

        // 2. 点「查看原件」打开阅读器期间，第二批结果不得丢失也不得叠在阅读器上
        app.buttons["saved_confirm_view"].tap()
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 5))
        XCTAssertFalse(done.exists, "阅读器打开期间不应同时弹出下一批确认页")

        // 3. 关闭阅读器后，第二批（同成员重复 + 失败）依次弹出且明细完整
        closeViewer.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 6), "上一批阅读器关闭后应依次展示第二批结果")
        XCTAssertTrue(app.staticTexts["1 份已在妈妈档案 · 1 份未保存"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '第 2 张照片：读取失败'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["saved_dup_open_same_0"].exists, "同成员重复应提供打开已有原件")
        XCTAssertTrue(app.buttons["saved_retry_failed"].exists)
        done.tap()
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 4))
    }

    func testBatchReviewFourDocumentsConfirmsSequentiallyWithoutCrash() {
        let app = launch(seedArgument: "-UITestSeedBatchReview4")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["第 1 / 4 张"].waitForExistence(timeout: 4))

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(confirm.exists)
        XCTAssertTrue(confirm.label.contains("确认本张（还剩 3 张）"), "实际：\(confirm.label)")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 3 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 4 / 4 张"].waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.label.contains("确认并记为一次看病"), "最后一张应提示整批记为一次看病，实际：\(confirm.label)")
        confirm.tap()

        // 4 张连续确认完成：不闪退，回到首页并生成一条含 4 份单据的就诊
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        let archivedCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 份单据'")).firstMatch
        XCTAssertTrue(archivedCard.waitForExistence(timeout: 5), "4 张批量核对后应归档为同一次看病的 4 份单据")
    }
}

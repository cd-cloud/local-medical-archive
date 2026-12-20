import XCTest

/// 对照 docs/reviews/ios-test-plan-v0.2.66.md 的 TS-02 / TS-04 新增 UI 用例：
/// 使用 DEBUG 启动参数注入确定性数据场景，验证跨成员归属确认、混合导入摘要、连续分享队列与 4 张批量核对。
@MainActor
final class TestPlanFunctionalUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(seedArgument: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", seedArgument,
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
        XCTAssertEqual(done.label, "稍后整理")
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案"].exists)
        XCTAssertTrue(app.staticTexts["3 张截图已自动拼接为长报告，原件已存好"].exists)
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].exists, "纯成功页应提供可点原件缩略图")
        XCTAssertTrue(app.buttons["saved_attach_encounter"].exists)
        XCTAssertEqual(app.buttons["saved_attach_encounter"].label, "添加到就诊")
        XCTAssertFalse(app.buttons["saved_confirm_review"].exists, "纯成功页不再显示核对指标主按钮")
        XCTAssertFalse(app.buttons["saved_retry_failed"].exists, "纯成功批次不应显示失败重试入口")
        shot(app, "40-纯成功保存确认页")

        // 无就诊记录时，添加到就诊应突出「新建就诊」入口；取消则不建记录
        app.buttons["saved_attach_encounter"].tap()
        let newEncBtn = app.buttons["picker_new_encounter"]
        XCTAssertTrue(newEncBtn.waitForExistence(timeout: 4))
        shot(app, "41-无就诊时选就诊突出新建")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 4))
    }

    func testConsecutiveShareBatchesQueueUntilPreviousSheetAndViewerClose() {
        let app = launch(seedArgument: "-UITestSeedQueuedShareBatches")
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))

        // 1. 第一批结果正常展示
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案"].exists)

        // 2. 点原件缩略图打开阅读器期间，第二批结果不得丢失也不得叠在阅读器上
        app.buttons["saved_confirm_thumb_0"].tap()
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

    func testBatchReviewFourDocumentsConfirmsSequentiallyWithoutAutoArchiveOrCrash() {
        let app = launch(seedArgument: "-UITestSeedBatchReview4")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["第 1 / 4 张"].waitForExistence(timeout: 4))

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(confirm.exists)
        XCTAssertEqual(confirm.label, "确认并核对下一张")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 3 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 4 / 4 张"].waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.label, "确认指标", "最后一张应提示确认指标而非自动记为一次看病，实际：\(confirm.label)")
        shot(app, "48-批量核对解耦最后一张确认指标")
        confirm.tap()

        // 核对与归档解耦：4 张连续确认不闪退，不自动建就诊，4 份原件回到待整理
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '4 份单据'")).firstMatch.exists)
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 5), "核对后未归档文件应保留在待整理中，而不是自动新建就诊")

        // 从待整理直接把其中 1 份未归档文件添加到就诊（无需先核对）
        inboxBanner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        let firstAttach = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox_attach_'")).firstMatch
        XCTAssertTrue(firstAttach.waitForExistence(timeout: 3))
        firstAttach.tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["添加到哪次就诊？"].exists)
    }

    // MARK: - 文件添加到一次就诊 I1–I8 界面验收

    private func launchWithArgs(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"] + extra
        app.launch()
        return app
    }

    private func encounterDetailAnchor(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["encounter_add_files_button"]
    }

    private func openMomEndoEncounter(_ app: XCUIApplication) {
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS '市第一医院 · 内分泌科'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        for _ in 0..<5 {
            let barTop = app.buttons["tab_add"].exists ? app.buttons["tab_add"].frame.minY : app.frame.maxY - 60
            if card.exists && card.isHittable && card.frame.minY > 110 && card.frame.maxY < barTop - 8 { break }
            app.swipeUp()
        }
        card.tap()
        XCTAssertTrue(encounterDetailAnchor(app).waitForExistence(timeout: 6), "详情页应有常驻「加文件」直出按钮")
    }

    private func openEncounterAddFilesMenu(_ app: XCUIApplication) {
        let addFilesBtn = encounterDetailAnchor(app)
        XCTAssertTrue(addFilesBtn.waitForExistence(timeout: 6), "详情页应有直出「加文件」按钮")
        for _ in 0..<3 where !(addFilesBtn.exists && addFilesBtn.isHittable) {
            app.swipeDown()
        }
        XCTAssertTrue(addFilesBtn.isHittable, "「加文件」按钮滑入屏幕后应可直接点击")
        addFilesBtn.tap()
        XCTAssertTrue(app.staticTexts["encounter_add_target_label"].waitForExistence(timeout: 4))
    }

    private func backToHome(_ app: XCUIApplication) {
        for _ in 0..<4 {
            if app.buttons["home_search_capsule"].waitForExistence(timeout: 1) { return }
            let back = app.buttons["BackButton"].firstMatch
            if back.exists, back.isHittable { back.tap() } else { break }
        }
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 4), "应能逐层返回到首页时间线")
    }

    private func dismissKeyboardInPickerIfNeeded(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let returnKey = keyboard.buttons.matching(NSPredicate(
            format: "identifier IN {'Search', 'search', 'Return', 'return', 'Done', 'done', 'Go'} OR label IN {'搜索', 'Search', 'search', '完成', 'Done', 'return', 'Return'}"
        )).firstMatch
        if returnKey.exists {
            returnKey.tap()
            if keyboard.waitForNonExistence(timeout: 2) { return }
        }
        let navBar = app.navigationBars["添加到哪次就诊？"]
        let titleText = navBar.staticTexts["添加到哪次就诊？"]
        if titleText.exists {
            titleText.tap()
            if keyboard.waitForNonExistence(timeout: 2) { return }
        }
        let closeSearchBtn = navBar.buttons["关闭"]
        if keyboard.exists, closeSearchBtn.exists {
            closeSearchBtn.tap()
            _ = keyboard.waitForNonExistence(timeout: 3)
        }
    }

    private func pickExistingEndoInPicker(_ app: XCUIApplication) {
        let endoRow = app.buttons["encounter_picker_row_B0000000-0000-0000-0000-000000000001"]
        let pickerBar = app.navigationBars["添加到哪次就诊？"]
        XCTAssertTrue(endoRow.waitForExistence(timeout: 6), "选就诊页应列出内分泌科就诊")
        dismissKeyboardInPickerIfNeeded(app)
        endoRow.tap()
        if pickerBar.waitForNonExistence(timeout: 3) { return }
        let errorText = app.staticTexts["attach_encounter_error"]
        if errorText.exists {
            XCTFail("添加到就诊失败：\(errorText.label)")
            return
        }
        if endoRow.exists {
            dismissKeyboardInPickerIfNeeded(app)
            endoRow.tap()
        }
        XCTAssertTrue(pickerBar.waitForNonExistence(timeout: 4), "选择内分泌科后选就诊弹窗应关闭（若未关闭说明行点按未生效）")
    }

    func testI2ViewerAttachPicksCorrectDepartmentAmongSameDaySameHospital() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        let recentRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '已存血糖报告A'")).firstMatch
        XCTAssertTrue(recentRow.waitForExistence(timeout: 6))
        recentRow.tap()

        let attachBtn = app.buttons["viewer_attach_encounter"]
        XCTAssertTrue(attachBtn.waitForExistence(timeout: 5), "未归档文件原件页应显示「添加到就诊」")
        attachBtn.tap()

        XCTAssertTrue(app.navigationBars["添加到哪次就诊？"].waitForExistence(timeout: 4))
        let endoRow = app.buttons["encounter_picker_row_B0000000-0000-0000-0000-000000000001"]
        let eyeRow = app.buttons["encounter_picker_row_B0000000-0000-0000-0000-000000000002"]
        XCTAssertTrue(endoRow.waitForExistence(timeout: 3) && eyeRow.exists, "同院同日不同科室两行都应可见")
        shot(app, "42-选就诊按科室区分")

        // 支持按科室搜索缩小目标
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists)
        search.tap()
        search.typeText("眼科")
        XCTAssertTrue(eyeRow.waitForExistence(timeout: 3))
        XCTAssertFalse(endoRow.exists, "搜索眼科时内分泌科行应被过滤")

        search.tap()
        let clearBtn = app.buttons["清除文本"]
        if clearBtn.waitForExistence(timeout: 2) { clearBtn.tap() } else {
            search.typeText(XCUIKeyboardKey.delete.rawValue)
            search.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        XCTAssertTrue(endoRow.waitForExistence(timeout: 3))
        dismissKeyboardInPickerIfNeeded(app)

        // 改选内分泌科行
        pickExistingEndoInPicker(app)
        XCTAssertTrue(app.staticTexts["本次就诊的文件（1）"].waitForExistence(timeout: 6), "添加后应打开目标内分泌科就诊并看到文件")
        XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-000000000021"].exists)
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 4), "添加后应提供撤销入口")
        shot(app, "43-添加后目标就诊与高亮撤销")

        // 撤销后眼科与内分泌科都恢复原状，不新增就诊记录
        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(encounterDetailAnchor(app).waitForExistence(timeout: 4), "撤销后文件移出，内分泌科回到 0 份文件，直出按钮仍在")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let eyeCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '市第一医院 · 眼科' AND label CONTAINS '1 份单据'")).firstMatch
        XCTAssertTrue(eyeCard.waitForExistence(timeout: 4), "眼科原有 1 份单据不受影响，就诊总数不变")
    }

    func testI3InboxRecentAndSearchAllAttachUnreviewedAndFailedDocsByCurrentViewerID() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])

        // 路径 1：待整理直接添加「识别失败原件B」（未核对 + 识别失败）
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 6))
        inboxBanner.tap()
        let failedAttach = app.buttons["inbox_attach_B0000000-0000-0000-0000-000000000022"]
        XCTAssertTrue(failedAttach.waitForExistence(timeout: 4), "识别失败原件也必须有直接「添加到就诊」按钮")
        failedAttach.tap()
        pickExistingEndoInPicker(app)
        XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-000000000022"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "添加到就诊不得自动弹核对页")
        let dismissBanner = app.buttons["undo_banner_dismiss"]
        XCTAssertTrue(dismissBanner.waitForExistence(timeout: 5))
        dismissBanner.tap()

        // 路径 2：最近保存打开阅读器，左右翻页后按「当前显示文件 ID」添加
        backToHome(app)
        let titleToID: [String: String] = [
            "已存血糖报告A": "B0000000-0000-0000-0000-000000000021",
            "中医院处方单C": "B0000000-0000-0000-0000-000000000023",
        ]
        let recentAny = app.buttons.matching(NSPredicate(format: "label CONTAINS '已存血糖报告A' OR label CONTAINS '中医院处方单C'")).firstMatch
        XCTAssertTrue(recentAny.waitForExistence(timeout: 4))
        recentAny.tap()
        XCTAssertTrue(app.buttons["close_document_viewer"].waitForExistence(timeout: 4))
        let pageIndicator = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label CONTAINS ' 份 · 左右滑动切换'")).firstMatch
        XCTAssertTrue(pageIndicator.waitForExistence(timeout: 3))
        let beforePage = pageIndicator.label
        app.windows.firstMatch.swipeLeft()
        _ = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label != %@", beforePage)).firstMatch.waitForExistence(timeout: 3)

        var matchedID: String?
        for _ in 0..<5 {
            let navTitle = app.navigationBars.firstMatch.identifier
            if let hit = titleToID.first(where: { navTitle.contains($0.key) })?.value {
                matchedID = hit
                break
            }
            app.windows.firstMatch.swipeLeft()
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertNotNil(matchedID, "翻页后应能找到未归档文件页，实际标题：\(app.navigationBars.firstMatch.identifier)")
        app.buttons["viewer_attach_encounter"].tap()
        pickExistingEndoInPicker(app)
        XCTAssertTrue(app.buttons["encounter_doc_row_\(matchedID!)"].waitForExistence(timeout: 5), "翻页后必须添加当前显示的那一份原件")

        // 路径 3：搜索找到另一份未归档文件并添加
        backToHome(app)
        app.buttons["home_search_capsule"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        let searchWord = matchedID == "B0000000-0000-0000-0000-000000000021" ? "中医院" : "血糖"
        let expectSuffix = matchedID == "B0000000-0000-0000-0000-000000000021" ? "0023" : "0021"
        field.typeText(searchWord)
        let resultRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", searchWord == "中医院" ? "中医院处方单C" : "已存血糖报告A")).firstMatch
        XCTAssertTrue(resultRow.waitForExistence(timeout: 5))
        resultRow.tap()
        XCTAssertTrue(app.buttons["viewer_attach_encounter"].waitForExistence(timeout: 4))
        app.buttons["viewer_attach_encounter"].tap()
        pickExistingEndoInPicker(app)
        XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-00000000\(expectSuffix)"].waitForExistence(timeout: 5))
    }

    func testI4UnfiledPickerMultiSelectUndoAndReAddKeepsOriginalIDs() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openMomEndoEncounter(app)
        shot(app, "51-单入口空就诊详情新排布")

        openEncounterAddFilesMenu(app)
        XCTAssertTrue(app.staticTexts["encounter_add_target_label"].waitForExistence(timeout: 4))
        let targetText = app.staticTexts["encounter_add_target_label"].label
        XCTAssertTrue(targetText.contains("妈妈") && targetText.contains("内分泌科"), "菜单顶部应显示目标成员与科室，实际：\(targetText)")
        XCTAssertTrue(app.buttons["encounter_add_scan"].exists)
        XCTAssertTrue(app.buttons["pick_saved_documents"].exists)
        app.buttons["encounter_add_library"].tap()
        XCTAssertTrue(app.buttons["encounter_add_photos"].waitForExistence(timeout: 2) && app.buttons["encounter_add_file"].exists)
        shot(app, "44-就诊添加文件菜单展开相册文件")

        app.buttons["pick_saved_documents"].tap()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 4))
        for suffix in ["0021", "0022", "0023"] {
            XCTAssertTrue(app.buttons["unfiled_row_B0000000-0000-0000-0000-00000000\(suffix)"].exists)
        }
        XCTAssertFalse(app.buttons["unfiled_row_B0000000-0000-0000-0000-000000000011"].exists, "已属眼科的文件不应出现在已存选择器")
        XCTAssertFalse(app.buttons["unfiled_row_B0000000-0000-0000-0000-000000000024"].exists, "爸爸的文件绝不能出现在妈妈的选择器")

        // 预览原件后返回选择器：选择器内的纯预览不叠出「添加到就诊/所属就诊」操作栏，避免三层弹窗
        app.buttons["unfiled_preview_B0000000-0000-0000-0000-000000000022"].tap()
        XCTAssertTrue(app.buttons["close_document_viewer"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["viewer_attach_encounter"].exists, "选择器内预览不应再叠出添加到就诊按钮")
        XCTAssertFalse(app.buttons["viewer_open_encounter"].exists)
        app.buttons["close_document_viewer"].tap()

        for suffix in ["0021", "0022", "0023"] {
            app.buttons["unfiled_row_B0000000-0000-0000-0000-00000000\(suffix)"].tap()
        }
        let confirm = app.buttons["unfiled_picker_confirm"]
        XCTAssertEqual(confirm.label, "添加 3 份到本次就诊")
        shot(app, "45-从已存文件选择多选")
        confirm.tap()

        XCTAssertTrue(app.staticTexts["本次就诊的文件（3）"].waitForExistence(timeout: 5))
        for suffix in ["0021", "0022", "0023"] {
            XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-00000000\(suffix)"].exists)
        }

        // 撤销：3 份全部回到待整理，就诊本身保留
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 3))
        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["本次就诊的文件（3）"].exists)
        XCTAssertTrue(encounterDetailAnchor(app).exists, "移出后常驻直出按钮仍在")
        XCTAssertTrue(app.staticTexts["encounter_empty_docs_hint"].exists)

        // 重新添加：原件 ID 与数量完全不变
        openEncounterAddFilesMenu(app)
        app.buttons["pick_saved_documents"].tap()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 4))
        for suffix in ["0021", "0022", "0023"] {
            app.buttons["unfiled_row_B0000000-0000-0000-0000-00000000\(suffix)"].tap()
        }
        app.buttons["unfiled_picker_confirm"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（3）"].waitForExistence(timeout: 5))
        for suffix in ["0021", "0022", "0023"] {
            XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-00000000\(suffix)"].exists)
        }
        app.buttons["undo_banner_dismiss"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.waitForExistence(timeout: 2), "3 份全部归入后妈妈待整理清零")
    }

    func testI6CancelEncounterFilePickerDoesNotLeakTargetToHomeCapture() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openMomEndoEncounter(app)

        openEncounterAddFilesMenu(app)
        XCTAssertTrue(app.buttons["encounter_add_scan"].waitForExistence(timeout: 3))
        app.buttons["encounter_add_scan"].tap()

        // 模拟器不支持相机时会回退到系统文件选择器（菜单收起+延迟拉起约 1s，必须显式等它出现再关）。
        // 系统文件选择器文案随模拟器语言变化（英文系统标签是 Browse 而非「浏览」），优先用系统稳定标识 DOC.browsingModeTabBar。
        let pickerMarker = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'DOC.browsingModeTabBar' OR label IN {'浏览', 'Browse'}"
        )).firstMatch
        let pickerAppeared = pickerMarker.waitForExistence(timeout: 10)
        XCTAssertTrue(pickerAppeared, "模拟器不支持扫描时应回退弹出系统文件选择器")
        if pickerAppeared {
            sleep(1)
            let cancelPred = NSPredicate(format: "label IN {'取消', 'Cancel'}")
            for _ in 0..<4 {
                if !pickerMarker.exists { break }
                let hittableCancels = app.buttons.matching(cancelPred).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
                if let c = hittableCancels.last {
                    c.tap()
                } else {
                    let anyCancel = app.buttons.matching(cancelPred).firstMatch
                    if anyCancel.exists { anyCancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
                }
                sleep(1)
            }
            XCTAssertTrue(pickerMarker.waitForNonExistence(timeout: 5), "系统文件选择器取消后必须真正关闭")
        }
        XCTAssertTrue(encounterDetailAnchor(app).waitForExistence(timeout: 5), "取消选择后应回到原就诊详情")
        XCTAssertFalse(app.navigationBars["核对单据"].exists)

        // 回到首页点底部「+」：必须是普通全局录入面板，绝不继承上次就诊目标
        for _ in 0..<5 {
            if app.buttons["tab_add"].exists { break }
            let navBack = app.navigationBars.buttons.element(boundBy: 0)
            let back = (navBack.exists && navBack.isHittable) ? navBack : app.buttons["BackButton"].firstMatch
            if back.exists && back.isHittable { back.tap() }
            sleep(1)
        }
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 4))
        app.buttons["tab_add"].tap()
        XCTAssertTrue(app.staticTexts["添加就诊或单据"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["encounter_add_target_label"].exists)
        app.buttons["close_capture_sheet"].tap()
    }

    func testConflictBatchReviewHidesArchiveToVisitButtonAndKeepsFilesUnfiled() {
        let app = launch(seedArgument: "-UITestSeedConflictReview2")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        let target = app.buttons["inline_archive_target"]
        XCTAssertTrue(target.waitForExistence(timeout: 4))
        XCTAssertTrue(target.label.contains("先分开保存"), "跨日跨院冲突批次默认去向应为分开保存，实际：\(target.label)")
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists, "去向为留在待整理时不得显示承诺归档到就诊的按钮")

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertEqual(confirm.label, "确认并核对下一张")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists)
        confirm.tap()

        // 核对完成只确认指标，两份文件均留在待整理、不新建就诊
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5))
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '2 份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '份单据' AND label CONTAINS '门诊'")).firstMatch.exists)
    }

    func testI7SavedConfirmationConflictDefaultsUnselectedAndNewEncounterCancelOrSave() {
        let app = launchWithArgs(["-UITestSeedSavedMultiConflict"])
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["saved_confirm_thumb_1"].exists)
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案"].exists)
        XCTAssertTrue(app.staticTexts["saved_attach_conflict_hint"].exists)
        let attachBtn = app.buttons["saved_attach_encounter"]
        XCTAssertTrue(attachBtn.exists)
        XCTAssertFalse(attachBtn.isEnabled, "日期/医院冲突时默认不勾选，主按钮应禁用直到用户明确勾选")
        shot(app, "46-跨日多份默认不勾选冲突提示")

        let rowA = app.buttons["saved_attach_select_A0000001-0000-0000-0000-000000000031"]
        let rowB = app.buttons["saved_attach_select_A0000001-0000-0000-0000-000000000032"]
        XCTAssertTrue(rowA.exists && rowB.exists)
        rowA.tap()
        XCTAssertEqual(attachBtn.label, "添加到就诊")
        XCTAssertTrue(attachBtn.isEnabled)
        rowB.tap()
        XCTAssertEqual(attachBtn.label, "添加到就诊（2 份）")

        attachBtn.tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))

        // 先点新建 -> 取消：不创建任何新就诊
        app.buttons["picker_new_encounter"].tap()
        XCTAssertTrue(app.buttons["新建并添加"].waitForExistence(timeout: 4))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4), "取消新建后应回到选就诊页且未建记录")

        // 再点新建 -> 新建并添加：只建 1 次并加入 2 份
        app.buttons["picker_new_encounter"].tap()
        let submit = app.buttons["新建并添加"]
        XCTAssertTrue(submit.waitForExistence(timeout: 4))
        submit.tap()

        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6), "新建并添加后应直接看到 2 份文件")
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 4))

        // 撤销本次新建就诊关联：文件回待整理，新建就诊保留并提示
        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件"].waitForExistence(timeout: 4))
        XCTAssertTrue(encounterDetailAnchor(app).exists, "新建就诊本身保留，仅移出文件，直出按钮仍在")
    }

    func testI8LargeDynamicTypeAndBackgroundReopenKeepAddFlowUsable() {
        let app = launchWithArgs([
            "-UITestSeedVisitAttachBase",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
        ])
        openMomEndoEncounter(app)
        openEncounterAddFilesMenu(app)
        let savedEntry = app.buttons["pick_saved_documents"]
        XCTAssertTrue(savedEntry.waitForExistence(timeout: 4))
        if !savedEntry.isHittable { app.swipeUp() }
        XCTAssertTrue(savedEntry.isHittable, "大字体下「从已存文件选择」必须可读可点")
        savedEntry.tap()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 4))

        // 退后台再回来：选择器状态与归属目标保持
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.0)
        app.activate()
        XCTAssertTrue(app.navigationBars["选择已存文件"].waitForExistence(timeout: 5))

        app.buttons["unfiled_row_B0000000-0000-0000-0000-000000000021"].tap()
        app.buttons["unfiled_picker_confirm"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（1）"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["encounter_doc_row_B0000000-0000-0000-0000-000000000021"].exists)
    }

    func testNewEncounterPrefillsOnlyConfidentOCRAndSelectsExamType() {
        let app = launch(seedArgument: "-UITestSeedPrefillAttach")
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].waitForExistence(timeout: 6))
        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()

        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["encounter_group_exam"].waitForExistence(timeout: 3))
        let examOption = app.buttons["encounter_kind_option_exam"]
        XCTAssertTrue(examOption.waitForExistence(timeout: 3))
        XCTAssertTrue(examOption.isSelected, "检验报告候选类型应高把握预填为医院检查检验")
        XCTAssertFalse(app.buttons["encounter_group_hospital"].isSelected)

        let dateSwitch = app.switches["已知就诊日期"]
        XCTAssertTrue(dateSwitch.waitForExistence(timeout: 3))
        XCTAssertEqual(dateSwitch.value as? String, "1")
        let hospField = app.textFields["医院或检查机构"]
        XCTAssertTrue(hospField.waitForExistence(timeout: 3))
        XCTAssertEqual(hospField.value as? String, "市第一医院")
        XCTAssertFalse(app.textFields["科室"].exists, "检查检验不适用科室，不应显示科室输入框")
        XCTAssertFalse(app.textFields["就诊摘要"].exists)
        XCTAssertTrue(app.textFields["检查结果"].exists, "检查检验的「诊断」应改为「检查结果」")
        shot(app, "49-OCR高把握预填新建就诊")

        // 键盘上方常驻「收起键盘」按钮：点一下即可收起中文/文本键盘
        hospField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 3), "键盘上方应显示「收起键盘」按钮")
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "点「收起键盘」后键盘应立即收起")

        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["检查检验"].waitForExistence(timeout: 5))

        // 检查检验就诊下的单据类型菜单只显示 5 个常用类型 + 更多子菜单，不再平铺 11 项
        let badge = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        badge.tap()
        for label in ["检验报告", "检查/影像报告", "病理报告", "发票/费用清单", "其他"] {
            XCTAssertTrue(popoverItem(app, label: label).waitForExistence(timeout: 3), "检查检验常用类型应包含：\(label)")
        }
        XCTAssertTrue(popoverItem(app, id: "doc_kind_more_menu").exists)
        XCTAssertFalse(popoverItem(app, label: "门诊病历").exists, "门诊病历应收进「更多单据类型」而非平铺")
        XCTAssertFalse(popoverItem(app, label: "医嘱/处方").exists, "医嘱/处方应收进「更多单据类型」而非平铺")
        shot(app, "54-检查检验就诊类型菜单精简")

        popoverItem(app, id: "doc_kind_more_menu").tap()
        XCTAssertTrue(popoverItem(app, label: "门诊病历").waitForExistence(timeout: 3), "更多子菜单展开后低频类型仍可选")
        popoverItem(app, label: "医嘱/处方").tap()
        XCTAssertTrue(app.buttons["单据类型：医嘱/处方，点按修改"].waitForExistence(timeout: 4), "从更多子菜单选类型后徽标应立即更新")
    }

    func testNewEncounterLowConfidenceLeavesBlankAndAllowsExamCenterChoice() {
        let app = launch(seedArgument: "-UITestSeedPrefillUnknown")
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].waitForExistence(timeout: 6))
        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()

        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        let dateSwitch = app.switches["已知就诊日期"]
        XCTAssertTrue(dateSwitch.waitForExistence(timeout: 3))
        XCTAssertEqual(dateSwitch.value as? String, "0", "多份单据日期冲突时不得拿今天兜底")
        XCTAssertFalse(app.buttons["日期选择器"].exists)
        let hospField = app.textFields["医院"]
        XCTAssertTrue(hospField.waitForExistence(timeout: 3))
        let hospValue = hospField.value as? String ?? ""
        XCTAssertTrue(hospValue.isEmpty || hospValue == "医院", "垃圾医院候选不得预填，实际值：\(hospValue)")
        XCTAssertTrue(app.buttons["encounter_group_hospital"].isSelected)
        XCTAssertTrue(app.buttons["encounter_kind_option_outpatient"].isSelected)
        XCTAssertTrue(app.textFields["科室"].exists, "医院就医仍保留科室字段")
        XCTAssertTrue(app.textFields["诊断"].exists)

        app.buttons["encounter_group_exam"].tap()
        XCTAssertTrue(app.buttons["encounter_kind_option_exam"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["encounter_kind_option_exam"].isSelected, "切到检查检验组默认选中医院检查检验")
        XCTAssertFalse(app.textFields["科室"].exists)
        app.buttons["encounter_kind_option_checkup"].tap()
        XCTAssertTrue(app.buttons["encounter_kind_option_checkup"].isSelected)
        XCTAssertFalse(app.buttons["encounter_kind_option_exam"].isSelected)
        XCTAssertTrue(app.textFields["体检中心"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.textFields["就诊摘要"].exists, "体检不显示就诊摘要")
        let resultField = app.textFields["检查结果"]
        XCTAssertTrue(resultField.waitForExistence(timeout: 2), "体检的「诊断」改为「检查结果」")
        shot(app, "50-检查检验二级选项卡与低把握不预填")

        resultField.tap()
        resultField.typeText("未见明显异常")
        if app.keyboards.firstMatch.exists {
            let kbDone = app.buttons["keyboard_dismiss_done"]
            if kbDone.waitForExistence(timeout: 2) { kbDone.tap() }
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
        }
        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["体检"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["未见明显异常"].waitForExistence(timeout: 4), "填入的检查结果应保存并展示在体检详情页")
        XCTAssertTrue(app.buttons["encounter_add_result_button"].exists)
        XCTAssertEqual(app.buttons["encounter_add_result_button"].label, "补充结果")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "encounter_checkup_compare_link").firstMatch.exists, "体检详情应保留「与既往体检对比」入口")
    }

    func testInboxBatchSelectReviewAllAndAddedTimeLayout() {
        let app = launch(seedArgument: "-UITestSeedInboxManage")
        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 6))
        banner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))

        // 1. 按添加日期分组、显示每份添加时间，去掉「未分类」标签与「未定日期 · 未知医院」分组头
        XCTAssertTrue(app.staticTexts["今天添加"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["昨天添加"].exists)
        XCTAssertFalse(app.staticTexts["未定日期 · 未知医院"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '未分类'")).firstMatch.exists)
        for suffix in 1...4 {
            let id = String(format: "C0000000-0000-0000-0000-%012d", suffix)
            let timeLabel = app.staticTexts["inbox_added_time_\(id)"]
            XCTAssertTrue(timeLabel.exists, "第 \(suffix) 份应显示添加时间")
            XCTAssertTrue(timeLabel.label.hasSuffix(" 添加"), "添加时间格式应可读，实际：\(timeLabel.label)")
        }

        // 2. 「全部核对」一次进入连续核对 4 张，中途不退出核对页，最后一张自动关闭且不自动归档
        app.buttons["inbox_review_all"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第 1 / 4 张"].waitForExistence(timeout: 4))
        let confirm = app.buttons["confirm_review_button"]
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 4 张"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["核对单据"].exists, "核对完第 1 张不应退回列表")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 3 / 4 张"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["核对单据"].exists)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 4 / 4 张"].waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6), "最后一张确认后应自动关闭核对页")
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        shot(app, "52-待整理全部核对后按添加时间分组无未分类标签")

        // 3. 「批量添加」默认全选，支持单卡勾选/取消与全选切换
        app.buttons["inbox_batch_select_enter"].tap()
        let confirmBatch = app.buttons["inbox_batch_attach_confirm"]
        XCTAssertTrue(confirmBatch.waitForExistence(timeout: 3))
        XCTAssertEqual(confirmBatch.label, "添加到就诊（4）")

        let id2 = "C0000000-0000-0000-0000-000000000002"
        let id3 = "C0000000-0000-0000-0000-000000000003"
        let id4 = "C0000000-0000-0000-0000-000000000004"
        app.buttons["inbox_select_card_\(id4)"].tap()
        XCTAssertEqual(confirmBatch.label, "添加到就诊（3）")
        XCTAssertFalse(app.buttons["inbox_select_card_\(id4)"].isSelected)

        app.buttons["inbox_select_all_toggle"].tap()
        XCTAssertEqual(confirmBatch.label, "添加到就诊（4）")
        app.buttons["inbox_select_all_toggle"].tap()
        XCTAssertEqual(confirmBatch.label, "添加到就诊（0）")
        XCTAssertFalse(confirmBatch.isEnabled)

        app.buttons["inbox_select_card_\(id2)"].tap()
        app.buttons["inbox_select_card_\(id3)"].tap()
        XCTAssertEqual(confirmBatch.label, "添加到就诊（2）")
        XCTAssertTrue(app.buttons["inbox_select_card_\(id2)"].isSelected)
        XCTAssertFalse(app.buttons["inbox_select_card_\(id4)"].isSelected)
        shot(app, "53-待整理勾选批量添加")

        // 4. 只把勾选的 2 份新建就诊并加入，未勾选的 2 份仍留在待整理
        confirmBatch.tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()
        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["encounter_doc_row_\(id2)"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["encounter_doc_row_\(id3)"].exists)
        XCTAssertFalse(app.buttons["encounter_doc_row_\(id4)"].exists)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["inbox_attach_C0000000-0000-0000-0000-000000000001"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["inbox_attach_\(id4)"].exists)
        XCTAssertTrue(app.buttons["inbox_attach_\(id2)"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["inbox_attach_\(id3)"].waitForNonExistence(timeout: 3))
    }

    func testDirectButtonsRecordResultEditInfoAndDocumentRename() {
        let app = launch(seedArgument: "-UITestSeedPrefillAttach")
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].waitForExistence(timeout: 6))
        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()
        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))

        // 1. 无下拉菜单与右上角圆钮：常用操作全部是摘要卡片内一眼可见、直接可点的按钮
        XCTAssertFalse(app.buttons["就诊管理"].exists)
        XCTAssertFalse(app.buttons["encounter_add_summary"].exists, "补充结果区已改为直出按钮，不再是点击弹出的菜单")
        XCTAssertFalse(app.buttons["encounter_add_files"].exists)
        let rowIDs = ["encounter_add_result_button", "encounter_add_files_button", "encounter_add_expense_button", "encounter_add_medication_button"]
        for id in rowIDs {
            let btn = app.buttons[id]
            XCTAssertTrue(btn.waitForExistence(timeout: 4), "直出按钮应直接可见：\(id)")
            XCTAssertTrue(btn.isHittable, "直出按钮无需展开菜单即可点击：\(id)")
        }
        let resultBtn = app.buttons["encounter_add_result_button"]
        XCTAssertEqual(resultBtn.label, "补充结果")
        XCTAssertEqual(app.buttons["encounter_add_files_button"].label, "加文件")
        let minYs = rowIDs.map { app.buttons[$0].frame.minY }
        let minXs = rowIDs.map { app.buttons[$0].frame.minX }
        for y in minYs {
            XCTAssertEqual(y, minYs[0], accuracy: 1.0, "四个直出按钮必须在同一行，不要分两行")
        }
        for idx in 1..<minXs.count {
            XCTAssertGreaterThan(minXs[idx], minXs[idx - 1], "四个按钮应从左到右依次排开")
        }
        let editInfoBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editInfoBtn.exists && editInfoBtn.isHittable, "标题行右侧应有可直接点击的「编辑信息」")
        shot(app, "56-就诊详情四个直出按钮")

        // 2. 点「补充检查结果」直达轻量速记页（不经过菜单，也不是完整编辑表单）
        resultBtn.tap()
        XCTAssertTrue(app.navigationBars["记录检查结果"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["encounter_group_exam"].exists, "速记检查结果不应打开完整编辑表单")
        XCTAssertFalse(app.textFields["医院或检查机构"].exists)
        let resultField = app.textFields["quick_summary_result_field"]
        XCTAssertTrue(resultField.waitForExistence(timeout: 2))
        resultField.tap()
        resultField.typeText("传染四项未见异常")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 2))
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        app.buttons["save_quick_summary"].tap()
        XCTAssertTrue(app.navigationBars["记录检查结果"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["传染四项未见异常"].waitForExistence(timeout: 4))
        XCTAssertTrue(encounterDetailAnchor(app).waitForExistence(timeout: 3), "填入结果后直出操作按钮仍在")

        // 3. 编辑信息、记费用、记用药、记指标各自一键直达对应弹窗，取消后回到详情
        app.buttons["encounter_edit_info_button"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.staticTexts["传染四项未见异常"].waitForExistence(timeout: 3))

        app.buttons["encounter_add_expense_button"].tap()
        XCTAssertTrue(app.navigationBars["录入费用"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["录入费用"].waitForNonExistence(timeout: 3))

        app.buttons["encounter_add_medication_button"].tap()
        XCTAssertTrue(app.navigationBars["记一种用药"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["记一种用药"].waitForNonExistence(timeout: 3))

        // 4. 单据行内「重命名」：自定义名称保存后在列表与阅读器同步显示，且类型徽标保留
        let renameBtn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_rename_'")).firstMatch
        XCTAssertTrue(renameBtn.waitForExistence(timeout: 4))
        renameBtn.tap()
        XCTAssertTrue(app.navigationBars["重命名单据"].waitForExistence(timeout: 3))
        let nameField = app.textFields["document_rename_input"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30))
        nameField.typeText("查血传染四项")
        app.buttons["save_document_rename"].tap()
        XCTAssertTrue(app.navigationBars["重命名单据"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["查血传染四项"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch.exists)
        shot(app, "58-单据重命名与检查结果展示")

        let rowBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS '查血传染四项'")).firstMatch
        if rowBtn.waitForExistence(timeout: 3) { rowBtn.tap() } else { app.staticTexts["查血传染四项"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["share_original_doc"].waitForExistence(timeout: 4))
        app.buttons["edit_from_viewer"].tap()
        let metaMenu = popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型")
        XCTAssertTrue(metaMenu.waitForExistence(timeout: 3))
        metaMenu.tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 3))
        let metaName = app.textFields["doc_meta_title_field"]
        XCTAssertTrue(metaName.waitForExistence(timeout: 2))
        XCTAssertEqual(metaName.value as? String, "查血传染四项")
        app.buttons["save_doc_meta_button"].tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForNonExistence(timeout: 3))
        app.buttons["close_document_viewer"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["查血传染四项"].exists, "保存单据信息后自定义名称仍在")
        XCTAssertTrue(app.buttons["单据类型：未分类，点按修改"].firstMatch.exists, "只改名保存不得把未分类单据静默改成「其他」类型")

        // 5. 删除入口在页面底部独立行，点击仍弹二次确认，取消不删除
        let deleteBtn = app.buttons["encounter_delete_button"]
        for _ in 0..<6 where !deleteBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(deleteBtn.waitForExistence(timeout: 3), "页面底部应提供删除这次就诊入口")
        deleteBtn.tap()
        XCTAssertTrue(app.buttons["删除就诊"].waitForExistence(timeout: 3), "点删除后应弹出二次确认对话框")
        let cancelDelete = app.buttons["取消"]
        XCTAssertTrue(cancelDelete.waitForExistence(timeout: 3), "删除确认框必须同时提供可点的「取消」按钮")
        cancelDelete.tap()
        XCTAssertTrue(app.buttons["删除就诊"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 3), "取消删除后文件保留")
    }

    func testOutpatientDirectButtonRecordsDiagnosisAndSummary() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openMomEndoEncounter(app)
        let item = app.buttons["encounter_add_result_button"]
        XCTAssertTrue(item.waitForExistence(timeout: 4))
        XCTAssertEqual(item.label, "补充诊断")
        XCTAssertFalse(app.buttons["encounter_add_summary"].exists)
        item.tap()
        XCTAssertTrue(app.navigationBars["记录诊断与摘要"].waitForExistence(timeout: 3))
        let diagField = app.textFields["quick_summary_diag_field"]
        XCTAssertTrue(diagField.waitForExistence(timeout: 2))
        XCTAssertEqual(diagField.value as? String, "2型糖尿病")
        let sumField = app.textFields["quick_summary_text_field"]
        sumField.tap()
        sumField.typeText("复诊开药")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        if kbDone.waitForExistence(timeout: 2) { kbDone.tap() }
        app.buttons["save_quick_summary"].tap()
        XCTAssertTrue(app.staticTexts["复诊开药"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["2型糖尿病"].exists)
        XCTAssertTrue(encounterDetailAnchor(app).exists)
    }
}

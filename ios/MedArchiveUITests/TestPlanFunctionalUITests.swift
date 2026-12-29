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

        // 2. 点「移到妈妈」直接弹确认框（不再多套一层单项气泡菜单），取消后原归属不变
        app.buttons["saved_dup_correct_menu_0"].tap()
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

        // 3. 完成退出后只保存了真正新增的那一份（从全部文件核对份数与名称）
        done.tap()
        let allFiles = app.buttons["home_unfiled_files_link"]
        XCTAssertTrue(allFiles.waitForExistence(timeout: 6))
        allFiles.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '共 1 份'")).firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '新增化验单'")).firstMatch.waitForExistence(timeout: 4))
    }

    func testStitchedImportHeadlineReportsCombinedScreenshots() {
        let app = launch(seedArgument: "-UITestSeedStitchedOutcome")
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertEqual(done.label, "完成")
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案"].exists)
        XCTAssertTrue(app.staticTexts["3 张截图已自动拼接为长报告，原件已存好"].exists)
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].exists, "纯成功页应提供可点原件缩略图")
        XCTAssertTrue(app.buttons["saved_attach_encounter"].exists)
        XCTAssertEqual(app.buttons["saved_attach_encounter"].label, "添加到就诊")
        XCTAssertTrue(app.buttons["saved_confirm_review"].exists, "保存页应提供「核对指标」入口")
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

        // 2. 点原件缩略图在确认页内打开阅读器：预览不销毁本批确认页，第二批也不叠在阅读器上
        app.buttons["saved_confirm_thumb_0"].tap()
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["1 份已在妈妈档案 · 1 份未保存"].exists, "第 1 批查看器打开期间第二批确认页不得叠上来")

        // 3. 关闭阅读器应回到第 1 批确认页；点「完成」结束本批后才依次弹出第二批
        closeViewer.tap()
        XCTAssertTrue(app.staticTexts["已保存到妈妈的档案"].waitForExistence(timeout: 4), "关闭预览后应回到原批次确认页")
        XCTAssertTrue(done.waitForExistence(timeout: 4) && done.isHittable)
        done.tap()
        XCTAssertTrue(app.staticTexts["1 份已在妈妈档案 · 1 份未保存"].waitForExistence(timeout: 6), "完成第 1 批后应依次展示第二批结果")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '第 2 张照片：读取失败'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["saved_dup_open_same_0"].exists, "同成员重复应提供打开已有原件")
        XCTAssertTrue(app.buttons["saved_retry_failed"].exists)
        app.buttons["saved_confirm_done"].tap()
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 4))
    }

    func testBatchReviewFourDocumentsConfirmsSequentiallyWithoutAutoArchiveOrCrash() {
        let app = launch(seedArgument: "-UITestSeedBatchReview4")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["第 1 / 4 张"].waitForExistence(timeout: 4))
        // 原图默认同屏展开，底部只有一个主按钮（不再有并排的两个确认/归档按钮）
        XCTAssertTrue(app.buttons["review_zoom_original_button"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists)

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(confirm.exists)
        XCTAssertEqual(confirm.label, "确认并继续")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 3 / 4 张"].waitForExistence(timeout: 5))

        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 4 / 4 张"].waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.label, "确认并完成", "最后一张主按钮提示确认并完成，实际：\(confirm.label)")
        shot(app, "48-批量核对末张确认并完成")
        confirm.tap()

        // 统一流程：4 张确认后自动归入同一次新建就诊并直接打开该就诊，底部给出可一键撤销横幅，不再残留 4 份待整理
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（4）"].waitForExistence(timeout: 8), "核对完应直接进入归入的就诊详情并看到 4 份文件")
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 4), "归档后应提供撤销保护横幅")
        shot(app, "48b-核对完成自动归入同一就诊")

        // 撤销：一键把 4 份文件移回待整理（不删原件、不删指标确认状态）
        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已移出 4 份文件'")).firstMatch.waitForExistence(timeout: 5), "撤销后应提示已移出 4 份文件")

        // 回首页进待整理，用行内「直接添加到就诊」小图标把其中 1 份直接添加就诊（无需核对）
        let backBtn = app.navigationBars.buttons.allElementsBoundByIndex.min { $0.frame.minX < $1.frame.minX }
        backBtn?.tap()
        usleep(300_000)
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 5), "撤销后 4 份原件应回到待整理")
        inboxBanner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已核对 · 待归档'")).firstMatch.exists, "核对过的文件在待整理中应标记为已核对")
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

    private func openFileViewerFromAllFiles(_ app: XCUIApplication, titleKeyword: String) {
        let allFiles = app.buttons["home_unfiled_files_link"]
        XCTAssertTrue(allFiles.waitForExistence(timeout: 5), "有未归类文件时首页应显示未归类文件入口")
        for _ in 0..<4 where !(allFiles.exists && allFiles.isHittable) { app.swipeUp() }
        XCTAssertTrue(allFiles.isHittable)
        allFiles.tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '份 · 按保存时间排列'")).firstMatch.waitForExistence(timeout: 4),
            "点全部文件应进入全部文件列表"
        )
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", titleKeyword)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4), "全部文件列表应能找到文件：\(titleKeyword)")
        row.tap()
    }

    private func closeInlineReviewViaButton(_ app: XCUIApplication) {
        let closeBtn = app.buttons["close_review"]
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 3))
        for _ in 0..<15 where !(closeBtn.exists && closeBtn.isHittable) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(closeBtn.isHittable, "核对面板收起按钮应就位可点")
        closeBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 4))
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
        openFileViewerFromAllFiles(app, titleKeyword: "已存血糖报告A")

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
        backToHome(app)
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

        // 路径 2：全部文件打开阅读器，左右翻页后按「当前显示文件 ID」添加
        backToHome(app)
        let titleToID: [String: String] = [
            "已存血糖报告A": "B0000000-0000-0000-0000-000000000021",
            "中医院处方单C": "B0000000-0000-0000-0000-000000000023",
        ]
        openFileViewerFromAllFiles(app, titleKeyword: "已存血糖报告A")
        XCTAssertTrue(app.buttons["close_document_viewer"].waitForExistence(timeout: 4))
        let pageIndicator = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label CONTAINS ' 份 · 左右滑动切换'")).firstMatch
        XCTAssertTrue(pageIndicator.waitForExistence(timeout: 3))
        let beforePage = pageIndicator.label
        app.windows.firstMatch.swipeLeft()
        _ = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label != %@", beforePage)).firstMatch.waitForExistence(timeout: 3)

        func currentViewerTitle() -> String {
            let known = Array(titleToID.keys) + ["识别失败", "眼科眼底"]
            return app.navigationBars.allElementsBoundByIndex
                .map(\.identifier)
                .first(where: { navID in known.contains(where: { navID.contains($0) }) }) ?? ""
        }
        var matchedID: String?
        for _ in 0..<5 {
            let title = currentViewerTitle()
            if let hit = titleToID.first(where: { title.contains($0.key) })?.value {
                matchedID = hit
                break
            }
            app.windows.firstMatch.swipeLeft()
            Thread.sleep(forTimeInterval: 0.4)
        }
        if matchedID == nil {
            for _ in 0..<5 {
                app.windows.firstMatch.swipeRight()
                Thread.sleep(forTimeInterval: 0.4)
                let title = currentViewerTitle()
                if let hit = titleToID.first(where: { title.contains($0.key) })?.value {
                    matchedID = hit
                    break
                }
            }
        }
        XCTAssertNotNil(matchedID, "翻页后应能找到未归档文件页，当前可见导航标题：\(currentViewerTitle())")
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
        XCTAssertFalse(app.buttons["viewer_swipe_up_review"].exists, "纯预览场景不应出现核对入口")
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

    func testConflictBatchReviewSplitsDatesIntoSeparateVisitsWithOverallUndo() {
        let app = launch(seedArgument: "-UITestSeedConflictReview2")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        let target = app.buttons["inline_archive_target"]
        XCTAssertTrue(target.waitForExistence(timeout: 4))
        XCTAssertTrue(target.label.contains("2026-12-12") && target.label.contains("市第一医院"),
                      "跨日跨院批次第 1 张默认按自身日期医院新建就诊，实际：\(target.label)")
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists)

        // 分组总览可直接打开查看分组方案，再返回核对
        let openPlan = app.buttons["open_archive_plan_button"]
        XCTAssertTrue(openPlan.waitForExistence(timeout: 3))
        openPlan.tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 4))
        let summaryText = app.staticTexts["archive_plan_summary_text"]
        XCTAssertTrue(summaryText.waitForExistence(timeout: 3))
        XCTAssertTrue(summaryText.label.contains("归入 2 次就诊"), "两个不同日期医院应分为两组新建，实际：\(summaryText.label)")
        app.buttons["close_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertEqual(confirm.label, "确认并继续")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists)
        let target2 = app.buttons["inline_archive_target"]
        XCTAssertTrue(target2.label.contains("2026-11-05") && target2.label.contains("中医院"),
                      "第 2 张去向应按自身线索而非粘滞第 1 张，实际：\(target2.label)")
        XCTAssertEqual(confirm.label, "确认并完成")
        confirm.tap()

        // 两份分别进入各自的新建就诊：打开主目标就诊只看到 1 份文件，绝不混成一次看病
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（1）"].waitForExistence(timeout: 8))
        let undo = app.buttons["undo_attachment"]
        XCTAssertTrue(undo.waitForExistence(timeout: 4))

        // 一键跨就诊整体撤销：2 份文件都退回待整理，已确认指标保留
        undo.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已移出 2 份文件'")).firstMatch.waitForExistence(timeout: 5))

        let backBtn = app.navigationBars.buttons.allElementsBoundByIndex.min { $0.frame.minX < $1.frame.minX }
        backBtn?.tap()
        usleep(400_000)
        let inboxBanner = app.buttons.matching(NSPredicate(format: "label CONTAINS '2 份文件待整理'")).firstMatch
        XCTAssertTrue(inboxBanner.waitForExistence(timeout: 5))
        inboxBanner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox_doc_row_'")).count, 2)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == '已核对 · 待归档'")).count, 2)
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

        let dateToggle = app.buttons["encounter_date_unknown_toggle"]
        XCTAssertTrue(dateToggle.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "encounter_date_picker")).firstMatch.exists)
        let hospField = app.textFields["医院或检查机构"]
        XCTAssertTrue(hospField.waitForExistence(timeout: 3))
        XCTAssertEqual(hospField.value as? String, "市第一医院")
        XCTAssertFalse(app.textFields["科室"].exists, "检查检验不适用科室，不应显示科室输入框")
        XCTAssertFalse(app.textFields["就诊摘要"].exists)
        let addPair = app.buttons["exam_pair_add_button"]
        XCTAssertTrue(addPair.waitForExistence(timeout: 3), "医院检查检验应有「添加一项」按钮")
        addPair.tap()
        let examResultField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "exam_pair_result_")).firstMatch
        for _ in 0..<5 where !examResultField.exists { app.swipeUp() }
        XCTAssertTrue(examResultField.waitForExistence(timeout: 2), "检查检验的「诊断」应改为「检查结果」（小屏滑入视野后可见）")
        shot(app, "49-OCR高把握预填新建就诊")
        for _ in 0..<5 where !(hospField.exists && hospField.isHittable) { app.swipeDown() }

        // 键盘上方常驻「收起键盘」按钮：点一下即可收起中文/文本键盘
        hospField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 3), "键盘上方应显示「收起键盘」按钮")
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "点「收起键盘」后键盘应立即收起")

        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["市第一医院"].waitForExistence(timeout: 5))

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
        // 候选日期不同（12-12 vs 11-05），真实候选回退冲突检测生效后默认全不选；用户明确勾选 2 份后再添加
        let initialAttach = app.buttons["saved_attach_encounter"]
        XCTAssertTrue(initialAttach.exists && !initialAttach.isEnabled, "候选日期冲突时应默认全不选，实际 enabled=\(initialAttach.isEnabled)")
        for rowBtn in app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'saved_attach_select_'")).allElementsBoundByIndex where rowBtn.identifier != "saved_batch_select_all_toggle" {
            rowBtn.tap()
        }
        XCTAssertTrue(app.buttons["saved_attach_encounter"].isEnabled, "勾选 2 份后添加到就诊可用")

        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()

        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["encounter_date_unknown_toggle"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["日期未知"].exists, "多份单据日期冲突时不得拿今天兜底，应显示日期未知")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "encounter_date_picker")).firstMatch.exists)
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
        let itemsField = app.textFields["检查项目"]
        for _ in 0..<4 where !(itemsField.exists && itemsField.isHittable) { app.swipeUp() }
        XCTAssertTrue(itemsField.waitForExistence(timeout: 2) && itemsField.isHittable, "体检/检查检验必须有独立的「检查项目」输入框")
        itemsField.tap()
        itemsField.typeText("胃镜")
        let itemsKbDone = app.buttons["keyboard_dismiss_done"]
        if itemsKbDone.waitForExistence(timeout: 2) && itemsKbDone.isHittable {
            itemsKbDone.tap()
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
        }
        usleep(300_000)
        let resultField = app.textFields["检查结果"]
        for _ in 0..<4 where !(resultField.exists && resultField.isHittable) { app.swipeUp() }
        XCTAssertTrue(resultField.waitForExistence(timeout: 2) && resultField.isHittable, "体检的「诊断」改为「检查结果」，与检查项目并列")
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
        let detailItemsText = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'encounter_exam_items_text'")).firstMatch
        for _ in 0..<5 where !(detailItemsText.exists && detailItemsText.isHittable) { app.swipeDown() }
        XCTAssertTrue(detailItemsText.waitForExistence(timeout: 4) && detailItemsText.label == "检查项目：胃镜", "填入的检查项目应保存并展示在体检详情页，实际 label：\(detailItemsText.label)")
        XCTAssertFalse(app.buttons["encounter_add_result_button"].exists, "体检详情不再显示补充结果按钮")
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

        // 3. 「批量添加」默认全不选、提交禁用；点「全选当前 4 份」后支持单卡取消与全选切换
        app.buttons["inbox_batch_select_enter"].tap()
        let confirmBatch = app.buttons["inbox_batch_attach_confirm"]
        XCTAssertTrue(confirmBatch.waitForExistence(timeout: 3))
        XCTAssertEqual(confirmBatch.label, "添加到就诊（0）")
        XCTAssertFalse(confirmBatch.isEnabled)

        let id2 = "C0000000-0000-0000-0000-000000000002"
        let id3 = "C0000000-0000-0000-0000-000000000003"
        let id4 = "C0000000-0000-0000-0000-000000000004"
        app.buttons["inbox_select_all_toggle"].tap()
        XCTAssertEqual(confirmBatch.label, "添加到就诊（4）")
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

    func testDetailPrimaryButtonsEditInfoExpenseHeightAndDocumentRename() {
        let app = launch(seedArgument: "-UITestSeedPrefillAttach")
        XCTAssertTrue(app.buttons["saved_confirm_thumb_0"].waitForExistence(timeout: 6))
        app.buttons["saved_attach_encounter"].tap()
        XCTAssertTrue(app.buttons["picker_new_encounter"].waitForExistence(timeout: 4))
        app.buttons["picker_new_encounter"].tap()
        XCTAssertTrue(app.navigationBars["新建就诊"].waitForExistence(timeout: 4))
        app.buttons["新建并添加"].tap()
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 6))

        // 1. 摘要卡只保留「加文件」「记费用」两个主按钮（补充结果与单独记用药入口已移除），同行并排
        XCTAssertFalse(app.buttons["就诊管理"].exists)
        XCTAssertFalse(app.buttons["encounter_add_summary"].exists)
        XCTAssertFalse(app.buttons["encounter_add_result_button"].exists, "补充结果入口已移除")
        XCTAssertFalse(app.buttons["encounter_add_medication_button"].exists, "单独记用药入口已移除")
        let rowIDs = ["encounter_add_files_button", "encounter_add_expense_button"]
        for id in rowIDs {
            let btn = app.buttons[id]
            XCTAssertTrue(btn.waitForExistence(timeout: 4), "直出按钮应直接可见：\(id)")
            XCTAssertTrue(btn.isHittable, "直出按钮无需展开菜单即可点击：\(id)")
        }
        XCTAssertEqual(app.buttons["encounter_add_files_button"].label, "加文件")
        XCTAssertEqual(app.buttons["encounter_add_expense_button"].label, "记费用")
        let minYs = rowIDs.map { app.buttons[$0].frame.minY }
        let minXs = rowIDs.map { app.buttons[$0].frame.minX }
        XCTAssertEqual(minYs[0], minYs[1], accuracy: 1.0, "两个直出按钮必须在同一行")
        XCTAssertGreaterThan(minXs[1], minXs[0], "两个按钮应从左到右依次排开")
        let editInfoBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editInfoBtn.exists && editInfoBtn.isHittable, "标题行右侧应有可直接点击的「编辑信息」")
        shot(app, "56-就诊详情两个直出按钮")

        // 2. 通过「编辑信息」录入检查结果并保存，保存后直接回详情展示
        editInfoBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))
        let resultField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "exam_pair_result_")).firstMatch
        if !resultField.exists, app.buttons["exam_pair_add_button"].exists {
            app.buttons["exam_pair_add_button"].tap()
            usleep(300_000)
        }
        for _ in 0..<4 where !(resultField.exists && resultField.isHittable) { app.swipeUp() }
        XCTAssertTrue(resultField.waitForExistence(timeout: 3))
        resultField.tap()
        resultField.typeText("传染四项未见异常")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        if kbDone.waitForExistence(timeout: 2) {
            kbDone.tap()
            _ = kbDone.waitForNonExistence(timeout: 3)
        }
        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "传染四项未见异常")).firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(encounterDetailAnchor(app).waitForExistence(timeout: 3), "保存结果后回到详情且操作按钮仍在")

        // 3. 记费用弹窗为半屏适中高度、保存按钮在导航栏可直接点，取消后回到详情
        app.buttons["encounter_add_expense_button"].tap()
        XCTAssertTrue(app.navigationBars["录入费用"].waitForExistence(timeout: 3))
        let expNav = app.navigationBars["录入费用"]
        XCTAssertGreaterThan(expNav.frame.minY, app.frame.height * 0.3, "录入费用弹窗不应是底部大面积留白的高弹窗，实际 navMinY=\(expNav.frame.minY) 屏高=\(app.frame.height)")
        let saveExpBtn = app.buttons["save_new_expense_button"]
        XCTAssertTrue(saveExpBtn.waitForExistence(timeout: 3) && saveExpBtn.isHittable, "保存费用按钮应在导航栏直接可见可点")
        shot(app, "57-半屏录入费用弹窗")
        expNav.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["录入费用"].waitForNonExistence(timeout: 3))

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

    func testOutpatientEditInfoUpdatesDiagnosisAndSummary() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openMomEndoEncounter(app)
        XCTAssertFalse(app.buttons["encounter_add_result_button"].exists, "门诊详情不再提供补充诊断按钮")
        let editBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 4))
        editBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))
        let diagField = app.textFields["诊断"]
        XCTAssertTrue(diagField.waitForExistence(timeout: 2))
        XCTAssertEqual(diagField.value as? String, "2型糖尿病")
        XCTAssertFalse(app.textFields["就诊摘要"].exists, "门诊摘要已合并到诊断输入框")
        diagField.tap()
        diagField.typeText(" 复诊开药")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        if kbDone.waitForExistence(timeout: 2) { kbDone.tap() }
        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "复诊开药")).firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(encounterDetailAnchor(app).exists)
    }

    func testHomeAndIndicatorsBottomRowsScrollFullyAboveBottomBar() {
        let excludedIDs: Set<String> = ["tab_records", "tab_add", "tab_more", "undo_attachment", "undo_banner_dismiss"]

        func contentButtons(in app: XCUIApplication) -> [XCUIElement] {
            let searchBottom = app.buttons["home_search_capsule"].exists ? app.buttons["home_search_capsule"].frame.maxY : 0
            let searchIconBottom = app.buttons["搜索病历"].exists ? app.buttons["搜索病历"].frame.maxY : 0
            let headerBottom = max(max(searchBottom, searchIconBottom), 110)
            return app.buttons.allElementsBoundByIndex.filter {
                $0.exists && !excludedIDs.contains($0.identifier) && $0.frame.minY >= headerBottom - 2
            }
        }

        func scrollToBottomAndAssertClearance(in app: XCUIApplication, contextLabel: String) {
            let barTop = app.buttons["tab_records"].frame.minY
            for _ in 0..<14 {
                let before = contentButtons(in: app).map { $0.frame.minY }.max() ?? 0
                app.swipeUp()
                usleep(200_000)
                let after = contentButtons(in: app).map { $0.frame.minY }.max() ?? 0
                if abs(after - before) < 1.0, after > 0 { break }
            }
            let candidates = contentButtons(in: app)
            guard let lowest = candidates.max(by: { $0.frame.minY < $1.frame.minY }) else {
                XCTFail("\(contextLabel)：未找到内容区按钮")
                return
            }
            XCTAssertLessThanOrEqual(lowest.frame.maxY, barTop + 1, "\(contextLabel)：滑到底后最底部内容必须完整停在底栏上方，实际 bottom=\(lowest.frame.maxY) barTop=\(barTop) label=\(lowest.label)")
            XCTAssertTrue(lowest.isHittable, "\(contextLabel)：最底部内容滑到底后必须可点击，实际 label=\(lowest.label)")
        }

        // 1. 首页「看病」时间线（按次就诊多卡片）：最底部就诊卡滑到底完整可见且可点开
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 6))
        scrollToBottomAndAssertClearance(in: app, contextLabel: "看病首页")
        let oldestCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '人民医院' AND label CONTAINS '心内科'")).firstMatch
        XCTAssertTrue(oldestCard.exists && oldestCard.isHittable, "最底部的人民医院心内科卡片应完整可见可点，实际 frame=\(oldestCard.frame)")
        oldestCard.tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 5), "点击最底部就诊卡应进入对应详情页")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 4))
        app.terminate()

        // 2. 演示档案「指标」总览（多指标行）：滑到底最底部指标行同样不被底栏截断
        let demoApp = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(demoApp.buttons["home_search_capsule"].waitForExistence(timeout: 6))
        demoApp.buttons["指标"].tap()
        XCTAssertTrue(demoApp.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '全部指标'")).firstMatch.waitForExistence(timeout: 5))
        scrollToBottomAndAssertClearance(in: demoApp, contextLabel: "指标总览")
    }

    func testManualNonStandardTextResultAppearsInIndicatorList() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 6))
        app.buttons["指标"].firstMatch.tap()
        let manualBtn = app.buttons["手动记一项"]
        XCTAssertTrue(manualBtn.waitForExistence(timeout: 4))
        manualBtn.tap()

        XCTAssertTrue(app.navigationBars["录入指标"].waitForExistence(timeout: 4))
        app.buttons["obs_indicator_selector"].tap()
        XCTAssertTrue(app.navigationBars["选择指标"].waitForExistence(timeout: 3))
        let searchField = app.textFields["搜索指标名称或别名"].firstMatch.exists
            ? app.textFields["搜索指标名称或别名"].firstMatch
            : app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 3))
        searchField.tap()
        searchField.typeText("白细胞计数")
        let row = app.buttons["白细胞计数"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()

        let refLowField = app.textFields["obs_ref_low_field"]
        XCTAssertTrue(refLowField.waitForExistence(timeout: 3))
        refLowField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "点击参考下限应弹出数字键盘")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 2), "数字键盘上方应显示「收起键盘」按钮")
        shot(app, "60-数字键盘收起胶囊按钮样式")
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "点收起键盘后数字键盘应关闭")

        let valueField = app.textFields.element(boundBy: 0)
        XCTAssertTrue(valueField.waitForExistence(timeout: 3))
        valueField.tap()
        valueField.typeText("偏高")
        XCTAssertTrue(kbDone.waitForExistence(timeout: 2))
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "键盘应收起以便点击保存")
        app.buttons["save_manual_observation"].tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForNonExistence(timeout: 4), "合法手动结果应正常保存并关闭弹窗")

        // 保存后进入该指标趋势详情：必须展示「文字结果（1 条）」而非「暂无已确认的检测记录 / 还没有指标趋势」
        XCTAssertTrue(app.staticTexts["文字结果（1 条）"].waitForExistence(timeout: 5), "手动录入的定性结果保存后必须在指标详情可见，不能被当成 OCR 噪音藏掉")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '偏高'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["暂无已确认的检测记录"].exists)
    }

    func testReviewManualEditSafeBindingAndKeyboardDismiss() {
        let app = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["inline_archive_target"].waitForExistence(timeout: 3))

        let manualAdd = app.buttons["manual_add_candidate"]
        let confirmBar = app.buttons["confirm_review_button"]
        for _ in 0..<6 {
            if manualAdd.exists && manualAdd.isHittable && manualAdd.frame.maxY < confirmBar.frame.minY - 8 && manualAdd.frame.minY > 140 {
                break
            }
            swipeFrontListUp(app)
            usleep(250_000)
        }
        XCTAssertTrue(manualAdd.exists && manualAdd.isHittable && manualAdd.frame.maxY < confirmBar.frame.minY - 8, "手动补一条按钮应滚到底栏上方可见可点")
        manualAdd.tap()
        let addExpenseBtn = app.buttons["补一条费用金额"]
        let addExpense = addExpenseBtn.exists ? addExpenseBtn : popoverItem(app, label: "补一条费用金额")
        XCTAssertTrue(addExpense.waitForExistence(timeout: 3), "点手动补一条后菜单应弹出「补一条费用金额」")
        addExpense.tap()

        let amountField = app.textFields.matching(NSPredicate(format: "placeholderValue == '0.00'")).firstMatch
        XCTAssertTrue(amountField.waitForExistence(timeout: 4), "补一条费用后金额输入框应立即展开可见")
        amountField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "费用金额应弹出数字键盘")
        let kbDone = app.buttons["keyboard_dismiss_done"]
        XCTAssertTrue(kbDone.waitForExistence(timeout: 2), "核对页数字键盘上方应显示「收起键盘」")
        amountField.typeText("86.5")
        kbDone.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "核对页点收起键盘后键盘应关闭")

        // 收起编辑（触发 saveDrafts 落库）再重新展开：安全 Binding 写入的值必须仍在摘要与输入框中，且 manual_add 身份保留显示「取消添加」
        let collapseBtn = app.buttons["收起"].firstMatch
        XCTAssertTrue(collapseBtn.waitForExistence(timeout: 2))
        collapseBtn.tap()
        XCTAssertTrue(amountField.waitForNonExistence(timeout: 2))
        let summaryRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '费用' AND label CONTAINS '86.5'")).firstMatch
        XCTAssertTrue(summaryRow.waitForExistence(timeout: 3), "收起后费用摘要应显示刚输入的金额，证明安全 Binding 写入生效，实际页面未找到 86.5")
        summaryRow.tap()

        // manual_add 行取消添加按 UUID 移除自身：输入框与该摘要行消失，其它候选行不受影响
        let cancelAddBtn = app.buttons["取消添加"].firstMatch
        XCTAssertTrue(cancelAddBtn.waitForExistence(timeout: 3), "重新展开手动补录行后应仍显示「取消添加」（未被误改为 user_picked）")
        cancelAddBtn.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '费用' AND label CONTAINS '86.5'")).firstMatch.waitForNonExistence(timeout: 3), "取消添加后该补录行应从主列表移除")
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "placeholderValue == '0.00'")).firstMatch.waitForNonExistence(timeout: 3), "取消添加后费用输入框应消失")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '糖化血红蛋白'")).firstMatch.exists, "不得误伤其它指标候选行")
    }

    func testViewerLargeImageSwipeUpAndCapsuleAndMenuEnterReview() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openFileViewerFromAllFiles(app, titleKeyword: "识别失败原件B")

        let closeViewer = app.buttons["close_document_viewer"]
        let swipeBtn = app.buttons["viewer_swipe_up_review"]
        let listRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '识别失败原件B'")).firstMatch
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 4))
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["review_from_viewer"].exists, "顶栏不放核对文字按钮")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '原件已保存 ·'")).firstMatch.exists)
        shot(app, "viewer_default_large_image")

        // 1. 真实单指向上轻扫图片 → 核对面板在当前查看器内跟手滑出（内嵌层存在、不二次弹 modal、不关查看器）
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5), "向上轻扫原图应在查看器内滑出核对界面")
        XCTAssertEqual(app.navigationBars.matching(identifier: "核对单据").count, 1)
        shot(app, "viewer_inline_review_opened_by_swipe")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "viewer_inline_review_panel").firstMatch.waitForExistence(timeout: 3),
            "应存在查看器内嵌核对面板而非独立 modal"
        )
        XCTAssertFalse(swipeBtn.isHittable, "核对展开时底层上滑胶囊被面板覆盖且触摸不可达")
        XCTAssertFalse(listRow.isHittable, "内嵌面板打开时查看器仍盖在全部文件列表上方")

        closeInlineReviewViaButton(app)
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable, "收起核对后回到同一查看器大图")
        XCTAssertTrue(closeViewer.exists && closeViewer.isHittable)
        XCTAssertFalse(listRow.isHittable, "收起核对后仍在查看器内，未退回全部文件列表")

        // 2. 点底部小胶囊与更多菜单也都在同一查看器内滑出/收起
        swipeBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "viewer_inline_review_panel").firstMatch.exists)
        closeInlineReviewViaButton(app)
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable)

        app.buttons["edit_from_viewer"].tap()
        let menuReview = popoverItem(app, label: "核对识别内容（指标 / 费用等）")
        XCTAssertTrue(menuReview.waitForExistence(timeout: 3))
        menuReview.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        closeInlineReviewViaButton(app)
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable)

        // 3. 正常关闭查看器本身回到打开前的全部文件列表
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        XCTAssertTrue(listRow.waitForExistence(timeout: 4) && listRow.isHittable)
    }

    func testViewerPDFPagingAndLongImageScrollDoNotCollideWithSwipeReview() {
        let app = launchWithArgs(["-UITestSeedViewerPdfLong"])
        // 已归入就诊的文件在对应就诊详情里找（首页不再混入已归档文件的独立入口）
        let encCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '慈铭体检中心'")).firstMatch
        XCTAssertTrue(encCard.waitForExistence(timeout: 6))
        encCard.tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 5))
        let pdfDocRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_' AND label CONTAINS '三页检验报告'")).firstMatch
        XCTAssertTrue(pdfDocRow.waitForExistence(timeout: 4) && pdfDocRow.isHittable)
        pdfDocRow.tap()

        let closeViewer = app.buttons["close_document_viewer"]
        let pageBar = app.descendants(matching: .any).matching(identifier: "pdf_page_indicator").firstMatch
        let swipeBtn = app.buttons["viewer_swipe_up_review"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 4))
        XCTAssertTrue(pageBar.waitForExistence(timeout: 8), "多页 PDF 应显示页码条")
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3))
        XCTAssertLessThanOrEqual(pageBar.frame.maxY, swipeBtn.frame.minY + 1, "PDF 页码条应位于上滑核对胶囊上方，不重叠")

        app.buttons["下一页"].tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "identifier == 'pdf_page_indicator' AND label BEGINSWITH '第 2 / 3'")).firstMatch.waitForExistence(timeout: 3)
        )
        XCTAssertFalse(app.navigationBars["核对单据"].exists)

        let hStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45))
        let hEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.44))
        hStart.press(forDuration: 0.05, thenDragTo: hEnd)
        XCTAssertTrue(closeViewer.exists)
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "PDF 左右滑翻页不应拉出核对面板")
        XCTAssertTrue(swipeBtn.exists && swipeBtn.isHittable)

        let pStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        let pEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        pStart.press(forDuration: 0.05, thenDragTo: pEnd)
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5), "PDF 向上轻扫应在查看器内滑出核对")
        closeInlineReviewViaButton(app)
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable)
        XCTAssertTrue(pageBar.exists, "收回核对后 PDF 页码条仍在")

        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))

        // 长图：同在就诊详情里找；未滚到底上滑只滚动阅读；点胶囊内嵌滑出核对后收回
        let longRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_' AND label CONTAINS '超长截图报告'")).firstMatch
        XCTAssertTrue(longRow.waitForExistence(timeout: 4))
        for _ in 0..<5 where !longRow.isHittable { app.swipeUp() }
        XCTAssertTrue(longRow.isHittable)
        longRow.tap()
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 4))
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.8)

        let lStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
        let lEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        lStart.press(forDuration: 0.08, thenDragTo: lEnd)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "长图未滚到底时上滑应继续阅读原图，不拉出核对")
        XCTAssertFalse(app.buttons["confirm_review_button"].exists)
        XCTAssertTrue(swipeBtn.exists && swipeBtn.isHittable)

        swipeBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        closeInlineReviewViaButton(app)
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable)
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 4))
    }

    func testViewerInlineReviewGrabberKeyboardAndFinishFlow() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openFileViewerFromAllFiles(app, titleKeyword: "已存血糖报告A")

        let closeViewer = app.buttons["close_document_viewer"]
        let swipeBtn = app.buttons["viewer_swipe_up_review"]
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 4))
        swipeBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))

        let grabber = app.descendants(matching: .any).matching(identifier: "review_panel_grabber").firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 3))
        for _ in 0..<10 where !grabber.isHittable { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(grabber.isHittable)

        // 1. 抓手小幅下拉（30pt）松手 → 回弹保持展开（也不因点按/拖动冲突误收起）
        let g0 = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        g0.press(forDuration: 0.15, thenDragTo: g0.withOffset(CGVector(dx: 0, dy: 30)))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(app.navigationBars["核对单据"].exists, "抓手小幅慢拉松手后应回弹保持核对展开")
        XCTAssertTrue(app.buttons["close_review"].exists)

        // 2. 抓手大幅下拉（320pt）松手 → 面板跟着滑下去收起，回到原查看器大图（外层查看器未关闭）
        XCTAssertTrue(app.buttons["close_review"].isHittable)
        let g1 = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        g1.press(forDuration: 0.05, thenDragTo: g1.withOffset(CGVector(dx: 0, dy: 320)))
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 4), "抓手下拉超阈值应收起核对面板")
        XCTAssertTrue(swipeBtn.waitForExistence(timeout: 3) && swipeBtn.isHittable, "抓手收回后回到原查看器大图")
        XCTAssertTrue(closeViewer.exists, "抓手下拉收面板不应连带把外层查看器下拉关闭")
        shot(app, "viewer_back_to_big_image_after_grabber_pull")

        // 3. 内嵌核对面板内的键盘避让与工具栏
        swipeBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        let titleField = app.textFields["review_doc_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 3))
        titleField.tap()
        let dismissKbd = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismissKbd.waitForExistence(timeout: 3), "内嵌面板键盘弹起后应有收起键盘工具项")
        XCTAssertTrue(dismissKbd.isHittable)
        XCTAssertTrue(app.buttons["review_keyboard_show_original"].waitForExistence(timeout: 3), "键盘弹起时应显示看原图对照入口")
        shot(app, "viewer_inline_review_keyboard")
        dismissKbd.tap()
        XCTAssertTrue(dismissKbd.waitForNonExistence(timeout: 3), "点收起键盘后工具栏消失且键盘释放焦点")
        let confirmBtn = app.buttons["confirm_review_button"]
        XCTAssertTrue(confirmBtn.waitForExistence(timeout: 3), "收起键盘后底部保存主按钮恢复")
        for _ in 0..<5 where !confirmBtn.isHittable { app.swipeUp() }
        XCTAssertTrue(confirmBtn.isHittable)
        shot(app, "viewer_inline_review_ready_to_finish")

        // 4. 完成核对：关闭核对同时关闭外层查看器，跳转目标就诊并露出撤销横幅
        confirmBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 6), "完成核对后外层查看器应一并关闭")
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 8), "完成后应按原逻辑跳到目标就诊详情")
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 6), "撤销横幅应在 RootTabView 正常露出")
    }

    func testViewerInlineReviewDarkAndAccessibilityLayouts() {
        let dark = launchWithArgs(["-UITestSeedVisitAttachBase", "-UITestDarkMode"])
        openFileViewerFromAllFiles(dark, titleKeyword: "已存血糖报告A")
        XCTAssertTrue(dark.buttons["viewer_swipe_up_review"].waitForExistence(timeout: 4))
        shot(dark, "viewer_big_image_dark")
        dark.buttons["viewer_swipe_up_review"].tap()
        XCTAssertTrue(dark.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(dark.buttons["close_review"].waitForExistence(timeout: 3))
        shot(dark, "viewer_inline_review_dark")
        closeInlineReviewViaButton(dark)
        XCTAssertTrue(dark.buttons["viewer_swipe_up_review"].waitForExistence(timeout: 3))
        dark.buttons["close_document_viewer"].tap()
        XCTAssertTrue(dark.buttons["close_document_viewer"].waitForNonExistence(timeout: 4))
        dark.terminate()

        let a11y = launchWithArgs(["-UITestSeedVisitAttachBase", "-UITestAccessibilityM"])
        openFileViewerFromAllFiles(a11y, titleKeyword: "已存血糖报告A")
        XCTAssertTrue(a11y.buttons["viewer_swipe_up_review"].waitForExistence(timeout: 4))
        a11y.buttons["viewer_swipe_up_review"].tap()
        XCTAssertTrue(a11y.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(a11y.buttons["close_review"].waitForExistence(timeout: 3))
        XCTAssertTrue(a11y.textFields["review_doc_title_field"].waitForExistence(timeout: 3))
        XCTAssertTrue(a11y.textFields["review_doc_title_field"].isHittable, "AX 大字下内嵌核对名称输入框首屏可见可点")
        shot(a11y, "viewer_inline_review_a11y")
        closeInlineReviewViaButton(a11y)
        XCTAssertTrue(a11y.buttons["viewer_swipe_up_review"].waitForExistence(timeout: 3) && a11y.buttons["viewer_swipe_up_review"].isHittable)
        a11y.buttons["close_document_viewer"].tap()
        XCTAssertTrue(a11y.buttons["close_document_viewer"].waitForNonExistence(timeout: 4))
    }

    func testHomeInboxReminderDismissExpenseLabelAndMemberListCleanup() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["最近保存"].exists, "首页不再显示「最近保存」区块")

        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 4), "有待整理文件时提醒条仍正常展示")
        let closeBanner = app.buttons["home_inbox_banner_dismiss"]
        XCTAssertTrue(closeBanner.exists && closeBanner.isHittable, "待整理提醒应带可关闭按钮")
        shot(app, "home_inbox_banner_with_close_no_recent_section")
        closeBanner.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.waitForNonExistence(timeout: 3), "点关闭后当前提醒条消失")
        shot(app, "home_after_inbox_banner_dismiss_no_recent")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home_browse_mode_picker").firstMatch.exists, "关掉提醒后按次/按事项与下方时间线保持不动")

        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        let expEntry = app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch
        XCTAssertTrue(expEntry.waitForExistence(timeout: 3))
        XCTAssertEqual(expEntry.label.trimmingCharacters(in: .whitespacesAndNewlines), "费用与报销", "费用与报销栏目右侧不再带金额数字")
        shot(app, "more_expense_row_without_number")
        app.terminate()

        let demoApp = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(demoApp.buttons["tab_more"].waitForExistence(timeout: 6))
        demoApp.buttons["tab_more"].tap()
        XCTAssertTrue(demoApp.navigationBars["我的"].waitForExistence(timeout: 4))
        let settingsLink = demoApp.buttons.matching(NSPredicate(format: "label CONTAINS '设置'")).firstMatch
        for _ in 0..<5 where !(settingsLink.exists && settingsLink.isHittable) { demoApp.swipeUp() }
        settingsLink.tap()
        XCTAssertTrue(demoApp.navigationBars["设置"].waitForExistence(timeout: 4))
        let famLink = demoApp.buttons.matching(NSPredicate(format: "label CONTAINS '家庭成员管理'")).firstMatch
        XCTAssertTrue(famLink.waitForExistence(timeout: 3))
        famLink.tap()
        XCTAssertTrue(demoApp.navigationBars["家庭成员"].waitForExistence(timeout: 4))
        XCTAssertTrue(demoApp.buttons.matching(NSPredicate(format: "label CONTAINS '妈妈(演示)'")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(demoApp.staticTexts.matching(NSPredicate(format: "label CONTAINS '年生'")).firstMatch.exists, "家庭成员列表不再展示出生年份")
        shot(demoApp, "family_members_list_no_birth_year")

        demoApp.buttons.matching(NSPredicate(format: "label CONTAINS '妈妈(演示)'")).firstMatch.tap()
        XCTAssertTrue(demoApp.navigationBars["编辑家庭成员"].waitForExistence(timeout: 3))
        let yearField = demoApp.textFields["出生年份(可选)"]
        XCTAssertTrue(yearField.exists, "编辑成员表单内仍保留出生年份字段")
        XCTAssertEqual(yearField.value as? String, "1958", "成员出生年份数据本身保持不变")
    }

    func testEncounterDocumentGroupsExpandCollapseAndOverview() {
        let app = launchWithArgs(["-UITestSeedShareMultiDocs"])
        XCTAssertTrue(app.staticTexts["本次就诊的文件（5）"].waitForExistence(timeout: 6))

        func groupHeader(_ raw: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "encounter_doc_group_header_\(raw)").firstMatch
        }
        func waitValue(_ el: XCUIElement, _ expected: String) -> Bool {
            for _ in 0..<25 {
                if el.exists, (el.value as? String) == expected { return true }
                usleep(80_000)
            }
            return el.exists && (el.value as? String) == expected
        }

        let labHeader = groupHeader("lab_and_exam")
        let billHeader = groupHeader("billing")
        XCTAssertTrue(labHeader.waitForExistence(timeout: 4), "检验检查组头应首屏可见")
        XCTAssertEqual(labHeader.value as? String, "已展开", "默认保持展开")
        let row1 = app.buttons["encounter_doc_row_F1000000-0000-0000-0000-000000000001"]
        let row4 = app.buttons["encounter_doc_row_F1000000-0000-0000-0000-000000000004"]
        XCTAssertTrue(row1.waitForExistence(timeout: 3))
        let toggleAll = app.buttons["encounter_doc_groups_toggle_all"]
        XCTAssertTrue(toggleAll.exists, "分组态应有全部收起/展开小胶囊")

        // 1. 收起「检验检查」：组内行移除，下方「费用票据」组被顶上来且保持展开、行可见
        labHeader.tap()
        XCTAssertTrue(waitValue(labHeader, "已收起"), "点组头应收起检验检查")
        XCTAssertTrue(row1.waitForNonExistence(timeout: 3), "收起后组内文件行从视图移除")
        XCTAssertTrue(billHeader.waitForExistence(timeout: 3), "上方组收起后下方费用票据组进入屏内")
        XCTAssertEqual(billHeader.value as? String, "已展开")
        XCTAssertTrue(row4.waitForExistence(timeout: 3) && row4.isHittable, "费用票据组内发票行正常可见可点")
        shot(app, "encounter_group_lab_collapsed_bill_expanded")

        // 2. 再点「检验检查」组头展开恢复
        labHeader.tap()
        XCTAssertTrue(waitValue(labHeader, "已展开"))
        XCTAssertTrue(row1.waitForExistence(timeout: 3), "再点组头应展开恢复文件行")

        // 3. 一键「全部收起」看全览：两组头相邻同屏可见可点，文件行全部收起
        for _ in 0..<5 where !toggleAll.isHittable { app.swipeDown() }
        XCTAssertTrue(toggleAll.isHittable)
        toggleAll.tap()
        XCTAssertTrue(waitValue(labHeader, "已收起") && waitValue(billHeader, "已收起"))
        XCTAssertTrue(row1.waitForNonExistence(timeout: 3))
        XCTAssertTrue(row4.waitForNonExistence(timeout: 3))
        XCTAssertTrue(labHeader.isHittable && billHeader.isHittable, "全收起后各组头同屏可见方便看全览")
        shot(app, "encounter_groups_all_collapsed_overview")

        // 4. 一键「全部展开」恢复组内文件（billHeader 可能被上方展开的 4 行挤出屏外懒加载，不断言屏外 exists）
        toggleAll.tap()
        XCTAssertTrue(waitValue(labHeader, "已展开"))
        XCTAssertTrue(row1.waitForExistence(timeout: 3), "全部展开后组内文件行恢复")

        // 5. 折叠状态下进入「选择分享」自动展开全部分组，且不显示全部收起钮
        toggleAll.tap()
        XCTAssertTrue(waitValue(labHeader, "已收起"))
        for _ in 0..<6 where !app.buttons["encounter_share_select_toggle"].isHittable { app.swipeDown() }
        app.buttons["encounter_share_select_toggle"].tap()
        XCTAssertTrue(app.buttons["encounter_share_select_cancel"].waitForExistence(timeout: 3), "应进入选择分享模式")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_share_row_'")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(labHeader.value as? String, "已展开", "进入分享选择应自动展开所有分组")
        XCTAssertFalse(app.buttons["encounter_doc_groups_toggle_all"].exists, "分享选择态不显示全部收起按钮")
        app.buttons["encounter_share_select_cancel"].tap()
        XCTAssertTrue(app.buttons["encounter_doc_groups_toggle_all"].waitForExistence(timeout: 3))
    }

    func testToastDismissesQuicklyOnTapAndAutoHidesShorter() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openFileViewerFromAllFiles(app, titleKeyword: "已存血糖报告A")
        XCTAssertTrue(app.buttons["edit_from_viewer"].waitForExistence(timeout: 4))

        let toastQuery = app.staticTexts.matching(NSPredicate(format: "label == '单据信息已更新'"))
        func visibleToast() -> XCUIElement? {
            toastQuery.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        }
        func anyToastExists() -> Bool {
            toastQuery.allElementsBoundByIndex.contains(where: { $0.exists })
        }
        func waitVisibleToast(timeout: TimeInterval) -> XCUIElement? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let v = visibleToast() { return v }
                usleep(30_000)
            }
            return visibleToast()
        }

        // 第一次：手动点真实可见（isHittable）的 toast 文本立即关闭（避开 sheet 转场期间在 AX 树残留的不可点同名 toast）
        app.buttons["edit_from_viewer"].tap()
        popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型").tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        app.buttons["save_doc_meta_button"].tap()
        let visibleToastEl = waitVisibleToast(timeout: 3)
        XCTAssertNotNil(visibleToastEl, "保存单据信息后应弹出可见 toast 提示")
        let tTap0 = Date()
        visibleToastEl?.tap()
        while anyToastExists(), Date().timeIntervalSince(tTap0) < 2 { usleep(30_000) }
        XCTAssertFalse(anyToastExists(), "点可见 toast 后所有同名 toast 应立即消失")
        XCTAssertLessThan(Date().timeIntervalSince(tTap0), 1.5, "手动点关闭应快速完成（实测 \(Date().timeIntervalSince(tTap0))s）")

        // 第二次：不点也应默认约 2 秒自动消失（旧短文案为 3 秒）
        app.buttons["edit_from_viewer"].tap()
        popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型").tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        app.buttons["save_doc_meta_button"].tap()
        XCTAssertNotNil(waitVisibleToast(timeout: 3), "再次保存应再弹可见 toast")
        let tAuto0 = Date()
        while anyToastExists(), Date().timeIntervalSince(tAuto0) < 4 { usleep(30_000) }
        XCTAssertFalse(anyToastExists(), "toast 应自动消失")
        let elapsed = Date().timeIntervalSince(tAuto0)
        XCTAssertLessThan(elapsed, 2.8, "短文案默认留存应已缩短（实测自动消失间隔 \(elapsed)s）")
    }

    func testNewExpenseMedAndSelfPayOnlyWithAutoFill() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        let expEntry = app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch
        XCTAssertTrue(expEntry.waitForExistence(timeout: 3))
        expEntry.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["expense_status_filter"].exists, "费用页不再提供报销状态筛选")
        XCTAssertFalse(app.staticTexts["已报销到账"].exists, "汇总区不再显示报销到账")
        shot(app, "expenses_page_no_reimb_status")

        app.buttons["记费用"].firstMatch.tap()
        let saveBtn = app.buttons["save_new_expense_button"]
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["录入费用"].exists)
        XCTAssertFalse(app.textFields["商保/二次报销（元，可选）"].exists)
        XCTAssertFalse(app.buttons["报销状态"].exists)

        let totalField = app.textFields["总费用（元）"]
        let insField = app.textFields["医保支付（元，可选）"]
        let selfField = app.textFields["个人自付（元，可选）"]
        XCTAssertTrue(totalField.exists && insField.exists && selfField.exists)
        totalField.tap()
        totalField.typeText("100")
        insField.tap()
        insField.typeText("30")
        for _ in 0..<20 where (selfField.value as? String) != "70.00" { usleep(100_000) }
        XCTAssertEqual(selfField.value as? String, "70.00", "输总费用与医保后自动算出个人自付 70.00")
        shot(app, "new_expense_med_selfpay_autofill")

        let kbDone = app.buttons["keyboard_dismiss_done"]
        if kbDone.waitForExistence(timeout: 2) && kbDone.isHittable { kbDone.tap() }
        for _ in 0..<15 where !(saveBtn.exists && saveBtn.isEnabled && saveBtn.isHittable) { usleep(100_000) }
        XCTAssertTrue(saveBtn.isEnabled)
        saveBtn.tap()
        XCTAssertTrue(saveBtn.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["¥100.00"].firstMatch.waitForExistence(timeout: 4) || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '70.00'")).firstMatch.exists)
    }

    func testMergeUndoViaToastRestoresMergedDocuments() {
        // 走真实合并入口：批量核对 4 份种子 -> 打开多选合并或直接单份并入上一张
        let app = launchWithArgs(["-UITestSeedBatchReview4"])
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))
        let beforeCount = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label CONTAINS '/ 4 张'")).firstMatch
        XCTAssertTrue(beforeCount.waitForExistence(timeout: 4), "合并前批次应显示为 4 张")
        // 核对页有更多菜单「多选合并几页…」或上一张并入：用工具栏 open_batch_merge_pages
        let mergeEntry = app.buttons["open_batch_merge_pages"].firstMatch
        if mergeEntry.exists {
            mergeEntry.tap()
        } else {
            app.buttons["review_more_menu"].tap()
            let menuMerge = app.buttons["open_batch_merge_pages"].firstMatch
            XCTAssertTrue(menuMerge.waitForExistence(timeout: 3))
            menuMerge.tap()
        }
        // 进入内嵌合并子页后找确认合并按钮（同容器切换，底层页码栏此时不在树中）
        let confirmMerge = app.buttons["confirm_batch_merge"].firstMatch
        XCTAssertTrue(confirmMerge.waitForExistence(timeout: 4), "应打开多选合并页")
        confirmMerge.tap()

        let undoQuery = app.buttons.matching(identifier: "toast_undo_button")
        var sawUndo = false
        for _ in 0..<40 where !sawUndo {
            sawUndo = undoQuery.allElementsBoundByIndex.contains(where: { $0.exists })
            if !sawUndo { Thread.sleep(forTimeInterval: 0.1) }
        }
        XCTAssertTrue(sawUndo, "合并成功后应弹出带撤销按钮的提示条")
        shot(app, "merge_undo_toast_visible")
        var tappedUndo = false
        for _ in 0..<20 where !tappedUndo {
            if let hit = undoQuery.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                hit.tap()
                tappedUndo = true
            } else {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        XCTAssertTrue(tappedUndo, "应点中前景可见的撤销按钮")
        XCTAssertTrue(app.staticTexts["已撤销合并"].firstMatch.waitForExistence(timeout: 5), "点撤销后应提示已撤销合并并恢复原单据")
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertFalse(undoQuery.allElementsBoundByIndex.contains(where: { $0.exists && $0.isHittable }), "撤销后不再残留可点的撤销按钮")
    }

    func testMergeWithPreviousUndoAndOverlongTitleGuard() {
        let app = launchWithArgs(["-UITestSeedBatchReview4"])
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6))

        let fourPages = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/ 4 张'")).firstMatch
        let threePages = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/ 3 张'")).firstMatch
        XCTAssertTrue(fourPages.waitForExistence(timeout: 4))

        let mergeBtn = app.buttons["merge_with_previous_doc"]
        if !mergeBtn.exists { app.buttons["next_review_doc"].tap() }
        XCTAssertTrue(mergeBtn.waitForExistence(timeout: 3), "非首张应提供「合并上一张」入口")

        mergeBtn.tap()
        let undoBtn = app.buttons.matching(identifier: "toast_undo_button").firstMatch
        XCTAssertTrue(undoBtn.waitForExistence(timeout: 5), "单张并入上一张成功后应弹出可撤销提示")
        XCTAssertTrue(threePages.waitForExistence(timeout: 3), "合并后本批应为 3 张")
        shot(app, "merge_with_previous_undo_toast")

        undoBtn.tap()
        XCTAssertTrue(app.staticTexts["已撤销合并"].firstMatch.waitForExistence(timeout: 5), "撤销后应提示已撤销合并")
        XCTAssertTrue(fourPages.waitForExistence(timeout: 4), "撤销合并后应恢复为 4 张")

        if !mergeBtn.exists { app.buttons["next_review_doc"].tap() }
        XCTAssertTrue(mergeBtn.waitForExistence(timeout: 3))
        let titleField = app.textFields["review_doc_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 3))
        titleField.tap()
        let existing = titleField.value as? String ?? ""
        titleField.typeText(String(repeating: "\u{8}", count: existing.count + 2) + String(repeating: "长", count: 65))
        let kbDone = app.buttons["keyboard_dismiss_done"]
        if kbDone.waitForExistence(timeout: 2) && kbDone.isHittable { kbDone.tap() }

        mergeBtn.tap()
        XCTAssertTrue(app.staticTexts["名称超过 60 字，请先修改后再合并"].waitForExistence(timeout: 4), "超长名称应拦截合并并提示先改名")
        XCTAssertTrue(app.buttons["confirm_error_locator"].waitForExistence(timeout: 2))
        XCTAssertTrue(fourPages.exists, "名称超长拦截后不得发生合并")
        XCTAssertFalse(threePages.exists)
        XCTAssertFalse(undoBtn.exists)
        shot(app, "merge_overlong_title_blocked")
    }

    private func setAmountField(_ field: XCUIElement, _ text: String, app: XCUIApplication) {
        for attempt in 0..<4 {
            for _ in 0..<4 where !field.isHittable {
                let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
                a.press(forDuration: 0.05, thenDragTo: b)
                usleep(200_000)
            }
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true {
                field.tap()
                usleep(300_000)
            }
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            usleep(150_000)
            field.typeText(String(repeating: "\u{8}", count: 50))
            if !text.isEmpty { field.typeText(text) }
            usleep(200_000)
            if (field.value as? String) == text { return }
            if attempt == 3 {
                XCTFail("金额输入框 \(field) 值未写入预期 \(text)，实际 \(String(describing: field.value))")
                return
            }
        }
    }

    func testExpenseOverTotalBlockedAndDifferenceHintNonBlocking() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))

        app.buttons["记费用"].firstMatch.tap()
        let saveBtn = app.buttons["save_new_expense_button"]
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 4))

        let totalField = app.textFields["总费用（元）"]
        let insField = app.textFields["医保支付（元，可选）"]
        let selfField = app.textFields["个人自付（元，可选）"]

        // 1. 总费用 100、医保 120 → 红字点明医保支付且保存按钮禁用
        setAmountField(totalField, "100", app: app)
        setAmountField(insField, "120", app: app)
        let errText = app.staticTexts["new_expense_validation_error"]
        XCTAssertTrue(errText.waitForExistence(timeout: 3), "医保超总额应显示红字校验错误")
        XCTAssertTrue(errText.label.contains("医保支付") && errText.label.contains("总费用"), "报错应标明具体字段，实际：\(errText.label)")
        for _ in 0..<15 where saveBtn.isEnabled { usleep(100_000) }
        XCTAssertFalse(saveBtn.isEnabled, "医保超总额时保存按钮必须禁用")
        let kbDone0 = app.buttons["keyboard_dismiss_done"]
        if kbDone0.waitForExistence(timeout: 2) && kbDone0.isHittable { kbDone0.tap() }
        usleep(200_000)
        shot(app, "expense_over_total_blocked")

        // 2. 先填医保再下调总额场景：重设总费用为 200（医保 120 合法），再把总费用下调到 100（仍阻断）
        setAmountField(totalField, "200", app: app)
        for _ in 0..<20 where saveBtn.isEnabled == false { usleep(100_000) }
        XCTAssertTrue(saveBtn.isEnabled, "总费用调到 200 后医保 120 不再超总额，保存恢复可用")
        setAmountField(totalField, "100", app: app)
        for _ in 0..<20 where saveBtn.isEnabled { usleep(100_000) }
        XCTAssertFalse(saveBtn.isEnabled, "下调总额到 100 后医保 120 再次超总额应禁用保存")

        // 3. 改医保为 80、手改自付为 10 → 合计 90 小于总额 100 仅提示核对差额，不阻止保存
        setAmountField(insField, "80", app: app)
        setAmountField(selfField, "10", app: app)
        let diffHint = app.staticTexts["new_expense_difference_hint"]
        XCTAssertTrue(diffHint.waitForExistence(timeout: 3), "合计小于总额应出现差额核对提示")
        XCTAssertFalse(errText.exists, "非阻断差额提示时不显示红字阻断错误")
        for _ in 0..<20 where !saveBtn.isEnabled { usleep(100_000) }
        XCTAssertTrue(saveBtn.isEnabled, "合计小于总额（可能有其它支付方式）不应阻止保存")
        let kbDone1 = app.buttons["keyboard_dismiss_done"]
        if kbDone1.waitForExistence(timeout: 2) && kbDone1.isHittable { kbDone1.tap() }
        usleep(200_000)
        shot(app, "expense_difference_hint_nonblocking")

        // 4. 自付单项超总额（手改自付 120 > 总 100）→ 阻断并标明个人自付
        setAmountField(selfField, "120", app: app)
        for _ in 0..<20 where (errText.exists ? errText.label.contains("个人自付") : false) == false { usleep(100_000) }
        XCTAssertTrue(errText.exists && errText.label.contains("个人自付"), "手改自付超总额也应标明个人自付并阻止")
        XCTAssertFalse(saveBtn.isEnabled)
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(saveBtn.waitForNonExistence(timeout: 3))
    }

    func testExpenseEditSheetOverTotalAndDifferenceHint() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))

        func dismissKeyboard() {
            let kbDone = app.buttons["keyboard_dismiss_done"]
            if kbDone.waitForExistence(timeout: 2) && kbDone.isHittable { kbDone.tap() }
            usleep(200_000)
        }
        func replaceField(_ field: XCUIElement, _ text: String) {
            setAmountField(field, text, app: app)
        }

        app.buttons["记费用"].firstMatch.tap()
        XCTAssertTrue(app.buttons["save_new_expense_button"].waitForExistence(timeout: 4))
        setAmountField(app.textFields["总费用（元）"], "100", app: app)
        setAmountField(app.textFields["医保支付（元，可选）"], "30", app: app)
        dismissKeyboard()
        app.buttons["save_new_expense_button"].tap()
        XCTAssertTrue(app.buttons["save_new_expense_button"].waitForNonExistence(timeout: 4))

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '自付' AND label CONTAINS '30'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4), "新建费用后明细列表应出现该记录")
        row.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForExistence(timeout: 4))

        let insField = app.textFields["医保支付"]
        let selfField = app.textFields["个人自付"]
        let err = app.staticTexts["expense_validation_error"]
        let saveEdit = app.buttons["保存修改"]

        replaceField(insField, "120")
        dismissKeyboard()
        XCTAssertTrue(err.waitForExistence(timeout: 3) && err.label.contains("医保支付"), "编辑页医保超总额应显示红字错误，实际：\(err.label)")
        XCTAssertFalse(saveEdit.isEnabled, "编辑页医保超总额必须禁用保存修改")
        shot(app, "expense_edit_over_total_blocked")

        replaceField(insField, "40")
        dismissKeyboard()
        XCTAssertTrue(err.waitForExistence(timeout: 3) && err.label.contains("合计"), "编辑页自付 70 + 医保 40 合计超总额 100 应阻断合计，实际：\(err.label)")
        XCTAssertFalse(saveEdit.isEnabled)

        replaceField(selfField, "20")
        dismissKeyboard()
        let hint = app.staticTexts["edit_expense_difference_hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 3), "合计小于总额应显示差额提示")
        XCTAssertFalse(err.exists)
        XCTAssertTrue(saveEdit.isEnabled)
        shot(app, "expense_edit_difference_hint")

        for _ in 0..<5 where !saveEdit.isHittable { app.swipeUp() }
        saveEdit.tap()
        XCTAssertTrue(app.navigationBars["编辑费用记录"].waitForNonExistence(timeout: 4))
        let updatedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '自付' AND label CONTAINS '20' AND label CONTAINS '40'")).firstMatch
        XCTAssertTrue(updatedRow.waitForExistence(timeout: 4), "保存修改后明细应更新为自付 20、医保 40")
    }

    func testEmptyCandidateFormShowsHonestUnclassifiedAndOptionalDate() {
        let app = launchWithArgs(["-UITestSeedVisitAttachBase"])
        openFileViewerFromAllFiles(app, titleKeyword: "识别失败原件B")
        let reviewBtn = app.buttons["viewer_swipe_up_review"]
        XCTAssertTrue(reviewBtn.waitForExistence(timeout: 4), "原件查看器应提供核对入口")
        reviewBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        let manualEntryBtn = app.buttons["查看原件后手动补录"]
        XCTAssertTrue(manualEntryBtn.waitForExistence(timeout: 4))
        manualEntryBtn.tap()

        let kindPicker = app.descendants(matching: .any).matching(identifier: "empty_doc_kind_picker").firstMatch
        XCTAssertTrue(kindPicker.waitForExistence(timeout: 4))
        let pickerText = "\(kindPicker.label) \(kindPicker.value as? String ?? "")"
        XCTAssertTrue(pickerText.contains("未分类"), "未分类单据类型选择器应如实显示未分类，实际：\(pickerText)")
        XCTAssertFalse(pickerText.contains("门诊病历"), "未分类单据不得伪装显示成门诊病历")

        let dateSwitch = app.switches["已知单据日期"]
        XCTAssertTrue(dateSwitch.waitForExistence(timeout: 3), "未知日期应提供「已知单据日期」开关而非默认填今天")
        XCTAssertEqual(dateSwitch.value as? String, "0")
        XCTAssertFalse(app.buttons["日期选择器"].exists, "开关关闭时不显示日期选择器、不默认展示今天")

        let barTarget = app.buttons["inline_archive_target"]
        let anchorField = app.textFields["review_doc_title_field"]
        func ensureSwitchAboveBottomBar() {
            for _ in 0..<8 where !(dateSwitch.exists && dateSwitch.isHittable
                && barTarget.exists
                && dateSwitch.frame.minY > 150
                && dateSwitch.frame.maxY < barTarget.frame.minY - 8) {
                let start = anchorField.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let end = start.withOffset(CGVector(dx: 0, dy: -230))
                start.press(forDuration: 0.08, thenDragTo: end)
                usleep(300_000)
            }
        }
        func tapSwitchKnob() {
            dateSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        }
        ensureSwitchAboveBottomBar()
        tapSwitchKnob()
        for _ in 0..<20 where (dateSwitch.value as? String) != "1" { usleep(100_000) }
        XCTAssertEqual(dateSwitch.value as? String, "1", "打开已知单据日期开关后开关值应为 1")
        XCTAssertTrue(app.buttons["日期选择器"].waitForExistence(timeout: 3), "用户明确打开开关后才显示日期选择器")
        ensureSwitchAboveBottomBar()
        tapSwitchKnob()
        for _ in 0..<20 where (dateSwitch.value as? String) != "0" { usleep(100_000) }
        XCTAssertTrue(app.buttons["日期选择器"].waitForNonExistence(timeout: 3), "再次关闭开关后日期清空且不显示选择器")
        shot(app, "59-空候选未分类与可选日期诚实显示")
    }

    private func typeIntoField(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(text)
    }

    private func assertKeyboardDismissWorks(_ app: XCUIApplication, focusedField: XCUIElement, shotName: String) {
        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 4), "键盘上方应展示 App 的「收起键盘」工具栏项")
        // 工具栏在键盘上滑动画初期即进入 AX 树，需等动画稳定后再判 isHittable，避免读到移动中 frame 造成偶发假失败
        var hittable = false
        for _ in 0..<10 where !hittable {
            usleep(250_000)
            hittable = dismiss.exists && dismiss.isHittable
        }
        XCTAssertTrue(hittable, "「收起键盘」动画稳定后应可点击")
        XCTAssertGreaterThanOrEqual(dismiss.frame.height, 36, "收起键盘可点高度不应小于 36pt，实际 \(dismiss.frame.height)")
        shot(app, shotName)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 3), "点击收起键盘后工具栏项应消失")
        XCTAssertTrue((focusedField.value(forKey: "hasKeyboardFocus") as? Bool) != true, "点击收起后输入框应失去键盘焦点")
    }

    func testOnboardingKeyboardDismissWorksForWelcomeTextAndBirthYearNumberPad() {
        let app = launchWithArgs([])
        XCTAssertTrue(app.buttons["创建并开始使用"].waitForExistence(timeout: 6))
        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        typeIntoField(nameField, "妈妈")
        assertKeyboardDismissWorks(app, focusedField: nameField, shotName: "fix-onboarding-initial-keyboard")

        app.buttons["创建并开始使用"].tap()
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["member_switcher"].firstMatch.tap()
        let addItem = popoverItem(app, label: "添加家庭成员")
        XCTAssertTrue(addItem.waitForExistence(timeout: 3))
        addItem.tap()
        XCTAssertTrue(app.navigationBars["添加家庭成员"].waitForExistence(timeout: 4))

        let yearField = app.textFields["出生年份（可选，如：1958）"]
        typeIntoField(yearField, "1960")
        assertKeyboardDismissWorks(app, focusedField: yearField, shotName: "fix-onboarding-year-numberpad-keyboard")
    }

    func testReviewKeyboardOpenKeepsValueFieldReachableAndRestoresArchiveBarOnDismiss() {
        let app = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 6))
        app.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '去核对'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))

        let manualAdd = app.buttons["manual_add_candidate"]
        let confirmBar = app.buttons["confirm_review_button"]
        for _ in 0..<6 {
            if manualAdd.exists && manualAdd.isHittable && manualAdd.frame.maxY < confirmBar.frame.minY - 8 && manualAdd.frame.minY > 140 { break }
            swipeFrontListUp(app)
            usleep(250_000)
        }
        manualAdd.tap()
        let item = app.buttons["补一条检验指标"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        let nameField = app.textFields["如 空腹血糖 / HbA1c"]
        typeIntoField(nameField, "空腹血糖")
        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 4))
        usleep(500_000)

        XCTAssertFalse(app.buttons["inline_archive_target"].exists, "键盘弹起时输入区应占满中部屏幕，不显示底部去向与确认栏")
        XCTAssertTrue(app.buttons["review_keyboard_show_original"].exists, "键盘弹起时导航栏应提供一键看图入口")
        shot(app, "fix-review-keyboard-open-layout")

        // 打字中一键全屏看原图（关闭后回到核对页）
        app.buttons["review_keyboard_show_original"].tap()
        XCTAssertTrue(app.navigationBars["原件与识别对照"].waitForExistence(timeout: 4))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
        usleep(500_000)

        let valueField = app.textFields["数值或 <0.01 / 阴性"].firstMatch
        XCTAssertTrue(valueField.waitForExistence(timeout: 3))
        let scrollView = app.collectionViews.firstMatch
        for _ in 0..<6 {
            if valueField.isHittable { break }
            let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.15, thenDragTo: end)
            usleep(300_000)
        }
        XCTAssertTrue(valueField.isHittable, "键盘弹起且无底部遮挡时，检测结果输入框应完整可见可点")
        valueField.tap()
        usleep(350_000)
        if (valueField.value(forKey: "hasKeyboardFocus") as? Bool) != true {
            valueField.tap()
            usleep(400_000)
        }
        valueField.typeText("7.8")
        XCTAssertTrue((valueField.value as? String)?.contains("7.8") == true, "输入数值应真实写入检测结果框")

        let dismissNow = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismissNow.waitForExistence(timeout: 2) && dismissNow.isHittable)
        dismissNow.tap()
        XCTAssertTrue(dismissNow.waitForNonExistence(timeout: 3), "点收起键盘后键盘应收起")
        XCTAssertTrue(app.buttons["inline_archive_target"].waitForExistence(timeout: 3), "键盘收起后底部「保存到」去向行应恢复显示")
        XCTAssertTrue(app.buttons["confirm_review_button"].waitForExistence(timeout: 3) && app.buttons["confirm_review_button"].isHittable, "键盘收起后底部主确认按钮恢复可见可点")
    }

    func testObservationEntryKeyboardBarDismissesAndSavesCleanly() {
        let app = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(app.buttons["指标"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["指标"].firstMatch.tap()
        let manual = app.buttons.matching(NSPredicate(format: "label CONTAINS '手动记一项'")).firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        manual.tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForExistence(timeout: 4))
        app.buttons["obs_indicator_selector"].tap()
        XCTAssertTrue(app.navigationBars["选择指标"].waitForExistence(timeout: 4))
        let search = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch : app.textFields.firstMatch
        typeIntoField(search, "FixCheckGLU")
        let createBtn = app.buttons["create_custom_indicator"]
        XCTAssertTrue(createBtn.waitForExistence(timeout: 3))
        createBtn.tap()

        typeIntoField(app.textFields["数值或文本结果（如 7.2 / <0.01 / 阴性）"], "7.2")
        let lowField = app.textFields["obs_ref_low_field"]
        lowField.tap()
        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 4))
        usleep(700_000)

        XCTAssertTrue(lowField.isHittable, "聚焦的参考下限输入框在键盘弹起时应可见可点")
        XCTAssertLessThanOrEqual(lowField.frame.maxY, dismiss.frame.minY, "聚焦输入框底边应在键盘工具栏上方而非被工具栏盖住")
        print("REVIEW_FIXED_ENTRY lowMaxY=\(lowField.frame.maxY) dismissMinY=\(dismiss.frame.minY) dismissHeight=\(dismiss.frame.height)")
        shot(app, "fix-entry-keyboard-layout")

        assertKeyboardDismissWorks(app, focusedField: lowField, shotName: "fix-entry-keyboard-before-dismiss")
        let saveBtn = app.buttons["save_manual_observation"]
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 2) && saveBtn.isHittable)
        saveBtn.tap()
        XCTAssertTrue(app.navigationBars["录入指标"].waitForNonExistence(timeout: 4), "收起键盘后保存指标应正常入库并关闭弹窗")
    }

    func testMemberSwitcherInsideExpensesAndConditionsStaysOnPageAndRefreshesData() {
        let app = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["member_switcher"].firstMatch.tap()
        let addItem = popoverItem(app, label: "添加家庭成员")
        XCTAssertTrue(addItem.waitForExistence(timeout: 3))
        addItem.tap()
        XCTAssertTrue(app.navigationBars["添加家庭成员"].waitForExistence(timeout: 4))
        typeIntoField(app.textFields["姓名或称呼（如：本人 / 妈妈）"], "爸爸")
        let kbDismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        if kbDismiss.waitForExistence(timeout: 2) && kbDismiss.isHittable {
            kbDismiss.tap()
            usleep(300_000)
        }
        app.buttons["保存成员"].tap()
        XCTAssertTrue(app.buttons["拍第一张单据或传报告"].waitForExistence(timeout: 5))

        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.staticTexts["费用与报销"].waitForExistence(timeout: 4))
        app.staticTexts["费用与报销"].tap()
        XCTAssertTrue(app.navigationBars["费用与报销"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["暂无费用明细"].waitForExistence(timeout: 4), "爸爸名下无费用时应显示空态")

        // 页内右上角切换成员到「妈妈(演示)」：必须停留在费用页且列表刷新出演示妈妈的费用
        app.buttons["member_switcher"].firstMatch.tap()
        let momItem = popoverItem(app, label: "妈妈(演示)")
        XCTAssertTrue(momItem.waitForExistence(timeout: 3))
        momItem.tap()
        usleep(600_000)
        XCTAssertTrue(app.navigationBars["费用与报销"].exists, "费用页内切换成员不得把当前页弹回「我的」根页")
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.label.contains("妈妈(演示)"))
        XCTAssertTrue(app.staticTexts["暂无费用明细"].waitForNonExistence(timeout: 4), "切换成员后费用数据应刷新，不能停留在旧成员空态")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '自付'")).firstMatch.waitForExistence(timeout: 4), "演示妈妈的费用明细行应展示出来")

        // 切回爸爸仍停留在费用页且回到空态
        app.buttons["member_switcher"].firstMatch.tap()
        let dadItem = popoverItem(app, label: "爸爸")
        XCTAssertTrue(dadItem.waitForExistence(timeout: 3))
        dadItem.tap()
        usleep(500_000)
        XCTAssertTrue(app.navigationBars["费用与报销"].exists)
        XCTAssertTrue(app.staticTexts["暂无费用明细"].waitForExistence(timeout: 4))
        shot(app, "fix-expenses-member-switch-in-place")

        // 疾病档案入口已按产品决定下线：返回「我的」根页后断言不再展示
        let expNavButtons = app.navigationBars["费用与报销"].buttons.allElementsBoundByIndex
        let backBtn = expNavButtons.min { $0.frame.minX < $1.frame.minX }
        XCTAssertNotNil(backBtn)
        backBtn?.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["疾病档案"].exists)
    }

    func testMetaEditSheetShowsUnclassifiedHonestlyAndRenameKeepsKindUnclassified() {
        let app = launchWithArgs(["-UITestSeedInboxManage"])
        openFileViewerFromAllFiles(app, titleKeyword: "医院单据")
        let editBtn = app.buttons["edit_from_viewer"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 4))
        editBtn.tap()
        let menuItem = popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型")
        XCTAssertTrue(menuItem.waitForExistence(timeout: 3))
        menuItem.tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))

        func unclassifiedKindVisible() -> Bool {
            if app.staticTexts["未分类"].exists { return true }
            return app.buttons.matching(NSPredicate(format: "label == '单据类型'")).allElementsBoundByIndex
                .contains(where: { $0.exists && ($0.value as? String) == "未分类" })
        }
        XCTAssertTrue(unclassifiedKindVisible() || {
            usleep(500_000)
            return unclassifiedKindVisible()
        }(), "修改单据信息里未分类类型应如实显示「未分类」而非「其他」或「门诊病历」")

        let titleField = app.textFields["doc_meta_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 3))
        titleField.tap()
        titleField.typeText(String(repeating: "\u{8}", count: 16))
        titleField.typeText("查血传染四项")
        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        if dismiss.waitForExistence(timeout: 2) && dismiss.isHittable {
            dismiss.tap()
        }
        app.buttons["save_doc_meta_button"].tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForNonExistence(timeout: 4))

        // 重新打开编辑表单：自定义名称保留且单据类型仍是「未分类」（未被静默写成 .other）
        XCTAssertTrue(editBtn.waitForExistence(timeout: 3))
        editBtn.tap()
        let menuItem2 = popoverItem(app, label: "修改名称 / 日期 / 医院 / 类型")
        XCTAssertTrue(menuItem2.waitForExistence(timeout: 3))
        menuItem2.tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        XCTAssertTrue((app.textFields["doc_meta_title_field"].value as? String) == "查血传染四项")
        XCTAssertTrue(unclassifiedKindVisible(), "仅改名保存后单据类型不得被改成「其他」，应仍为未分类")
        shot(app, "fix-meta-edit-unclassified-and-rename")
    }

    func testImportReviewConfirmUnifiesRenameImageCompareAndAutoArchive() {
        let app = launchWithArgs(["-UITestSeedPrefillAttach"])
        let reviewEntry = app.buttons["saved_confirm_review"]
        let groupPrimary = app.buttons["saved_group_organize"]
        XCTAssertTrue(reviewEntry.waitForExistence(timeout: 6), "多份纯成功导入页保留「核对指标」次级入口")
        XCTAssertEqual(reviewEntry.label, "核对指标", "核对指标固定为次级操作，不再占据主按钮改名")
        XCTAssertTrue(reviewEntry.isEnabled, "非冲突多份默认已全选，核对指标可直接点击")
        XCTAssertTrue(groupPrimary.exists && groupPrimary.label == "预览这 2 份分组", "多份主按钮统一围绕文件去向命名并写明份数，实际：\(groupPrimary.label)")
        XCTAssertTrue(groupPrimary.frame.minY < reviewEntry.frame.minY, "文件去向主按钮在上方，核对指标在下方次级区")
        XCTAssertTrue(app.buttons["saved_attach_encounter"].exists, "直接添加到就诊仍保留为次级入口")
        reviewEntry.tap()

        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第 1 / 2 张"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["review_zoom_original_button"].waitForExistence(timeout: 4), "原图应默认同屏展开供对照")
        XCTAssertFalse(app.buttons["explicit_archive_button"].exists, "底部不应再有两个并排按钮")

        // 放大对照全屏查看原图并可关闭返回
        app.buttons["review_zoom_original_button"].tap()
        XCTAssertTrue(app.navigationBars["原件与识别对照"].waitForExistence(timeout: 4))
        shot(app, "flow-fullscreen-compare")
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))

        // 看着原图直接改名字，键盘可收起
        let titleField = app.textFields["review_doc_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 3))
        titleField.tap()
        titleField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        titleField.typeText("空腹血糖全套")
        let dismissKb = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismissKb.waitForExistence(timeout: 3) && dismissKb.isHittable)
        dismissKb.tap()
        XCTAssertTrue(dismissKb.waitForNonExistence(timeout: 3))

        // 前后手动翻页比较相邻截图，改名草稿不丢
        app.buttons["next_review_doc"].tap()
        XCTAssertTrue(app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 4))
        app.buttons["previous_review_doc"].tap()
        XCTAssertTrue(app.staticTexts["第 1 / 2 张"].waitForExistence(timeout: 4))
        XCTAssertTrue((app.textFields["review_doc_title_field"].value as? String)?.contains("空腹血糖全套") == true, "前后翻页后自定义名称草稿不应丢失")

        // 主按钮连续确认：两张自动归入同一次新建就诊并打开详情，显示自定义名称与撤销横幅
        let primary = app.buttons["confirm_review_button"]
        XCTAssertEqual(primary.label, "确认并继续")
        primary.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["confirm_review_button"].label, "确认并完成")
        shot(app, "flow-review-second-doc")
        app.buttons["confirm_review_button"].tap()

        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（2）"].waitForExistence(timeout: 8), "最后一张保存后应自动归入就诊并打开详情")
        XCTAssertTrue(app.staticTexts["空腹血糖全套"].waitForExistence(timeout: 4), "核对页改的名字应显示在就诊文件列表里")
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 4))
        shot(app, "flow-archived-visit-with-custom-names")
    }

    func testEncounterRowRenameShowsOriginalAndDropsClutterText() {
        let app = launchWithArgs(["-DemoMode"])
        XCTAssertTrue(app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 6))
        let visitCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '份单据' AND label CONTAINS '门诊'")).firstMatch
        XCTAssertTrue(visitCard.waitForExistence(timeout: 5))
        visitCard.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '本次就诊的文件'")).firstMatch.waitForExistence(timeout: 5))

        let renameBtn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_rename_'")).firstMatch
        XCTAssertTrue(renameBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch.exists, "类型标签仍可直接点改")
        XCTAssertFalse(app.staticTexts["点标签选类型"].exists, "去掉冗余的点标签选类型提示小字")
        shot(app, "flow-encounter-rows-clean")

        renameBtn.tap()
        XCTAssertTrue(app.navigationBars["重命名单据"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["rename_zoom_original"].waitForExistence(timeout: 3), "改名弹窗应带原图与放大入口")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "rename_original_preview").firstMatch.waitForExistence(timeout: 3))
        shot(app, "flow-rename-sheet-with-image")

        app.buttons["rename_zoom_original"].tap()
        XCTAssertTrue(app.navigationBars["原件与识别对照"].waitForExistence(timeout: 4))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["重命名单据"].waitForExistence(timeout: 4))

        let input = app.textFields["document_rename_input"]
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        input.typeText("查血传染四项")
        let kbDismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        if kbDismiss.waitForExistence(timeout: 2) && kbDismiss.isHittable { kbDismiss.tap() }
        app.buttons["save_document_rename"].tap()
        XCTAssertTrue(app.navigationBars["重命名单据"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '查血传染四项'")).firstMatch.waitForExistence(timeout: 4))
    }

    func testWeChatImportGuideAndFilePickerEntry() {
        let app = launchWithArgs([])
        XCTAssertTrue(app.buttons["创建并开始使用"].waitForExistence(timeout: 6))
        app.buttons["本人"].tap()
        app.buttons["创建并开始使用"].tap()
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 6))

        app.buttons["tab_add"].tap()
        XCTAssertTrue(app.buttons["从文件导入"].waitForExistence(timeout: 4))
        let wechatRow = app.buttons["open_wechat_guide_from_capture"]
        XCTAssertTrue(wechatRow.waitForExistence(timeout: 3))
        wechatRow.tap()

        XCTAssertTrue(app.navigationBars["从微信聊天导入"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '存入就诊档案'")).firstMatch.exists, "指引必须写明真实扩展名称「存入就诊档案」")
        XCTAssertTrue(app.buttons["wechat_guide_open_wechat"].exists)
        shot(app, "flow-wechat-guide")
        app.buttons["wechat_guide_close"].tap()
        XCTAssertTrue(app.buttons["从文件导入"].waitForExistence(timeout: 3), "关闭指引后回到添加面板")

        // 再次进入指引，点「从文件 App 选择」应拉起系统文件选择器（多选 PDF/图片）
        app.buttons["open_wechat_guide_from_capture"].tap()
        XCTAssertTrue(app.navigationBars["从微信聊天导入"].waitForExistence(timeout: 4))
        app.buttons["wechat_guide_pick_files"].tap()
        let systemCancel = app.buttons.matching(NSPredicate(format: "label IN {'取消', 'Cancel'}")).firstMatch
        XCTAssertTrue(systemCancel.waitForExistence(timeout: 20), "点击从文件 App 选择后应弹出系统文件选择器（高负载下允许系统选择器启动耗时超过 8s）")
        systemCancel.tap()
        usleep(500_000)
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 4) || app.buttons["member_switcher"].firstMatch.waitForExistence(timeout: 4), "取消系统选择器后正常回到 App")
    }

    func testWeChatGuideBackToArchiveClosesGuideAndCaptureSheet() {
        let app = launchWithArgs([])
        XCTAssertTrue(app.buttons["创建并开始使用"].waitForExistence(timeout: 6))
        app.buttons["本人"].tap()
        app.buttons["创建并开始使用"].tap()
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 6))

        app.buttons["tab_add"].tap()
        XCTAssertTrue(app.buttons["open_wechat_guide_from_capture"].waitForExistence(timeout: 4))
        app.buttons["open_wechat_guide_from_capture"].tap()

        let backBtn = app.buttons["wechat_guide_back_to_app"]
        XCTAssertTrue(backBtn.waitForExistence(timeout: 4), "微信指引应提供「发好了，回到就诊档案」直达按钮")
        XCTAssertEqual(backBtn.label, "发好了，回到就诊档案")
        backBtn.tap()

        XCTAssertTrue(backBtn.waitForNonExistence(timeout: 4), "点回到就诊档案后微信指引页应立即关闭")
        XCTAssertTrue(app.buttons["从文件导入"].waitForNonExistence(timeout: 4), "点回到就诊档案后外层录入面板也应一并关闭，回到首页")
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 4) && app.buttons["tab_add"].isHittable, "回到首页后底部 + 应恢复可点击")
        shot(app, "wechat-guide-back-to-archive")
    }
}

import XCTest

/// 大批量混合单据（不同就诊日期、医院、单据类型、尺寸与长图）下的归档、待整理与补核对端到端验证。
@MainActor
final class BatchArchiveFlowUITests: XCTestCase {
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

    private func segmentItem(_ app: XCUIApplication, label: String) -> XCUIElement {
        let types = [NSNumber(value: XCUIElement.ElementType.button.rawValue)]
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND elementType IN %@", label, types))
            .firstMatch
    }

    private func inboxRowCount(_ app: XCUIApplication) -> Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox_doc_row_'")).count
    }

    func testMixedBatch20OneClickClusterArchiveAndOverallUndo() {
        let app = launch(seedArgument: "-UITestSeedMixedBatch20")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["第 1 / 20 张"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["inline_archive_target"].label.contains("市第一医院"))

        app.buttons["open_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 5))
        let summary = app.staticTexts["archive_plan_summary_text"]
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertEqual(summary.label, "归入 4 次就诊 15 份，5 份留待整理", "默认应按日期+医院分簇并匹配已有就诊：\(summary.label)")
        shot(app, "batch20-分组归档总览默认智能分组")

        // 把第 19 张（体检长图一）移到「留在待整理」，汇总份数即时更新；再移回原组恢复
        let doc19 = "D1000000-0000-0000-0000-000000000019"
        let chipMenu19 = popoverItem(app, id: "cluster_doc_menu_\(doc19)")
        XCTAssertTrue(chipMenu19.waitForExistence(timeout: 4) && chipMenu19.isHittable)
        chipMenu19.tap()
        let stayItem = popoverItem(app, label: "留在待整理")
        XCTAssertTrue(stayItem.waitForExistence(timeout: 3))
        stayItem.tap()
        XCTAssertEqual(summary.label, "归入 4 次就诊 14 份，6 份留待整理")

        // doc19 已移入排最后的「留在待整理」组；List 预加载屏幕外单元格（exists=true 未入屏），且 isHittable 只保证中心点可见，
        // 必须滚到整个 chip 都位于底部固定按钮上方再点，避免触点落到被底栏遮挡的下缘或底栏主按钮上
        let chipMenu19Again = popoverItem(app, id: "cluster_doc_menu_\(doc19)")
        let planConfirmBtn = app.buttons["confirm_cluster_plan_button"]
        var scrollTries = 0
        while scrollTries < 8 {
            let fullyAboveBar = chipMenu19Again.exists && chipMenu19Again.frame.maxY < planConfirmBtn.frame.minY - 8
                && chipMenu19Again.frame.minY > 130
            if fullyAboveBar { break }
            app.swipeUp()
            usleep(350_000)
            scrollTries += 1
        }
        XCTAssertTrue(chipMenu19Again.exists && chipMenu19Again.isHittable
            && chipMenu19Again.frame.maxY < planConfirmBtn.frame.minY - 8,
            "doc19 分组按钮应完整位于底部归档按钮上方（chip=\(chipMenu19Again.frame) confirm=\(planConfirmBtn.frame)）")
        chipMenu19Again.tap()
        let moveBack = popoverItem(app, label: "移到：2026-12-12 · 慈铭体检中心")
        XCTAssertTrue(moveBack.waitForExistence(timeout: 3))
        moveBack.tap()
        XCTAssertEqual(summary.label, "归入 4 次就诊 15 份，5 份留待整理")

        // 一键按分组归档：15 份进入 4 次就诊（含并入已有就诊），5 份无日期留在待整理
        let confirm = app.buttons["confirm_cluster_plan_button"]
        XCTAssertTrue(confirm.isHittable)
        confirm.tap()

        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 8), "部分文件留在待整理时应落到待整理页方便继续处理")
        let undoBtn = app.buttons["undo_attachment"]
        XCTAssertTrue(undoBtn.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已添加 15 份，5 份待整理'")).firstMatch.exists)
        XCTAssertEqual(inboxRowCount(app), 5, "默认 5 份无日期单据应留在待整理，实际 \(inboxRowCount(app))")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == '待核对'")).count, 5, "按分组添加不确认指标，留下的 5 份仍应为待核对")
        XCTAssertFalse(app.staticTexts["已核对 · 待归档"].exists, "按分组添加不得把未核对文件变成已核对")
        shot(app, "batch20-分簇归档后5份留待整理与整体撤销横幅")

        // 一次撤销把跨 4 个就诊的 15 份全部退回待整理（共 20 份回到待整理）
        undoBtn.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已移出 15 份文件'")).firstMatch.waitForExistence(timeout: 6))
        let rowsAfterUndo = inboxRowCount(app)
        XCTAssertEqual(rowsAfterUndo, 20, "整体撤销后 20 份应全部回到待整理，实际 \(rowsAfterUndo)")

        // 回到首页：原有就诊 E0 仍只剩它原本的 1 份单据（整体撤销不误伤原有归属，也不残留混入文件）
        app.navigationBars.buttons.element(boundBy: 0).tap()
        usleep(500_000)
        let e0Card = app.buttons.matching(NSPredicate(format: "label CONTAINS '北京大学人民医院' AND label CONTAINS '份单据'")).firstMatch
        var tries = 0
        while !e0Card.exists && tries < 4 {
            app.swipeUp()
            usleep(300_000)
            tries += 1
        }
        XCTAssertTrue(e0Card.waitForExistence(timeout: 3), "首页应能看到原有就诊卡片")
        XCTAssertTrue(e0Card.label.contains("1 份单据"), "撤销后 E0 应恢复为原本仅有的 1 份单据，实际：\(e0Card.label)")
    }

    func testPerDocChoiceNotStickyAndPreviewHeightAndLongImageFitToggle() {
        let app = launch(seedArgument: "-UITestSeedMixedBatch20")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))

        let target = app.buttons["inline_archive_target"]
        XCTAssertTrue(target.waitForExistence(timeout: 4))
        target.tap()
        let stayItem = popoverItem(app, label: "留在待整理")
        XCTAssertTrue(stayItem.waitForExistence(timeout: 3))
        stayItem.tap()
        XCTAssertTrue(app.buttons["inline_archive_target"].label.contains("留在待整理"))

        app.buttons["next_review_doc"].tap()
        XCTAssertTrue(app.staticTexts["第 2 / 20 张"].waitForExistence(timeout: 4))
        let target2 = app.buttons["inline_archive_target"].label
        XCTAssertTrue(target2.contains("2026-12-10") && target2.contains("市第一医院") && !target2.contains("留在待整理"),
                      "第 1 张改去向不应粘滞到第 2 张，实际：\(target2)")

        // 原图两档高度切换：容器高度从约 200 变为约 320
        let previewBox = app.descendants(matching: .any).matching(identifier: "review_inline_original_container").firstMatch
        XCTAssertTrue(previewBox.waitForExistence(timeout: 3))
        let heightBtn = app.buttons["toggle_preview_height"]
        XCTAssertTrue(heightBtn.exists)
        let h1 = previewBox.frame.height
        heightBtn.tap()
        let h2 = previewBox.frame.height
        XCTAssertGreaterThan(h2, h1 + 60, "点大图后原图面板应变高（\(h1) → \(h2)）")
        app.buttons["toggle_preview_height"].tap()
        usleep(200_000)
        XCTAssertLessThan(app.descendants(matching: .any).matching(identifier: "review_inline_original_container").firstMatch.frame.height, h2 - 60)

        // 稍后整理退出 → 待整理搜索「体检长图一」→ 打开长图单据验证「铺满/整页」切换
        app.buttons["close_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5))
        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '20 份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        banner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))

        let search = app.textFields["inbox_search_field"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("体检长图一")
        let longRow = app.buttons["inbox_doc_row_D1000000-0000-0000-0000-000000000019"]
        XCTAssertTrue(longRow.waitForExistence(timeout: 4))
        longRow.tap()

        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        let fitBtn = app.buttons["toggle_long_image_fit"]
        XCTAssertTrue(fitBtn.waitForExistence(timeout: 8), "长宽比大于 1.9 的长图应自动提供铺满/整页切换")
        XCTAssertEqual(fitBtn.label, "长图显示方式：按宽铺满上下滑")
        shot(app, "长图默认按宽铺满可上下滑动")
        fitBtn.tap()
        XCTAssertEqual(app.buttons["toggle_long_image_fit"].label, "长图显示方式：整页缩放")
        app.buttons["toggle_long_image_fit"].tap()
        XCTAssertEqual(app.buttons["toggle_long_image_fit"].label, "长图显示方式：按宽铺满上下滑")
    }

    func testInboxClueCardsGroupingSearchAndSimilarSelect() {
        let app = launch(seedArgument: "-UITestSeedMixedBatch20")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        app.buttons["close_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5))

        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '20 份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        banner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))

        // 默认按添加时间分组，卡片显示报告日期·医院与添加时间，不显示「未分类」
        XCTAssertTrue(app.staticTexts["今天添加"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["2026-12-10 · 市第一医院"].exists)
        XCTAssertTrue(app.staticTexts["日期待补 · 医院待补"].exists)
        let timeLabel = app.staticTexts["inbox_added_time_D1000000-0000-0000-0000-000000000001"]
        XCTAssertTrue(timeLabel.exists && timeLabel.label.hasSuffix(" 添加"))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '未分类'")).firstMatch.exists)
        shot(app, "待整理新卡片-报告日期医院与添加时间")

        // 切换按报告日期分组
        let byReport = segmentItem(app, label: "按报告日期")
        XCTAssertTrue(byReport.waitForExistence(timeout: 3))
        byReport.tap()
        XCTAssertTrue(app.staticTexts["2026-12-10 报告"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["报告日期待补"].exists)
        XCTAssertFalse(app.staticTexts["今天添加"].exists)
        shot(app, "待整理按报告日期分组")

        let byAdded = segmentItem(app, label: "按添加时间")
        XCTAssertTrue(byAdded.waitForExistence(timeout: 3))
        byAdded.tap()
        XCTAssertTrue(app.staticTexts["今天添加"].waitForExistence(timeout: 3))

        // 关键词搜索与月份搜索（12月 → -12- 日期匹配）
        let search = app.textFields["inbox_search_field"]
        search.tap()
        search.typeText("中医院")
        XCTAssertEqual(inboxRowCount(app), 4, "搜中医院应命中 4 份中医院单据，实际 \(inboxRowCount(app))")
        app.buttons["inbox_search_clear"].tap()
        XCTAssertEqual(inboxRowCount(app), 20)

        search.tap()
        search.typeText("12月")
        let monthCount = inboxRowCount(app)
        XCTAssertEqual(monthCount, 11, "搜 12月 应命中所有 12 月报告（6+3+2=11 份），实际 \(monthCount)")
        app.buttons["inbox_search_clear"].tap()
        XCTAssertEqual(inboxRowCount(app), 20)

        // 同组一起选 + 核对所选
        app.buttons["inbox_batch_select_enter"].tap()
        let selectedCount = app.staticTexts["inbox_selected_count"]
        XCTAssertTrue(selectedCount.waitForExistence(timeout: 3))
        XCTAssertEqual(selectedCount.label, "已选 0 份", "进入选择模式应默认零选中")
        app.buttons["inbox_select_all_toggle"].tap()
        XCTAssertEqual(selectedCount.label, "已选 20 份")
        app.buttons["inbox_select_all_toggle"].tap()
        XCTAssertEqual(selectedCount.label, "已选 0 份")

        let card1 = app.buttons["inbox_select_card_D1000000-0000-0000-0000-000000000001"]
        card1.tap()
        XCTAssertEqual(selectedCount.label, "已选 1 份")
        app.buttons["inbox_select_similar"].tap()
        XCTAssertEqual(selectedCount.label, "已选 6 份", "同组一起选应把同日期同医院的 6 份市一单据一起选中")

        app.buttons["inbox_review_selected"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第 1 / 6 张"].waitForExistence(timeout: 4))
    }

    func testEncounterUnreviewedOneTapReviewAndMultiMergePages() {
        // 1. 就诊内未核对文件一键补核对，归属不变
        let app = launch(seedArgument: "-UITestSeedEncounterWithUnreviewed")
        XCTAssertTrue(app.staticTexts["本次就诊的文件（3）"].waitForExistence(timeout: 8))
        let reviewBtn = app.buttons["encounter_review_unreviewed"]
        XCTAssertTrue(reviewBtn.waitForExistence(timeout: 4))
        XCTAssertEqual(reviewBtn.label, "核对剩余 2 份")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_pending_'")).count, 2)
        shot(app, "就诊页-未核对徽标与一键核对入口")

        reviewBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第 1 / 2 张"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["inline_archive_target"].exists, "已挂就诊文件核对不应再出现保存到去向选择")

        let confirm = app.buttons["confirm_review_button"]
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 2 张"].waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（3）"].waitForExistence(timeout: 5))
        XCTAssertTrue(reviewBtn.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["encounter_doc_row_C2000000-0000-0000-0000-000000000001"].exists, "补核对后文件仍归属原就诊")

        // 2. 批量核对中多选合并两页为一份 PDF 单据并留在原处继续核对
        let app2 = launch(seedArgument: "-UITestSeedMixedBatch20")
        XCTAssertTrue(app2.navigationBars["核对单据"].waitForExistence(timeout: 8))
        XCTAssertTrue(app2.staticTexts["第 1 / 20 张"].exists)
        shot(app2, "20张混合批次-核对页含分组归档入口")

        let moreByID = popoverItem(app2, id: "review_more_menu")
        let moreMenu = moreByID.exists ? moreByID : popoverItem(app2, label: "更多操作")
        XCTAssertTrue(moreMenu.waitForExistence(timeout: 3))
        moreMenu.tap()
        let mergeItem = popoverItem(app2, label: "多选合并几页…")
        XCTAssertTrue(mergeItem.waitForExistence(timeout: 3))
        mergeItem.tap()

        XCTAssertTrue(app2.navigationBars["多选合并几页"].waitForExistence(timeout: 4))
        let confirmMerge = app2.buttons["confirm_batch_merge"]
        XCTAssertTrue(confirmMerge.waitForExistence(timeout: 3) && confirmMerge.isEnabled)
        confirmMerge.tap()

        XCTAssertTrue(app2.navigationBars["多选合并几页"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app2.staticTexts["第 1 / 19 张"].waitForExistence(timeout: 5), "合并两页后本批剩余单据数应变为 19，实际页码：\(app2.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 '")).allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(app2.staticTexts["第 1 / 2 页"].waitForExistence(timeout: 6), "合并后的原件应为 2 页 PDF 并在原图面板可翻页")
        shot(app2, "多选合并后生成2页PDF并留在当前张")
    }
}

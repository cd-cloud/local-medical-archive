import XCTest

/// ios-improvement-326620e 报告验收场景 UI 测试：P0 确认解耦、范围限定、同日多科室待选、记录就诊直达详情、六查询搜索、多份分享。
@MainActor
final class ReportImprovementUITests: XCTestCase {
    private func launch(seedArgument: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", seedArgument,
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

    private func popoverContains(_ app: XCUIApplication, text: String, also containsOther: String? = nil) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .popUpButton, .menuButton, .menuItem].map { NSNumber(value: $0.rawValue) }
        if let containsOther {
            return app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND elementType IN %@", text, containsOther, types)).firstMatch
        }
        return app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND elementType IN %@", text, types)).firstMatch
    }

    private func inboxRowCount(_ app: XCUIApplication) -> Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox_doc_row_'")).count
    }

    func testCaptureTopEntriesAndManualSaveOpensDetailWithAddFiles() {
        let app = launch(seedArgument: "-UITestSeedInboxManage")
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 5))
        app.buttons["tab_add"].tap()

        let scan = app.buttons["capture_scan_entry"]
        let manual = app.buttons["add_manual_visit"]
        XCTAssertTrue(scan.waitForExistence(timeout: 4))
        XCTAssertTrue(manual.waitForExistence(timeout: 4))
        XCTAssertTrue(scan.label.contains("拍照存文件"))
        XCTAssertTrue(manual.label.contains("记一次就诊"))
        XCTAssertEqual(scan.frame.minY, manual.frame.minY, accuracy: 2, "拍照存文件与记一次就诊应首屏并列同一行")
        let albumBtn = app.buttons["从相册选图"]
        XCTAssertTrue(albumBtn.exists && manual.frame.maxY < albumBtn.frame.minY, "两个常用动作应排在相册/文件导入选项上方")
        shot(app, "录入面板-拍照存文件与记一次就诊并列首行")

        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
        let hosp = app.textFields["医院"]
        hosp.tap()
        hosp.typeText("市第一医院")
        app.typeText("\n")
        let summary = app.textFields["诊断"]
        if summary.waitForExistence(timeout: 2) {
            summary.tap()
            summary.typeText("两周后带报告复查")
            app.typeText("\n")
        }
        let kbDone = app.buttons["keyboard_dismiss_done"].firstMatch
        if kbDone.waitForExistence(timeout: 2) && kbDone.isHittable { kbDone.tap() }
        usleep(300_000)
        let extrasToggle = app.buttons["encounter_expand_extras"]
        for _ in 0..<5 where !(extrasToggle.exists && extrasToggle.isHittable) { app.swipeUp(); usleep(150_000) }
        XCTAssertTrue(extrasToggle.waitForExistence(timeout: 2), "新建就诊默认应提供展开费用折叠行（小屏可下滑找到）")
        XCTAssertFalse(app.textFields["encounter_quick_expense_total"].exists, "新建默认应收起费用输入区，先记一句话即可保存")
        let save = app.buttons["save_encounter_nav"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertEqual(save.label, "保存就诊")
        shot(app, "手动新建表单-收起费用用药与保存就诊按钮")
        save.tap()

        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 5))
        let addFiles = app.buttons["encounter_add_files_button"]
        XCTAssertTrue(addFiles.waitForExistence(timeout: 5), "手动保存后必须用新建就诊 ID 打开详情并露出「加文件」")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '市第一医院'")).firstMatch.exists)
        shot(app, "手动保存后直接落到新就诊详情露出加文件")

        addFiles.tap()
        XCTAssertTrue(app.buttons["encounter_add_scan"].waitForExistence(timeout: 4), "接着补拍处方可直接点「加文件」")
        let cancelBtn = app.buttons["取消"].firstMatch
        if cancelBtn.waitForExistence(timeout: 2) { cancelBtn.tap() }
    }

    func testSavedConfirmationSingleHighlightsAttachAndConflictHighlightsGroupAdd() {
        let singleApp = launch(seedArgument: "-UITestSeedStitchedOutcome")
        let attach = singleApp.buttons["saved_attach_encounter"]
        let review = singleApp.buttons["saved_confirm_review"]
        let done = singleApp.buttons["saved_confirm_done"]
        XCTAssertTrue(attach.waitForExistence(timeout: 6))
        XCTAssertEqual(attach.label, "添加到就诊")
        XCTAssertTrue(attach.isEnabled)
        XCTAssertTrue(review.exists && review.label == "核对指标")
        XCTAssertTrue(done.label == "完成")
        XCTAssertTrue(attach.frame.minY < review.frame.minY, "单份保存后「添加到就诊」应为主按钮排在「核对指标」上方")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 4))

        let app = launch(seedArgument: "-UITestSeedSavedMultiConflict")
        let groupBtn = app.buttons["saved_group_organize"]
        XCTAssertTrue(groupBtn.waitForExistence(timeout: 6))
        XCTAssertEqual(groupBtn.label, "预览全部 2 份分组", "零勾选时主按钮须明示预览全部份数且不写入")
        XCTAssertTrue(groupBtn.isEnabled)
        let conflictAttach = app.buttons["saved_attach_encounter"]
        let conflictReview = app.buttons["saved_confirm_review"]
        XCTAssertEqual(conflictReview.label, "核对指标", "核对指标固定为次级操作")
        XCTAssertTrue(groupBtn.frame.minY < conflictReview.frame.minY, "文件去向主按钮应在核对指标上方")
        XCTAssertFalse(conflictAttach.isEnabled)
        XCTAssertFalse(conflictReview.isEnabled, "全不选时核对指标禁用，绝不回退到整批")
        XCTAssertTrue(app.staticTexts["saved_attach_conflict_hint"].exists)
        shot(app, "冲突保存页-突出按组整理与全不选保护")

        groupBtn.tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["archive_plan_confirm_note"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["archive_plan_confirm_note"].label, "指标确认状态保持不变")
        let confirmAdd = app.buttons["confirm_cluster_plan_button"]
        XCTAssertTrue(confirmAdd.label.contains("按分组添加"))
        shot(app, "分组归档总览-按分组添加与确认状态不变说明")
        confirmAdd.tap()

        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '本次就诊的文件'")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["undo_attachment"].waitForExistence(timeout: 5))
        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已移出 2 份文件'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testSameDayTwoDepartmentsDefaultsToCandidateInboxAndExplicitPicks() {
        let app = launch(seedArgument: "-UITestSeedSameDayTwoDepts")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["第 1 / 7 张"].waitForExistence(timeout: 4))

        let target = app.buttons["inline_archive_target"]
        XCTAssertTrue(target.label.contains("待选就诊"), "同日同院两个科室时应显示待选就诊，实际：\(target.label)")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '暂不替你选'")).firstMatch.exists)
        shot(app, "同日同院两科室-待选就诊不替用户选")

        target.tap()
        let endoItem = popoverContains(app, text: "内分泌科", also: "09:00")
        XCTAssertTrue(endoItem.waitForExistence(timeout: 4))
        endoItem.tap()
        XCTAssertTrue(app.buttons["inline_archive_target"].label.contains("加到："))

        let confirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(confirm.label.contains("确认并"), "逐张主按钮文案应为保存并继续/保存并完成，实际：\(confirm.label)")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["第 2 / 7 张"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["inline_archive_target"].label.contains("待选就诊"), "第 1 张手动选科后第 2 张仍保持待选不粘滞")

        // 第 2–4 张保持待选（确认指标但留待整理），第 5–7 张中医院同日期自动一组新建
        for _ in 0..<6 {
            let btn = app.buttons["confirm_review_button"]
            XCTAssertTrue(btn.waitForExistence(timeout: 3))
            btn.tap()
            usleep(350_000)
        }

        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已添加 4 份，3 份待整理'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(inboxRowCount(app), 3, "未明确选科的 3 份应留在待整理，其余 4 份已分组提交，实际留下 \(inboxRowCount(app))")
        for suffix in 2...4 {
            let id = String(format: "E2000000-0000-0000-0000-%012d", suffix)
            XCTAssertTrue(app.buttons["inbox_doc_row_\(id)"].exists)
        }
        shot(app, "同日两科室-明确分组提交后仅3份未选科留待整理")

        app.buttons["undo_attachment"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已移出 4 份文件'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(inboxRowCount(app), 7)
    }

    func testInboxSearchScopesReviewAndSimilarSelectionWithExplicitOptIn() {
        let app = launch(seedArgument: "-UITestSeedSameDayTwoDepts")
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        app.buttons["close_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5))

        let banner = app.buttons.matching(NSPredicate(format: "label CONTAINS '7 份文件待整理'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        banner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))

        let search = app.textFields["inbox_search_field"]
        search.tap()
        search.typeText("中医院")
        XCTAssertEqual(inboxRowCount(app), 3)
        let reviewAll = app.buttons["inbox_review_all"]
        XCTAssertEqual(reviewAll.label, "核对结果中的 3 份")
        reviewAll.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第 1 / 3 张"].waitForExistence(timeout: 4), "搜索 3 份后核对只能处理这 3 份，不能越界到 7 份")
        app.buttons["close_review"].tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 4))
        XCTAssertEqual(inboxRowCount(app), 3)

        app.buttons["inbox_search_clear"].tap()
        search.tap()
        search.typeText("中医院单据1")
        XCTAssertEqual(inboxRowCount(app), 1)

        app.buttons["inbox_batch_select_enter"].tap()
        let countLabel = app.staticTexts["inbox_selected_count"]
        XCTAssertEqual(countLabel.label, "已选 0 份")
        let doc5 = "E2000000-0000-0000-0000-000000000005"
        app.buttons["inbox_select_card_\(doc5)"].tap()
        XCTAssertEqual(countLabel.label, "已选 1 份")
        app.buttons["inbox_select_similar"].tap()
        XCTAssertEqual(countLabel.label, "已选 1 份", "同组一起选默认只限定在当前筛选结果内")
        let expandOutside = app.buttons["inbox_select_similar_outside"]
        XCTAssertTrue(expandOutside.waitForExistence(timeout: 3))
        XCTAssertTrue(expandOutside.label.contains("筛选外还有 2 份同组文件"))
        expandOutside.tap()
        XCTAssertTrue(countLabel.label.contains("已选 3 份") && countLabel.label.contains("含筛选外 2"), "主动扩选后数量如实含筛选外：\(countLabel.label)")
        shot(app, "待整理-同组限结果内与筛选外主动扩选")
    }

    func testReportSixSearchQueriesDirectOpenMemberIsolationAndReturnKeepsQuery() {
        let app = launch(seedArgument: "-UITestSeedSearchReportCase")
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 6))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))

        func replaceQuery(_ q: String) {
            field.tap()
            let clearCN = app.buttons["清除文本"].firstMatch
            let clearEN = app.buttons["Clear text"].firstMatch
            if clearCN.exists { clearCN.tap() } else if clearEN.exists { clearEN.tap() } else {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            }
            if !q.isEmpty { field.typeText(q) }
            usleep(600_000)
        }

        // 表中 6 个查询 + 验收任务 3 的「就诊月份+科室」查询：逐个验证直接命中唯一原件、真实打开原件并返回保留关键词
        let queries = ["4月 血常规", "4月血常规", "3月 血常规", "5月 血常规", "内分泌科 血常规", "回访原单", "3月 内分泌科"]
        for q in queries {
            replaceQuery(q)
            let hitButtons = app.buttons.matching(NSPredicate(format: "label CONTAINS '复查报告'"))
            XCTAssertTrue(hitButtons.firstMatch.waitForExistence(timeout: 4), "查询「\(q)」应直接命中复查报告原件")
            XCTAssertEqual(hitButtons.count, 1, "查询「\(q)」不得混入爸爸名下的同名报告，实际数量 \(hitButtons.count)")
            let row = hitButtons.firstMatch
            row.tap()
            let closeBtn = app.buttons["close_document_viewer"]
            XCTAssertTrue(closeBtn.waitForExistence(timeout: 5), "查询「\(q)」命中后应能直接打开原件阅读器")
            closeBtn.tap()
            XCTAssertTrue(closeBtn.waitForNonExistence(timeout: 4))
            XCTAssertEqual(app.searchFields.firstMatch.value as? String, q, "查询「\(q)」打开原件返回后关键词应保留")
        }

        replaceQuery("内分泌科血常规")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '复查报告'")).firstMatch.waitForExistence(timeout: 4))

        replaceQuery("3月 血常规")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '按 3 月就诊找到'")).firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '3 月就诊 · 报告 4 月 18 日'")).firstMatch.exists)
        shot(app, "搜索3月血常规-显示就诊命中原因与跨月报告日期")

        replaceQuery("5月 血常规")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '按 5 月保存找到'")).firstMatch.waitForExistence(timeout: 4))

        replaceQuery("回访原单")
        let hit = app.buttons.matching(NSPredicate(format: "label CONTAINS '复查报告'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 4))
        hit.tap()
        let closeViewer = app.buttons["close_document_viewer"]
        XCTAssertTrue(closeViewer.waitForExistence(timeout: 5), "搜索命中后应能直接打开原件阅读器")
        closeViewer.tap()
        XCTAssertTrue(closeViewer.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "回访原单", "返回搜索页应保留原关键词")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '复查报告'")).firstMatch.exists)
    }

    func testSearchMonthWordAndHospitalCompoundQueries() {
        let app = launch(seedArgument: "-UITestSeedSearchReportCase")
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 6))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))

        func replaceQuery(_ q: String) {
            field.tap()
            let clearCN = app.buttons["清除文本"].firstMatch
            let clearEN = app.buttons["Clear text"].firstMatch
            if clearCN.exists { clearCN.tap() } else if clearEN.exists { clearEN.tap() } else {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            }
            if !q.isEmpty { field.typeText(q) }
            usleep(700_000)
        }

        let hitPredicate = NSPredicate(format: "label CONTAINS '复查报告'")
        for q in ["4月份血常规", "2026年4月份血常规", "市一医院血常规", "血常规4月份"] {
            replaceQuery(q)
            let hits = app.buttons.matching(hitPredicate)
            XCTAssertTrue(hits.firstMatch.waitForExistence(timeout: 4), "查询「\(q)」应命中复查报告")
            XCTAssertEqual(hits.count, 1, "查询「\(q)」只应命中 1 份复查报告，实际 \(hits.count)")
            if q == "4月份血常规" {
                shot(app, "search_month_word_hit")
            }
            hits.firstMatch.tap()
            let closeBtn = app.buttons["close_document_viewer"]
            XCTAssertTrue(closeBtn.waitForExistence(timeout: 5), "查询「\(q)」命中后应能打开原件")
            closeBtn.tap()
            XCTAssertTrue(closeBtn.waitForNonExistence(timeout: 4))
            XCTAssertEqual(app.searchFields.firstMatch.value as? String, q)
        }

        replaceQuery("4月19日血常规")
        usleep(500_000)
        XCTAssertEqual(app.buttons.matching(hitPredicate).count, 0, "相邻日期 4月19日 不得误命中 4月18日 报告")
        shot(app, "search_compound_negative_april19")
    }

    func testMultiShareSelectionPreviewCancelRetryAndUnreadableBlock() {
        // A. 选 4 份中 3 份（含两份同名血常规），预览外发名重名加序号、取消两次均保留勾选
        let app = launch(seedArgument: "-UITestSeedShareMultiDocs")
        XCTAssertTrue(app.staticTexts["本次就诊的文件（5）"].waitForExistence(timeout: 6))
        app.buttons["encounter_share_select_toggle"].tap()
        XCTAssertTrue(app.buttons["encounter_share_confirm"].exists && !app.buttons["encounter_share_confirm"].isEnabled)
        XCTAssertEqual(app.staticTexts["encounter_share_selected_count"].label, "已选 0 份")

        for idx in 1...3 {
            let id = String(format: "F1000000-0000-0000-0000-%012d", idx)
            app.buttons["encounter_share_row_\(id)"].tap()
        }
        let shareBtn = app.buttons["encounter_share_confirm"]
        XCTAssertEqual(shareBtn.label, "分享原件（3）")
        shareBtn.tap()

        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["share_confirm_member_name"].label, "妈妈")
        XCTAssertEqual(app.staticTexts["share_confirm_count"].label, "共 3 份")
        var previewTexts: [String] = []
        for idx in 0..<3 {
            let row = app.descendants(matching: .any).matching(identifier: "share_preview_row_\(idx)").firstMatch
            XCTAssertTrue(row.exists, "第 \(idx) 行预览应存在")
            previewTexts.append(row.label)
        }
        let joined = previewTexts.joined(separator: "\n")
        XCTAssertTrue(joined.contains("血常规.png") && joined.contains("血常规 2.png"), "同名报告应按标题生成可读外发名并加序号，实际：\(joined)")
        XCTAssertFalse(joined.contains("发票"), "未勾选的发票不得出现在外发预览里：\(joined)")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "share_preview_row_3").firstMatch.exists)
        shot(app, "多份分享预检-家人缩略图份数与可读文件名序号")

        // 第一次取消：预检页取消 → 勾选保留
        app.buttons["cancel_multi_share"].tap()
        XCTAssertTrue(app.buttons["encounter_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["encounter_share_confirm"].label, "分享原件（3）")

        // 第二次重试进入系统分享再取消 → 回到预检页且勾选仍保留；随后关闭预检页仍保留
        app.buttons["encounter_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        app.buttons["confirm_multi_share"].tap()
        let closeSys = app.descendants(matching: .any).matching(identifier: "header.closeButton").firstMatch
        XCTAssertTrue(closeSys.waitForExistence(timeout: 6), "点发送后应真正打开系统多文件分享面板（含 header.closeButton）")
        XCTAssertTrue(closeSys.isHittable)
        closeSys.tap()
        XCTAssertTrue(app.staticTexts["share_status_note"].waitForExistence(timeout: 5), "取消系统分享后应回到预检确认页并提示勾选保留")
        XCTAssertTrue(app.staticTexts["share_status_note"].label.contains("勾选保持不变"))
        XCTAssertTrue(app.buttons["confirm_multi_share"].isHittable)
        app.buttons["cancel_multi_share"].tap()
        XCTAssertTrue(app.buttons["encounter_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["encounter_share_confirm"].label, "分享原件（3）", "两次取消后父级勾选都必须保留")

        // 退出选择模式后：原件归属与未核对状态未因分享改变
        app.buttons["encounter_share_select_cancel"].tap()
        XCTAssertTrue(app.buttons["encounter_share_select_toggle"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["本次就诊的文件（5）"].exists)
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_pending_'")).count, 3, "退出选择后未核对徽标仍在（List 屏幕外行懒加载，可见数至少 3）")

        // B. 含损坏不可读原件时：明确列出哪份不可读、不打开系统分享、不静默少发
        app.buttons["encounter_share_select_toggle"].tap()
        for idx in [1, 2, 5] {
            let id = String(format: "F1000000-0000-0000-0000-%012d", idx)
            app.buttons["encounter_share_row_\(id)"].tap()
        }
        app.buttons["encounter_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        app.buttons["confirm_multi_share"].tap()
        let errorText = app.staticTexts["share_prepare_error"]
        XCTAssertTrue(errorText.waitForExistence(timeout: 5), "不可读原件应给出明确错误说明")
        XCTAssertTrue(errorText.label.contains("损坏原件") && errorText.label.contains("未发送任何文件"), "错误文案须点名不可读文件且不静默少发：\(errorText.label)")
        XCTAssertTrue(app.buttons["confirm_multi_share"].exists, "存在不可读文件时不得拉起系统分享面板")
        shot(app, "多份分享-不可读原件明确提示不静默少发")
    }
}

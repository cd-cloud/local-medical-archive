import XCTest

/// 窄屏（SE）、深色模式与 AccessibilityM 大字体自适应专项测试。断言均相对当前窗口尺寸，可在不同尺寸模拟器上重复执行。
@MainActor
final class AdaptiveQaUITests: XCTestCase {
    private let baseArgs = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]

    private func launch(seed: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + [seed] + extra
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertHorizontallyInsideWindow(_ el: XCUIElement, _ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(el.exists, "\(label) 应存在", file: file, line: line)
        guard el.exists else { return }
        let w = app.frame.width
        XCTAssertGreaterThanOrEqual(el.frame.minX, -1, "\(label) 左缘不应超出屏幕（minX=\(el.frame.minX), 屏宽=\(w)）", file: file, line: line)
        XCTAssertLessThanOrEqual(el.frame.maxX, w + 1, "\(label) 右缘不应超出屏幕（maxX=\(el.frame.maxX), 屏宽=\(w)）", file: file, line: line)
        XCTAssertGreaterThan(el.frame.width, 8, "\(label) 不应被挤压成零宽", file: file, line: line)
    }

    private func assertInsideWindow(_ el: XCUIElement, _ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        assertHorizontallyInsideWindow(el, app, label, file: file, line: line)
        guard el.exists else { return }
        let h = app.frame.height
        XCTAssertGreaterThanOrEqual(el.frame.minY, -1, "\(label) 上缘不应超出窗口（minY=\(el.frame.minY)）", file: file, line: line)
        XCTAssertLessThanOrEqual(el.frame.maxY, h + 1, "\(label) 下缘不应超出窗口（maxY=\(el.frame.maxY), 屏高=\(h)）", file: file, line: line)
    }

    private func assertNonOverlapping(_ a: XCUIElement, _ b: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard a.exists, b.exists else { return }
        let inter = a.frame.intersection(b.frame)
        let overlaps = !inter.isNull && inter.width > 1 && inter.height > 1
        XCTAssertFalse(overlaps, "\(label) 不应重叠：A=\(a.frame) B=\(b.frame)", file: file, line: line)
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    @discardableResult
    private func ensureHittable(
        _ el: XCUIElement, _ app: XCUIApplication, maxSwipes: Int = 8,
        bottomLimit: (() -> CGFloat)? = nil
    ) -> Bool {
        let viewH = app.frame.height
        func dragContent(up: Bool) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.62 : 0.38))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
            start.press(forDuration: 0.12, thenDragTo: end)
        }
        func safeBounds() -> (CGFloat, CGFloat) {
            let nav = app.navigationBars.firstMatch
            let navBottom = nav.exists ? nav.frame.maxY : 0
            let bot = min(app.frame.maxY, bottomLimit?() ?? app.frame.maxY)
            return (max(0, navBottom) + 4, bot - 6)
        }
        func isReady() -> Bool {
            guard el.exists else { return false }
            let f = el.frame
            let (topSafe, botSafe) = safeBounds()
            guard f.width > 0, f.height >= 12, f.minY >= topSafe, f.maxY <= botSafe else { return false }
            return el.isHittable
        }
        func nudgeTowardSafeArea() {
            guard el.exists else { return }
            let f = el.frame
            let (topSafe, botSafe) = safeBounds()
            let center = (topSafe + botSafe) / 2
            if f.height > 0, f.midY > 0 {
                dragContent(up: f.midY >= center)
            } else {
                dragContent(up: f.minY < viewH)
            }
        }
        if isReady() { return true }
        for _ in 0..<maxSwipes {
            if isReady() { return true }
            if el.exists { nudgeTowardSafeArea() } else { dragContent(up: true) }
            usleep(150_000)
        }
        for _ in 0..<(maxSwipes * 2) {
            if el.exists { break }
            dragContent(up: false)
            usleep(150_000)
        }
        for _ in 0..<maxSwipes {
            if isReady() { return true }
            if el.exists { nudgeTowardSafeArea() } else { dragContent(up: true) }
            usleep(150_000)
        }
        let fDesc = el.exists ? "\(el.frame)" : "nonexistent"
        print("ENSURE_HITTABLE_MISS exists=\(el.exists) frame=\(fDesc) screen=\(app.frame)")
        return el.exists && el.isHittable
    }

    private func dismissKeyboardIfNeeded(_ app: XCUIApplication) {
        let done = app.buttons["keyboard_dismiss_done"].firstMatch
        if done.waitForExistence(timeout: 3) {
            XCTAssertTrue(done.isHittable, "键盘弹起时「收起键盘」按钮必须可点击")
            assertInsideWindow(done, app, "键盘工具栏收起按钮")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 3), "点「收起键盘」后按钮应随键盘一起消失")
        }
    }

    // MARK: - 核对页键盘与名称上限

    private func runReviewKeyboardFlow(extra: [String], shotName: String) {
        let app = launch(seed: "-UITestSeedPrefillAttach", extra: extra)
        let reviewBtn = app.buttons["saved_confirm_review"]
        XCTAssertTrue(reviewBtn.waitForExistence(timeout: 8))
        reviewBtn.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))

        let titleField = app.textFields["review_doc_title_field"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4))
        titleField.tap()
        titleField.typeText("核对改名")
        let kbDone = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(kbDone.waitForExistence(timeout: 3), "核对页输入名称时键盘上方必须有收起键盘按钮")
        assertInsideWindow(kbDone, app, "核对页收起键盘按钮")
        shot(app, shotName + "-键盘弹起")
        kbDone.tap()
        XCTAssertTrue(kbDone.waitForNonExistence(timeout: 3), "收起键盘后工具栏应收起")

        let target = app.buttons["inline_archive_target"]
        let confirm = app.buttons["confirm_review_button"]
        XCTAssertTrue(target.waitForExistence(timeout: 3) && target.isHittable, "键盘收起后归档去向按钮应恢复可见可点")
        XCTAssertTrue(confirm.waitForExistence(timeout: 3) && confirm.isHittable, "键盘收起后确认主按钮应恢复可见可点")
        assertInsideWindow(target, app, "归档去向按钮")
        assertInsideWindow(confirm, app, "确认主按钮")
        assertNonOverlapping(target, confirm, "归档去向按钮与确认主按钮")
        shot(app, shotName + "-键盘收起")
    }

    func testReviewKeyboardDismissAndRestoreBars() {
        runReviewKeyboardFlow(extra: [], shotName: "常规-核对键盘")
    }

    func testReviewKeyboardDismissAccessibilityMDark() {
        runReviewKeyboardFlow(extra: ["-UITestAccessibilityM", "-UITestDarkMode"], shotName: "大字体深色-核对键盘")
    }

    func testMetaEditNameLimitDisablesSaveAndDismissesKeyboard() {
        let app = launch(seed: "-UITestSeedPrefillAttach", extra: ["-UITestAccessibilityM"])
        XCTAssertTrue(app.buttons["saved_confirm_review"].waitForExistence(timeout: 8))
        app.buttons["saved_confirm_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        app.buttons["inline_archive_target"].tap()
        let editItem = popoverItem(app, label: "修改名称 / 日期 / 医院…")
        XCTAssertTrue(editItem.waitForExistence(timeout: 3))
        editItem.tap()

        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        let metaTitle = app.textFields["doc_meta_title_field"]
        XCTAssertTrue(metaTitle.waitForExistence(timeout: 3))
        metaTitle.tap()
        metaTitle.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 70))
        metaTitle.typeText(String(repeating: "a", count: 61))
        XCTAssertTrue(app.staticTexts["doc_meta_limit_hint"].waitForExistence(timeout: 3), "超过 60 字应立即显示字数超限提示")
        let saveBtn = app.buttons["save_doc_meta_button"]
        XCTAssertTrue(saveBtn.exists && !saveBtn.isEnabled, "名称超 60 字时保存按钮必须禁用")
        dismissKeyboardIfNeeded(app)
        shot(app, "大字体-元数据名称超限提示")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4), "超长未保存时点取消应正常返回核对页")
    }

    // MARK: - 保存确认页（单份非纯成功无假勾选框 + medium detent 挤压检查）

    func testSavedSingleNonPureRowIsNotFakeCheckboxAndOpensPreview() {
        let app = launch(seed: "-UITestSeedMixedOutcome")
        let row = app.buttons["saved_single_file_preview_row"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'saved_attach_select_'")).count, 0,
                       "单份可处理文件不应展示可切换但不生效的假勾选框")
        let attach = app.buttons["saved_attach_encounter"]
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(attach.exists && done.exists)
        assertInsideWindow(attach, app, "单份添加到就诊主按钮")
        assertInsideWindow(done, app, "单份完成按钮")
        assertNonOverlapping(attach, done, "单份主按钮与完成按钮")
        shot(app, "单份非纯成功保存页")

        if ensureHittable(row, app, maxSwipes: 4) {
            row.tap()
            let close = app.buttons["close_document_viewer"]
            XCTAssertTrue(close.waitForExistence(timeout: 6), "点单份信息行应打开原件查看器")
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        } else {
            XCTFail("单份信息行在弹窗内应可滚动到并点击，不应被底栏挤死")
        }
    }

    func testSavedMultiConflictSheetButtonsInWindowAccessibilityM() {
        let app = launch(seed: "-UITestSeedSavedMultiConflict", extra: ["-UITestAccessibilityM"])
        let organize = app.buttons["saved_group_organize"]
        XCTAssertTrue(organize.waitForExistence(timeout: 8))
        let done = app.buttons["saved_confirm_done"]
        XCTAssertTrue(done.exists)
        assertInsideWindow(organize, app, "冲突批次按组整理按钮")
        assertInsideWindow(done, app, "冲突批次完成按钮")
        assertNonOverlapping(organize, done, "按组整理与完成按钮")
        shot(app, "大字体-多份冲突保存页初始弹窗")

        // 点击按组整理应顺利进入分组归档总览，证明主按钮在中等高度弹窗下也可真实命中
        organize.tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 6), "保存确认页按组整理按钮必须可点并打开分组归档总览")
    }

    // MARK: - 分组归档总览

    private func runGroupPlanLayoutFlow(extra: [String], shotName: String) {
        let app = launch(seed: "-UITestSeedMixedBatch20", extra: extra)
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        app.buttons["open_archive_plan_button"].tap()
        XCTAssertTrue(app.navigationBars["分组添加预览"].waitForExistence(timeout: 5))

        let confirm = app.buttons["confirm_cluster_plan_button"]
        let back = app.buttons["back_to_review_from_plan_button"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3) && confirm.isHittable)
        XCTAssertTrue(back.waitForExistence(timeout: 3) && back.isHittable)
        assertInsideWindow(confirm, app, "分组总览主按钮")
        assertInsideWindow(back, app, "分组总览返回按钮")
        assertNonOverlapping(confirm, back, "分组总览主按钮与返回按钮")

        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cluster_doc_menu_'")).firstMatch
        if ensureHittable(chip, app, maxSwipes: 8) {
            // 若底栏遮挡下沿，先滚一点再点
            chip.tap()
            let peek = popoverItem(app, label: "查看原图")
            XCTAssertTrue(peek.waitForExistence(timeout: 3), "点单据卡片应弹出包含查看原图的操作面板")
            assertInsideWindow(peek, app, "操作面板查看原图项")
            shot(app, shotName + "-单据操作面板")
            for dy in [0.66, 0.74, 0.62] {
                if !app.staticTexts["调整单据分组"].exists { break }
                let cancel = popoverItem(app, label: "取消")
                if cancel.exists && cancel.isHittable {
                    cancel.tap()
                } else {
                    // 弹窗卡片高度约占顶部至 ~0.60 屏高，点卡片下方 0.62~0.74 之间的遮罩区域关闭
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
                }
                usleep(350_000)
            }
            XCTAssertTrue(app.staticTexts["调整单据分组"].waitForNonExistence(timeout: 4), "操作面板应能可靠关闭")
        } else {
            XCTFail("分组总览中的单据卡片应可滚动到并点击")
        }

        for _ in 0..<20 where !(back.exists && back.isHittable && confirm.exists && confirm.isHittable) {
            usleep(100_000)
        }
        XCTAssertTrue(back.isHittable && confirm.isHittable, "操作面板关闭后底部主按钮与返回按钮应恢复可用")
        back.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 4))
    }

    func testGroupArchivePlanLayoutNormal() {
        runGroupPlanLayoutFlow(extra: [], shotName: "常规-分组总览")
    }

    func testGroupArchivePlanLayoutAccessibilityM() {
        runGroupPlanLayoutFlow(extra: ["-UITestAccessibilityM"], shotName: "大字体-分组总览")
    }

    // MARK: - 就诊详情摘要卡双按钮与 header

    private func runEncounterDetailLayoutFlow(extra: [String], shotName: String) {
        let app = launch(seed: "-UITestSeedEncounterWithUnreviewed", extra: extra)
        XCTAssertTrue(app.staticTexts["本次就诊的文件（3）"].waitForExistence(timeout: 8))

        let buttons = [
            app.buttons["encounter_add_files_button"],
            app.buttons["encounter_add_expense_button"],
        ]
        for (idx, b) in buttons.enumerated() {
            assertHorizontallyInsideWindow(b, app, "摘要直出按钮\(idx)")
            assertInsideWindow(b, app, "摘要直出按钮\(idx)")
        }
        for i in buttons.indices {
            for j in buttons.indices where j > i {
                assertNonOverlapping(buttons[i], buttons[j], "摘要按钮\(i)与\(j)")
            }
        }
        shot(app, shotName + "-摘要卡两按钮")

        let reviewUnreviewed = app.buttons["encounter_review_unreviewed"]
        assertHorizontallyInsideWindow(reviewUnreviewed, app, "核对剩余入口")
        let headerTitle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '本次就诊的文件'")).firstMatch
        assertNonOverlapping(headerTitle, reviewUnreviewed, "文件区标题与核对剩余按钮")

        let renameBtn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_rename_'")).firstMatch
        XCTAssertTrue(ensureHittable(renameBtn, app), "文件行重命名按钮应可滚动到并点击")
        assertHorizontallyInsideWindow(renameBtn, app, "文件行重命名按钮")
        shot(app, shotName + "-文件列表")
    }

    func testEncounterSummaryButtonsAndHeaderNormal() {
        runEncounterDetailLayoutFlow(extra: [], shotName: "常规-就诊详情")
    }

    func testEncounterSummaryButtonsAndHeaderAccessibilityMDark() {
        runEncounterDetailLayoutFlow(extra: ["-UITestAccessibilityM", "-UITestDarkMode"], shotName: "大字体深色-就诊详情")
    }

    // MARK: - 分享预检页

    private func runShareConfirmFlow(extra: [String], shotName: String) {
        let app = launch(seed: "-UITestSeedShareMultiDocs", extra: extra)
        XCTAssertTrue(app.staticTexts["本次就诊的文件（5）"].waitForExistence(timeout: 8))
        let toggle = byId(app, "encounter_share_select_toggle")
        XCTAssertTrue(ensureHittable(toggle, app), "多选分享入口应固定可见可点（不随类型胶囊滚出横向屏外）")
        shot(app, shotName + "-就诊文件区固定选择分享入口")
        toggle.tap()

        let countLabel = app.staticTexts["encounter_share_selected_count"]
        let bottomSafe = { countLabel.frame.minY - 16 }
        for idx in 1...3 {
            let id = String(format: "F1000000-0000-0000-0000-%012d", idx)
            let row = byId(app, "encounter_share_row_\(id)")
            for attempt in 0..<3 {
                XCTAssertTrue(ensureHittable(row, app, bottomLimit: bottomSafe), "分享选择行 \(idx) 应完整滚入底栏上方可视区")
                row.tap()
                let targetText = "已选 \(idx) 份"
                for _ in 0..<15 where countLabel.label != targetText { usleep(100_000) }
                if countLabel.label == targetText { break }
                // 未生效时先把下方未露出的行真实上拉进视口再重试
                let up = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                let down = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
                up.press(forDuration: 0.12, thenDragTo: down)
                usleep(200_000)
                if attempt == 2 { XCTFail("第 \(idx) 行点击后未生效，当前计数 \(countLabel.label)") }
            }
        }
        shot(app, shotName + "-分享选择态底栏与三份勾选")
        let confirmShare = byId(app, "encounter_share_confirm")
        XCTAssertTrue(ensureHittable(confirmShare, app, maxSwipes: 3), "分享底部确认按钮应可点击")
        confirmShare.tap()

        let sendBtn = byId(app, "confirm_multi_share")
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["share_confirm_count"].label, "共 3 份", "进入预检页时必须确实是 3 份被选中")
        assertInsideWindow(sendBtn, app, "分享预检发送按钮")
        let cancelBtn = byId(app, "cancel_multi_share")
        assertHorizontallyInsideWindow(cancelBtn, app, "分享预检取消按钮")
        XCTAssertTrue(cancelBtn.isHittable)
        shot(app, shotName + "-分享预检")

        cancelBtn.tap()
        XCTAssertTrue(sendBtn.waitForNonExistence(timeout: 4))
        XCTAssertTrue(ensureHittable(confirmShare, app, maxSwipes: 4))
        XCTAssertEqual(app.staticTexts["encounter_share_selected_count"].label, "已选 3 份", "取消预检后应保留原 3 份勾选")
    }

    func testShareConfirmLayoutAndCancelKeepsSelection() {
        runShareConfirmFlow(extra: [], shotName: "常规")
    }

    func testShareConfirmLayoutAccessibilityMDark() {
        runShareConfirmFlow(extra: ["-UITestAccessibilityM", "-UITestDarkMode"], shotName: "大字体深色")
    }

    // MARK: - 录入面板与手动记就诊键盘链路

    func testCaptureAndManualVisitKeyboardAccessibilityMDark() {
        let app = launch(seed: "-UITestSeedVisitAttachBase", extra: ["-UITestAccessibilityM", "-UITestDarkMode"])
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 8))
        app.buttons["tab_add"].tap()

        let scan = app.buttons["capture_scan_entry"]
        let manual = app.buttons["add_manual_visit"]
        XCTAssertTrue(scan.waitForExistence(timeout: 4) && manual.exists)
        assertInsideWindow(scan, app, "录入面板拍照入口")
        assertInsideWindow(manual, app, "录入面板记一次就诊入口")
        shot(app, "大字体深色-录入面板")

        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 5))
        let hosp = app.textFields["医院"]
        XCTAssertTrue(ensureHittable(hosp, app, maxSwipes: 3))
        hosp.tap()
        hosp.typeText("市第一医院")
        dismissKeyboardIfNeeded(app)

        let summary = app.textFields["诊断"]
        if summary.waitForExistence(timeout: 3) {
            for _ in 0..<10 where !(summary.exists && summary.isHittable) {
                app.swipeUp()
                usleep(250_000)
            }
            XCTAssertTrue(summary.exists && summary.isHittable, "AXM 下向上滚动应能找到合并后的诊断输入框")
            summary.tap()
            summary.typeText("测试摘要")
            // 多行文本框回车是换行，必须有键盘工具栏收起按钮可点
            let kbDone = app.buttons["keyboard_dismiss_done"].firstMatch
            XCTAssertTrue(kbDone.waitForExistence(timeout: 3), "多行诊断输入弹起键盘时必须提供「收起键盘」按钮")
            assertInsideWindow(kbDone, app, "多行摘要键盘收起按钮")
            kbDone.tap()
            XCTAssertTrue(kbDone.waitForNonExistence(timeout: 3))
        }

        let save = byId(app, "save_encounter_nav")
        XCTAssertTrue(save.waitForExistence(timeout: 4), "导航栏保存按钮应存在")
        XCTAssertTrue(save.isEnabled, "已填医院后导航栏保存按钮应可用")
        save.tap()
        XCTAssertTrue(app.buttons["encounter_add_files_button"].waitForExistence(timeout: 8), "手动保存就诊后应直达就诊详情露出加文件")
        shot(app, "大字体深色-保存后直达就诊详情")
    }

    // MARK: - 首页底部内容与搜索（含深色）

    func testHomeScrollBottomAndSearchInDark() {
        let app = launch(seed: "-UITestSeedMixedBatch20", extra: ["-UITestDarkMode"])
        // MixedBatch20 启动会打开核对页，先关闭核对回到首页
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 8))
        let closeBtn = app.navigationBars["核对单据"].buttons["close_review"]
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 3), "核对页导航栏应有「稍后整理」退出按钮")
        closeBtn.tap()
        XCTAssertTrue(app.buttons["tab_add"].waitForExistence(timeout: 5))

        for _ in 0..<6 { app.swipeUp() }
        usleep(300_000)
        shot(app, "深色-首页滚动到底部")

        let searchCapsule = app.buttons["home_search_capsule"]
        for _ in 0..<5 { app.swipeDown() }
        XCTAssertTrue(searchCapsule.waitForExistence(timeout: 4))
        assertHorizontallyInsideWindow(searchCapsule, app, "首页搜索框")
        searchCapsule.tap()
        let field = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("市一医院 血常规")
        dismissKeyboardIfNeeded(app)
        shot(app, "深色-组合搜索结果")
    }
}

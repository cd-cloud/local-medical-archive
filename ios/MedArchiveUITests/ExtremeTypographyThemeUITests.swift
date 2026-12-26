import UIKit
import XCTest

/// 老人极限大字体（accessibility3 / accessibility5）+ 浅深主题像素一致性 + 独立锁屏窗外观专项。
/// 所有滚动定位均使用短距按压拖动（约 12% 屏高、按压 0.12s），不使用惯性快滑。
@MainActor
final class ExtremeTypographyThemeUITests: XCTestCase {
    private let baseArgs = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]

    private func launchApp(extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + extra
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func firstByPrefix(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func waitUntilTrue(_ timeout: TimeInterval, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(150_000)
        }
        return condition()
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
        XCTAssertGreaterThan(el.frame.width, 8, "\(label) 不应被挤压成零宽（width=\(el.frame.width)）", file: file, line: line)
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

    private func shortDragContent(_ app: XCUIApplication, up: Bool) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.62 : 0.38))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        start.press(forDuration: 0.12, thenDragTo: end)
    }

    @discardableResult
    private func ensureHittable(
        _ el: XCUIElement, _ app: XCUIApplication, maxSwipes: Int = 8,
        bottomLimit: (() -> CGFloat)? = nil
    ) -> Bool {
        let isBottomBarControl: Bool = {
            guard el.exists else { return false }
            let id = el.identifier
            return id == "open_archive_plan_button" || id == "inline_archive_target" || id == "confirm_review_button"
        }()
        func safeBounds() -> (CGFloat, CGFloat) {
            let reviewNav = app.navigationBars["核对单据"]
            let navBottom: CGFloat
            if reviewNav.exists {
                navBottom = reviewNav.frame.maxY
            } else {
                let navs = app.navigationBars.allElementsBoundByIndex.filter { $0.exists }
                navBottom = navs.map(\.frame.minY).min().flatMap { minY in navs.filter { abs($0.frame.minY - minY) < 2 }.map(\.frame.maxY).max() } ?? 0
            }
            if isBottomBarControl {
                return (max(0, navBottom) + 4, app.frame.maxY - 6)
            }
            var defaultBot = app.frame.maxY - 6
            let confirmBtn = app.buttons["confirm_review_button"].firstMatch
            if confirmBtn.exists {
                defaultBot = min(defaultBot, confirmBtn.frame.minY - 70)
            } else {
                let doneBtn = app.buttons["saved_confirm_done"].firstMatch
                if doneBtn.exists { defaultBot = min(defaultBot, doneBtn.frame.minY - 10) }
            }
            let bot = min(defaultBot, bottomLimit?() ?? app.frame.maxY)
            return (max(0, navBottom) + 4, bot - 6)
        }
        func isReady() -> Bool {
            guard el.exists else { return false }
            let f = el.frame
            let (topSafe, botSafe) = safeBounds()
            guard f.width > 0, f.height >= 24, f.midY >= topSafe, f.midY <= botSafe else { return false }
            return el.isHittable
        }
        func nudgeTowardSafeArea() {
            let f = el.frame
            let (topSafe, botSafe) = safeBounds()
            if f.height > 0, f.midY > 0 {
                shortDragContent(app, up: f.midY >= (topSafe + botSafe) / 2)
            } else {
                shortDragContent(app, up: f.minY < app.frame.height)
            }
        }

        if isReady() { return true }
        for _ in 0..<maxSwipes {
            if isReady() { return true }
            if el.exists { nudgeTowardSafeArea() } else { shortDragContent(app, up: true) }
            usleep(180_000)
        }
        for _ in 0..<(maxSwipes * 2) where !el.exists {
            shortDragContent(app, up: true)
            usleep(180_000)
        }
        for _ in 0..<maxSwipes {
            if isReady() { return true }
            if el.exists { nudgeTowardSafeArea() } else { shortDragContent(app, up: true) }
            usleep(180_000)
        }
        return el.exists && el.isHittable
    }

    private func dismissKeyboardIfNeeded(_ app: XCUIApplication) {
        let done = app.buttons["keyboard_dismiss_done"].firstMatch
        if done.waitForExistence(timeout: 2) {
            XCTAssertTrue(done.isHittable, "键盘弹起时「收起键盘」按钮必须可点击")
            assertInsideWindow(done, app, "键盘工具栏收起按钮")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 3), "点「收起键盘」后按钮应随键盘一起消失")
        }
    }

    private func tapBack(_ app: XCUIApplication) {
        let nav = app.navigationBars.firstMatch
        let back = nav.buttons.matching(NSPredicate(format: "label IN {'返回', 'Back'} OR identifier == 'BackButton'")).firstMatch
        if back.exists && back.isHittable {
            back.tap()
            return
        }
        let firstBtn = nav.buttons.element(boundBy: 0)
        if firstBtn.exists && firstBtn.isHittable {
            firstBtn.tap()
        }
    }

    private func ensureOnHomeRoot(_ app: XCUIApplication) {
        for _ in 0..<10 {
            let capsule = byId(app, "home_search_capsule")
            if capsule.exists && capsule.isHittable { return }
            var dismissedSheet = false
            for title in ["取消", "关闭", "暂不核对"] {
                let btn = app.buttons[title].firstMatch
                if btn.exists && btn.isHittable {
                    btn.tap()
                    dismissedSheet = true
                    break
                }
            }
            if !dismissedSheet {
                if app.navigationBars["我的"].exists && byId(app, "tab_records").isHittable {
                    byId(app, "tab_records").tap()
                } else if byId(app, "close_review").exists && byId(app, "close_review").isHittable {
                    byId(app, "close_review").tap()
                } else {
                    tapBack(app)
                }
            }
            usleep(500_000)
        }
        _ = byId(app, "home_search_capsule").waitForExistence(timeout: 4)
    }

    private func openInboxFromHome(_ app: XCUIApplication) {
        ensureOnHomeRoot(app)
        let banner = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "份文件待整理"))
            .firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8), "首页应显示「有 N 份文件待整理」入口")
        if !banner.isHittable { _ = ensureHittable(banner, app, maxSwipes: 6) }
        banner.tap()
        XCTAssertTrue(app.navigationBars["待整理文件"].waitForExistence(timeout: 6), "点待整理入口后应进入待整理列表页")
    }

    // MARK: - 1. accessibility3 核心链路不截断/不重叠

    func testAccessibility3CoreFlowsNoTruncationOrOverlap() {
        let app = launchApp(extra: ["-UITestDynamicTypeRaw", "accessibility3", "-DemoMode"])
        shot(app, "acc3-启动瞬间（启动层若在屏不应崩）")
        _ = byId(app, "launch_loading_overlay").waitForNonExistence(timeout: 8)

        let searchCapsule = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCapsule.waitForExistence(timeout: 8), "首页搜索胶囊应出现")
        assertHorizontallyInsideWindow(searchCapsule, app, "首页搜索胶囊")

        let switcher = byId(app, "member_switcher")
        XCTAssertTrue(switcher.waitForExistence(timeout: 5), "首页成员切换按钮应存在")
        if !switcher.isHittable { _ = ensureHittable(switcher, app, maxSwipes: 4) }
        switcher.tap()
        let sheetNav = app.navigationBars["切换家庭成员"]
        let sheetTitle = app.staticTexts["切换家庭成员"].firstMatch
        let sheetAppeared = sheetNav.waitForExistence(timeout: 5) || sheetTitle.waitForExistence(timeout: 2)
        XCTAssertTrue(sheetAppeared, "点 member_switcher 应弹出 OptionListSheet（切换家庭成员）")
        if sheetAppeared {
            XCTAssertTrue(popoverItem(app, label: "添加家庭成员").waitForExistence(timeout: 3), "成员切换弹层内应渲染可选项按钮行")
            let closeBtn = app.buttons["关闭"].firstMatch
            if closeBtn.exists && closeBtn.isHittable {
                closeBtn.tap()
            } else {
                popoverItem(app, label: "关闭").tap()
            }
            XCTAssertTrue(sheetNav.waitForNonExistence(timeout: 5), "关闭成员切换弹层后导航栏标题应消失")
        }
        assertHorizontallyInsideWindow(searchCapsule, app, "关闭成员弹层后的首页搜索胶囊")

        openInboxFromHome(app)
        let inboxScroll = app.scrollViews.firstMatch.exists
            ? app.scrollViews.firstMatch
            : (app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch)
        XCTAssertTrue(inboxScroll.exists, "待整理页列表/滚动容器应存在且可滚动")
        let inboxRows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'inbox_doc_row_'"))
        XCTAssertTrue(inboxRows.firstMatch.waitForExistence(timeout: 5), "待整理页应有未归档单据卡片行")
        for row in inboxRows.allElementsBoundByIndex.prefix(6) where row.exists {
            assertHorizontallyInsideWindow(row, app, "待整理卡片行")
        }
        shortDragContent(app, up: true)
        usleep(200_000)
        assertHorizontallyInsideWindow(inboxRows.firstMatch, app, "短距拖动后待整理首行")
        shot(app, "acc3-待整理列表")

        ensureOnHomeRoot(app)
        let firstCard = firstByPrefix(app, "home_encounter_card_")
        for _ in 0..<10 {
            if firstCard.exists { break }
            shortDragContent(app, up: true)
            usleep(200_000)
        }
        XCTAssertTrue(firstCard.exists, "DemoMode 首页滚动后应出现演示就诊卡片 home_encounter_card_*")
        if !firstCard.isHittable { _ = ensureHittable(firstCard, app, maxSwipes: 6) }
        firstCard.tap()

        let summaryButtons = [
            byId(app, "encounter_add_result_button"),
            byId(app, "encounter_add_files_button"),
            byId(app, "encounter_add_expense_button"),
            byId(app, "encounter_add_medication_button"),
        ]
        let editInfoBtn = byId(app, "encounter_edit_info_button")
        XCTAssertTrue(summaryButtons[1].waitForExistence(timeout: 8), "就诊详情摘要卡「加文件」按钮应出现")
        XCTAssertTrue(summaryButtons[0].waitForExistence(timeout: 5), "摘要卡按钮组应完整加载")
        if !summaryButtons[0].isHittable { _ = ensureHittable(summaryButtons[0], app, maxSwipes: 5) }
        for (idx, b) in summaryButtons.enumerated() {
            XCTAssertTrue(b.exists, "摘要卡按钮 \(idx) 应存在")
            guard b.exists else { continue }
            if b.frame.minY < 0 || b.frame.maxY > app.frame.height {
                _ = ensureHittable(b, app, maxSwipes: 4)
            }
            assertInsideWindow(b, app, "摘要卡按钮 \(idx)")
        }
        for i in summaryButtons.indices {
            for j in summaryButtons.indices where j > i {
                assertNonOverlapping(summaryButtons[i], summaryButtons[j], "摘要卡按钮\(i)与按钮\(j)（2×2 网格）")
            }
        }
        // 「编辑信息」位于摘要卡顶部 header（在 4 按钮上方），先把列表回滚到顶部使其实例化
        for _ in 0..<12 {
            if editInfoBtn.exists { break }
            shortDragContent(app, up: false)
            usleep(200_000)
        }
        XCTAssertTrue(editInfoBtn.waitForExistence(timeout: 5), "编辑信息按钮应存在（经短距滚动查找后）")
        if editInfoBtn.exists {
            if !editInfoBtn.isHittable { _ = ensureHittable(editInfoBtn, app, maxSwipes: 4) }
            assertInsideWindow(editInfoBtn, app, "就诊详情编辑信息按钮")
        }
        let reviewUnreviewed = byId(app, "encounter_review_unreviewed")
        if reviewUnreviewed.waitForExistence(timeout: 2) {
            assertHorizontallyInsideWindow(reviewUnreviewed, app, "核对剩余入口")
            let headerTitle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '本次就诊的文件'")).firstMatch
            _ = headerTitle.waitForExistence(timeout: 3)
            assertNonOverlapping(headerTitle, reviewUnreviewed, "文件区标题与核对剩余按钮")
        }
        shot(app, "acc3-就诊详情摘要按钮")

        ensureOnHomeRoot(app)
        let tabMore = byId(app, "tab_more")
        XCTAssertTrue(tabMore.waitForExistence(timeout: 5), "首页底栏 tab_more 应出现")
        tabMore.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "点 tab_more 后应进入「我的」")

        let moreMemberCard = byId(app, "more_member_card")
        XCTAssertTrue(moreMemberCard.waitForExistence(timeout: 5), "当前有演示成员时 more_member_card 应存在")
        if moreMemberCard.exists {
            if !moreMemberCard.isHittable { _ = ensureHittable(moreMemberCard, app, maxSwipes: 4) }
            assertInsideWindow(moreMemberCard, app, "我的-成员档案卡")
        }

        let storageBackupCard = byId(app, "storage_backup_card")
        if !storageBackupCard.waitForExistence(timeout: 3) {
            for _ in 0..<8 where !storageBackupCard.exists {
                shortDragContent(app, up: true)
                usleep(200_000)
            }
        }
        XCTAssertTrue(storageBackupCard.exists, "我的页「存储与备份」卡（storage_backup_card）应存在")
        if storageBackupCard.exists {
            if !storageBackupCard.isHittable { _ = ensureHittable(storageBackupCard, app, maxSwipes: 5) }
            assertInsideWindow(storageBackupCard, app, "我的-存储与备份卡")
            storageBackupCard.tap()
            XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 6), "点 storage_backup_card 应进入备份与恢复页")
            tapBack(app)
            XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "从备份与恢复返回后应回到「我的」")
        }
    }

    func testInboxSeedInboxManageAccessibility3HasFourUnarchivedRows() {
        let app = launchApp(extra: ["-UITestDynamicTypeRaw", "accessibility3", "-UITestSeedInboxManage"])
        _ = byId(app, "launch_loading_overlay").waitForNonExistence(timeout: 8)
        XCTAssertTrue(byId(app, "home_search_capsule").waitForExistence(timeout: 8), "种子启动后首页应就绪")

        openInboxFromHome(app)
        XCTAssertTrue(app.scrollViews.firstMatch.waitForExistence(timeout: 3), "待整理列表 ScrollView 应存在可滚动")
        let rowPred = NSPredicate(format: "identifier BEGINSWITH 'inbox_doc_row_'")
        var seenRowIDs = Set<String>()
        for _ in 0..<14 {
            let rows = app.descendants(matching: .any).matching(rowPred)
            for row in rows.allElementsBoundByIndex where row.exists && row.frame.width > 0 {
                assertHorizontallyInsideWindow(row, app, "inbox_doc_row 横向不越界")
                seenRowIDs.insert(row.identifier)
            }
            if seenRowIDs.count >= 4 { break }
            shortDragContent(app, up: true)
            usleep(220_000)
        }
        XCTAssertGreaterThanOrEqual(seenRowIDs.count, 4, "-UITestSeedInboxManage 应在收件箱提供 ≥4 份未归档单据，实际收集到 \(seenRowIDs.count) 个不同卡片")
        shot(app, "acc3-种子收件箱≥4份单据")

        let firstRow = firstByPrefix(app, "inbox_doc_row_")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 4))
        if !firstRow.isHittable { _ = ensureHittable(firstRow, app, maxSwipes: 4) }
        firstRow.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6), "点待整理卡片行应进入核对页")
        let closeReview = byId(app, "close_review")
        if closeReview.waitForExistence(timeout: 3), closeReview.isHittable {
            closeReview.tap()
            _ = app.navigationBars["核对单据"].waitForNonExistence(timeout: 5)
        }
    }

    // MARK: - 2. accessibility5 核对页 / 分组预览 / 录入面板

    func testAccessibility5ReviewAndPlanLayouts() {
        let app = launchApp(extra: ["-UITestDynamicTypeRaw", "accessibility5", "-UITestSeedMixedBatch20"])
        _ = byId(app, "launch_loading_overlay").waitForNonExistence(timeout: 8)

        let reviewNav = app.navigationBars["核对单据"]
        let reviewOpened = reviewNav.waitForExistence(timeout: 10)
        XCTAssertTrue(reviewOpened, "-UITestSeedMixedBatch20 应直接打开核对页（导航栏「核对单据」）")

        if reviewOpened {
            let prevDoc = byId(app, "previous_review_doc")
            if prevDoc.waitForExistence(timeout: 3) {
                XCTAssertGreaterThanOrEqual(prevDoc.frame.width, 36, "上一张按钮宽度应 >= 36pt（大字目标 44pt），实际 \(prevDoc.frame.width)")
                assertHorizontallyInsideWindow(prevDoc, app, "上一张按钮")
            }
            let nextDoc = byId(app, "next_review_doc")
            if nextDoc.waitForExistence(timeout: 2) {
                XCTAssertGreaterThanOrEqual(nextDoc.frame.width, 36, "下一张按钮宽度应 >= 36pt（大字目标 44pt），实际 \(nextDoc.frame.width)")
                assertHorizontallyInsideWindow(nextDoc, app, "下一张按钮")
            }

            let pageIndicator = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '第 ' AND label ENDSWITH ' 张'")).firstMatch
            XCTAssertTrue(pageIndicator.waitForExistence(timeout: 4), "多份核对页应显示「第 x / N 张」页码")

            let inlineTarget = byId(app, "inline_archive_target")
            if inlineTarget.waitForExistence(timeout: 2) {
                XCTAssertGreaterThan(inlineTarget.frame.width, 8, "归档去向按钮宽度应 > 8，实际 \(inlineTarget.frame.width)")
                assertHorizontallyInsideWindow(inlineTarget, app, "归档去向按钮")
            }

            let openPlan = byId(app, "open_archive_plan_button")
            if openPlan.waitForExistence(timeout: 2) {
                assertInsideWindow(openPlan, app, "分组添加按钮（不截断不超屏）")
            }

            let confirm = byId(app, "confirm_review_button")
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "confirm_review_button 应存在")
            if confirm.exists {
                if !confirm.isHittable { _ = ensureHittable(confirm, app, maxSwipes: 3) }
                XCTAssertTrue(confirm.isHittable, "confirm_review_button 应可点击（或经 ensureHittable 可点）")
                let label = confirm.label.isEmpty ? app.buttons["confirm_review_button"].label : confirm.label
                XCTAssertTrue(
                    label == "保存并继续" || label == "保存并完成",
                    "confirm_review_button 文案应为「保存并继续」或「保存并完成」，实际「\(label)」"
                )
            }
            shot(app, "acc5-核对页底栏与翻页")

            let toggleHeight = byId(app, "toggle_preview_height")
            if toggleHeight.waitForExistence(timeout: 2) && toggleHeight.isHittable {
                toggleHeight.tap()
                usleep(350_000)
                let container = byId(app, "review_inline_original_container")
                XCTAssertTrue(container.waitForExistence(timeout: 3) && container.exists, "切换原图高度后 review_inline_original_container 应仍存在")
            }

            let toggleOriginal = byId(app, "toggle_original_preview")
            if toggleOriginal.waitForExistence(timeout: 2) {
                XCTAssertGreaterThan(toggleOriginal.frame.width, 30, "原图收起/展开按钮宽度应 > 30pt，实际 \(toggleOriginal.frame.width)")
                assertHorizontallyInsideWindow(toggleOriginal, app, "原图展开/收起按钮")
            }

            // 展开任一可编辑候选行并测键盘收起按钮
            dismissKeyboardIfNeeded(app)
            let bottomAboveReviewBar = { [weak app] () -> CGFloat in
                guard let app else { return 10_000 }
                let inlineT = self.byId(app, "inline_archive_target")
                return inlineT.exists ? inlineT.frame.minY - 8 : app.frame.maxY
            }
            let expandGroup = app.buttons["toggle_normal_observations"]
            if ensureHittable(expandGroup, app, maxSwipes: 6, bottomLimit: bottomAboveReviewBar) {
                expandGroup.tap()
                _ = waitUntilTrue(3) { !app.buttons["toggle_normal_observations"].label.contains("展开查看") }
            }
            let candidatePred = NSPredicate(format: "label CONTAINS %@", "空腹血糖")
            let candidateRow = app.buttons.matching(candidatePred).firstMatch
            let foundCandidate = ensureHittable(candidateRow, app, maxSwipes: 12, bottomLimit: bottomAboveReviewBar)
            if !foundCandidate {
                let btnDump = app.buttons.allElementsBoundByIndex.prefix(40).map { "[label='\($0.label)' hittable=\($0.isHittable) y=\($0.frame.minY)-\($0.frame.maxY) id=\($0.identifier)]" }
                print("AX5_CANDIDATE_MISS_BUTTONS\n" + btnDump.joined(separator: "\n"))
                shot(app, "ax5-candidate-miss-screen")
            }
            XCTAssertTrue(foundCandidate, "核对页应能找到完整位于底栏上方、可点的候选行")
            if foundCandidate {
                if candidateRow.frame.midY >= bottomAboveReviewBar() || !candidateRow.isHittable {
                    _ = ensureHittable(candidateRow, app, maxSwipes: 5, bottomLimit: bottomAboveReviewBar)
                }
                XCTAssertTrue(
                    candidateRow.isHittable && candidateRow.frame.midY < bottomAboveReviewBar(),
                    "点击候选行前其中心必须位于底栏上方且可命中，实际 frame=\(candidateRow.frame)"
                )
                candidateRow.tap()
                usleep(500_000)

                let kbDone = byId(app, "keyboard_dismiss_done")
                var kbVisible = kbDone.waitForExistence(timeout: 2)
                if !kbVisible {
                    let candidateField = app.textFields.matching(NSPredicate(format: "identifier == %@ OR label == %@", "如 空腹血糖 / HbA1c", "指标名称")).firstMatch
                    if ensureHittable(candidateField, app, maxSwipes: 5, bottomLimit: bottomAboveReviewBar) {
                        XCTAssertTrue(candidateField.isHittable && candidateField.frame.midY < bottomAboveReviewBar(), "候选输入框须在底栏上方可点")
                        candidateField.tap()
                        kbVisible = kbDone.waitForExistence(timeout: 3)
                    }
                }
                if kbVisible {
                    XCTAssertTrue(kbDone.isHittable, "keyboard_dismiss_done 出现时必须在屏内可点击")
                    XCTAssertGreaterThanOrEqual(kbDone.frame.height, 30, "keyboard_dismiss_done 可点高度应 >= 30pt，实际 \(kbDone.frame.height)")
                    shot(app, "acc5-候选行展开键盘弹起")
                    kbDone.tap()
                    let disappeared = kbDone.waitForNonExistence(timeout: 3)
                    if !disappeared {
                        let focusedInputs = app.textFields.matching(NSPredicate(format: "hasKeyboardFocus == true")).count
                            + app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).count
                        XCTAssertEqual(focusedInputs, 0, "点击 keyboard_dismiss_done 后工具按钮应消失或输入框失焦")
                    }
                }
            }
            dismissKeyboardIfNeeded(app)
            usleep(500_000)

            // 分组添加预览 ReviewArchivePlanSheet
            XCTAssertFalse(app.navigationBars["选择去向"].exists, "进入分组预览前不应残留「选择去向」弹层（候选行点击未落到去向行）")
            let ax5InlineTargetRow = app.buttons["inline_archive_target"].firstMatch
            if ax5InlineTargetRow.exists {
                let titleTexts = ax5InlineTargetRow.staticTexts.matching(NSPredicate(format: "label != %@", "去向")).allElementsBoundByIndex
                let titleWidths = titleTexts.map { $0.frame.width }
                XCTAssertTrue(titleWidths.contains(where: { $0 > 40 }), "AX5 下「去向」详情文字宽度必须可见（不能被分组添加挤压成细线），实际宽度=\(titleWidths)")
                assertNonOverlapping(ax5InlineTargetRow, byId(app, "open_archive_plan_button"), "AX5 去向行与分组添加按钮")
            }
            let planButton = app.buttons["open_archive_plan_button"].firstMatch.exists
                ? app.buttons["open_archive_plan_button"].firstMatch
                : byId(app, "open_archive_plan_button")
            XCTAssertTrue(planButton.waitForExistence(timeout: 6), "键盘收起后 open_archive_plan_button 应恢复可见")
            if planButton.exists {
                if !planButton.isHittable { dismissKeyboardIfNeeded(app); usleep(500_000) }
                XCTAssertTrue(planButton.isHittable, "分组添加按钮在底栏必须可点击（不被键盘或弹窗遮挡）")
                planButton.tap()
                let planNav = app.navigationBars["分组添加预览"]
                let planOpened = planNav.waitForExistence(timeout: 6)
                XCTAssertTrue(planOpened, "open_archive_plan_button 应打开「分组添加预览」页")
                if planOpened {
                    let confirmPlan = byId(app, "confirm_cluster_plan_button")
                    let backPlan = byId(app, "back_to_review_from_plan_button")
                    XCTAssertTrue(confirmPlan.waitForExistence(timeout: 5), "confirm_cluster_plan_button 应存在")
                    XCTAssertTrue(backPlan.waitForExistence(timeout: 5), "back_to_review_from_plan_button 应存在")
                    XCTAssertTrue(confirmPlan.isHittable, "confirm_cluster_plan_button 应可点击")
                    XCTAssertTrue(backPlan.isHittable, "back_to_review_from_plan_button 应可点击")
                    assertInsideWindow(confirmPlan, app, "分组预览-按分组添加主按钮")
                    assertInsideWindow(backPlan, app, "分组预览-返回按钮")
                    assertNonOverlapping(confirmPlan, backPlan, "分组预览主按钮与返回按钮")

                    let summaryText = byId(app, "archive_plan_summary_text")
                    let confirmNote = byId(app, "archive_plan_confirm_note")
                    XCTAssertTrue(summaryText.waitForExistence(timeout: 3), "archive_plan_summary_text 应存在")
                    XCTAssertTrue(confirmNote.waitForExistence(timeout: 3), "archive_plan_confirm_note 应存在")
                    shot(app, "acc5-分组添加预览")

                    if backPlan.isHittable {
                        backPlan.tap()
                        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5), "从分组预览返回应回到核对单据页")
                    }
                }
            }

            let closeReview = byId(app, "close_review")
            if closeReview.waitForExistence(timeout: 3), closeReview.isHittable {
                closeReview.tap()
                XCTAssertTrue(reviewNav.waitForNonExistence(timeout: 5), "关闭核对页后应返回首页根页")
            }
        }

        ensureOnHomeRoot(app)
        let tabAdd = byId(app, "tab_add")
        XCTAssertTrue(tabAdd.waitForExistence(timeout: 6), "首页根页底栏 +（tab_add）应存在")
        tabAdd.tap()

        let scanEntry = byId(app, "capture_scan_entry")
        let manualEntry = byId(app, "add_manual_visit")
        XCTAssertTrue(scanEntry.waitForExistence(timeout: 5), "录入面板 capture_scan_entry 应存在")
        XCTAssertTrue(manualEntry.waitForExistence(timeout: 5), "录入面板 add_manual_visit 应存在")
        XCTAssertTrue(
            abs(scanEntry.frame.minY - manualEntry.frame.minY) <= 2,
            "accessibility5 下「拍照存文件」与「记一次就诊」必须仍然同一行（minY 差 <= 2pt），实际 minY1=\(scanEntry.frame.minY), minY2=\(manualEntry.frame.minY)"
        )
        let scanLabel = scanEntry.label.isEmpty ? scanEntry.descendants(matching: .staticText).firstMatch.label : scanEntry.label
        let manualLabel = manualEntry.label.isEmpty ? manualEntry.descendants(matching: .staticText).firstMatch.label : manualEntry.label
        XCTAssertTrue(scanLabel.contains("拍照存文件"), "capture_scan_entry 文案应含「拍照存文件」，实际「\(scanLabel)」")
        XCTAssertTrue(manualLabel.contains("记一次就诊"), "add_manual_visit 文案应含「记一次就诊」，实际「\(manualLabel)」")
        XCTAssertGreaterThanOrEqual(scanEntry.frame.minX, -1, "capture_scan_entry minX 应 >= -1")
        XCTAssertLessThanOrEqual(scanEntry.frame.maxX, app.frame.width + 1, "capture_scan_entry maxX 不应超屏")
        XCTAssertGreaterThanOrEqual(manualEntry.frame.minX, -1, "add_manual_visit minX 应 >= -1")
        XCTAssertLessThanOrEqual(manualEntry.frame.maxX, app.frame.width + 1, "add_manual_visit maxX 不应超屏")
        assertHorizontallyInsideWindow(scanEntry, app, "录入面板拍照存文件")
        assertHorizontallyInsideWindow(manualEntry, app, "录入面板记一次就诊")
        shot(app, "acc5-录入面板双入口同一行")

        let closeCapture = byId(app, "close_capture_sheet")
        XCTAssertTrue(closeCapture.waitForExistence(timeout: 3), "录入面板关闭按钮应存在")
        closeCapture.tap()
        XCTAssertTrue(closeCapture.waitForNonExistence(timeout: 4), "点 close_capture_sheet 后录入面板应关闭")
    }

    // MARK: - 3. 浅深主题全屏像素一致性

    private func pixelRGBA(in image: UIImage, nx: CGFloat, ny: CGFloat) -> (r: Double, g: Double, b: Double) {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return (0, 0, 0) }
        let px = min(max(Int(nx * CGFloat(cg.width)), 0), cg.width - 1)
        let py = min(max(Int(ny * CGFloat(cg.height)), 0), cg.height - 1)
        let capacity = 4
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        buffer.initialize(repeating: 0, count: capacity)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: buffer,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return (0, 0, 0) }
        ctx.draw(cg, in: CGRect(x: -CGFloat(px), y: CGFloat(py) - CGFloat(cg.height) + 1, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Double(buffer[0]) / 255.0, Double(buffer[1]) / 255.0, Double(buffer[2]) / 255.0)
    }

    private func meanRGB(in image: UIImage, grid: Int = 32) -> (r: Double, g: Double, b: Double) {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0, grid > 0 else { return (0, 0, 0) }
        let count = grid * grid * 4
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        defer { buffer.deallocate() }
        buffer.initialize(repeating: 0, count: count)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: buffer,
            width: grid,
            height: grid,
            bitsPerComponent: 8,
            bytesPerRow: grid * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return (0, 0, 0) }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: grid, height: grid))
        var rSum = 0.0
        var gSum = 0.0
        var bSum = 0.0
        for i in 0..<(grid * grid) {
            rSum += Double(buffer[i * 4]) / 255.0
            gSum += Double(buffer[i * 4 + 1]) / 255.0
            bSum += Double(buffer[i * 4 + 2]) / 255.0
        }
        let n = Double(grid * grid)
        return (rSum / n, gSum / n, bSum / n)
    }

    private func assertScreenMeanTheme(_ app: XCUIApplication, screen: String, isLight: Bool, file: StaticString = #filePath, line: UInt = #line) {
        sleep(1)
        let fullShot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: fullShot)
        attachment.name = "THEME-\(isLight ? "light" : "dark")-\(screen)"
        attachment.lifetime = .keepAlways
        add(attachment)

        let mean = meanRGB(in: fullShot.image, grid: 32)
        let nxLeft = Double(6.0 / max(app.frame.width, 1))
        let edgeSamples = [0.18, 0.35, 0.55, 0.75].map { ny in
            pixelRGBA(in: fullShot.image, nx: CGFloat(nxLeft), ny: CGFloat(ny))
        }
        let edgeDesc = edgeSamples.map { String(format: "(%.2f,%.2f,%.2f)", $0.r, $0.g, $0.b) }.joined(separator: " ")
        print(String(
            format: "[THEME-PIXEL] screen=%@ scheme=%@ mean=(%.4f,%.4f,%.4f) leftEdge(6pt)=%@",
            screen, isLight ? "light" : "dark", mean.r, mean.g, mean.b, edgeDesc
        ))

        if isLight {
            XCTAssertGreaterThan(mean.r, 0.75, "\(screen) 浅色全图平均 R 应 > 0.75，实际 \(mean.r)", file: file, line: line)
            XCTAssertGreaterThan(mean.g, 0.75, "\(screen) 浅色全图平均 G 应 > 0.75，实际 \(mean.g)", file: file, line: line)
            XCTAssertGreaterThan(mean.b, 0.75, "\(screen) 浅色全图平均 B 应 > 0.75，实际 \(mean.b)", file: file, line: line)
        } else {
            XCTAssertLessThan(mean.r, 0.28, "\(screen) 深色全图平均 R 应 < 0.28，实际 \(mean.r)", file: file, line: line)
            XCTAssertLessThan(mean.g, 0.28, "\(screen) 深色全图平均 G 应 < 0.28，实际 \(mean.g)", file: file, line: line)
            XCTAssertLessThan(mean.b, 0.28, "\(screen) 深色全图平均 B 应 < 0.28，实际 \(mean.b)", file: file, line: line)
        }
    }

    private func runThemePixelFlow(isLight: Bool, schemeArg: String) {
        let app = launchApp(extra: ["-DemoMode", schemeArg])
        _ = byId(app, "launch_loading_overlay").waitForNonExistence(timeout: 8)
        let firstCard = firstByPrefix(app, "home_encounter_card_")
        XCTAssertTrue(firstCard.waitForExistence(timeout: 10), "DemoMode 首页就诊卡应加载完成")

        // 1. 首页
        assertScreenMeanTheme(app, screen: "01-首页", isLight: isLight)

        // 2. 就诊详情
        if !firstCard.isHittable { _ = ensureHittable(firstCard, app, maxSwipes: 5) }
        firstCard.tap()
        XCTAssertTrue(byId(app, "encounter_add_files_button").waitForExistence(timeout: 8), "应进入就诊详情页")
        assertScreenMeanTheme(app, screen: "02-就诊详情", isLight: isLight)

        // 3. 返回首页 -> 搜索页
        ensureOnHomeRoot(app)
        let searchCapsule = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCapsule.waitForExistence(timeout: 5))
        if !searchCapsule.isHittable { _ = ensureHittable(searchCapsule, app, maxSwipes: 4) }
        searchCapsule.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 6), "点搜索胶囊应进入「查找文件」页")
        dismissKeyboardIfNeeded(app)
        assertScreenMeanTheme(app, screen: "03-查找文件", isLight: isLight)

        // 4. 首页 -> 待整理 -> 核对页 DocumentReviewSheet（收起大段白色原图纸张后测弹窗铬件与背景一致性）
        ensureOnHomeRoot(app)
        openInboxFromHome(app)
        let firstInboxRow = firstByPrefix(app, "inbox_doc_row_")
        XCTAssertTrue(firstInboxRow.waitForExistence(timeout: 5), "待整理页应有演示复查单卡片")
        if !firstInboxRow.isHittable { _ = ensureHittable(firstInboxRow, app, maxSwipes: 4) }
        firstInboxRow.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 6), "应打开核对页弹窗")
        XCTAssertTrue(byId(app, "confirm_review_button").waitForExistence(timeout: 6))
        dismissKeyboardIfNeeded(app)

        let toggleOriginal = byId(app, "toggle_original_preview")
        if toggleOriginal.waitForExistence(timeout: 2), toggleOriginal.label.contains("收起"), toggleOriginal.isHittable {
            toggleOriginal.tap()
            usleep(300_000)
        }
        assertScreenMeanTheme(app, screen: "04-核对页弹窗", isLight: isLight)

        let closeReview = byId(app, "close_review")
        XCTAssertTrue(closeReview.waitForExistence(timeout: 4))
        closeReview.tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForNonExistence(timeout: 5), "关闭核对弹窗后应回到待整理列表")
        ensureOnHomeRoot(app)

        // 5. 我的 -> 设置 -> 备份与恢复 -> 返回我的 -> 设置 -> 隐私锁
        let tabMore = byId(app, "tab_more")
        XCTAssertTrue(tabMore.waitForExistence(timeout: 5), "回到首页后底栏 tab_more 应可见")
        tabMore.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        assertScreenMeanTheme(app, screen: "05-我的", isLight: isLight)

        let settingsEntry = app.buttons["设置"].firstMatch
        if !settingsEntry.exists {
            for _ in 0..<8 {
                if settingsEntry.exists { break }
                shortDragContent(app, up: true)
                usleep(200_000)
            }
        }
        XCTAssertTrue(settingsEntry.waitForExistence(timeout: 4) || settingsEntry.exists, "「我的」页应有「设置」入口（经滚动查找）")
        _ = ensureHittable(settingsEntry, app, maxSwipes: 5)
        settingsEntry.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5), "应进入「设置」页")
        assertScreenMeanTheme(app, screen: "06-设置", isLight: isLight)

        let backupEntry = app.buttons["备份与恢复"].firstMatch
        XCTAssertTrue(backupEntry.waitForExistence(timeout: 5), "设置页应有「备份与恢复」入口")
        if !backupEntry.isHittable { _ = ensureHittable(backupEntry, app, maxSwipes: 4) }
        backupEntry.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 6), "应进入「备份与恢复」页")
        assertScreenMeanTheme(app, screen: "07-备份与恢复", isLight: isLight)

        tapBack(app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5), "从备份返回应回到「设置」")
        tapBack(app)
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "再从设置返回应回到「我的」")

        let settingsAgain = app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsAgain.waitForExistence(timeout: 5))
        if !settingsAgain.isHittable { _ = ensureHittable(settingsAgain, app, maxSwipes: 4) }
        settingsAgain.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))

        let privacyEntry = app.buttons["隐私锁"].firstMatch
        XCTAssertTrue(privacyEntry.waitForExistence(timeout: 5), "设置页应有「隐私锁」入口")
        if !privacyEntry.isHittable { _ = ensureHittable(privacyEntry, app, maxSwipes: 4) }
        privacyEntry.tap()
        XCTAssertTrue(app.navigationBars["隐私锁"].waitForExistence(timeout: 5), "应进入「隐私锁」设置页")
        assertScreenMeanTheme(app, screen: "08-隐私锁", isLight: isLight)
    }

    func testLightThemePixelConsistencyAcrossScreens() {
        runThemePixelFlow(isLight: true, schemeArg: "-UITestLightMode")
    }

    func testDarkThemePixelConsistencyAcrossScreens() {
        runThemePixelFlow(isLight: false, schemeArg: "-UITestDarkMode")
    }

    // MARK: - 4. 独立 Window 锁屏页跟随强制浅深外观

    func testLockScreenMatchesForcedDarkAndLightAppearance() {
        for (schemeArg, isLight) in [("-UITestDarkMode", false), ("-UITestLightMode", true)] {
            let app = XCUIApplication()
            app.launchArguments = [
                "-DemoMode", "-InMemoryStore", "-DisableCoachMark", "-UITestDisableAnimations",
                "-UITestStartUnlockedThenHoldLock", "-medarchive.applock.enabled", "YES", schemeArg,
            ]
            app.launch()
            XCTAssertTrue(byId(app, "tab_add").waitForExistence(timeout: 10), "holdLock 启动应先正常进入主界面")

            XCUIDevice.shared.press(.home)
            usleep(800_000)
            app.activate()

            let lockScreen = byId(app, "app_lock_screen")
            XCTAssertTrue(lockScreen.waitForExistence(timeout: 8), "holdLock + 开启隐私锁时切回前台必须显示独立 window 锁屏页")
            XCTAssertTrue(byId(app, "unlock_app_button").waitForExistence(timeout: 4))

            sleep(1)
            let fullShot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: fullShot)
            attachment.name = "LOCK-SCREEN-\(isLight ? "light" : "dark")"
            attachment.lifetime = .keepAlways
            add(attachment)

            let mean = meanRGB(in: fullShot.image, grid: 32)
            print(String(
                format: "[THEME-PIXEL] screen=独立锁屏页 scheme=%@ mean=(%.4f,%.4f,%.4f)",
                isLight ? "light" : "dark", mean.r, mean.g, mean.b
            ))
            if isLight {
                XCTAssertGreaterThan(mean.r, 0.85, "浅色锁屏平均 R 应 > 0.85，实际 \(mean.r)")
                XCTAssertGreaterThan(mean.g, 0.85, "浅色锁屏平均 G 应 > 0.85，实际 \(mean.g)")
                XCTAssertGreaterThan(mean.b, 0.85, "浅色锁屏平均 B 应 > 0.85，实际 \(mean.b)")
            } else {
                XCTAssertLessThan(mean.r, 0.15, "深色锁屏平均 R 应 < 0.15，实际 \(mean.r)")
                XCTAssertLessThan(mean.g, 0.15, "深色锁屏平均 G 应 < 0.15，实际 \(mean.g)")
                XCTAssertLessThan(mean.b, 0.15, "深色锁屏平均 B 应 < 0.15，实际 \(mean.b)")
            }
            app.terminate()
        }
    }
}

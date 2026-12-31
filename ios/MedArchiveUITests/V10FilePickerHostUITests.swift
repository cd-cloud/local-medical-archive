import XCTest

/// 宿主预置「文件」App 样本后定向执行的 `.fileImporter` 真实系统文件选择器验收（T06 详情导入 PDF、T18 从文件选择器恢复 B20）。
/// 默认全量 UI 不携带 `LMA_V10_FILE_PICKER_HOST=1` 时按设计 `XCTSkip` 并如实计入跳过数。
@MainActor
final class V10FilePickerHostUITests: XCTestCase {
    private func requireHost() throws {
        if ProcessInfo.processInfo.environment["LMA_V10_FILE_PICKER_HOST"] != "1" {
            throw XCTSkip("需宿主先把样本放入模拟器「文件」存储并以 LMA_V10_FILE_PICKER_HOST=1 定向运行")
        }
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let kbDone = byId(app, "keyboard_dismiss_done")
        if kbDone.waitForExistence(timeout: 2), kbDone.isHittable {
            kbDone.tap()
        }
    }

    private func hittableRowMatching(_ app: XCUIApplication, query: String) -> XCUIElement? {
        let pred = NSPredicate(format: "label CONTAINS %@", query)
        for cells in [app.cells.matching(pred), app.buttons.matching(pred)] {
            for el in cells.allElementsBoundByIndex.reversed() where el.exists && el.isHittable && el.frame.height > 20 && el.frame.height < 220 {
                return el
            }
        }
        return nil
    }

    private func tapPickerRowIfFound(_ app: XCUIApplication, query: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let row = hittableRowMatching(app, query: query) {
                row.tap()
                usleep(700_000)
                // iOS 26/27 文件选择器网格多选模式：点行只勾选，需再点右上角「打开 / Open」确认交付
                let openBtn = app.buttons.matching(NSPredicate(format: "label IN {'打开', 'Open'}")).firstMatch
                if openBtn.waitForExistence(timeout: 1), openBtn.isEnabled {
                    if openBtn.isHittable { openBtn.tap() } else { openBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
                }
                return true
            }
            usleep(300_000)
        }
        return false
    }

    @discardableResult
    private func pickFileInSystemFilesUI(_ app: XCUIApplication, query: String) -> Bool {
        let tabBarID = byId(app, "DOC.browsingModeTabBar")
        let pickerAppeared = tabBarID.waitForExistence(timeout: 12) || app.buttons.matching(NSPredicate(format: "label IN {'浏览', 'Browse'}")).firstMatch.waitForExistence(timeout: 3)
        XCTAssertTrue(pickerAppeared, "系统文件选择器应弹出")
        sleep(1)
        shot(app, "文件选择器打开现场")

        if tapPickerRowIfFound(app, query: query, timeout: 2) { return true }

        // 尝试「最近项目」标签
        let recents = app.buttons.matching(NSPredicate(format: "label IN {'最近项目', 'Recents'}")).firstMatch
        if recents.exists { recents.tap(); sleep(1) }
        if tapPickerRowIfFound(app, query: query, timeout: 2) { return true }

        // 尝试「浏览」→ 我的 iPhone / On My iPhone（点具体按钮而非 tabBar 容器中心）
        let tabBrowse = app.tabBars.buttons.matching(NSPredicate(format: "label IN {'浏览', 'Browse'}")).firstMatch
        let plainBrowse = app.buttons.matching(NSPredicate(format: "label IN {'浏览', 'Browse'} AND identifier != 'DOC.browsingModeTabBar'")).firstMatch
        if tabBrowse.exists && tabBrowse.isHittable { tabBrowse.tap(); sleep(1) }
        else if plainBrowse.exists && plainBrowse.isHittable { plainBrowse.tap(); sleep(1) }
        let localLoc = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'我的 iPhone', 'On My iPhone'}")).firstMatch
        if localLoc.exists && localLoc.isHittable { localLoc.tap(); sleep(1) }
        if tapPickerRowIfFound(app, query: query, timeout: 2) { return true }

        // 兜底用选择器内搜索框
        let search = app.searchFields.firstMatch.exists ? app.searchFields.firstMatch : app.textFields.firstMatch
        if search.exists && search.isHittable {
            search.tap()
            search.typeText(query)
            sleep(1)
            shot(app, "文件选择器搜索结果")
            if tapPickerRowIfFound(app, query: query, timeout: 4) { return true }
        }
        shot(app, "文件选择器未找到目标样本")
        return false
    }

    func testV10FilePickerFromDetailImportsRealPDF() throws {
        try requireHost()
        let base = ProcessInfo.processInfo.environment["LMA_V10_PDF_BASENAME"] ?? "V10DetailPickSample"
        let app = XCUIApplication()
        app.launchArguments = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations", "-UITestSeedShareMultiDocs"]
        app.launch()

        XCTAssertTrue(app.staticTexts["本次就诊的文件（5）"].waitForExistence(timeout: 10), "预置就诊详情应有 5 份文件")
        app.buttons["encounter_add_files_button"].tap()
        let lib = app.buttons["encounter_add_library"]
        XCTAssertTrue(lib.waitForExistence(timeout: 4))
        lib.tap()
        let fileBtn = app.buttons["encounter_add_file"]
        XCTAssertTrue(fileBtn.waitForExistence(timeout: 3))
        fileBtn.tap()

        XCTAssertTrue(pickFileInSystemFilesUI(app, query: base), "应在系统文件选择器选中预置 PDF \(base)")
        let sixDocs = app.staticTexts["本次就诊的文件（6）"]
        XCTAssertTrue(sixDocs.waitForExistence(timeout: 25), "通过「文件」导入的 PDF 应直接添加到当前就诊使文件数变为 6，无需先核对指标")
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "详情直接加 PDF 不得强拉核对页")
        shot(app, "详情从文件App导入PDF后落到本次就诊")
    }

    func testV10FilePickerRestoreB20OnFreshSimulator() throws {
        try requireHost()
        let app = XCUIApplication()
        app.launchArguments = ["-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]
        app.launch()

        let createBtn = app.buttons["创建并开始使用"]
        XCTAssertTrue(createBtn.waitForExistence(timeout: 15), "全新设备应先出现建档引导")
        let preset = app.buttons["本人"]
        if preset.waitForExistence(timeout: 4) { preset.tap() }
        createBtn.tap()
        XCTAssertTrue(byId(app, "tab_more").waitForExistence(timeout: 10))

        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 6))
        let importBtn = byId(app, "import_backup_button")
        for _ in 0..<8 where !(importBtn.exists && importBtn.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).press(
                forDuration: 0.1,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            )
            usleep(200_000)
        }
        importBtn.tap()

        XCTAssertTrue(pickFileInSystemFilesUI(app, query: "b20_cross"), "应在系统文件选择器选中预置的 b20_cross.lma-backup")

        let alert = app.alerts["请输入备份密码"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "从文件选择器选到加密备份后应提示输入备份密码")
        let secure = alert.secureTextFields.firstMatch.exists ? alert.secureTextFields.firstMatch : app.secureTextFields.firstMatch
        secure.tap()
        secure.typeText("CrossDeviceB20Pw")
        alert.buttons["解密并导入"].tap()

        let okToast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '备份恢复完成' AND label CONTAINS '新增 20 份单据'")).firstMatch
        XCTAssertTrue(okToast.waitForExistence(timeout: 90), "文件选择器恢复 B20 应提示新增 20 份单据")
        for _ in 0..<3 {
            for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
                if alertEl.buttons["知道了"].exists { alertEl.buttons["知道了"].tap() }
            }
            usleep(400_000)
        }

        if !byId(app, "tab_more").exists || !byId(app, "tab_more").isHittable {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap() }
        }
        byId(app, "tab_more").tap()
        let cardAfter = byId(app, "storage_backup_card")
        XCTAssertTrue(cardAfter.waitForExistence(timeout: 10))
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && !cardAfter.label.contains("已存 20 份文件") { usleep(200_000) }
        XCTAssertTrue(cardAfter.label.contains("已存 20 份文件"), "文件选择器恢复后应有 20 份单据，实际 \(cardAfter.label)")
        shot(app, "第二台全新模拟器文件选择器恢复B20成功")
    }
}

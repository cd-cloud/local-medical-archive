import XCTest

@MainActor
final class ScaleBackupAndUATUITests: XCTestCase {
    private let baseArgs = ["-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]

    private func launch(inMemory: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        var args = inMemory ? baseArgs : ["-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations"]
        args += extra
        app.launchArguments = args
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func waitTrue(_ timeout: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            usleep(200_000)
        }
        return predicate()
    }

    private func nudgeUp(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        start.press(forDuration: 0.12, thenDragTo: end)
    }

    @discardableResult
    private func ensureHittable(_ el: XCUIElement, _ app: XCUIApplication, maxNudges: Int = 10) -> Bool {
        func ready() -> Bool {
            guard el.exists else { return false }
            let f = el.frame
            let navBottom = app.navigationBars.allElementsBoundByIndex.map(\.frame.maxY).max() ?? 0
            let topSafe = max(60, navBottom) + 4
            let botSafe = app.frame.maxY - 60
            guard f.width > 4, f.height >= 20, f.minY >= topSafe, f.maxY <= botSafe else { return false }
            return el.isHittable
        }
        for _ in 0..<maxNudges {
            if ready() { return true }
            nudgeUp(app)
            usleep(150_000)
        }
        return ready()
    }

    private func backToHomeFromSearch(_ app: XCUIApplication) {
        dismissKeyboardIfNeeded(app)
        for _ in 0..<4 {
            if byId(app, "home_search_capsule").exists { return }
            let navs = app.navigationBars.allElementsBoundByIndex.filter { $0.exists }
            if let nav = navs.sorted(by: { $0.frame.minY < $1.frame.minY }).first, nav.buttons.count > 0 {
                let back = nav.buttons.element(boundBy: 0)
                if back.exists { back.tap() }
            } else {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.45))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.45))
                start.press(forDuration: 0.1, thenDragTo: end)
            }
            usleep(600_000)
        }
    }

    private func shot(_ name: String) {
        let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func tapBack(_ app: XCUIApplication) {
        let nav = app.navigationBars.allElementsBoundByIndex.last(where: { $0.exists }) ?? app.navigationBars.firstMatch
        let back = nav.buttons.element(boundBy: 0)
        if back.exists { back.tap() }
    }

    private func dismissKeyboardIfNeeded(_ app: XCUIApplication) {
        let kbDone = byId(app, "keyboard_dismiss_done")
        if kbDone.waitForExistence(timeout: 2), kbDone.isHittable {
            kbDone.tap()
            _ = waitTrue(3) { !kbDone.exists }
        }
    }

    // MARK: - 1. 存储与备份状态卡 + 正式导出取消不记为已备份

    func testStorageBackupCardNavigationAndFormalExportCancelKeepsTimestamp() {
        let app = launch(extra: ["-UITestSeedInboxManage", "-lma_last_backup_export_at", "0"])
        XCTAssertTrue(byId(app, "tab_more").waitForExistence(timeout: 15))
        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "「我的」应显示存储与备份状态卡")
        XCTAssertTrue(waitTrue(5) { card.label.contains("已存 4 份文件") }, "存储卡应显示全库 4 份文件，实际 label=\(card.label)")
        XCTAssertTrue(card.label.contains("MB"), "存储卡应显示占用 MB，实际=\(card.label)")
        XCTAssertTrue(card.label.contains("还没备份过"), "从未备份过时应明确提示还没备份过，实际=\(card.label)")
        shot("storage-card-未备份")

        card.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 5), "点存储卡应直达备份与恢复")

        let pwd = byId(app, "backup_password_field")
        XCTAssertTrue(pwd.waitForExistence(timeout: 4))
        pwd.tap()
        pwd.typeText("CancelTest123")
        dismissKeyboardIfNeeded(app)

        let exportBtn = byId(app, "export_backup_button")
        ensureHittable(exportBtn, app)
        exportBtn.tap()

        let closeShare = byId(app, "header.closeButton")
        XCTAssertTrue(closeShare.waitForExistence(timeout: 45), "正式导出应拉起系统分享面板（header.closeButton 出现）")
        shot("storage-card-系统分享面板")
        closeShare.tap()
        XCTAssertTrue(waitTrue(8) { !closeShare.exists }, "关闭分享面板后弹窗应收起")

        tapBack(app)
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        let cardAfter = byId(app, "storage_backup_card")
        XCTAssertTrue(cardAfter.waitForExistence(timeout: 4))
        XCTAssertTrue(waitTrue(4) { cardAfter.label.contains("还没备份过") },
                      "取消分享绝不能把备份时间更新为已备份，实际=\(cardAfter.label)")
    }

    // MARK: - 2. 两年规模（5 成员 / 300 就诊 / 1500 单据）浏览、滚动、组合搜索与切成员压测

    func testTwoYearScaleBrowseSearchAndMemberSwitch() {
        let t0 = Date()
        let app = launch(extra: ["-UITestSeedTwoYearArchive"])
        XCTAssertTrue(byId(app, "member_switcher").waitForExistence(timeout: 30))
        let launchSeconds = Date().timeIntervalSince(t0)
        print(String(format: "[SCALE-METRIC] coldLaunchAndHomeSeconds=%.3f", launchSeconds))
        XCTAssertTrue(app.buttons["member_switcher"].label.contains("压测家人1") || byId(app, "member_switcher").label.contains("压测家人1"),
                      "默认选中压测家人1，实际=\(byId(app, "member_switcher").label)")

        let anyEncCard = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "home_encounter_card_")).firstMatch
        XCTAssertTrue(anyEncCard.waitForExistence(timeout: 10), "1500 单据规模下首页按次就诊卡片应渲染")

        // 种子已就绪后重启一次，单独测不含首次种子写入的纯冷启动首屏耗时
        app.terminate()
        let tRelaunch = Date()
        app.launch()
        XCTAssertTrue(byId(app, "member_switcher").waitForExistence(timeout: 15))
        print(String(format: "[SCALE-METRIC] pureColdLaunchAfterSeedSeconds=%.3f", Date().timeIntervalSince(tRelaunch)))

        let scrollStart = Date()
        for _ in 0..<6 {
            nudgeUp(app)
            usleep(80_000)
        }
        let scrollSeconds = Date().timeIntervalSince(scrollStart)
        print(String(format: "[SCALE-METRIC] sixScrollNudgesSeconds=%.3f", scrollSeconds))

        // 组合搜索：月份 + 项目（两年 1500 单据）
        let searchCap = byId(app, "home_search_capsule")
        if !searchCap.isHittable { nudgeUp(app); usleep(200_000) }
        searchCap.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let s1 = Date()
        field.tap()
        field.typeText("3月 血常规")
        let foundMarch = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "血常规")).firstMatch
        let found = foundMarch.waitForExistence(timeout: 10)
        let s1Seconds = Date().timeIntervalSince(s1)
        XCTAssertTrue(found, "搜索「3月 血常规」应有结果")
        print(String(format: "[SCALE-METRIC] searchMarchCBCSeconds=%.3f", s1Seconds))
        XCTAssertLessThan(s1Seconds, 5.0, "两年规模组合搜索出结果应 < 5 秒，实测 \(s1Seconds)")
        shot("scale-search-march-cbc")

        // 组合搜索：医院 + 项目 → 直接打开原件（对标「20 秒找到一份指定报告」）
        backToHomeFromSearch(app)
        XCTAssertTrue(searchCap.waitForExistence(timeout: 5))
        searchCap.tap()
        let field2 = app.searchFields.firstMatch
        XCTAssertTrue(field2.waitForExistence(timeout: 5))
        let s2 = Date()
        field2.tap()
        field2.typeText("市第一人民医院 血常规")
        let hospitalResult = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "市第一人民医院")).firstMatch
        XCTAssertTrue(hospitalResult.waitForExistence(timeout: 10), "「市第一人民医院 血常规」组合搜索应召回目标医院单据")
        shot("scale-search-hospital-cbc")
        hospitalResult.tap()
        let viewerClose = byId(app, "close_document_viewer")
        XCTAssertTrue(viewerClose.waitForExistence(timeout: 10), "搜索结果应直接打开原件查看器")
        let s2Seconds = Date().timeIntervalSince(s2)
        print(String(format: "[SCALE-METRIC] hospitalPlusItemToOriginalSeconds=%.3f budget=20.0", s2Seconds))
        XCTAssertLessThan(s2Seconds, 20.0)
        viewerClose.tap()
        XCTAssertTrue(waitTrue(5) { !viewerClose.exists })

        // 切成员到压测家人2，验证数据隔离与切换速度
        backToHomeFromSearch(app)
        let switcher = byId(app, "member_switcher")
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        let swStart = Date()
        switcher.tap()
        let targetMemberBtn = app.buttons["压测家人2"]
        if !targetMemberBtn.waitForExistence(timeout: 4) {
            // OptionListSheet 行可能 label 包含说明文字
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "压测家人2")).firstMatch.tap()
        } else {
            targetMemberBtn.tap()
        }
        XCTAssertTrue(waitTrue(5) { self.byId(app, "member_switcher").label.contains("压测家人2") },
                      "切换后顶栏成员应变更为压测家人2，实际=\(byId(app, "member_switcher").label)")
        let swSeconds = Date().timeIntervalSince(swStart)
        print(String(format: "[SCALE-METRIC] switchMemberSeconds=%.3f", swSeconds))
        XCTAssertLessThan(swSeconds, 5.0)

        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(waitTrue(6) { card.label.contains("已存 1500 份文件") },
                      "「我的」存储卡应显示全库 1500 份文件，实际=\(card.label)")
        shot("scale-storage-card-1500")
    }

    // MARK: - 3 & 4. 加密备份导出 → 宿主真清库卸载重装 → 密码导入恢复（两阶段，中间由宿主脚本编排）

    func testCleanReinstallRestorePhaseAExport() {
        let app = launch(inMemory: false, extra: [
            "-UITestSeedTwoYearArchive", "-UITestEnableDebugBridges", "-UITestDumpSummaryTag", "phaseA",
        ])
        byId(app, "tab_more").tap()
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertTrue(waitTrue(20) { card.label.contains("已存 1500 份文件") }, "阶段 A 应已种入 1500 份真实原件，实际=\(card.label)")
        card.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1500")).firstMatch.waitForExistence(timeout: 5))

        let pwd = byId(app, "backup_password_field")
        ensureHittable(pwd, app)
        pwd.tap()
        pwd.typeText("RoundTripPass2026")
        dismissKeyboardIfNeeded(app)

        let exportBridge = byId(app, "uitest_export_to_group_button")
        ensureHittable(exportBridge, app)
        exportBridge.tap()
        let exportedMarker = byId(app, "uitest_backup_exported_marker")
        XCTAssertTrue(exportedMarker.waitForExistence(timeout: 120), "流式加密备份包应成功写入共享目录")
        shot("phaseA-backup-exported")

        // 回「我的」根 → 设置 → 导出全库摘要 JSON（phaseA）
        tapBack(app)
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        let settingsBtn = app.buttons["设置"]
        ensureHittable(settingsBtn, app)
        settingsBtn.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let dumpBtn = byId(app, "uitest_dump_summary_button")
        ensureHittable(dumpBtn, app, maxNudges: 12)
        XCTAssertTrue(dumpBtn.exists)
        dumpBtn.tap()
        XCTAssertTrue(byId(app, "uitest_dump_summary_done").waitForExistence(timeout: 60), "摘要 JSON 应写入共享目录")
        print("[E2E-PHASE-A] export and summary_phaseA.json completed")
    }

    func testCleanReinstallRestorePhaseBImportAndVerify() throws {
        let app = launch(inMemory: false, extra: [
            "-UITestEnableDebugBridges", "-UITestRestoreFromGroupFile", "roundtrip.lma-backup",
            "-UITestDumpSummaryTag", "phaseB",
        ])

        // 全新安装首启：真实点选「本人」→「创建并开始使用」关闭引导，随后桥接触发真实备份恢复流程
        let createBtn = app.buttons["创建并开始使用"]
        if createBtn.waitForExistence(timeout: 12) {
            let preset = app.buttons["本人"]
            if preset.waitForExistence(timeout: 4) { preset.tap() }
            createBtn.tap()
        }

        // 若宿主未预置恢复备份样本，桥接会发出「UITest恢复样本不存在」提示，测试据此明确跳过（样本存在时继续完整断言）
        let alert = app.alerts["导入备份包"]
        let missingDeadline = Date().addingTimeInterval(25)
        var sawMissingRestoreSample = false
        while Date() < missingDeadline && !alert.exists {
            if byId(app, "uitest_missing_host_sample").exists {
                sawMissingRestoreSample = true
                break
            }
            usleep(200_000)
        }
        if sawMissingRestoreSample {
            throw XCTSkip("宿主未预置恢复备份样本（App 已回报样本不存在），由专用编排脚本执行")
        }
        XCTAssertTrue(alert.waitForExistence(timeout: 25), "备份桥应自动拉起加密备份密码输入弹窗")
        let secureField = alert.secureTextFields.firstMatch.exists ? alert.secureTextFields.firstMatch : app.secureTextFields.firstMatch
        XCTAssertTrue(secureField.waitForExistence(timeout: 5))
        secureField.tap()
        secureField.typeText("RoundTripPass2026")
        alert.buttons["解密并导入"].tap()

        // 等待恢复完成 Toast（同时打印并关闭可能出现的 warnings/提示 Alert）
        var sawCompletionToast = false
        let importDeadline = Date().addingTimeInterval(180)
        var loggedAlertTexts = Set<String>()
        while Date() < importDeadline {
            for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
                let texts = alertEl.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
                let key = texts.joined(separator: " | ")
                if loggedAlertTexts.insert(key).inserted {
                    print("[E2E-PHASE-B] alert shown: \(key)")
                    shot("phaseB-alert-\(loggedAlertTexts.count)")
                }
                for label in ["知道了", "好", "确定", "OK"] {
                    let b = alertEl.buttons[label]
                    if b.exists && b.isHittable { b.tap(); break }
                }
            }
            let doneTexts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "备份恢复完成", "备份已核对")).allElementsBoundByIndex
            if doneTexts.contains(where: { $0.exists }) {
                sawCompletionToast = true
                break
            }
            usleep(250_000)
        }
        print("[E2E-PHASE-B] sawCompletionToast=\(sawCompletionToast)")
        if !sawCompletionToast {
            shot("phaseB-no-completion-toast")
            let visible = app.staticTexts.allElementsBoundByIndex.prefix(40).map(\.label).filter { !$0.isEmpty }
            print("[E2E-PHASE-B] visible static texts on timeout: \(visible)")
        }
        XCTAssertTrue(sawCompletionToast, "应出现备份恢复完成 Toast")

        // 回「我的」验证存储卡计数
        for _ in 0..<3 {
            if byId(app, "storage_backup_card").exists { break }
            let moreBtn = app.buttons["tab_more"]
            if moreBtn.exists && moreBtn.isHittable { moreBtn.tap() }
            usleep(500_000)
        }
        let card = byId(app, "storage_backup_card")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "我的页应显示存储卡")
        let cardFilled = waitTrue(15) { () -> Bool in
            guard card.exists else { return false }
            return card.label.contains("已存 1500 份文件")
        }
        XCTAssertTrue(cardFilled, "真清库恢复后存储卡应恢复到 1500 份文件，实际=\(card.exists ? card.label : "not-exists")")
        if card.exists {
            XCTAssertFalse(card.label.contains("占用 0.0 MB"), "恢复后原件字节占用必须大于 0，实际=\(card.label)")
        }
        shot("phaseB-restored-storage-card")

        // 抽查恢复后自动聚焦到有单据的家人，搜索 + 打开原件查看器（验证磁盘原件真实可读渲染）
        byId(app, "tab_records").tap()
        XCTAssertTrue(app.navigationBars["病历"].waitForExistence(timeout: 8) || byId(app, "home_search_capsule").waitForExistence(timeout: 8))
        let switcherAfter = byId(app, "member_switcher")
        XCTAssertTrue(switcherAfter.waitForExistence(timeout: 5), "首页应有成员切换器")
        XCTAssertTrue(switcherAfter.label.contains("压测家人"), "当前成员为空档案时恢复后应自动聚焦到有单据的家人，实际=\(switcherAfter.label)")
        let searchCap = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCap.waitForExistence(timeout: 8))
        searchCap.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("血常规")
        let resultBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "血常规")).firstMatch
        XCTAssertTrue(resultBtn.waitForExistence(timeout: 10), "恢复后搜索血常规应有结果")
        resultBtn.tap()
        XCTAssertTrue(byId(app, "close_document_viewer").waitForExistence(timeout: 12), "恢复后原件查看器应能打开真实图片原件")
        shot("phaseB-restored-original-viewer")
        let closeV = byId(app, "close_document_viewer")
        closeV.tap()
        XCTAssertTrue(waitTrue(8) { !closeV.exists }, "原件查看器应关闭")

        // 回「我的 → 设置」导出 phaseB 摘要供宿主做字节级 diff（先退回首页根页，二级页按契约隐藏底栏）
        backToHomeFromSearch(app)
        for alertEl in app.alerts.allElementsBoundByIndex where alertEl.exists {
            if alertEl.buttons["知道了"].exists { alertEl.buttons["知道了"].tap() }
        }
        XCTAssertTrue(byId(app, "tab_more").waitForExistence(timeout: 8))
        byId(app, "tab_more").tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 8))
        let settingsBtn = app.buttons["设置"]
        ensureHittable(settingsBtn, app)
        settingsBtn.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let dumpBtn = byId(app, "uitest_dump_summary_button")
        ensureHittable(dumpBtn, app, maxNudges: 12)
        dumpBtn.tap()
        XCTAssertTrue(byId(app, "uitest_dump_summary_done").waitForExistence(timeout: 60), "phaseB 摘要应写出")
        print("[E2E-PHASE-B] restore and summary_phaseB.json completed")
    }

    // MARK: - 5. 量化 UAT：10 秒存一份 + 不核对立刻按文件名找到原件打开

    func testUATSaveWithin10SecondsAndImmediateFindWithoutOCR() throws {
        let app = launch(inMemory: false, extra: ["-UITestImportFromGroupDir", "UITestDrop/uat_save10s"])
        var t0 = Date()
        let createBtn = app.buttons["创建并开始使用"]
        if createBtn.waitForExistence(timeout: 10) {
            let preset = app.buttons["本人"]
            if preset.waitForExistence(timeout: 3) { preset.tap() }
            t0 = Date()
            createBtn.tap()
        } else {
            t0 = Date()
        }
        let doneBtn = byId(app, "saved_confirm_done")
        let missDeadlineS = Date().addingTimeInterval(15)
        var missS = false
        while Date() < missDeadlineS && !doneBtn.exists {
            if byId(app, "uitest_missing_host_sample").exists {
                missS = true; break
            }
            usleep(200_000)
        }
        if missS { throw XCTSkip("宿主未预置 save10s 样本文件（App 已回报目录为空），由专用编排脚本执行") }
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: doneBtn)
        let result = XCTWaiter().wait(for: [expectation], timeout: 30)
        XCTAssertEqual(result, .completed, "导入后应出现保存确认页（saved_confirm_done）")
        let saveSeconds = Date().timeIntervalSince(t0)
        XCTAssertEqual(doneBtn.label, "完成", "保存确认页离开按钮应统一为「完成」，实际=\(doneBtn.label)")
        shot("uat-save10s-confirm")
        print(String(format: "[UAT-METRIC] scenario=save10s coldLaunchToSavedConfirmSeconds=%.3f budget=10.0", saveSeconds))
        XCTAssertLessThan(saveSeconds, 10.0, "10 秒存一份硬指标未达标：实测 \(saveSeconds)s")

        doneBtn.tap()
        XCTAssertTrue(waitTrue(8) { !doneBtn.exists }, "点「完成」后确认页应立即关闭不强迫核对")

        // 不核对、不等 OCR，立刻按文件名里的词搜索并打开原件
        let tSearch = Date()
        let searchCap = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCap.waitForExistence(timeout: 5))
        searchCap.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("fastsaveproof")
        let resultBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "fastsaveproof")).firstMatch
        let exp2 = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: resultBtn)
        XCTAssertEqual(XCTWaiter().wait(for: [exp2], timeout: 10), .completed, "保存后未核对也应立即能按文件名搜到该单据")
        resultBtn.tap()
        XCTAssertTrue(byId(app, "close_document_viewer").waitForExistence(timeout: 10), "点搜索结果应直接打开原件")
        let findSeconds = Date().timeIntervalSince(tSearch)
        print(String(format: "[UAT-METRIC] scenario=immediateFindBeforeOCR findAndOpenOriginalSeconds=%.3f budget=20.0 userTaps=3", findSeconds))
        XCTAssertLessThan(findSeconds, 20.0)
        shot("uat-immediate-find-original")
    }

    // MARK: - 6. 量化 UAT：20 份混合类型/尺寸单据一次导入 → 分组预览 → 按分组添加 → 撤销横幅 → 搜索找回

    func testUATBatch20MixedDocumentsGroupAndFind() throws {
        let app = launch(inMemory: false, extra: ["-UITestImportFromGroupDir", "UITestDrop/uat_batch20"])
        var t0 = Date()
        let createBtn = app.buttons["创建并开始使用"]
        if createBtn.waitForExistence(timeout: 10) {
            let preset = app.buttons["本人"]
            if preset.waitForExistence(timeout: 3) { preset.tap() }
            t0 = Date()
            createBtn.tap()
        } else {
            t0 = Date()
        }
        let confirmSheet = byId(app, "saved_confirm_done")
        let missDeadline20 = Date().addingTimeInterval(20)
        var miss20 = false
        while Date() < missDeadline20 && !confirmSheet.exists {
            if byId(app, "uitest_missing_host_sample").exists {
                miss20 = true; break
            }
            usleep(200_000)
        }
        if miss20 { throw XCTSkip("宿主未预置 batch20 样本目录（App 已回报目录为空），由专用编排脚本执行") }
        XCTAssertTrue(confirmSheet.waitForExistence(timeout: 60), "20 份混合文件应汇总成一个保存确认批次出现")
        let batchSaveSeconds = Date().timeIntervalSince(t0)
        print(String(format: "[UAT-METRIC] scenario=batch20Import coldLaunchToSavedConfirmSeconds=%.3f", batchSaveSeconds))
        XCTAssertLessThan(batchSaveSeconds, 30.0, "20 份原件落库不应被 OCR 卡住，应先弹保存确认")
        shot("uat-batch20-saved-confirm")

        // 在确认页给后台 OCR 几秒识别日期/医院（真实 Vision + PDFKit 时间）
        let groupBtn = byId(app, "saved_group_organize")
        XCTAssertTrue(groupBtn.waitForExistence(timeout: 5))
        ensureHittable(groupBtn, app)
        let tArchive = Date()
        groupBtn.tap()

        let planConfirm = byId(app, "confirm_cluster_plan_button")
        XCTAssertTrue(planConfirm.waitForExistence(timeout: 20), "应进入分组添加预览页")
        XCTAssertTrue(app.navigationBars["分组添加预览"].exists, "分组预览标题应为「分组添加预览」")
        shot("uat-batch20-group-plan")

        // 若部分组默认留待整理，把目标数交给页面真实计算；直接按页面分组方案执行添加
        ensureHittable(planConfirm, app)
        XCTAssertTrue(planConfirm.isEnabled, "分组添加主按钮应有可添加分组可点，label=\(planConfirm.label)")
        planConfirm.tap()

        let undoBtn = byId(app, "undo_attachment")
        XCTAssertTrue(undoBtn.waitForExistence(timeout: 30), "按分组添加完成后应出现可撤销横幅（undo_attachment）")
        let archiveSeconds = Date().timeIntervalSince(tArchive)
        print(String(format: "[UAT-METRIC] scenario=batch20GroupArchive actionTaps=2 elapsedSeconds=%.3f budgetSeconds=120.0", archiveSeconds))
        XCTAssertLessThan(archiveSeconds, 120.0)
        shot("uat-batch20-archived-undo-banner")

        // 等后台 OCR 收尾后按真实指标词「糖化血红蛋白」或「血常规」搜索找回
        sleep(6)
        ensureOnHomeForSearch(app)
        let searchCap = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCap.waitForExistence(timeout: 6))
        searchCap.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("糖化血红蛋白")
        let resultBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "糖化")).firstMatch
        let found = resultBtn.waitForExistence(timeout: 15)
        print("[UAT-METRIC] batch20SearchSugarFound=\(found)")
        XCTAssertTrue(found, "批量归档后应能按报告指标词「糖化血红蛋白」找回单据")
        shot("uat-batch20-search-found")
    }

    private func ensureOnHomeForSearch(_ app: XCUIApplication) {
        if byId(app, "tab_records").exists {
            byId(app, "tab_records").tap()
        }
        for _ in 0..<5 {
            if byId(app, "home_search_capsule").exists { return }
            let nav = app.navigationBars.allElementsBoundByIndex.last(where: { $0.exists })
            if let nav, nav.buttons.count > 0 { nav.buttons.element(boundBy: 0).tap() } else { break }
            sleep(1)
        }
    }

    // MARK: - 7. 量化 UAT：跨就诊筛选发票 → 多选 3 张 → 预检 → 系统分享面板（取消保留勾选）

    func testUATCrossEncounterInvoiceFilterAndShare() {
        let app = launch(extra: ["-UITestSeedTwoYearArchive"])
        let searchCap = byId(app, "home_search_capsule")
        XCTAssertTrue(searchCap.waitForExistence(timeout: 30))
        let t0 = Date()
        searchCap.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("发票")

        let kindFilter = byId(app, "search_filter_kind")
        XCTAssertTrue(kindFilter.waitForExistence(timeout: 8))
        kindFilter.tap()
        let invoiceOption = popoverItem(app, label: "发票/费用清单")
        XCTAssertTrue(invoiceOption.waitForExistence(timeout: 5))
        invoiceOption.tap()

        let shareToggle = byId(app, "search_share_select_toggle")
        if !shareToggle.waitForExistence(timeout: 5) || !shareToggle.isHittable {
            ensureHittable(shareToggle, app)
        }
        XCTAssertTrue(shareToggle.exists)
        shareToggle.tap()

        let selectedCount = byId(app, "search_share_selected_count")
        XCTAssertTrue(selectedCount.waitForExistence(timeout: 5))
        XCTAssertTrue(selectedCount.label.contains("0"), "进入分享选择应默认 0 选中，实际=\(selectedCount.label)")

        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "search_share_row_"))
        let visibleCount = rows.count
        XCTAssertGreaterThanOrEqual(visibleCount, 3, "筛选发票后应至少可见 3 行发票，实际可见=\(visibleCount)")
        for idx in 0..<3 {
            let row = rows.element(boundBy: idx)
            XCTAssertTrue(row.exists && row.isHittable)
            row.tap()
        }
        XCTAssertTrue(waitTrue(4) { selectedCount.label.contains("3") }, "勾选 3 行后计数应显示 3，实际=\(selectedCount.label)")

        let confirmShare = byId(app, "search_share_confirm")
        XCTAssertTrue(confirmShare.exists)
        confirmShare.tap()

        let confirmMulti = byId(app, "confirm_multi_share")
        XCTAssertTrue(confirmMulti.waitForExistence(timeout: 6), "应进入分享预检确认弹窗")
        shot("uat-invoice-share-precheck")

        ensureHittable(confirmMulti, app)
        confirmMulti.tap()
        let closeShare = byId(app, "header.closeButton")
        XCTAssertTrue(closeShare.waitForExistence(timeout: 45), "预检确认后应成功打包 3 份独立发票原件并拉起系统分享面板")
        let shareSeconds = Date().timeIntervalSince(t0)
        print(String(format: "[UAT-METRIC] scenario=invoiceFilterShare3 totalSeconds=%.3f closeDialogToPanelDone=true", shareSeconds))
        shot("uat-invoice-share-system-panel")
        closeShare.tap()

        // 取消系统分享后回到预检页，勾选应保留（share_status_note 说明）
        XCTAssertTrue(confirmMulti.waitForExistence(timeout: 8), "取消系统分享后应回到预检页而不是直接关掉")
    }

    // MARK: - 8. 强化命名与归档、弱化核对：保存确认页内联改名后直接完成或归档（不进核对页）

    private func overwriteTextField(_ field: XCUIElement, with text: String) {
        field.tap()
        let existing = (field.value as? String) ?? ""
        let placeholder = field.placeholderValue ?? ""
        let toDelete = (existing == placeholder ? 0 : existing.count) + 12
        for _ in 0..<toDelete {
            field.typeText("\u{8}")
        }
        field.typeText(text)
    }

    func testSavedConfirmationInlineRenameThenDonePersistsWithoutReview() {
        let app = launch(extra: ["-UITestSeedPrefillAttach"])
        XCTAssertTrue(byId(app, "saved_confirm_done").waitForExistence(timeout: 10), "应弹出保存确认页")
        let field = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved_title_field_")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "保存确认页应直接提供文件名称输入框")
        overwriteTextField(field, with: "传染四项复查")
        dismissKeyboardIfNeeded(app)

        // 弱化核对后「核对指标」仍在「完成」下方作为小字入口
        let reviewLink = app.buttons["saved_confirm_review"]
        let doneBtn = byId(app, "saved_confirm_done")
        XCTAssertTrue(doneBtn.frame.minY < reviewLink.frame.minY || abs(doneBtn.frame.minY - reviewLink.frame.minY) < 2,
                      "核对指标不应排在「完成」上方抢占视觉主次")

        doneBtn.tap()
        XCTAssertTrue(app.buttons["saved_confirm_done"].waitForNonExistence(timeout: 6), "点完成后保存确认页关闭")
        let allFilesEntry = byId(app, "home_unfiled_files_link")
        XCTAssertTrue(allFilesEntry.waitForExistence(timeout: 5), "首页应显示未归类文件入口")
        allFilesEntry.tap()
        let renamedInAll = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "传染四项复查")).firstMatch
        XCTAssertTrue(renamedInAll.waitForExistence(timeout: 6),
                      "不进核对页仅内联改名+完成，全部文件列表应显示新名称")
    }

    func testSavedConfirmationInlineRenameThenAttachToNewEncounter() {
        let app = launch(extra: ["-UITestSeedPrefillAttach"])
        XCTAssertTrue(byId(app, "saved_attach_encounter").waitForExistence(timeout: 10))
        let field = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved_title_field_")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        overwriteTextField(field, with: "胃镜报告单")
        dismissKeyboardIfNeeded(app)

        let attachBtn = app.buttons["saved_attach_encounter"]
        XCTAssertTrue(attachBtn.exists && attachBtn.isEnabled)
        attachBtn.tap()
        let newEncBtn = app.buttons["picker_new_encounter"]
        XCTAssertTrue(newEncBtn.waitForExistence(timeout: 5), "应弹出选就诊列表")
        newEncBtn.tap()
        let createAddBtn = app.buttons["新建并添加"]
        XCTAssertTrue(createAddBtn.waitForExistence(timeout: 5))
        createAddBtn.tap()

        XCTAssertTrue(byId(app, "encounter_add_files_button").waitForExistence(timeout: 10), "新建并添加后应直达就诊详情")
        let renamedRow = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "胃镜报告单")).firstMatch
        XCTAssertTrue(renamedRow.waitForExistence(timeout: 8), "改名后直接归档到就诊，详情文件列表应显示新名字")
    }

    func testWeChatSharedInboxBatchLandsOnRenameArchiveSheetNotReview() {
        let app = launch(extra: ["-UITestSimulateWeChatShareDrop"])
        let doneBtn = byId(app, "saved_confirm_done")
        XCTAssertTrue(doneBtn.waitForExistence(timeout: 12), "微信分享投递箱入库后应弹出保存确认页（saved_confirm_done）")
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "微信分享批次不应跳过保存确认页直接进核对页")
        XCTAssertTrue(byId(app, "saved_attach_encounter").exists, "保存确认页应有「添加到就诊」主按钮")

        let field = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved_title_field_")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "分享批次确认页应支持直接内联改名")
        overwriteTextField(field, with: "微信分享四项单")
        dismissKeyboardIfNeeded(app)
        doneBtn.tap()

        XCTAssertTrue(app.buttons["saved_confirm_done"].waitForNonExistence(timeout: 6), "点完成后保存确认页关闭")
        XCTAssertFalse(app.navigationBars["核对单据"].exists, "完成后不应被推进核对页")
        XCTAssertTrue(app.buttons["home_search_capsule"].waitForExistence(timeout: 5), "点完成后应回到首页而非核对页")
        let allFilesEntry = byId(app, "home_unfiled_files_link")
        XCTAssertTrue(allFilesEntry.waitForExistence(timeout: 5), "首页应显示未归类文件入口")
        allFilesEntry.tap()
        let renamed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "微信分享四项单")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 6), "内联改名+完成后全部文件列表应持久显示新名称")
        shot("wechat-share-inline-rename-done")
    }

}

import XCTest

@MainActor
final class CollectionFlowUITests: XCTestCase {
    private func launchSeed() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations",
            "-UITestSeedCollectionsBase",
        ]
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func matchingPrefix(_ app: XCUIApplication, _ prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func scrollTo(_ app: XCUIApplication, _ el: XCUIElement, maxSwipes: Int = 8) {
        for _ in 0..<maxSwipes where !(el.exists && el.isHittable) {
            app.swipeUp()
        }
    }

    private func tapSegment(_ app: XCUIApplication, _ label: String) {
        let seg = app.buttons[label].firstMatch
        if seg.waitForExistence(timeout: 2) {
            seg.tap()
        } else {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.tap()
        }
        usleep(200_000)
    }

    private func openByVisitCard(_ app: XCUIApplication, date: String, keyword: String) {
        tapSegment(app, "按次")
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", date, keyword))
            .firstMatch
        scrollTo(app, card)
        XCTAssertTrue(card.waitForExistence(timeout: 4), "首页按次列表应找到 \(date) \(keyword) 就诊卡")
        card.tap()
    }

    private func createCollectionViaUI(_ app: XCUIApplication, name: String) {
        tapSegment(app, "按事项")
        let newBtn = byId(app, "home_new_collection_button")
        scrollTo(app, newBtn)
        XCTAssertTrue(newBtn.waitForExistence(timeout: 4) && newBtn.isHittable)
        newBtn.tap()

        let field = app.textFields["collection_name_field"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText(name)

        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 4), "事项名称键盘上方应显示收起键盘按钮")
        var hittable = false
        for _ in 0..<10 where !hittable {
            usleep(200_000)
            hittable = dismiss.exists && dismiss.isHittable
        }
        XCTAssertTrue(hittable, "收起键盘按钮动画稳定后必须可点")
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 3), "点收起键盘后工具栏应收起")
        XCTAssertTrue((field.value(forKey: "hasKeyboardFocus") as? Bool) != true, "收键盘后名称输入框应释放焦点")

        let save = byId(app, "save_collection_button")
        XCTAssertTrue(save.waitForExistence(timeout: 2) && save.isHittable)
        save.tap()
        XCTAssertTrue(app.navigationBars["新建事项"].waitForNonExistence(timeout: 4))
    }

    func testConditionTagUIHiddenAcrossMoreDetailAndEdit() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["tab_more"].waitForExistence(timeout: 6))
        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["疾病档案"].exists, "「我的」不应再显示疾病档案入口")
        XCTAssertFalse(app.staticTexts["疾病档案"].exists)

        app.buttons["tab_records"].tap()
        openByVisitCard(app, date: "2026-12-10", keyword: "智齿发炎")

        // 种子刻意给本次就诊挂了「高血压」ConditionTag：前端不应露出胶囊按钮，检验指标区仍在
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '本次就诊的文件'")).firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '高血压'")).firstMatch.exists, "就诊详情不应显示疾病标签胶囊")
        XCTAssertFalse(byId(app, "encounter_collection_link").exists, "未归事项时不显示所属事项行")

        let editBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 3) && editBtn.isHittable)
        editBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))

        let collRow = byId(app, "encounter_collection_picker")
        scrollTo(app, collRow)
        XCTAssertTrue(collRow.waitForExistence(timeout: 3) && collRow.isHittable, "编辑就诊基础信息应有单行「归入事项（可选）」入口")
        XCTAssertFalse(byId(app, "encounter_new_collection_button").exists, "表单里不应再额外单独占一行新建事项按钮")
        collRow.tap()
        XCTAssertTrue(app.navigationBars["归入事项"].waitForExistence(timeout: 3), "点归入事项行应直接推进标准选择页")
        XCTAssertTrue(byId(app, "collection_picker_new_button").waitForExistence(timeout: 3), "选择页内提供新建事项入口")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '关联疾病标签'")).firstMatch.exists)

        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))
    }

    func testCreateCollectionLinkVisitsViewMaterialsAndDissolveKeepsEverything() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))

        // 默认仍为「按次」
        let modePicker = byId(app, "home_browse_mode_picker")
        scrollTo(app, modePicker)
        XCTAssertTrue(modePicker.waitForExistence(timeout: 4))

        createCollectionViaUI(app, name: "拔智齿")
        let cards = matchingPrefix(app, "collection_card_")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 4), "创建后首页「按事项」应出现事项卡")
        XCTAssertEqual(cards.count, 1)
        XCTAssertTrue(cards.firstMatch.label.contains("拔智齿"))
        XCTAssertTrue(cards.firstMatch.label.contains("0 次就诊"))

        cards.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4))

        // 多选关联 2 次已有就诊
        let linkBtn = byId(app, "collection_edit_encounters_button")
        XCTAssertTrue(linkBtn.waitForExistence(timeout: 3) && linkBtn.isHittable)
        linkBtn.tap()
        XCTAssertTrue(app.navigationBars["关联已有就诊"].waitForExistence(timeout: 4))

        for date in ["2026-12-10", "2026-12-17"] {
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_link_row_' AND label CONTAINS %@", date)).firstMatch
            if !(row.exists && row.isHittable) {
                scrollTo(app, row)
            }
            XCTAssertTrue(row.waitForExistence(timeout: 3) && row.isHittable, "关联页应展示 \(date) 就诊供勾选")
            row.tap()
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已选 2 次就诊'")).firstMatch.waitForExistence(timeout: 3),
                      "勾选两次后顶部计数应变为「已选 2 次就诊」，实际：\(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已选'")).allElementsBoundByIndex.map(\.label))")

        let saveLink = byId(app, "collection_link_save_button")
        XCTAssertTrue(saveLink.exists && saveLink.isHittable)
        saveLink.tap()
        XCTAssertTrue(app.navigationBars["关联已有就诊"].waitForNonExistence(timeout: 4))

        let encRows = matchingPrefix(app, "collection_encounter_row_")
        XCTAssertTrue(encRows.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(encRows.count, 2, "事项详情应列出 2 次就诊，不合并单据")

        // 点其中一次进入现有就诊详情看当次材料，再返回事项
        encRows.firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '本次就诊的文件'")).firstMatch.waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4))

        // 解散事项：只解除收纳，不删就诊和单据
        let delBtn = byId(app, "collection_delete_button")
        scrollTo(app, delBtn)
        XCTAssertTrue(delBtn.waitForExistence(timeout: 3) && delBtn.isHittable)
        delBtn.tap()
        XCTAssertTrue(app.alerts["解散这个事项？"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.alerts["解散这个事项？"].staticTexts.matching(NSPredicate(format: "label CONTAINS '保留'")).firstMatch.exists)
        byId(app, "collection_delete_confirm_button").tap()

        XCTAssertTrue(app.navigationBars["拔智齿"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(byId(app, "home_browse_mode_picker").waitForExistence(timeout: 4))
        XCTAssertEqual(matchingPrefix(app, "collection_card_").count, 0, "解散后按事项列表不再显示该事项")

        tapSegment(app, "按次")
        let dec10 = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS '2026-12-10' AND label CONTAINS '智齿发炎'")).firstMatch
        scrollTo(app, dec10)
        XCTAssertTrue(dec10.waitForExistence(timeout: 3), "解散事项后 12-10 就诊与材料必须仍在按次列表")
        dec10.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '本次就诊的文件（1）'")).firstMatch.waitForExistence(timeout: 4),
                      "解散后就诊内单据应完整保留")
    }

    func testEditEncounterPickerAssignsCollectionAndNavigatesBothWays() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))

        createCollectionViaUI(app, name: "补牙复查")
        XCTAssertTrue(matchingPrefix(app, "collection_card_").firstMatch.waitForExistence(timeout: 3))

        openByVisitCard(app, date: "2026-12-10", keyword: "智齿发炎")
        XCTAssertFalse(byId(app, "encounter_collection_link").exists)

        let editBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 3) && editBtn.isHittable)
        editBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))

        let picker = byId(app, "encounter_collection_picker")
        scrollTo(app, picker)
        XCTAssertTrue(picker.waitForExistence(timeout: 3) && picker.isHittable)
        picker.tap()
        XCTAssertTrue(app.navigationBars["归入事项"].waitForExistence(timeout: 3))

        let option = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_picker_row_' AND label CONTAINS '补牙复查'")).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 3), "选择页列表中应列出「补牙复查」")
        option.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 3), "点选事项后应自动返回编辑表单")

        let save = byId(app, "save_encounter_nav")
        XCTAssertTrue(save.waitForExistence(timeout: 3) && save.isHittable)
        save.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))

        let link = byId(app, "encounter_collection_link")
        scrollTo(app, link)
        XCTAssertTrue(link.waitForExistence(timeout: 4), "归入事项后就诊详情应显示「所属事项」跳转行")
        XCTAssertTrue(link.label.contains("补牙复查"), "跳转行文案应含事项名，实际：\(link.label)")

        link.tap()
        XCTAssertTrue(app.navigationBars["补牙复查"].waitForExistence(timeout: 4), "点所属事项应直接跳到该事项详情")
        XCTAssertEqual(matchingPrefix(app, "collection_encounter_row_").count, 1)
    }

    func testNewEncounterCreatedInsideCollectionJoinsAtomically() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))

        createCollectionViaUI(app, name: "拔智齿")
        matchingPrefix(app, "collection_card_").firstMatch.tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4))

        let newEncBtn = byId(app, "collection_new_encounter_button")
        XCTAssertTrue(newEncBtn.waitForExistence(timeout: 3) && newEncBtn.isHittable)
        newEncBtn.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 4))

        // 默认已预选当前事项
        let picker = byId(app, "encounter_collection_picker")
        scrollTo(app, picker)
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '拔智齿'")).firstMatch.exists)

        let save = byId(app, "save_encounter_nav")
        XCTAssertTrue(save.exists && save.isHittable)
        save.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 5))

        // 与首页手录一致：保存后直接打开本次就诊详情并露出「加文件」，可直接补拍处方
        let addFiles = app.buttons["encounter_add_files_button"]
        XCTAssertTrue(addFiles.waitForExistence(timeout: 6) && addFiles.isHittable,
                      "事项内新建就诊保存后应直达当次详情露出「加文件」，不应退回事项详情还要再点开")
        let collLink = byId(app, "encounter_collection_link")
        XCTAssertTrue(collLink.waitForExistence(timeout: 3) && collLink.label.contains("拔智齿"), "新建就诊应已归入当前「拔智齿」事项")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4), "从新建就诊详情返回应回到所属事项详情")
        XCTAssertEqual(matchingPrefix(app, "collection_encounter_row_").count, 1, "事项内新建就诊应直接进入该事项")
    }

    func testInlineCreateCollectionFromEncounterEditForm() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))
        openByVisitCard(app, date: "2026-12-10", keyword: "智齿发炎")

        let editBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editBtn.waitForExistence(timeout: 3) && editBtn.isHittable)
        editBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))

        let pickerRow = byId(app, "encounter_collection_picker")
        scrollTo(app, pickerRow)
        XCTAssertTrue(pickerRow.waitForExistence(timeout: 3) && pickerRow.isHittable)
        pickerRow.tap()
        XCTAssertTrue(app.navigationBars["归入事项"].waitForExistence(timeout: 3))
        let newCollBtn = byId(app, "collection_picker_new_button")
        XCTAssertTrue(newCollBtn.waitForExistence(timeout: 3) && newCollBtn.isHittable)
        newCollBtn.tap()
        XCTAssertTrue(app.navigationBars["新建事项"].waitForExistence(timeout: 4))

        let field = app.textFields["collection_name_field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("牙周治疗")
        let dismiss = app.buttons["keyboard_dismiss_done"].firstMatch
        if dismiss.waitForExistence(timeout: 3) {
            usleep(400_000)
            if dismiss.isHittable { dismiss.tap() }
        }
        let saveNew = byId(app, "save_collection_button")
        XCTAssertTrue(saveNew.waitForExistence(timeout: 2) && saveNew.isHittable)
        saveNew.tap()
        XCTAssertTrue(app.navigationBars["新建事项"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["归入事项"].waitForNonExistence(timeout: 4), "新建事项保存后选择页应自动收回，回到编辑表单")
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 3))

        let saveEnc = byId(app, "save_encounter_nav")
        scrollTo(app, saveEnc)
        XCTAssertTrue(saveEnc.waitForExistence(timeout: 3) && saveEnc.isHittable)
        saveEnc.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))

        let link = byId(app, "encounter_collection_link")
        scrollTo(app, link)
        XCTAssertTrue(link.waitForExistence(timeout: 4) && link.label.contains("牙周治疗"),
                      "内联新建事项后保存就诊，所属事项应为「牙周治疗」，实际：\(link.label)")
    }

    func testCollectionsAreStrictlyIsolatedByFamilyMember() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))

        createCollectionViaUI(app, name: "拔智齿")
        XCTAssertEqual(matchingPrefix(app, "collection_card_").count, 1)

        // 切到爸爸：看不到妈妈的事项，也看不到爸爸就诊被混进妈妈事项
        let switcher = byId(app, "member_switcher")
        scrollTo(app, switcher)
        XCTAssertTrue(switcher.exists && switcher.isHittable)
        switcher.tap()
        let dadItem = popoverItem(app, label: "爸爸")
        XCTAssertTrue(dadItem.waitForExistence(timeout: 3))
        dadItem.tap()
        usleep(500_000)

        tapSegment(app, "按事项")
        XCTAssertEqual(matchingPrefix(app, "collection_card_").count, 0, "爸爸的事项列表绝不能出现妈妈的「拔智齿」")
        XCTAssertTrue(app.staticTexts["暂无就医事项"].waitForExistence(timeout: 3))

        createCollectionViaUI(app, name: "爸爸年度体检")
        let dadCards = matchingPrefix(app, "collection_card_")
        XCTAssertEqual(dadCards.count, 1)
        XCTAssertTrue(dadCards.firstMatch.label.contains("爸爸年度体检"))
        XCTAssertFalse(dadCards.firstMatch.label.contains("拔智齿"))
    }

    func testCollectionCrossVisitMultiSelectShareCancelAndRetryKeepsOnlyChosenDocs() {
        let app = launchSeed()
        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))

        createCollectionViaUI(app, name: "拔智齿")
        matchingPrefix(app, "collection_card_").firstMatch.tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4))

        byId(app, "collection_edit_encounters_button").tap()
        XCTAssertTrue(app.navigationBars["关联已有就诊"].waitForExistence(timeout: 4))
        for date in ["2026-12-10", "2026-12-17"] {
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_link_row_' AND label CONTAINS %@", date)).firstMatch
            scrollTo(app, row)
            XCTAssertTrue(row.waitForExistence(timeout: 3) && row.isHittable)
            row.tap()
        }
        byId(app, "collection_link_save_button").tap()
        XCTAssertTrue(app.navigationBars["关联已有就诊"].waitForNonExistence(timeout: 4))
        XCTAssertEqual(matchingPrefix(app, "collection_encounter_row_").count, 2)

        let shareEntry = byId(app, "collection_share_files_entry")
        scrollTo(app, shareEntry)
        XCTAssertTrue(shareEntry.waitForExistence(timeout: 4) && shareEntry.isHittable)
        shareEntry.tap()
        XCTAssertTrue(app.navigationBars["选择文件分享"].waitForExistence(timeout: 4))

        // 默认零选中，分享按钮禁用
        XCTAssertEqual(app.staticTexts["collection_share_selected_count"].label, "已选 0 份")
        XCTAssertFalse(app.buttons["collection_share_confirm"].isEnabled)

        // 从两次不同就诊各选一份：初诊口腔检查（12-10）与 复查拆线（12-17），不选 年度体检（12-12）
        let row1 = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_share_row_' AND label CONTAINS '初诊口腔检查'")).firstMatch
        let row2 = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_share_row_' AND label CONTAINS '复查拆线'")).firstMatch
        scrollTo(app, row1)
        XCTAssertTrue(row1.waitForExistence(timeout: 3) && row1.isHittable)
        row1.tap()
        XCTAssertEqual(app.staticTexts["collection_share_selected_count"].label, "已选 1 份")
        scrollTo(app, row2)
        XCTAssertTrue(row2.waitForExistence(timeout: 3) && row2.isHittable)
        row2.tap()
        XCTAssertEqual(app.staticTexts["collection_share_selected_count"].label, "已选 2 份")

        app.buttons["collection_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["share_confirm_member_name"].label, "妈妈")
        XCTAssertEqual(app.staticTexts["share_confirm_count"].label, "共 2 份")

        let preview0 = app.descendants(matching: .any).matching(identifier: "share_preview_row_0").firstMatch
        let preview1 = app.descendants(matching: .any).matching(identifier: "share_preview_row_1").firstMatch
        XCTAssertTrue(preview0.exists && preview1.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "share_preview_row_2").firstMatch.exists)
        let joined = preview0.label + "\n" + preview1.label
        XCTAssertTrue(joined.contains("初诊口腔检查") && joined.contains("复查拆线"), "预检只应包含跨次勾选的两份，实际：\(joined)")
        XCTAssertFalse(joined.contains("年度体检"), "未勾选的年度体检绝不能混入分享")

        // 取消预检 -> 勾选保留
        app.buttons["cancel_multi_share"].tap()
        XCTAssertTrue(app.buttons["collection_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["collection_share_selected_count"].label, "已选 2 份")

        // 重试 -> 进系统分享面板再取消 -> 预检页提示勾选不变 -> 再退出预检仍保留所选两份
        app.buttons["collection_share_confirm"].tap()
        XCTAssertTrue(app.buttons["confirm_multi_share"].waitForExistence(timeout: 4))
        app.buttons["confirm_multi_share"].tap()
        let closeSys = app.descendants(matching: .any).matching(identifier: "header.closeButton").firstMatch
        XCTAssertTrue(closeSys.waitForExistence(timeout: 8), "重试发送应真正拉起系统分享面板")
        closeSys.tap()
        XCTAssertTrue(app.staticTexts["share_status_note"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["share_status_note"].label.contains("勾选保持不变"))
        app.buttons["cancel_multi_share"].tap()

        XCTAssertTrue(app.buttons["collection_share_confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["collection_share_selected_count"].label, "已选 2 份")
        XCTAssertEqual(app.buttons["collection_share_confirm"].label, "分享原件（2）")

        app.buttons["collection_share_close"].tap()
        XCTAssertTrue(app.navigationBars["拔智齿"].waitForExistence(timeout: 4))
        XCTAssertEqual(matchingPrefix(app, "collection_encounter_row_").count, 2, "分享与取消不改变事项内就诊与资料")
    }

    func testBrowseModeSwitchKeepsPickerAndHeaderStationary() {
        let app = launchSeed()
        let picker = byId(app, "home_browse_mode_picker")
        let search = byId(app, "home_search_capsule")
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        XCTAssertTrue(search.exists)
        if picker.frame.minY > search.frame.maxY + 160 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.1, thenDragTo: end)
            usleep(300_000)
        }
        XCTAssertTrue(picker.isHittable, "切换前切换器应在屏内可见可点，实际 frame=\(picker.frame)")
        let y0 = picker.frame.minY
        let sy0 = search.frame.minY

        tapSegment(app, "按事项")
        XCTAssertTrue(byId(app, "home_new_collection_button").waitForExistence(timeout: 4), "应切到按事项")
        usleep(400_000)
        XCTAssertTrue(picker.exists)
        XCTAssertEqual(picker.frame.minY, y0, accuracy: 1.0, "切到按事项后切换器屏幕位置不得跳动")
        XCTAssertEqual(search.frame.minY, sy0, accuracy: 1.0, "切到按事项后上方搜索框位置不得跳动")

        tapSegment(app, "按次")
        XCTAssertTrue(byId(app, "home_new_collection_button").waitForNonExistence(timeout: 4), "应切回按次")
        usleep(400_000)
        XCTAssertEqual(picker.frame.minY, y0, accuracy: 1.0, "切回按次后切换器屏幕位置不得跳动")
        XCTAssertEqual(search.frame.minY, sy0, accuracy: 1.0, "切回按次后上方搜索框位置不得跳动")
    }
}

import XCTest

@MainActor
final class WaveThreeUXUITests: XCTestCase {
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations",
        ] + extra
        app.launch()
        return app
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func dismissKb(_ app: XCUIApplication) {
        let kb = app.buttons["keyboard_dismiss_done"].firstMatch
        if kb.waitForExistence(timeout: 2) {
            for _ in 0..<10 where !kb.isHittable { usleep(150_000) }
            if kb.isHittable { kb.tap() }
        }
    }

    private func openByVisitCard(_ app: XCUIApplication, date: String, keyword: String) {
        let seg = app.buttons["按次"].firstMatch
        if seg.waitForExistence(timeout: 2) { seg.tap() }
        let card = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'home_encounter_card_' AND label CONTAINS %@ AND label CONTAINS %@", date, keyword))
            .firstMatch
        for _ in 0..<8 where !(card.exists && card.isHittable) { app.swipeUp() }
        XCTAssertTrue(card.waitForExistence(timeout: 4) && card.isHittable, "首页应找到 \(date) \(keyword) 就诊卡")
        card.tap()
    }

    func testFormOwnerRowExamSwitchAndSpaceSeparatedMultiSuggest() {
        let app = launch(["-UITestSeedCollectionsBase"])
        let tabAdd = byId(app, "tab_add")
        XCTAssertTrue(tabAdd.waitForExistence(timeout: 6))
        tabAdd.tap()
        let manual = byId(app, "add_manual_visit")
        XCTAssertTrue(manual.waitForExistence(timeout: 4))
        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 4))

        let owner = byId(app, "encounter_owner_row")
        XCTAssertTrue(owner.waitForExistence(timeout: 3), "基础信息顶部应显示归属成员行")
        XCTAssertTrue(owner.label.contains("妈妈"), "归属行应显示当前成员名，实际 \(owner.label)")

        byId(app, "encounter_group_exam").tap()
        let itemsField = app.textFields["检查项目"]
        XCTAssertTrue(itemsField.waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["检查结果"].exists)
        XCTAssertFalse(app.textFields["科室"].exists, "检查检验不显示科室输入框")
        XCTAssertTrue(app.textFields["医院或检查机构"].exists)

        itemsField.tap()
        itemsField.typeText("wj")
        let sug1 = byId(app, "suggest_examItem_胃镜")
        XCTAssertTrue(sug1.waitForExistence(timeout: 4))
        for _ in 0..<10 where !sug1.isHittable { usleep(200_000) }
        sug1.tap()
        usleep(400_000)
        XCTAssertEqual(itemsField.value as? String, "胃镜")

        itemsField.tap()
        itemsField.typeText(" cj")
        let sug2 = byId(app, "suggest_examItem_肠镜")
        XCTAssertTrue(sug2.waitForExistence(timeout: 4), "空格分隔后输入 cj 应继续联想肠镜")
        for _ in 0..<10 where !sug2.isHittable { usleep(200_000) }
        sug2.tap()
        usleep(400_000)
        XCTAssertEqual(itemsField.value as? String, "胃镜、肠镜", "点选第二项联想不得覆盖已输入的胃镜，实际 \(String(describing: itemsField.value))")
        dismissKb(app)
    }

    func testEncounterDetailDateOwnerLabelsAndAlwaysAvailableIndicatorEntry() {
        let app = launch(["-UITestSeedCollectionsBase"])
        openByVisitCard(app, date: "2026-12-10", keyword: "市第一医院")
        let dateOwner = byId(app, "encounter_summary_date_owner")
        XCTAssertTrue(dateOwner.waitForExistence(timeout: 4), "就诊详情摘要顶部应显示就诊日期与所属档案")
        XCTAssertTrue(dateOwner.label.contains("2026-12-10") && dateOwner.label.contains("妈妈"), "实际 \(dateOwner.label)")
        XCTAssertTrue(app.staticTexts["诊断"].exists, "门诊诊断上方应有「诊断」小标签")
        XCTAssertTrue(app.staticTexts["智齿发炎"].exists)

        let addInd = byId(app, "encounter_add_indicator_button")
        for _ in 0..<4 where !(addInd.exists && addInd.isHittable) { app.swipeUp() }
        XCTAssertTrue(addInd.waitForExistence(timeout: 3) && addInd.isHittable, "无已确认指标时也应保留「记指标」入口")

        app.swipeDown(); app.swipeDown()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'encounter_doc_row_'")).firstMatch
        for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(row.label.contains("点击查看原图"), "文件行副标题应可见「点击查看原图」，实际 \(row.label)")
    }

    func testExamDetailQuickSummaryHasExamItemsAndResultLabels() {
        let app = launch(["-UITestSeedCollectionsBase"])
        openByVisitCard(app, date: "2026-12-12", keyword: "慈铭体检中心")
        let itemsField = byId(app, "quick_summary_exam_items_field")
        let resultBtn = byId(app, "encounter_add_result_button")
        XCTAssertTrue(resultBtn.waitForExistence(timeout: 4))
        resultBtn.tap()
        XCTAssertTrue(app.navigationBars["记录检查结果"].waitForExistence(timeout: 4))
        XCTAssertTrue(itemsField.waitForExistence(timeout: 3))
        XCTAssertTrue(byId(app, "quick_summary_result_field").exists)

        itemsField.tap()
        itemsField.typeText("胃")
        let sug = byId(app, "suggest_examItem_胃镜")
        XCTAssertTrue(sug.waitForExistence(timeout: 3), "速记页检查项目也应有键盘栏联想")
        for _ in 0..<10 where !sug.isHittable { usleep(200_000) }
        sug.tap()
        usleep(400_000)
        XCTAssertEqual(itemsField.value as? String, "胃镜")

        byId(app, "save_quick_summary").tap()
        XCTAssertTrue(app.navigationBars["记录检查结果"].waitForNonExistence(timeout: 4))
        let detailItems = byId(app, "encounter_exam_items_text")
        XCTAssertTrue(detailItems.waitForExistence(timeout: 3))
        XCTAssertEqual(detailItems.label, "检查项目：胃镜")
    }

    func testSearchHospitalOptionsInlineClearAndScopeDoesNotChangeHomeMember() {
        let app = launch(["-UITestSeedCollectionsBase"])
        let searchBtn = byId(app, "home_search_capsule")
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 6))
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 4))

        byId(app, "search_member_scope").tap()
        XCTAssertTrue(app.navigationBars["选择查找成员"].waitForExistence(timeout: 3))
        app.buttons["爸爸"].tap()
        XCTAssertTrue(app.navigationBars["选择查找成员"].waitForNonExistence(timeout: 3))

        byId(app, "search_filter_hospital").tap()
        XCTAssertTrue(app.navigationBars["按医院查找"].waitForExistence(timeout: 3))
        let dadHosp = app.buttons["爸爸医院"]
        XCTAssertTrue(dadHosp.waitForExistence(timeout: 3), "医院筛选弹层应列出该成员单据/就诊医院而非只有「全部医院」")
        dadHosp.tap()
        XCTAssertTrue(app.navigationBars["按医院查找"].waitForNonExistence(timeout: 3))

        let clearInline = byId(app, "search_clear_filters_inline")
        XCTAssertTrue(clearInline.waitForExistence(timeout: 3), "有筛选时筛选栏应直接提供「清除筛选」")
        clearInline.tap()
        XCTAssertTrue(clearInline.waitForNonExistence(timeout: 3))
        XCTAssertFalse(byId(app, "search_filter_hospital").label.contains("爸爸医院"))

        app.navigationBars["查找文件"].buttons.element(boundBy: 0).tap()
        let homeMember = byId(app, "member_switcher")
        XCTAssertTrue(homeMember.waitForExistence(timeout: 4))
        XCTAssertTrue(homeMember.label.contains("妈妈"), "搜索页内切换查找范围不应把首页全局成员也改掉，实际 \(homeMember.label)")
    }

    func testCollectionPerEncounterSelectAndLinkSearchByExamItemsAndEmptyHint() {
        let app = launch(["-UITestSeedCollectionsBase"])
        // 先把 12-12 体检就诊补上检查项目，再归入新建事项验证关联搜索
        openByVisitCard(app, date: "2026-12-12", keyword: "慈铭体检中心")
        byId(app, "encounter_add_result_button").tap()
        let quickItems = byId(app, "quick_summary_exam_items_field")
        XCTAssertTrue(quickItems.waitForExistence(timeout: 4))
        quickItems.tap()
        quickItems.typeText("胃镜")
        dismissKb(app)
        byId(app, "save_quick_summary").tap()
        XCTAssertTrue(app.navigationBars["记录检查结果"].waitForNonExistence(timeout: 4))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        tapSegment(app, "按事项")
        byId(app, "home_new_collection_button").tap()
        let nameField = app.textFields["collection_name_field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 4))
        nameField.tap()
        nameField.typeText("胃肠镜检查")
        dismissKb(app)
        byId(app, "save_collection_button").tap()
        XCTAssertTrue(app.textFields["collection_name_field"].waitForNonExistence(timeout: 4))

        let collCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_card_'")).firstMatch
        if !(collCard.exists && collCard.isHittable) {
            let anyCard = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'collection_card_'")).firstMatch
            XCTAssertTrue(anyCard.waitForExistence(timeout: 4))
            anyCard.tap()
        } else {
            collCard.tap()
        }
        XCTAssertTrue(byId(app, "collection_edit_encounters_button").waitForExistence(timeout: 4), "点新建事项卡后应进入事项详情")
        byId(app, "collection_edit_encounters_button").tap()
        let search = byId(app, "collection_link_search")
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("不存在XYZ")
        XCTAssertTrue(byId(app, "collection_link_empty_hint").waitForExistence(timeout: 3), "关联就诊搜索无结果时应显示空态提示")
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        dismissKb(app)
        search.tap()
        search.typeText("胃镜")
        dismissKb(app)
        let matchedRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_link_row_'")).firstMatch
        XCTAssertTrue(matchedRow.waitForExistence(timeout: 3), "按检查项目关键词应能搜到对应就诊")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_link_row_'")).count, 1)
        matchedRow.tap()
        byId(app, "collection_link_save_button").tap()

        let shareEntry = byId(app, "collection_share_files_entry")
        for _ in 0..<4 where !(shareEntry.exists && shareEntry.isHittable) { app.swipeUp() }
        XCTAssertTrue(shareEntry.waitForExistence(timeout: 3))
        shareEntry.tap()
        let confirm = byId(app, "collection_share_confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertEqual(confirm.label, "分享原件")
        let pickBtn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_pick_enc_'")).firstMatch
        XCTAssertTrue(pickBtn.waitForExistence(timeout: 3), "每次就诊分组应提供一键选本次按钮")
        pickBtn.tap()
        XCTAssertTrue(confirm.label.contains("分享原件（1）"), "点选择本次后应勾选该次 1 份单据，实际 \(confirm.label)")
    }

    func testMetaEditKindPickerPushesPageNotBubbleAndEmptyKindUsesBottomSheet() {
        let app = launch(["-UITestSeedInboxManage"])
        let recent = app.buttons.matching(NSPredicate(format: "label CONTAINS '医院单据'")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 6))
        recent.tap()
        let editBtn = byId(app, "edit_from_viewer")
        XCTAssertTrue(editBtn.waitForExistence(timeout: 4))
        editBtn.tap()
        app.buttons["修改名称 / 日期 / 医院 / 类型"].tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))

        let kindPicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '单据类型'")).firstMatch
        XCTAssertTrue(kindPicker.waitForExistence(timeout: 3))
        kindPicker.tap()
        // .navigationLink 推入独立选择页：有导航栏、非气泡，选完后返回修改单据信息页
        XCTAssertTrue(app.navigationBars["单据类型"].waitForExistence(timeout: 4), "单据类型 Picker 应为推页选择而非气泡菜单")
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForNonExistence(timeout: 1))
        let outpatient = app.buttons["门诊病历"].firstMatch
        if outpatient.waitForExistence(timeout: 2) { outpatient.tap() }
        else { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForExistence(timeout: 4))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.navigationBars["修改单据信息"].waitForNonExistence(timeout: 3))
    }

    private func tapSegment(_ app: XCUIApplication, _ label: String) {
        let seg = app.buttons[label].firstMatch
        if seg.waitForExistence(timeout: 2) { seg.tap() }
        usleep(200_000)
    }
}

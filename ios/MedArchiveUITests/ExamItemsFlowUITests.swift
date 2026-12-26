import XCTest

@MainActor
final class ExamItemsFlowUITests: XCTestCase {
    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func replaceText(_ text: String, in field: XCUIElement, app: XCUIApplication) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        usleep(200_000)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 50))
        field.typeText(text)
        dismissKeyboard(app)
        usleep(300_000)
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let kbDone = app.buttons["keyboard_dismiss_done"].firstMatch
        if kbDone.waitForExistence(timeout: 2) {
            for _ in 0..<10 where !kbDone.isHittable { usleep(200_000) }
            if kbDone.isHittable { kbDone.tap() }
        }
    }

    func testCheckupFormHasExamItemsWithPinyinSuggestAndEditInfoKeepsResult() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations",
            "-UITestSeedCollectionsBase",
        ]
        app.launch()

        XCTAssertTrue(app.buttons["member_switcher"].waitForExistence(timeout: 6))
        let tabAdd = byId(app, "tab_add")
        XCTAssertTrue(tabAdd.waitForExistence(timeout: 3))
        tabAdd.tap()

        let manual = byId(app, "add_manual_visit")
        XCTAssertTrue(manual.waitForExistence(timeout: 4))
        manual.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 4))

        byId(app, "encounter_group_exam").tap()
        let checkupCard = byId(app, "encounter_kind_option_checkup")
        XCTAssertTrue(checkupCard.waitForExistence(timeout: 3))
        checkupCard.tap()
        XCTAssertTrue(app.textFields["体检中心"].waitForExistence(timeout: 2))

        let itemsField = app.textFields["检查项目"]
        let resultField = app.textFields["检查结果"]
        XCTAssertTrue(itemsField.waitForExistence(timeout: 2), "体检中心表单应有「检查项目」输入框")
        XCTAssertTrue(resultField.waitForExistence(timeout: 2), "体检中心表单应保留独立的「检查结果」输入框")
        XCTAssertFalse(app.textFields["科室"].exists)
        XCTAssertFalse(app.textFields["就诊摘要"].exists)

        // 拼音首字母 wj -> 联想胃镜；点选后自动填入并收起键盘
        itemsField.tap()
        itemsField.typeText("wj")
        let sug = byId(app, "suggest_examItem_胃镜")
        XCTAssertTrue(sug.waitForExistence(timeout: 4), "输入拼音首字母 wj 后键盘工具栏应推荐「胃镜」，当前工具栏按钮：\(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'suggest_'")).allElementsBoundByIndex.map(\.identifier))")
        for _ in 0..<10 where !sug.isHittable { usleep(200_000) }
        sug.tap()
        usleep(400_000)
        XCTAssertEqual(itemsField.value as? String, "胃镜")

        // 用全选替换验证手动改写能力（纯中文词避免 XCUITest 合成标点键触发输入法未上屏组合态）
        replaceText("胃镜肠镜", in: itemsField, app: app)
        XCTAssertEqual(itemsField.value as? String, "胃镜肠镜")

        resultField.tap()
        resultField.typeText("浅表性胃炎")
        dismissKeyboard(app)
        XCTAssertEqual(resultField.value as? String, "浅表性胃炎")

        let save = byId(app, "save_encounter_nav")
        XCTAssertTrue(save.waitForExistence(timeout: 3) && save.isHittable)
        save.tap()
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForNonExistence(timeout: 5))

        let detailItems = byId(app, "encounter_exam_items_text")
        XCTAssertTrue(detailItems.waitForExistence(timeout: 5), "保存后详情页应展示检查项目")
        XCTAssertEqual(detailItems.label, "检查项目：胃镜肠镜")
        XCTAssertTrue(app.staticTexts["浅表性胃炎"].waitForExistence(timeout: 3), "检查结果应与检查项目分别展示")

        // 通过「编辑信息」改检查项目不误伤检查结果（「补充结果」速记入口已移除）
        XCTAssertFalse(app.buttons["encounter_add_result_button"].exists, "详情页不再提供补充结果按钮")
        let editInfoBtn = app.buttons["encounter_edit_info_button"]
        XCTAssertTrue(editInfoBtn.waitForExistence(timeout: 4))
        editInfoBtn.tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForExistence(timeout: 4))
        let editItems = app.textFields["检查项目"]
        XCTAssertTrue(editItems.waitForExistence(timeout: 3))
        XCTAssertEqual(editItems.value as? String, "胃镜肠镜", "编辑页检查项目应预填已有值")

        replaceText("肠镜", in: editItems, app: app)
        XCTAssertEqual(editItems.value as? String, "肠镜")

        app.buttons["save_encounter_nav"].tap()
        XCTAssertTrue(app.navigationBars["编辑看病记录"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(detailItems.waitForExistence(timeout: 3) && detailItems.label == "检查项目：肠镜")
        XCTAssertTrue(app.staticTexts["浅表性胃炎"].exists, "修改检查项目后原检查结果必须仍在")

        // 返回首页卡片直接能看到项目与结果摘要
        app.navigationBars.buttons.firstMatch.tap()
        let homeSummary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '肠镜' AND label CONTAINS '浅表性胃炎'")).firstMatch
        XCTAssertTrue(homeSummary.waitForExistence(timeout: 4), "首页检查检验卡片应直接展示检查项目摘要")
    }
}

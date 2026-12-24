import XCTest

/// 可视化 UX 走查截图脚本：覆盖真实用户各主要流程与状态，产出带名称截图附件供逐张人工核图。
/// 断言保持克制（探索性走查不因单步文案差异中途放弃后续截图），但关键入口必须可达。
@MainActor
final class UXVisualAuditUITests: XCTestCase {
    private func makeApp(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-InMemoryStore", "-DisableAppLock", "-DisableCoachMark", "-UITestDisableAnimations",
        ] + extra
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let att = XCTAttachment(screenshot: app.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    private func tapIf(_ el: XCUIElement, swipes: Int = 4) {
        let app = XCUIApplication()
        for _ in 0..<swipes where !(el.exists && el.isHittable) {
            if el.exists, el.frame.maxY < 140, el.frame.width > 0 {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
            usleep(200_000)
        }
        if el.exists && el.isHittable {
            el.tap()
            usleep(300_000)
        }
    }

    private func dismissKb(_ app: XCUIApplication) {
        let kb = app.buttons["keyboard_dismiss_done"].firstMatch
        if kb.waitForExistence(timeout: 1.5) && kb.isHittable {
            kb.tap()
            usleep(300_000)
        }
    }

    func testTour01OnboardingAndManualForms() {
        let app = makeApp(["-ResetOnboardingState"])
        app.launch()
        XCTAssertTrue(app.buttons["onboarding_try_demo"].waitForExistence(timeout: 6) || app.staticTexts["这份资料存给谁？"].waitForExistence(timeout: 3))
        shot(app, "01_onboarding_welcome")

        tapIf(app.buttons["妈妈"].firstMatch, swipes: 0)
        let nameField = app.textFields["姓名或称呼（如：本人 / 妈妈）"]
        if nameField.exists {
            nameField.tap()
            nameField.typeText("妈妈")
            dismissKb(app)
        }
        shot(app, "02_onboarding_filled")
        tapIf(app.buttons["创建并开始使用"], swipes: 2)
        XCTAssertTrue(byId(app, "empty_manual_visit").waitForExistence(timeout: 5))
        shot(app, "03_empty_home_centered")

        tapIf(byId(app, "empty_manual_visit"))
        XCTAssertTrue(app.navigationBars["添加就诊"].waitForExistence(timeout: 4))
        shot(app, "04_manual_form_outpatient")

        tapIf(byId(app, "encounter_group_exam"))
        tapIf(byId(app, "encounter_kind_option_exam"), swipes: 1)
        shot(app, "05_manual_form_exam_hospital")

        tapIf(byId(app, "encounter_kind_option_checkup"), swipes: 1)
        shot(app, "06_manual_form_checkup")

        let itemsField = app.textFields["检查项目"]
        if itemsField.waitForExistence(timeout: 2) {
            itemsField.tap()
            itemsField.typeText("wj")
            usleep(500_000)
            shot(app, "07_exam_items_pinyin_suggest")
            dismissKb(app)
        }

        let collRow = byId(app, "encounter_collection_picker")
        tapIf(collRow)
        if app.navigationBars["归入事项"].waitForExistence(timeout: 2) {
            shot(app, "08_collection_picker_page")
            tapIf(byId(app, "collection_picker_new_button"), swipes: 3)
            if app.navigationBars["新建事项"].waitForExistence(timeout: 2) {
                shot(app, "09_inline_new_collection_sheet")
                tapIf(app.buttons["取消"], swipes: 0)
            }
            tapIf(app.navigationBars.buttons.firstMatch, swipes: 0)
        }
    }

    func testTour02SavedConfirmationAndCaptureSheet() {
        let singleNonPure = makeApp(["-UITestSeedMixedOutcome"])
        singleNonPure.launch()
        XCTAssertTrue(byId(singleNonPure, "saved_attach_encounter").waitForExistence(timeout: 6))
        shot(singleNonPure, "10_saved_confirm_single_nonpure")
        singleNonPure.terminate()

        let pure = makeApp(["-UITestSeedStitchedOutcome"])
        pure.launch()
        XCTAssertTrue(byId(pure, "saved_attach_encounter").waitForExistence(timeout: 6))
        shot(pure, "15_saved_confirm_single_pure")
        pure.terminate()

        let conflict = makeApp(["-UITestSeedSavedMultiConflict"])
        conflict.launch()
        XCTAssertTrue(byId(conflict, "saved_group_organize").waitForExistence(timeout: 6))
        shot(conflict, "13_saved_confirm_multi_conflict")
        tapIf(byId(conflict, "saved_group_organize"), swipes: 0)
        if conflict.navigationBars["分组归档总览"].waitForExistence(timeout: 4) {
            shot(conflict, "14_cluster_plan_preview")
            tapIf(byId(conflict, "close_archive_plan_button"), swipes: 0)
        }
        conflict.terminate()

        let capture = makeApp([])
        capture.launch()
        tapIf(capture.buttons["onboarding_try_demo"], swipes: 0)
        usleep(500_000)
        tapIf(byId(capture, "tab_add"), swipes: 0)
        if capture.navigationBars["拍单据或记就诊"].waitForExistence(timeout: 2) || capture.buttons["capture_scan_entry"].waitForExistence(timeout: 3) {
            shot(capture, "11_quick_capture_sheet")
            tapIf(byId(capture, "open_wechat_guide_from_capture"), swipes: 2)
            if capture.navigationBars["从微信导入"].waitForExistence(timeout: 2)
                || capture.staticTexts.matching(NSPredicate(format: "label CONTAINS '微信'")).firstMatch.exists {
                shot(capture, "12_wechat_guide")
            }
        }
    }

    func testTour03ReviewFlow() {
        let app = makeApp(["-UITestSeedPrefillAttach"])
        app.launch()
        XCTAssertTrue(app.buttons["saved_confirm_review"].waitForExistence(timeout: 6))
        app.buttons["saved_confirm_review"].tap()
        XCTAssertTrue(app.navigationBars["核对单据"].waitForExistence(timeout: 5))
        usleep(600_000)
        shot(app, "20_review_first_screen")

        tapIf(byId(app, "inline_archive_target"), swipes: 0)
        if app.navigationBars["保存到（选择去向）"].waitForExistence(timeout: 2) {
            shot(app, "22_review_archive_target_sheet")
            tapIf(app.buttons["关闭"], swipes: 0)
        }

        let manualAdd = app.buttons["manual_add_candidate"]
        for _ in 0..<8 where !(manualAdd.exists && manualAdd.isHittable) {
            app.swipeUp()
        }
        if manualAdd.exists && manualAdd.isHittable {
            manualAdd.tap()
            usleep(400_000)
            shot(app, "23_review_manual_add_action")
            // 用「取消添加」收起手动补录行，避免残留
            if app.navigationBars["手动补一条"].exists {
                tapIf(app.buttons["关闭"].firstMatch, swipes: 0)
                usleep(400_000)
            }
        }

        tapIf(byId(app, "review_zoom_original_button"), swipes: 0)
        if app.navigationBars["原件与识别对照"].waitForExistence(timeout: 2) {
            shot(app, "24_review_original_compare")
            tapIf(app.buttons["关闭"], swipes: 0)
        }
    }

    func testTour04InboxAndBatchOrganize() {
        let inbox = makeApp(["-UITestSeedInboxManage"])
        inbox.launch()
        let banner = inbox.buttons.matching(NSPredicate(format: "label CONTAINS '份文件待整理'")).firstMatch
        tapIf(banner, swipes: 2)
        if inbox.navigationBars["待整理文件"].waitForExistence(timeout: 3) {
            shot(inbox, "30_inbox_list")
            tapIf(byId(inbox, "inbox_batch_select_enter"))
            shot(inbox, "31_inbox_batch_select")
            tapIf(byId(inbox, "inbox_select_all_toggle"), swipes: 2)
            shot(inbox, "32_inbox_batch_all_selected")
            tapIf(byId(inbox, "inbox_select_similar"), swipes: 3)
            shot(inbox, "33_inbox_batch_select_similar")
        }
        inbox.terminate()

        let batch = makeApp(["-UITestSeedMixedBatch20"])
        batch.launch()
        if batch.navigationBars["核对单据"].waitForExistence(timeout: 6) {
            shot(batch, "34_batch20_review")
            tapIf(byId(batch, "open_archive_plan_button"), swipes: 3)
            if batch.navigationBars["分组归档总览"].waitForExistence(timeout: 4) {
                shot(batch, "35_cluster_plan_20_top")
                batch.swipeUp()
                usleep(300_000)
                shot(batch, "36_cluster_plan_20_scrolled")
            }
        }
    }

    func testTour05EncounterDetailsAndKindSheet() {
        let demo = makeApp(["-DemoMode"])
        demo.launch()
        let card = demo.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch
        tapIf(card, swipes: 2)
        if demo.staticTexts.matching(NSPredicate(format: "label CONTAINS '本次就诊的文件'")).firstMatch.waitForExistence(timeout: 4) {
            shot(demo, "41_encounter_detail_outpatient")
            let badge = demo.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'doc_kind_badge_'")).firstMatch
            tapIf(badge, swipes: 4)
            if demo.navigationBars["单据类型"].waitForExistence(timeout: 3) {
                shot(demo, "42_doc_kind_bottom_sheet")
                tapIf(byId(demo, "doc_kind_more_menu"), swipes: 4)
                if byId(demo, "doc_kind_more_menu").label.contains("收起") {
                    shot(demo, "43_doc_kind_more_expanded")
                }
                tapIf(demo.buttons["关闭"], swipes: 0)
            }
        }
        demo.terminate()

        let exam = makeApp(["-UITestSeedCollectionsBase"])
        exam.launch()
        let checkupCard = exam.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS '慈铭体检中心' AND label CONTAINS '体检'")).firstMatch
        tapIf(checkupCard, swipes: 4)
        if exam.navigationBars["体检"].waitForExistence(timeout: 3) {
            shot(exam, "44_encounter_detail_checkup")
            tapIf(exam.buttons["encounter_add_result_button"], swipes: 2)
            if exam.navigationBars["记录检查结果"].waitForExistence(timeout: 3) {
                shot(exam, "45_quick_summary_exam_sheet")
                tapIf(exam.buttons["取消"], swipes: 0)
            }
        }

        let oralCard = exam.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS '市第一医院' AND label CONTAINS '智齿发炎'")).firstMatch
        tapIf(exam.buttons["BackButton"], swipes: 0)
        tapIf(oralCard, swipes: 3)
        if exam.buttons["encounter_add_files_button"].waitForExistence(timeout: 3) {
            shot(exam, "46_encounter_detail_outpatient_seed")
            tapIf(exam.buttons["encounter_edit_info_button"], swipes: 2)
            if exam.navigationBars["编辑看病记录"].waitForExistence(timeout: 2) {
                shot(exam, "47_edit_encounter_sheet")
            }
        }
    }

    func testTour06CollectionsAndShareFlow() {
        let app = makeApp(["-UITestSeedCollectionsBase"])
        app.launch()
        let modePicker = byId(app, "home_browse_mode_picker")
        for _ in 0..<6 where !(modePicker.exists && modePicker.isHittable) { app.swipeUp() }
        shot(app, "50_home_browse_mode_picker")

        let seg = app.buttons["按事项"]
        if seg.waitForExistence(timeout: 2) { seg.tap() } else { app.descendants(matching: .any).matching(NSPredicate(format: "label == '按事项'")).firstMatch.tap() }
        usleep(300_000)
        shot(app, "51_home_by_collection_empty")

        tapIf(byId(app, "home_new_collection_button"), swipes: 0)
        let nameField = app.textFields["collection_name_field"]
        if nameField.waitForExistence(timeout: 3) {
            nameField.tap()
            nameField.typeText("拔智齿")
            dismissKb(app)
            tapIf(byId(app, "save_collection_button"), swipes: 0)
        }
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'collection_card_'")).firstMatch
        tapIf(card, swipes: 3)
        if app.navigationBars["拔智齿"].waitForExistence(timeout: 3) {
            shot(app, "52_collection_detail_empty")

            tapIf(byId(app, "collection_edit_encounters_button"), swipes: 0)
            if app.navigationBars["关联已有就诊"].waitForExistence(timeout: 3) {
                shot(app, "53_collection_link_encounters")
                for date in ["2026-12-10", "2026-12-17"] {
                    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_link_row_' AND label CONTAINS %@", date)).firstMatch
                    for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp() }
                    if row.exists && row.isHittable { row.tap() }
                }
                tapIf(byId(app, "collection_link_save_button"), swipes: 0)
            }
            usleep(400_000)
            shot(app, "54_collection_detail_linked")

            tapIf(byId(app, "collection_share_files_entry"), swipes: 4)
            if app.navigationBars["选择文件分享"].waitForExistence(timeout: 3) {
                shot(app, "55_collection_share_select_zero")
                let r1 = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_share_row_'")).element(boundBy: 0)
                let r2 = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection_share_row_'")).element(boundBy: 1)
                tapIf(r1, swipes: 1)
                tapIf(r2, swipes: 1)
                shot(app, "56_collection_share_selected_two")
                tapIf(byId(app, "collection_share_confirm"), swipes: 0)
                if app.buttons["confirm_multi_share"].waitForExistence(timeout: 3) {
                    shot(app, "57_share_confirm_precheck")
                    tapIf(byId(app, "cancel_multi_share"), swipes: 0)
                }
            }
        }
    }

    func testTour07SearchFiltersAndResults() {
        let app = makeApp(["-DemoMode"])
        app.launch()
        let searchBtn = byId(app, "home_search_capsule")
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 6))
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["查找文件"].waitForExistence(timeout: 4))
        shot(app, "60_search_initial")

        tapIf(byId(app, "search_filter_time"), swipes: 0)
        if app.navigationBars["按时间查找"].waitForExistence(timeout: 2) {
            shot(app, "61_search_time_sheet")
            tapIf(app.buttons["关闭"], swipes: 0)
        }
        tapIf(byId(app, "search_filter_hospital"), swipes: 0)
        if app.navigationBars["按医院查找"].waitForExistence(timeout: 2) {
            shot(app, "62_search_hospital_sheet")
            tapIf(app.buttons["关闭"], swipes: 0)
        }
        tapIf(byId(app, "search_filter_kind"), swipes: 0)
        if app.navigationBars["按类型查找"].waitForExistence(timeout: 2) {
            shot(app, "63_search_kind_sheet")
            tapIf(app.buttons["关闭"], swipes: 0)
        }

        let field = app.textFields.matching(NSPredicate(format: "label CONTAINS '找报告' OR placeholderValue CONTAINS '找报告'")).firstMatch
        let anyField = field.exists ? field : app.textFields.firstMatch
        if anyField.waitForExistence(timeout: 2) {
            anyField.tap()
            anyField.typeText("血糖")
            dismissKb(app)
            usleep(800_000)
            shot(app, "64_search_results_query")
            tapIf(byId(app, "search_share_select_toggle"), swipes: 2)
            shot(app, "65_search_share_select_mode")
        }
    }

    func testTour08IndicatorsMoreDarkAndAccessibility() {
        let app = makeApp(["-DemoMode"])
        app.launch()
        tapIf(app.buttons["指标"], swipes: 0)
        usleep(300_000)
        shot(app, "70_indicators_view")
        tapIf(app.buttons["手动记一项"], swipes: 0)
        if app.navigationBars["录入指标"].waitForExistence(timeout: 2) {
            shot(app, "71_manual_observation_sheet")
            tapIf(app.buttons["取消"], swipes: 0)
        }

        app.buttons["tab_more"].tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 4))
        shot(app, "72_more_root")
        tapIf(app.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch, swipes: 3)
        if app.navigationBars["费用与报销"].waitForExistence(timeout: 3) {
            shot(app, "73_expenses_page")
            tapIf(app.buttons["BackButton"], swipes: 0)
        }
        tapIf(app.buttons["设置"].firstMatch, swipes: 4)
        if app.navigationBars["设置"].waitForExistence(timeout: 3) {
            shot(app, "74_settings_page")
        }
        app.terminate()

        let dark = makeApp(["-DemoMode", "-UITestDarkMode"])
        dark.launch()
        shot(dark, "75_dark_home")
        let card = dark.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch
        tapIf(card, swipes: 2)
        shot(dark, "76_dark_encounter_detail")
        dark.terminate()

        let a11y = makeApp(["-DemoMode", "-UITestAccessibilityM"])
        a11y.launch()
        shot(a11y, "78_a11y_home")
        tapIf(a11y.buttons.matching(NSPredicate(format: "label CONTAINS '1 份单据'")).firstMatch, swipes: 3)
        shot(a11y, "79_a11y_detail")
    }


    func testTour09NonBubbleAuditExtras() {
        // 验证隐式 Picker 改造后的实际界面：修改单据信息（推页类型选择）、空候选单据类型底部弹层、体检对比选择、录入费用选择器
        let metaApp = makeApp(["-UITestSeedInboxManage"])
        metaApp.launch()
        let recent = metaApp.buttons.matching(NSPredicate(format: "label CONTAINS '医院单据'")).firstMatch
        if recent.waitForExistence(timeout: 6) {
            tapIf(recent, swipes: 2)
            tapIf(byId(metaApp, "edit_from_viewer"), swipes: 2)
            let editMeta = metaApp.buttons["修改名称 / 日期 / 医院 / 类型"].firstMatch
            if editMeta.waitForExistence(timeout: 3) {
                editMeta.tap()
                if metaApp.navigationBars["修改单据信息"].waitForExistence(timeout: 4) {
                    shot(metaApp, "80_meta_edit_navigation_pickers")
                    let kp = metaApp.buttons.matching(NSPredicate(format: "label BEGINSWITH '单据类型'")).firstMatch
                    tapIf(kp, swipes: 0)
                    if metaApp.navigationBars["单据类型"].waitForExistence(timeout: 3) {
                        shot(metaApp, "81_meta_kind_push_list_not_bubble")
                    }
                }
            }
        }
        metaApp.terminate()

        let emptyApp = makeApp(["-UITestSeedVisitAttachBase"])
        emptyApp.launch()
        let failed = emptyApp.buttons.matching(NSPredicate(format: "label CONTAINS '识别失败原件B'")).firstMatch
        if failed.waitForExistence(timeout: 6) {
            tapIf(failed, swipes: 2)
            tapIf(byId(emptyApp, "review_from_viewer"), swipes: 3)
            if emptyApp.navigationBars["核对单据"].waitForExistence(timeout: 4) {
                tapIf(byId(emptyApp, "manualEntry"), swipes: 2)
                let manualEntryBtn = emptyApp.buttons["查看原件后手动补录"].firstMatch
                tapIf(manualEntryBtn, swipes: 3)
                let kindBtn = byId(emptyApp, "empty_doc_kind_picker")
                for _ in 0..<5 where !(kindBtn.exists && kindBtn.isHittable) { emptyApp.swipeUp() }
                shot(emptyApp, "82_empty_candidate_kind_button")
                tapIf(kindBtn, swipes: 0)
                if emptyApp.navigationBars["单据类型"].waitForExistence(timeout: 3) {
                    shot(emptyApp, "83_empty_kind_bottom_sheet_not_bubble")
                    tapIf(emptyApp.buttons["关闭"].firstMatch, swipes: 0)
                }
            }
        }
        emptyApp.terminate()

        let expApp = makeApp(["-DemoMode"])
        expApp.launch()
        tapIf(expApp.buttons["tab_more"].firstMatch, swipes: 0)
        if expApp.navigationBars["我的"].waitForExistence(timeout: 4) {
            tapIf(expApp.buttons.matching(NSPredicate(format: "label CONTAINS '费用与报销'")).firstMatch, swipes: 4)
            if expApp.navigationBars["费用与报销"].waitForExistence(timeout: 3) {
                let newBtn = expApp.buttons["录入费用"].firstMatch
                tapIf(newBtn, swipes: 0)
                if expApp.navigationBars["录入费用"].waitForExistence(timeout: 3) {
                    shot(expApp, "84_expense_form_navigation_pickers")
                    tapIf(expApp.buttons["取消"].firstMatch, swipes: 0)
                }
            }
        }
        expApp.terminate()
    }
}

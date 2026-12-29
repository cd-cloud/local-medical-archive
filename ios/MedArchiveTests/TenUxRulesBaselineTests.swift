import Foundation
import Testing

struct TenUxRulesBaselineTests {
    private func source(_ relativePathUnderMedArchive: String) throws -> String {
        let viewsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("MedArchive")
        let url = viewsDir.appendingPathComponent(relativePathUnderMedArchive)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func reviewSheetAndHighFrequencyFlowsDoNotStackBusinessModalSheets() throws {
        let review = try source("Views/DocumentReviewSheet.swift")
        #expect(!review.contains(".sheet("), "核对页自身已是弹窗时不得再用 .sheet 叠业务子弹窗，应走根 Group 内嵌子页")
        #expect(!review.contains("OrganizeSheet") && !review.contains("search_all_encounters_for_archive"))
        #expect(!review.contains("back_to_review_from_plan_button"))

        let cases: [(file: String, forbidden: [String])] = [
            ("Views/Documents/DocumentBrowserViews.swift", [".sheet(item: $inlinePreviewRequest"]),
            ("Views/DocumentViewerSheet.swift", [".sheet(isPresented: $showMetaEdit", ".sheet(isPresented: $showViewerActionsSheet"]),
            ("Views/QuickCaptureSheet.swift", [".sheet(isPresented: $showWeChatGuide"]),
            ("Views/QuickAttachViews.swift", [".sheet(isPresented: $showWeChatGuide"]),
            ("Views/Indicators/ObservationEntrySheet.swift", [".sheet(isPresented: $showPicker"]),
            ("Views/AttachToEncounterFlow.swift", [".sheet(item: $newFormSession", "asyncAfter"]),
            ("Views/Encounters/EncounterEditSheet.swift", [".sheet(isPresented: $showCreate", ".sheet(isPresented: $showMergePicker"]),
            ("Views/ReviewArchivePlanSheet.swift", [".sheet(item: $peekRequest"]),
            ("Views/DocumentKindPickerBadge.swift", [".sheet(isPresented: $showBatchKindSheet"]),
            ("Views/Indicators/ObservationEditSheet.swift", ["DocumentReviewSheet(", ".sheet(item: $previewDoc"]),
            ("Views/CollectionsViews.swift", [".sheet(item: $multiShareRequest", "ShareDocumentsConfirmSheet("]),
            ("Views/Encounters/EncounterDetailView.swift", ["back_to_review_from_plan_button"]),
            ("Views/ExpensesView.swift", [".confirmationDialog"]),
            ("Views/Settings/MemberEditSheet.swift", [".confirmationDialog"]),
        ]
        for item in cases {
            let text = try source(item.file)
            for token in item.forbidden {
                #expect(!text.contains(token), "\(item.file) 不应再包含嵌套弹窗或死代码标记：\(token)")
            }
        }
    }

    @Test func deadOrganizeFlowAndStackedSheetStateFlagsAreRemoved() throws {
        #expect(try !source("Views/InboxView.swift").contains("OrganizeSheet"))
        let vm = try source("Views/Review/DocumentReviewViewModel.swift")
        #expect(!vm.contains("showCustomOrganize") && !vm.contains("openCustomOrganize"))
        let coordinator = try source("Views/CaptureAndReviewCoordinator.swift")
        #expect(!coordinator.contains("case .visit:"))
        #expect(coordinator.contains("isRestoringBackup"), "备份恢复应保留防重入锁")
        #expect(coordinator.contains("backup_restore_progress_banner"))
    }

    @Test func normalStatusesAvoidProminentBadgesAndRowsAvoidRepeatedInstructions() throws {
        #expect(try !source("Views/Settings/SettingsView.swift").contains("BadgeView(text: \"当前\""))
        #expect(try !source("Views/GlobalSearchView.swift").contains("BadgeView(text: x.status.label"))
        #expect(try !source("Views/ReviewCandidateRow.swift").contains("BadgeView("))
        let encounterDetail = try source("Views/Encounters/EncounterDetailView.swift")
        #expect(!encounterDetail.contains("点击查看原图"))
        #expect(!encounterDetail.contains("点击可编辑"))
        let more = try source("Views/MoreViews.swift")
        #expect(!more.contains("\"去备份\""))
        #expect(try source("Views/Documents/DocumentBrowserViews.swift").contains("filenameNote"))
        let expense = try source("Views/ExpensesView.swift")
        #expect(!expense.contains("点击可编辑"))
        #expect(expense.contains("ExpenseAmountValidator"), "费用金额关系校验不得回退")
    }

    @Test func listViewsContainNoDecorativeLeftColorBarsOrCustomBorderBars() throws {
        let viewsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("MedArchive")
        let enumerator = FileManager.default.enumerator(at: viewsDir, includingPropertiesForKeys: nil)!
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            let raw = try String(contentsOf: url, encoding: .utf8)
            let source = raw
                .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
            #expect(!source.contains("UnevenRoundedRectangle"), "\(url.lastPathComponent) 出现单边圆角色条风险组件")
            #expect(!source.contains(".border("), "\(url.lastPathComponent) 出现单边/整边 .border 修饰")
            #expect(!source.contains(".overlay(alignment: .leading"), "\(url.lastPathComponent) 出现左侧 leading overlay，禁止用于装饰色条")
            for line in source.split(separator: "\n") where line.contains("Rectangle()") {
                #expect(line.contains(".contentShape(Rectangle())"), "非 contentShape 用途的 Rectangle() 需评审是否装饰竖条：\(line)")
            }
        }
        #expect(scanned >= 35)
    }

    @Test func keyIdentifiersAndAtomicMergeContractsSurviveUxCleanup() throws {
        let review = try source("Views/DocumentReviewSheet.swift")
        for token in ["confirm_review_button", "review_doc_title_field", "inline_archive_target", "close_review", "review_keyboard_show_original"] {
            #expect(review.contains(token), "核对页关键标识丢失：\(token)")
        }
        let plan = try source("Views/ReviewArchivePlanSheet.swift")
        for token in ["confirm_cluster_plan_button", "close_archive_plan_button", "archive_plan_confirm_note", "cluster_doc_menu_"] {
            #expect(plan.contains(token), "分组预览关键标识丢失：\(token)")
        }
        let expense = try source("Views/ExpensesView.swift")
        for token in ["save_new_expense_button", "expense_encounter_picker", "expense_delete_confirm_button", "expense_delete_cancel_button"] {
            #expect(expense.contains(token))
        }
    }
}

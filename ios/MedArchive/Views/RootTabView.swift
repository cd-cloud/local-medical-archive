import SwiftData
import SwiftUI

/// 极简三格根容器：底部只有「病历 | + 录入 | 我的」。
/// 录入/核对/归档/引导弹窗由 `CaptureAndReviewModifier` 统一承载。
struct RootTabView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]

    private var currentMember: FamilyMember? {
        members.first(where: { $0.id == state.selectedMemberID }) ?? members.first
    }

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            if state.isInMemoryFallback {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("临时模式：数据库未能打开，本次录入不会被保存。请重启 App 或清理手机空间。")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.72, green: 0.13, blue: 0.13))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("memory_fallback_banner")
            }
            Group {
                switch state.selectedTab {
                case .records:
                    NavigationStack(path: $state.recordsPath) {
                        HomeView(member: currentMember, onAddMember: { state.showAddMember = true })
                            .navigationDestination(for: RecordsDestination.self) { dest in
                                switch dest {
                                case .inbox: InboxView(member: currentMember).navigationBarHidden(false)
                                case .search: GlobalSearchView(member: currentMember).navigationBarHidden(false)
                                case .documents: MemberDocumentsView(member: currentMember).navigationBarHidden(false)
                                case .encounter(let id): EncounterRouteView(encounterID: id)
                                case .collection(let id): CollectionRouteView(collectionID: id).navigationBarHidden(false)
                                }
                            }
                    }
                case .more:
                    NavigationStack(path: $state.morePath) {
                        MoreView(member: currentMember)
                            .navigationDestination(for: MoreDestination.self) { dest in
                                switch dest {
                                case .conditions: ConditionsView(member: currentMember)
                                case .expenses: ExpensesView(member: currentMember)
                                case .checkupComparison: CheckupComparisonView(member: currentMember)
                                case .aiOrganize:
                                    if LaunchCapabilities.externalAIEnabled { AIBatchOrganizeView(member: currentMember) }
                                case .aiSettings:
                                    if LaunchCapabilities.externalAIEnabled { AISettingsPage() }
                                case .settings: SettingsView()
                                case .familyMembers: FamilyMembersSettingsView()
                                case .privacyAlerts: PrivacyAndAlertsSettingsView()
                                case .backupSettings:
                                    if AppConfig.isLocalBackupEnabled {
                                        BackupSettingsView()
                                    }
                                case .externalAIHandoffGuide:
                                    if LaunchCapabilities.externalAIEnabled { ExternalAIHandoffGuideView() }
                                }
                            }
                    }
                    .onChange(of: state.morePath) { _, newPath in
                        guard !LaunchCapabilities.externalAIEnabled else { return }
                        let blocked: [MoreDestination] = [.aiOrganize, .aiSettings, .externalAIHandoffGuide]
                        let filtered = newPath.filter { !blocked.contains($0) }
                        if filtered != newPath { state.morePath = filtered }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 底栏与撤销横幅作为兄弟视图停靠底部，不用跨 NavigationStack 的外层 safeAreaInset 叠加：
            // 后者在真机上不会把自定义底栏高度传进内层 ScrollView，导致最后一张卡片被底栏挡住滑不上来。
            if state.undoAttachmentPrompt != nil || showBottomBar {
                VStack(spacing: 0) {
                    if let prompt = state.undoAttachmentPrompt {
                        undoBanner(prompt)
                    }
                    if showBottomBar {
                        MinimalBottomBar(
                            selectedTab: $state.selectedTab,
                            onTapRecordsAgain: { state.recordsPath = [] },
                            onTapMoreAgain: { state.morePath = [] },
                            onTapPlus: {
                                // 系统相册/扫描/文件选择器打开期间不重入录入面板，防止 SwiftUI 丢弃选择结果
                                guard state.guardWritableArchive(), !state.isCapturePickerActive else { return }
                                if state.selectedTab == .records, case .encounter(let encounterID)? = state.recordsPath.last {
                                    state.encounterAddFilesMenuRequest = encounterID
                                } else if currentMember == nil {
                                    state.showAddMember = true
                                } else {
                                    state.showCaptureSheet = true
                                }
                            }
                        )
                    }
                }
                .background(AppTheme.surface.ignoresSafeArea(edges: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(state)
        .toast(
            $state.toastMessage,
            serial: state.toastSerial,
            undoAction: state.toastUndoAction,
            onClearUndo: { state.toastUndoAction = nil }
        )
        .captureAndReviewCoordinator(currentMember: currentMember)
        .onAppear { state.selectMember(from: members) }
        .onChange(of: members.map(\.id)) { _, _ in
            state.selectMember(from: members)
        }
        .onChange(of: state.selectedMemberID) { _, newID in
            if let prompt = state.undoAttachmentPrompt, prompt.receipt.memberID != newID {
                state.undoAttachmentPrompt = nil
            }
        }
    }

    private func undoBanner(_ prompt: UndoAttachmentPrompt) -> some View {
        let icon = Image(systemName: "checkmark.circle.fill")
            .font(.title3)
            .dynamicTypeSize(.large)
            .foregroundStyle(AppTheme.primary)
        let textBlock = VStack(alignment: .leading, spacing: 2) {
            let lines = prompt.message.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            Text(lines.first ?? prompt.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
            if lines.count > 1 {
                Text(lines.dropFirst().joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
        }
        let undoButton = Button {
            guard state.undoAttachmentPrompt?.id == prompt.id else { return }
            let isCurrent = AttachmentActions.isUndoPromptCurrent(prompt, state: state)
            state.undoAttachmentPrompt = nil
            guard isCurrent else {
                state.toastMessage = "文件归属已再次变更，未执行撤销；如需调整请进入对应就诊详情页操作"
                return
            }
            AttachmentActions.undo(prompt, context: modelContext, state: state)
        } label: {
            Text("撤销文件归属")
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .foregroundStyle(AppTheme.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("undo_attachment")

        let closeButton = Button {
            state.undoAttachmentPrompt = nil
        } label: {
            Image(systemName: "xmark")
                .font(.body)
                .dynamicTypeSize(.large)
                .foregroundStyle(AppTheme.secondary)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭提示")
        .accessibilityIdentifier("undo_banner_dismiss")

        return Group {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        icon
                        textBlock
                            .frame(maxWidth: .infinity, alignment: .leading)
                        closeButton
                    }
                    HStack {
                        Spacer()
                        undoButton
                    }
                }
            } else {
                HStack(spacing: 12) {
                    icon
                    textBlock
                    Spacer(minLength: 8)
                    undoButton
                    closeButton
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.primary.opacity(0.3)))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, showBottomBar ? 4 : 8)
    }

    private var showBottomBar: Bool {
        (state.selectedTab == .records && state.recordsPath.isEmpty)
            || (state.selectedTab == .more && state.morePath.isEmpty)
    }
}

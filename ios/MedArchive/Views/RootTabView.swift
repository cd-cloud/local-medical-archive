import SwiftData
import SwiftUI

/// 极简三格根容器：底部只有「病历 | + 录入 | 我的」。
/// 录入/核对/归档/引导弹窗由 `CaptureAndReviewModifier` 统一承载；角标仅订阅未归档单据。
struct RootTabView: View {
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Query(filter: #Predicate<MedicalDocument> { $0.encounter == nil })
    private var inboxDocs: [MedicalDocument]

    private var currentMember: FamilyMember? {
        members.first(where: { $0.id == state.selectedMemberID }) ?? members.first
    }

    private var inboxBadgeCount: Int {
        guard let mid = currentMember?.id else { return 0 }
        return inboxDocs.reduce(0) { $1.member?.id == mid ? $0 + 1 : $0 }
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
                .background(Color.red.opacity(0.92))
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
                                case .encounter(let id): EncounterRouteView(encounterID: id)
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
                                case .medications: MedicationsView(member: currentMember)
                                case .checkupComparison: CheckupComparisonView(member: currentMember)
                                case .aiOrganize: AIBatchOrganizeView(member: currentMember)
                                case .aiSettings: AISettingsPage()
                                case .settings: SettingsView()
                                case .familyMembers: FamilyMembersSettingsView()
                                case .privacyAlerts: PrivacyAndAlertsSettingsView()
                                case .backupSettings:
                                    if AppConfig.isLocalBackupEnabled || AppConfig.isDesktopBackupInteropEnabled {
                                        BackupSettingsView()
                                    }
                                case .externalAIHandoffGuide: ExternalAIHandoffGuideView()
                                }
                            }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showBottomBar {
                MinimalBottomBar(
                    selectedTab: $state.selectedTab,
                    badgeCount: inboxBadgeCount,
                    onTapRecordsAgain: { state.recordsPath = [] },
                    onTapMoreAgain: { state.morePath = [] },
                    onTapPlus: {
                        // 系统相册/扫描/文件选择器打开期间不重入录入面板，防止 SwiftUI 丢弃选择结果
                        guard state.guardWritableArchive(), !state.isCapturePickerActive else { return }
                        if currentMember == nil {
                            state.showAddMember = true
                        } else {
                            state.showCaptureSheet = true
                        }
                    }
                )
            }
        }
        .environment(state)
        .toast($state.toastMessage)
        .captureAndReviewCoordinator(currentMember: currentMember)
        .onAppear { state.selectMember(from: members) }
        .onChange(of: members.map(\.id)) { _, _ in
            state.selectMember(from: members)
        }
    }

    private var showBottomBar: Bool {
        (state.selectedTab == .records && state.recordsPath.isEmpty)
            || (state.selectedTab == .more && state.morePath.isEmpty)
    }
}

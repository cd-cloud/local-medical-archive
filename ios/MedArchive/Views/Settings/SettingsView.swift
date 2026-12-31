import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 分层精简后的「设置」主页：只展示 5 个清晰分类入口，按需点进二级子页配置。
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    #if DEBUG
    @State private var dumpSummaryDone = false
    #endif
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var showClearDemoConfirm = false

    private var hasDemo: Bool { members.contains { $0.isDemo || $0.notes == "虚构演示数据" } }

    var body: some View {
        List {
            Section {
                NavigationLink(value: MoreDestination.familyMembers) {
                    HStack {
                        Label("家庭成员管理", systemImage: "person.2")
                        Spacer()
                        Text("\(members.count) 人")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }

                if AppConfig.isLocalBackupEnabled {
                    NavigationLink(value: MoreDestination.backupSettings) {
                        Label("备份与恢复", systemImage: "externaldrive.badge.icloud")
                    }
                }

                NavigationLink(value: MoreDestination.privacyAlerts) {
                    Label("隐私锁", systemImage: "lock.shield")
                }

                if LaunchCapabilities.externalAIEnabled {
                    NavigationLink(value: MoreDestination.aiSettings) {
                        HStack {
                            Label("AI 辅助识别", systemImage: "sparkles")
                            Spacer()
                            Text(AISettingsStore.shared.isAPIReady ? "已开启" : "未开启（可选）")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                    }
                }
            }

            Section("示例档案") {
                Button(hasDemo ? "清除示例档案" : "载入示例档案（体验用）", role: hasDemo ? .destructive : .none) {
                    if hasDemo {
                        showClearDemoConfirm = true
                        return
                    }
                    guard state.guardWritableArchive() else { return }
                    var demoMember: FamilyMember?
                    guard Persistence.update(context, { demoMember = try ArchiveRepository(context: context).loadDemoIfNeeded() }) else { return }
                    if let demoMember {
                        state.selectedMemberID = demoMember.id
                        state.morePath = []
                        state.selectedTab = .records
                        state.recordsSubTab = .encounters
                        state.recordsPath = []
                    }
                    state.toastMessage = "已切换到示例档案，体验完可在「设置」中一键清除"
                }
                .accessibilityIdentifier(hasDemo ? "clear_demo_archive" : "load_demo_archive")
            }

            Section("关于") {
                Link(destination: AppConfig.sourceCodeURL) {
                    Label("开源代码与项目主页（GitHub）", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .accessibilityIdentifier("open_github_repo")
                LabeledContent("版本", value: AppConfig.appVersionDisplay)
            }

            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestEnableDebugBridges") {
                Section("自动化测试工具（仅调试版）") {
                    Button(dumpSummaryDone ? "导出测试库摘要（已完成）" : "导出测试库摘要") {
                        let args = ProcessInfo.processInfo.arguments
                        var tag = "A"
                        if let idx = args.firstIndex(of: "-UITestDumpSummaryTag"), args.indices.contains(idx + 1) {
                            tag = args[idx + 1]
                        }
                        do {
                            _ = try UITestSummaryDumper.writeSummary(context: context, tag: tag)
                            dumpSummaryDone = true
                        } catch {
                            state.toastMessage = "摘要导出失败：\(error.localizedDescription)"
                        }
                    }
                    .accessibilityIdentifier("uitest_dump_summary_button")
                    if dumpSummaryDone {
                        Text("摘要已导出到共享目录")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("uitest_dump_summary_done")
                    }
                }
            }
            #endif
        }
        .appListBackground()
        .navigationTitle("设置")
        .confirmationDialog("确定清除示例档案吗？你自己的家庭成员与记录不受影响。",
                            isPresented: $showClearDemoConfirm, titleVisibility: .visible) {
            Button("清除示例档案", role: .destructive) {
                guard Persistence.update(context, { try ArchiveRepository(context: context).clearDemoData() }) else { return }
                state.toastMessage = "示例档案已清除"
            }
            Button("取消", role: .cancel) {}
        }
    }
}

struct FamilyMembersSettingsView: View {
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var editingMember: FamilyMember?

    var body: some View {
        Form {
            Section {
                ForEach(members, id: \.id) { m in
                    Button { editingMember = m } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(m.displayName).foregroundStyle(AppTheme.ink)
                                    if m.id == state.selectedMemberID {
                                        Text("当前")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                }
                                if let notes = m.notes, !notes.isEmpty {
                                    Text(notes).font(.caption).foregroundStyle(AppTheme.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    state.showAddMember = true
                } label: {
                    Label("添加家庭成员", systemImage: "person.badge.plus")
                        .foregroundStyle(AppTheme.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .appListBackground()
        .navigationTitle("家庭成员")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingMember) { m in
            MemberEditSheet(member: m) { editingMember = nil }
        }
    }
}

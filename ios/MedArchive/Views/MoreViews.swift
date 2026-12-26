import SwiftData
import SwiftUI

/// 「我的」Tab：收敛全部低频与管理工具（费用、疾病标签、家人与隐私设置）
struct MoreView: View {
    let member: FamilyMember?
    @Environment(AppState.self) private var state
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("lma_last_backup_export_at") private var lastExportTimestamp: Double = 0
    @State private var storageDocCount = 0
    @State private var storageBytes: Int64 = 0
    @State private var storageRefreshToken = 0
    @Query private var encounters: [Encounter]
    @Query(filter: #Predicate<ExpenseRecord> { $0.isConfirmed })
    private var confirmedExpenses: [ExpenseRecord]
    @State private var showGuide = false
    @State private var showReplayIntro = false
    @State private var pendingReplayIntro = false

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
    }

    private var yearExpenseCents: Decimal {
        let year = Calendar.current.component(.year, from: Date())
        let scoped = ArchiveSummary.memberExpenses(
            confirmedExpenses, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id))
        )
        return ArchiveSummary.yearExpenseTotal(scoped, year: year)
    }

    var body: some View {
        List {
            if let member {
                Section {
                    NavigationLink(value: MoreDestination.familyMembers) {
                        HStack(spacing: 12) {
                            Text(String(member.displayName.prefix(1)))
                                .font(.headline)
                                .foregroundStyle(AppTheme.primary)
                                .lineLimit(1)
                                .padding(4)
                                .frame(minWidth: 44, minHeight: 44)
                                .background(AppTheme.primarySoft, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(member.displayName) 的档案")
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                                Text("查看或编辑成员资料、添加家人")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("more_member_card")
                }
            }


            Section {
                Button {
                    guard AppConfig.isLocalBackupEnabled else { return }
                    state.morePath.append(MoreDestination.backupSettings)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Label {
                                Text(verbatim: "已存 \(storageDocCount) 份文件")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                            } icon: {
                                Image(systemName: "internaldrive")
                            }
                            Spacer(minLength: 8)
                            Text(String(format: "占用 %.1f MB", Double(storageBytes) / 1_048_576.0))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            Text(lastExportTimestamp > 0
                                ? "上次备份：\(Date(timeIntervalSince1970: lastExportTimestamp).medicalDateString)"
                                : "还没备份过")
                                .font(.caption)
                                .foregroundStyle(lastExportTimestamp > 0 ? AppTheme.secondary : AppTheme.warning)
                                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 3 : 2)
                            Spacer(minLength: 8)
                            if AppConfig.isLocalBackupEnabled {
                                Text("去备份")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("storage_backup_card")
            } header: {
                Text("存储与备份")
            } footer: {
                Text("卸载 App 会删除本机未备份的数据，建议定期导出加密备份保存到「文件」。")
            }

            Section("健康工具") {
                NavigationLink(value: MoreDestination.checkupComparison) {
                    Label("体检对比", systemImage: "arrow.left.arrow.right")
                }
                NavigationLink(value: MoreDestination.expenses) {
                    HStack {
                        Label("费用与报销", systemImage: "yensign.circle")
                        Spacer()
                        if yearExpenseCents > 0 {
                            Text(MoneyParser.formatYuan(yearExpenseCents))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.secondary)
                        }
                    }
                }
            }

            Section {
                Button {
                    showGuide = true
                } label: {
                    Label("新手指引与隐私说明", systemImage: "questionmark.circle")
                }
                .foregroundStyle(AppTheme.ink)
                .accessibilityIdentifier("open_user_guide")

                NavigationLink(value: MoreDestination.settings) {
                    Label("设置", systemImage: "gearshape")
                }
            } footer: {
                Text("数据仅保存在本机 · 本系统不提供诊断、治疗或用药建议")
            }
        }
        .appListBackground()
        .navigationTitle("我的")
        .onAppear { storageRefreshToken &+= 1 }
        .task(id: storageRefreshToken) {
            let descriptor = FetchDescriptor<MedicalDocument>()
            storageDocCount = (try? context.fetchCount(descriptor)) ?? 0
            let originalsDir = DocumentStore().directoryURL
            let bytes: Int64 = await Task.detached(priority: .utility) {
                guard let urls = try? FileManager.default.contentsOfDirectory(
                    at: originalsDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]
                ) else { return 0 }
                var total: Int64 = 0
                for url in urls {
                    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                          values.isRegularFile == true, let size = values.fileSize else { continue }
                    total += Int64(size)
                }
                return total
            }.value
            storageBytes = bytes
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member, resetsNavigationStack: true) }
        }
        .sheet(isPresented: $showGuide, onDismiss: {
            // 等指南页完全关闭后再弹出重播引导,避免同帧连续 present 被 UIKit 丢弃
            if pendingReplayIntro {
                pendingReplayIntro = false
                showReplayIntro = true
            }
        }) {
            AppGuideView(onReplayWelcome: {
                pendingReplayIntro = true
                showGuide = false
            })
        }
        .sheet(isPresented: $showReplayIntro) {
            NavigationStack {
                OnboardingIntroPager(finishTitle: "完成指引") { showReplayIntro = false }
                    .background(AppTheme.bg)
                    .navigationTitle("新手指引")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showReplayIntro = false }
                        }
                    }
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

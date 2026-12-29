import SwiftData
import SwiftUI

/// 「我的」Tab：成员档案、健康工具、存储备份与设置入口
struct MoreView: View {
    let member: FamilyMember?
    @Environment(AppState.self) private var state
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("lma_last_backup_export_at") private var lastExportTimestamp: Double = 0
    @State private var storageDocCount: Int?
    @State private var storageBytes: Int64?
    @State private var storageRefreshToken = 0
    @State private var showGuide = false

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
                            Text("\(member.displayName) 的档案")
                                .font(.headline)
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("more_member_card")
                }
            }

            Section("健康工具") {
                NavigationLink(value: MoreDestination.checkupComparison) {
                    Label("体检对比", systemImage: "arrow.left.arrow.right")
                }
                NavigationLink(value: MoreDestination.expenses) {
                    Label("费用与报销", systemImage: "yensign.circle")
                }
            }

            Section {
                Button {
                    guard AppConfig.isLocalBackupEnabled else { return }
                    state.morePath.append(MoreDestination.backupSettings)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if let storageDocCount, let storageBytes {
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
                            } else {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AppTheme.line)
                                    .frame(width: 118, height: 14)
                                Spacer(minLength: 8)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AppTheme.line)
                                    .frame(width: 78, height: 14)
                            }
                        }
                        .frame(minHeight: 20, alignment: .center)
                        .accessibilityHidden(storageDocCount == nil || storageBytes == nil)

                        HStack(spacing: 8) {
                            Text(lastExportTimestamp > 0
                                ? "上次备份：\(Date(timeIntervalSince1970: lastExportTimestamp).medicalDateString)"
                                : "还没备份过")
                                .font(.caption)
                                .foregroundStyle(lastExportTimestamp > 0 ? AppTheme.secondary : AppTheme.warning)
                                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 3 : 2)
                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: 17, alignment: .center)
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

            Section {
                Button {
                    showGuide = true
                } label: {
                    HStack {
                        Label("新手指引与隐私说明", systemImage: "questionmark.circle")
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
                .foregroundStyle(AppTheme.ink)
                .accessibilityIdentifier("open_user_guide")

                NavigationLink(value: MoreDestination.settings) {
                    Label("设置", systemImage: "gearshape")
                }
            } footer: {
                Text("数据仅保存在本机 · 不提供诊断或用药建议")
            }
        }
        .appListBackground()
        .navigationTitle("我的")
        .onAppear { storageRefreshToken &+= 1 }
        .task(id: storageRefreshToken) {
            let descriptor = FetchDescriptor<MedicalDocument>()
            let count = (try? context.fetchCount(descriptor)) ?? 0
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
            guard !Task.isCancelled else { return }
            storageDocCount = count
            storageBytes = bytes
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member, resetsNavigationStack: true) }
        }
        .sheet(isPresented: $showGuide) {
            UserGuideSheetContainer()
        }
    }
}

private struct UserGuideSheetContainer: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showingReplay = false

    var body: some View {
        if showingReplay {
            NavigationStack {
                OnboardingIntroPager(finishTitle: "返回指南") {
                    showingReplay = false
                }
                .background(AppTheme.bg)
                .navigationTitle("新手指引")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
        } else {
            AppGuideView(onReplayWelcome: {
                showingReplay = true
            })
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

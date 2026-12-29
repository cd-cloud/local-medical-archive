import SwiftData
import SwiftUI

struct OnboardingSheet: View {
    var isInitial: Bool = true
    var hasPendingBackup: Bool = false
    var pendingSharedCount: Int = 0
    var onRestorePendingBackup: (() -> Void)? = nil
    var onRestoreFromFiles: (() -> Void)? = nil
    var onCreated: (FamilyMember) -> Void
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var saved = false
    @State private var showIntro = false
    @State private var name = ""
    @State private var birthYear = ""
    @State private var notes = ""
    @State private var errorMessage: String?

    private let quickPresets = ["本人", "妈妈", "爸爸", "家人"]

    var body: some View {
        NavigationStack {
            if isInitial && showIntro {
                OnboardingIntroPager(finishTitle: "返回填写称呼") {
                    withAnimation { showIntro = false }
                }
                .background(AppTheme.bg)
                .navigationTitle("使用指引")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("返回建档") { withAnimation { showIntro = false } }
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("onboarding_skip")
                    }
                }
            } else if isInitial {
                initialWelcomeBody
                    .navigationTitle("欢迎使用就诊档案")
                    .navigationBarTitleDisplayMode(.inline)
                    .interactiveDismissDisabled(true)
            } else {
                addMemberFormBody
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private var initialWelcomeBody: some View {
        ScrollView {
            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(AppTheme.primarySoft)
                        .frame(width: 78, height: 78)
                    Image(systemName: "heart.text.square.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(AppTheme.primary)
                }
                .padding(.top, 28)

                VStack(spacing: 8) {
                    Text("这份资料存给谁？")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                    if pendingSharedCount > 0 {
                        Label("收到 \(pendingSharedCount) 份分享文件，选一位家人即可自动存好", systemImage: "tray.and.arrow.down.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Text("全部资料仅保存在本机，无需注册账号")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 12) {
                    TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                        .font(.body)
                        .padding(14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.6)))

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            ForEach(quickPresets, id: \.self) { preset in
                                let selected = name == preset
                                Button {
                                    name = preset
                                } label: {
                                    Text(preset)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(selected ? AppTheme.onPrimary : AppTheme.primary)
                                        .frame(minHeight: 24)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(selected ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                        }

                        LazyVGrid(
                            columns: [GridItem(.flexible()), GridItem(.flexible())],
                            spacing: 8
                        ) {
                            ForEach(quickPresets, id: \.self) { preset in
                                let selected = name == preset
                                Button {
                                    name = preset
                                } label: {
                                    Text(preset)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                        .foregroundStyle(selected ? AppTheme.onPrimary : AppTheme.primary)
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(selected ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(AppTheme.abnormal)
                    }
                }

                VStack(spacing: 12) {
                    Button {
                        create()
                    } label: {
                        Text("创建并开始使用")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(
                                name.trimmingCharacters(in: .whitespaces).isEmpty
                                    ? AppTheme.primary.opacity(0.35)
                                    : AppTheme.primary,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)

                    if hasPendingBackup {
                        Button {
                            onRestorePendingBackup?()
                        } label: {
                            Label("恢复刚打开的备份包（无需新建成员）", systemImage: "arrow.down.doc.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .foregroundStyle(AppTheme.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding_restore_pending_backup")
                    }

                    if AppConfig.isLocalBackupEnabled, !hasPendingBackup, let onRestoreFromFiles {
                        Button(action: onRestoreFromFiles) {
                            Text("从备份包恢复档案")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding_restore_from_files")
                    }

                    HStack(spacing: 12) {
                        Button {
                            withAnimation { showIntro = true }
                        } label: {
                            Text("查看使用步骤")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding_show_intro")

                        Button {
                            guard state.guardWritableArchive() else { return }
                            var demoMember: FamilyMember?
                            guard Persistence.update(context, { demoMember = try ArchiveRepository(context: context).loadDemoIfNeeded() }) else { return }
                            if let demoMember {
                                onCreated(demoMember)
                            } else {
                                onDone()
                            }
                        } label: {
                            Text("载入示例档案体验")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding_try_demo")
                    }

                    if pendingSharedCount > 0 {
                        Text("演示仅展示虚构样本，不会导入或改动您分享的文件")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                            .multilineTextAlignment(.center)
                    }
                }

                Text("资料仅保存在本机，不做诊断建议。首次拍照时才请求相机权限。")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AppTheme.bg)
        .toolbar {
            KeyboardBarToolbar.dismissItem()
        }
    }

    private var addMemberFormBody: some View {
        Form {
            Section {
                TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                TextField("出生年份（可选，如：1958）", text: $birthYear).keyboardType(.numberPad)
                TextField("备注（过敏史、血型等，可选）", text: $notes)
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(AppTheme.abnormal)
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("添加家庭成员")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: onDone)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存成员") { create() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            KeyboardBarToolbar.dismissItem()
        }
    }

    private func create() {
        guard !saved, state.guardWritableArchive() else { return }
        let trimmedYear = birthYear.trimmingCharacters(in: .whitespaces)
        let currentYear = Calendar.current.component(.year, from: Date())
        var year: Int?
        if !trimmedYear.isEmpty {
            guard let parsed = Int(trimmedYear), (1900...currentYear).contains(parsed) else {
                errorMessage = "请输入有效的出生年份（1900–\(currentYear)），或留空"
                return
            }
            year = parsed
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespaces)
        let member = FamilyMember(
            displayName: name.trimmingCharacters(in: .whitespaces),
            birthYear: year,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes
        )
        guard Persistence.update(context, { context.insert(member) }) else { return }
        saved = true
        onCreated(member)
    }
}

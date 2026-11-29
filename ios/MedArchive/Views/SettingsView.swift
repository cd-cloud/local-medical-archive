import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppLockService.self) private var lockService
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var editingMember: FamilyMember?
    @State private var showClearDemoConfirm = false
    @State private var backupPassword = ""
    @State private var exportURL: URL?
    @State private var showImporter = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var notifyEnabled = NotificationService.isEnabled
    @State private var screenshotSenseEnabled = ScreenshotSenseService.isEnabled

    private var hasDemo: Bool { members.contains { $0.notes == "虚构演示数据" } }

    var body: some View {
        @Bindable var lock = lockService
        Form {
            Section("家庭成员（点击可编辑或删除）") {
                ForEach(members) { m in
                    Button { editingMember = m } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.displayName).foregroundStyle(AppTheme.ink)
                                    if m.id == state.selectedMemberID {
                                        BadgeView(text: "当前", tint: AppTheme.primary)
                                    }
                                }
                                if let notes = m.notes, !notes.isEmpty {
                                    Text(notes).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let y = m.birthYear { Text("\(y) 年生").font(.caption).foregroundStyle(.secondary) }
                            Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    state.showAddMember = true
                } label: {
                    Label("添加家庭成员", systemImage: "person.badge.plus")
                }
            }
            Section("安全与提醒") {
                Toggle("启动时使用面容 / 密码锁定", isOn: $lock.isEnabled)
                Toggle("切回 App 时感知微信新截图", isOn: Binding(
                    get: { screenshotSenseEnabled },
                    set: { newVal in
                        ScreenshotSenseService.isEnabled = newVal
                        screenshotSenseEnabled = newVal
                        if newVal {
                            Task {
                                let granted = await ScreenshotSenseService.requestAccessIfNeeded()
                                if !granted {
                                    state.toastMessage = "请在系统设置中允许访问照片，以便自动感知刚截取的报告截图"
                                }
                            }
                        }
                    }
                ))
                Toggle("待办到期当天上午 9 点本地提醒", isOn: Binding(
                    get: { notifyEnabled },
                    set: { newVal in
                        if newVal {
                            Task {
                                let granted = await NotificationService.requestAuthorization()
                                notifyEnabled = granted
                                if granted { NotificationService.rescheduleAll(context: context) }
                            }
                        } else {
                            NotificationService.isEnabled = false
                            notifyEnabled = false
                        }
                    }
                ))
                Text("所有原件与结构化数据仅保存在本机，锁屏时由 iOS 完整数据保护加密；提醒为纯本地通知，无统计或广告 SDK。截图感知仅检查最近 5 分钟的新截图，需授权访问照片。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("备份与电脑互传") {
                SecureField("备份密码(可选,设置后使用 AES-GCM 加密)", text: $backupPassword)
                Button("导出备份包(AirDrop / 文件 / 电脑)") {
                    do {
                        exportURL = try BackupService(context: context).exportBackup(password: backupPassword)
                    } catch {
                        state.toastMessage = error.localizedDescription
                    }
                }
                Button("从备份包导入(自动去重合并)") {
                    showImporter = true
                }
                Text("备份包(.lma-backup)包含全部档案数据与原始单据，可通过 AirDrop 发送到 Mac，或保存到「文件」App 换机迁移。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("演示数据") {
                if hasDemo {
                    Button("清除虚构演示数据", role: .destructive) { showClearDemoConfirm = true }
                } else {
                    Button("载入虚构演示数据") {
                        ArchiveRepository(context: context).loadDemoIfNeeded()
                        state.toastMessage = "演示数据已载入"
                    }
                }
            }
            Section("关于") {
                LabeledContent("版本", value: AppConfig.appVersionDisplay)
                Text("本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。字段级医疗信息请人工核对确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .appListBackground()
        .navigationTitle("设置")
        .sheet(item: $editingMember) { m in
            MemberEditSheet(member: m) { editingMember = nil }
        }
        .sheet(item: $exportURL) { url in
            ShareSheet(items: [url])
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip, .data]) { result in
            guard case .success(let url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if BackupService.needsPassword(for: data) {
                pendingImportData = data
                importPassword = ""
                showImportPasswordAlert = true
            } else {
                performImport(data: data, password: "")
            }
        }
        .alert("请输入备份密码", isPresented: $showImportPasswordAlert) {
            SecureField("备份密码", text: $importPassword)
            Button("取消", role: .cancel) { pendingImportData = nil }
            Button("解密并导入") {
                if let data = pendingImportData { performImport(data: data, password: importPassword) }
                pendingImportData = nil
            }
        }
        .confirmationDialog("确定清除虚构演示数据吗？你自己的家庭成员与记录不受影响。",
                            isPresented: $showClearDemoConfirm, titleVisibility: .visible) {
            Button("清除演示数据", role: .destructive) {
                ArchiveRepository(context: context).clearDemoData()
                state.toastMessage = "演示数据已清除"
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func performImport(data: Data, password: String) {
        do {
            let count = try BackupService(context: context).importBackup(archiveData: data, password: password)
            state.toastMessage = "备份导入完成，新增 \(count) 条记录"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

struct MemberEditSheet: View {
    @Bindable var member: FamilyMember
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allMembers: [FamilyMember]
    @State private var name: String
    @State private var birthYear: String
    @State private var notes: String
    @State private var showDeleteConfirm = false

    private var recordCount: Int {
        member.documents.count + member.encounters.count + member.observations.count + member.actionItems.count
    }

    init(member: FamilyMember, onDone: @escaping () -> Void) {
        self.member = member
        self.onDone = onDone
        _name = State(initialValue: member.displayName)
        _birthYear = State(initialValue: member.birthYear.map(String.init) ?? "")
        _notes = State(initialValue: member.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("成员信息") {
                    TextField("姓名/称呼", text: $name)
                    TextField("出生年份(可选)", text: $birthYear).keyboardType(.numberPad)
                    TextField("备注(过敏史、血型等)", text: $notes, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    Button("保存修改") {
                        let trimmedName = name.trimmingCharacters(in: .whitespaces)
                        guard !trimmedName.isEmpty else { return }
                        let currentYear = Calendar.current.component(.year, from: Date())
                        let yRaw = birthYear.trimmingCharacters(in: .whitespaces)
                        if !yRaw.isEmpty {
                            guard let y = Int(yRaw), (1900...currentYear).contains(y) else {
                                state.toastMessage = "请输入有效的出生年份（1900–\(currentYear)）"
                                return
                            }
                            member.birthYear = y
                        } else {
                            member.birthYear = nil
                        }
                        member.displayName = trimmedName
                        member.notes = notes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : notes
                        try? context.save()
                        state.toastMessage = "成员信息已更新"
                        onDone()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    if allMembers.count > 1 {
                        Button("删除此成员", role: .destructive) { showDeleteConfirm = true }
                    }
                }
            }
            .appListBackground()
            .navigationTitle("编辑家庭成员")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
            .confirmationDialog(
                recordCount > 0
                    ? "「\(member.displayName)」名下有 \(recordCount) 条档案/单据记录，删除成员将一并删除这些本地记录，确定继续吗？"
                    : "确定删除成员「\(member.displayName)」吗？",
                isPresented: $showDeleteConfirm, titleVisibility: .visible
            ) {
                Button("删除成员及名下记录", role: .destructive) {
                    ArchiveRepository(context: context).deleteMember(member)
                    if state.selectedMemberID == member.id {
                        state.selectedMemberID = allMembers.first(where: { $0.id != member.id })?.id
                    }
                    state.toastMessage = "成员已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

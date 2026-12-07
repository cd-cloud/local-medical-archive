import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 分层精简后的「设置」主页：只展示 5 个清晰分类入口，按需点进二级子页配置。
struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var showClearDemoConfirm = false

    private var hasDemo: Bool { members.contains { $0.notes == "虚构演示数据" } }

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

                NavigationLink(value: MoreDestination.aiSettings) {
                    HStack {
                        Label("AI 辅助识别", systemImage: "sparkles")
                        Spacer()
                        Text(AISettingsStore.shared.isAPIReady ? "已配置 API" : "未配置 API")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }

                NavigationLink(value: MoreDestination.privacyAlerts) {
                    Label("隐私锁与提醒", systemImage: "lock.shield")
                }

                NavigationLink(value: MoreDestination.backupSettings) {
                    Label("备份与换机", systemImage: "externaldrive.badge.icloud")
                }
            }

            Section {
                if hasDemo {
                    Button("清除示例档案", role: .destructive) { showClearDemoConfirm = true }
                } else {
                    Button("载入示例档案（体验用）") {
                        guard Persistence.perform(context, { try ArchiveRepository(context: context).loadDemoIfNeeded() }) else { return }
                        state.toastMessage = "示例档案已载入"
                    }
                }
                LabeledContent("版本", value: AppConfig.appVersionDisplay)
            } header: {
                Text("示例档案与关于")
            } footer: {
                Text("本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。所有数据默认仅保存在本机。")
            }
        }
        .appListBackground()
        .navigationTitle("设置与备份")
        .confirmationDialog("确定清除示例档案吗？你自己的家庭成员与记录不受影响。",
                            isPresented: $showClearDemoConfirm, titleVisibility: .visible) {
            Button("清除示例档案", role: .destructive) {
                guard Persistence.perform(context, { try ArchiveRepository(context: context).clearDemoData() }) else { return }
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
            Section("点击成员可编辑或删除") {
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
        }
        .appListBackground()
        .navigationTitle("家庭成员")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingMember) { m in
            MemberEditSheet(member: m) { editingMember = nil }
        }
    }
}

struct AISettingsPage: View {
    /// 以弹窗形式从单据核对页打开时隐藏批量整理跳转（避免脱离「我的」导航栈）
    var showsBatchOrganizeLink: Bool = true

    var body: some View {
        Form {
            AISettingsSection()
            if AISettingsStore.shared.enabled && !AISettingsStore.shared.isAPIReady {
                Section {
                    Label("API 尚未配置完整（需填写并保存 Key、同意远程发送授权）。完成前点单据核对页的「AI 帮我重读」会提示先完成配置，或临时选用免 Key 手机 AI 帮看。",
                          systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.primary)
                }
            }
            Section {
                if showsBatchOrganizeLink {
                    NavigationLink(value: MoreDestination.aiOrganize) {
                        Label("AI 批量整理旧病历", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("open_ai_batch_organize")
                    NavigationLink(value: MoreDestination.externalAIHandoffGuide) {
                        Label("免 Key 手机 AI App 帮看（实验）", systemImage: "arrow.up.forward.app")
                    }
                    .accessibilityIdentifier("open_external_ai_guide")
                } else {
                    NavigationLink {
                        ExternalAIHandoffGuideView()
                    } label: {
                        Label("免 Key 手机 AI App 帮看（实验）", systemImage: "arrow.up.forward.app")
                    }
                    .accessibilityIdentifier("open_external_ai_guide")
                }
            } header: {
                Text("高级 / 实验功能")
            } footer: {
                Text("AI 仅读取你确认后的脱敏文字，提取结果需逐项核对后才会写入正式档案。")
            }
        }
        .appListBackground()
        .navigationTitle("AI 辅助识别")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 免 Key 手机 AI App 接力说明（实验功能，收在 AI 设置高级区，不作为默认主推）
struct ExternalAIHandoffGuideView: View {
    var body: some View {
        Form {
            Section("这是什么") {
                Text("没有 API Key 时，可借用手机里已安装的 Kimi、豆包、DeepSeek 或 ChatGPT App 帮看单据：App 先把常见隐私信息打码，由你核对后复制过去，再把 AI 回复粘回来自动提取字段。")
                    .font(.subheadline)
            }
            Section("使用步骤") {
                Label("在单据核对页点「AI 帮我重读」，选择「免 Key 手机 AI App 帮看」", systemImage: "1.circle")
                Label("核对打码后的文字，点「复制提示词」", systemImage: "2.circle")
                Label("切换到手机里的 AI App 粘贴并发送，复制它的完整回复", systemImage: "3.circle")
                Label("回到就诊档案点「粘贴并导入」，核对提取结果后确认保存", systemImage: "4.circle")
            }
            .font(.subheadline)
            Section {
                Label("需要手动切换 App 与复制粘贴，适合偶尔补漏；经常整理建议配置 API Key 一键完成。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
        .appListBackground()
        .navigationTitle("免 Key 手机 AI 帮看")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PrivacyAndAlertsSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppLockService.self) private var lockService
    @Environment(AppState.self) private var state
    @State private var notifyEnabled = NotificationService.isEnabled
    @State private var hideNotifyDetail = NotificationService.hideSensitiveDetail

    var body: some View {
        Form {
            Section {
                Toggle("启动及切回 App 时使用面容 / 密码锁定", isOn: Binding(
                    get: { lockService.isEnabled },
                    set: { newVal in
                        if !lockService.setEnabled(newVal), newVal {
                            state.toastMessage = "设备未设置锁屏密码，请先在系统设置中开启密码与面容 ID"
                        }
                    }
                ))
                if let msg = lockService.availabilityMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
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
                            NotificationService.cancelAll()
                        }
                    }
                ))
                Toggle("锁屏通知隐藏病情详情", isOn: Binding(
                    get: { hideNotifyDetail },
                    set: { newVal in
                        NotificationService.hideSensitiveDetail = newVal
                        hideNotifyDetail = newVal
                        NotificationService.rescheduleAll(context: context)
                    }
                ))
                .disabled(!notifyEnabled)
                Link("打开系统权限设置", destination: URL(string: UIApplication.openSettingsURLString)!)
            } footer: {
                Text("原件与结构化数据默认保存在本机；主动使用外部 AI 时，确认的脱敏文本会发往所选服务，锁屏时由 iOS 完整数据保护加密；提醒为纯本地通知，无统计或广告 SDK，默认不在锁屏通知中显示成员姓名与病情。从相册选图使用系统选择器，无需授予完整相册权限。")
            }
        }
        .appListBackground()
        .navigationTitle("隐私锁与提醒")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BackupSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var backupPassword = ""
    @State private var exportURL: URL?
    @State private var showImporter = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var showPlaintextWarning = false
    @State private var isExporting = false
    @State private var isImporting = false

    private var isBusy: Bool { isExporting || isImporting }

    var body: some View {
        Form {
            Section {
                SecureField("备份密码（建议填写，用于加密保护病历）", text: $backupPassword)
                    .disabled(isBusy)
                Button {
                    if backupPassword.isEmpty {
                        showPlaintextWarning = true
                    } else {
                        performExport()
                    }
                } label: {
                    HStack {
                        Text("导出备份包（AirDrop / 文件 / 电脑）")
                        if isExporting {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isBusy)
                if isExporting {
                    Text("正在本机加密打包病历与原始单据，请稍候…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                Button {
                    showImporter = true
                } label: {
                    HStack {
                        Text("从备份包导入（自动去重合并）")
                        if isImporting {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isBusy)
                if isImporting {
                    Text("正在后台解密并校验备份包，请稍候…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            } header: {
                Text("导出与导入")
            } footer: {
                Text("备份包包含全部档案数据与原始单据，可通过 AirDrop 发送到电脑，或保存到「文件」App 换机迁移。填写密码后备份包会加密保护；不填密码任何人都能打开查看。")
            }
        }
        .appListBackground()
        .navigationTitle("备份与换机")
        .navigationBarTitleDisplayMode(.inline)
        .alert("备份包将不加密", isPresented: $showPlaintextWarning) {
            Button("去设置密码", role: .cancel) {}
            Button("仍要明文导出", role: .destructive, action: performExport)
        } message: {
            Text("当前未设置备份密码，导出的文件可被直接解压查看全部病历原件与隐私信息。建议先填写备份密码再导出。")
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
    }

    private func performExport() {
        guard !isBusy else { return }
        isExporting = true
        let password = backupPassword
        Task { @MainActor in
            defer { isExporting = false }
            do {
                exportURL = try await BackupService(context: context).exportBackup(password: password)
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }

    private func performImport(data: Data, password: String) {
        guard !isBusy else { return }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let count = try await BackupService(context: context).importBackup(archiveData: data, password: password)
                if let warning = BackupService.legacyPrivacyWarning(for: data) {
                    PersistenceErrors.shared.message = warning
                }
                state.toastMessage = "备份导入完成，新增 \(count) 条记录"
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }
}

/// AI 辅助识别配置(API Key 仅存 Keychain,远程服务须显式勾选授权)
struct AISettingsSection: View {
    @Environment(AppState.self) private var state
    @State private var store = AISettingsStore.shared
    @State private var apiKeyInput = ""
    @State private var testing = false
    @State private var testMessage: String?
    @State private var testOK = false
    @State private var showAdvancedAPI = AISettingsStore.shared.enabled

    var body: some View {
        @Bindable var s = store
        Section {
            DisclosureGroup(isExpanded: $showAdvancedAPI) {
                Toggle("使用自己的 API Key 识别", isOn: $s.enabled)
                if s.enabled {
                    Picker("AI 服务", selection: $s.provider) {
                        ForEach(AIPreset.all, id: \.id) { p in
                            Text(p.label).tag(p.id)
                        }
                    }
                    .onChange(of: s.provider) { oldID, newID in
                        if let preset = AIPreset.all.first(where: { $0.id == newID }), !preset.baseURL.isEmpty {
                            s.baseURL = preset.baseURL
                            s.model = preset.model
                        }
                        if oldID != newID, store.hasAPIKey {
                            store.clearAPIKey()
                            apiKeyInput = ""
                            testOK = true
                            testMessage = "已切换服务，请填写该服务对应的 API Key（旧密钥不会跨服务复用）"
                        } else {
                            testMessage = nil
                        }
                    }
                    if s.provider == "custom" {
                        TextField("API 地址 (Base URL)", text: $s.baseURL)
                            .onChange(of: s.baseURL) { oldValue, newValue in
                                if AIEndpointPolicy.origin(oldValue) != AIEndpointPolicy.origin(newValue) {
                                    testMessage = "服务地址已变更；更换服务地址后需重新保存密钥并授权。"
                                }
                            }
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("模型名称", text: $s.model)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SecureField(
                        s.hasAPIKey ? "API Key（已保存 \(s.maskedAPIKey)，输入新 Key 后点保存）" : "API Key（仅存本机钥匙串）",
                        text: $apiKeyInput
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { saveEnteredKey() }

                    if !AISettingsStore.isLocalEndpoint(s.baseURL) {
                        Toggle("我同意将脱敏后的单据文字发送给该服务（文字将离开本机，不上传原图）", isOn: $s.allowRemote)
                            .font(.caption)
                    }

                    Toggle("扫描后自动用 AI 补充提取", isOn: $s.autoExtractOnScan)
                        .font(.subheadline)

                    if let testMessage {
                        Text(testMessage)
                            .font(.caption)
                            .foregroundStyle(testOK ? .green : .red)
                    }

                    HStack(spacing: 12) {
                        Button(testing ? "测试中…" : "测试连接") {
                            runTest()
                        }
                        .disabled(testing)
                        Spacer()
                        if !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("保存 Key") { saveEnteredKey() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            Button("清空输入") { apiKeyInput = "" }
                                .font(.caption)
                        } else if s.hasAPIKey {
                            Button("清除已存 Key", role: .destructive) {
                                store.clearAPIKey()
                                testMessage = nil
                            }
                            .font(.caption)
                        }
                    }
                }
            } label: {
                Text("高级：使用自己的 API Key（可选）")
                    .foregroundStyle(AppTheme.ink)
            }
        } footer: {
            Text("不配置 Key 时，点单据核对页的「AI 帮我重读」即可用手机里的 AI App 帮看。配置 API 后仅发送识别文字，所有结果仍需你核对确认。")
        }
    }

    private func saveEnteredKey() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard store.saveAPIKey(trimmed) else { testOK = false; testMessage = "钥匙串保存失败，请检查 API 地址或解锁设备后重试"; return }
        apiKeyInput = ""
        testOK = true
        testMessage = "API Key 已保存到本机钥匙串（\(store.maskedAPIKey)）"
    }

    private func runTest() {
        let pending = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty {
            guard store.saveAPIKey(pending) else { testOK = false; testMessage = "钥匙串保存失败，请重试"; return }
            apiKeyInput = ""
        }
        testing = true
        testMessage = nil
        let base = store.baseURL
        let mdl = store.model
        let allow = store.allowRemote
        Task {
            do {
                let ms = try await AIService().testConnection(
                    baseURL: base, model: mdl,
                    apiKey: store.apiKey, allowRemote: allow
                )
                testOK = true
                testMessage = "连接成功（\(mdl)，耗时 \(ms) ms）"
            } catch {
                testOK = false
                testMessage = error.localizedDescription
            }
            testing = false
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
                        guard Persistence.save(context) else { return }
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
                    guard Persistence.perform(context, { try ArchiveRepository(context: context).deleteMember(member) }) else { return }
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

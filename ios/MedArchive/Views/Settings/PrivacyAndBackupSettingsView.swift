import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ExternalAIHandoffGuideView: View {
    var body: some View {
        Form {
            Section("这是什么") {
                Text("没有 API Key 时，可借用手机里已安装的 Kimi、豆包、DeepSeek 或 ChatGPT，帮忙整理某一次看病的单据文字：先把常见隐私信息打码，由你核对后复制过去，再把 AI 回复粘回来提取指标与用药。")
                    .font(.subheadline)
            }
            Section("使用步骤") {
                Label("打开「AI 批量整理旧病历」进入「AI 批量整理」，在要整理的就诊下点「用 AI App 整理」", systemImage: "1.circle")
                Label("先打开「我已核对，允许复制或分享以上内容」开关，再点「确认并复制」", systemImage: "2.circle")
                Label("切换到手机里的 AI App 粘贴并发送，等它回复后复制完整回复内容", systemImage: "3.circle")
                Label("回到本页点「粘贴」导入；回到「AI 批量整理」后，在「待确认草稿」区核对并点「采用并写入」", systemImage: "4.circle")
            }
            .font(.subheadline)
            Section {
                Text("手动复制粘贴适合偶尔补漏，无需配置 API Key。")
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
    @Environment(AppLockService.self) private var lockService
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Section {
                Toggle("启动及切回 App 时使用面容 / 密码锁定", isOn: Binding(
                    get: { lockService.isEnabled },
                    set: { newVal in
                        if !lockService.setEnabled(newVal), newVal {
                            state.toastMessage = lockService.availabilityMessage ?? "无法开启隐私锁"
                        }
                    }
                ))
                if let notice = lockService.noticeMessage {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(AppTheme.warning)
                }
                if let msg = lockService.availabilityMessage, lockService.noticeMessage == nil {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(AppTheme.warning)
                }
                Link("打开系统权限设置", destination: URL(string: UIApplication.openSettingsURLString)!)
            } footer: {
                Text(LaunchCapabilities.externalAIEnabled
                     ? "未开启密码锁时，切到后台也会遮挡病历，回到前台自动恢复。使用外部 AI 时仅发送你确认后的脱敏文字。"
                     : "未开启密码锁时，切到后台也会遮挡病历，回到前台自动恢复。本版不开放外部 AI，病历内容仅保存在本机。")
            }
        }
        .appListBackground()
        .navigationTitle("隐私锁")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BackupSettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var members: [FamilyMember]
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @AppStorage("lma_last_backup_export_at") private var lastExportTimestamp: Double = 0
    @State private var backupPassword = ""
    @State private var showPassword = false
    @State private var exportURL: URL?
    @State private var exportedTempFile: URL?
    @State private var showImporter = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var showPlaintextWarning = false
    @State private var isExporting = false
    @State private var isImporting = false
    #if DEBUG
    @State private var debugGroupExportDone = false
    #endif

    private var isBusy: Bool { isExporting || isImporting }

    var body: some View {
        Form {
            Section {
                LabeledContent("当前本机档案", value: "\(members.count) 位成员 · \(encounters.count) 次看病 · \(documents.count) 份单据")
                    .font(.subheadline)
                LabeledContent("上次完成分享", value: lastExportTimestamp > 0
                    ? Date(timeIntervalSince1970: lastExportTimestamp).medicalDateString
                    : "还没备份过")
                    .font(.subheadline)
            }

            Section {
                HStack {
                    if showPassword {
                        TextField("备份密码（留空则不加密）", text: $backupPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("backup_password_field")
                    } else {
                        SecureField("备份密码（留空则不加密）", text: $backupPassword)
                            .accessibilityIdentifier("backup_password_field")
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(AppTheme.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                    .accessibilityIdentifier("toggle_backup_password_visibility")
                }
                .disabled(isBusy)
                Button {
                    if backupPassword.isEmpty {
                        showPlaintextWarning = true
                    } else {
                        performExport()
                    }
                } label: {
                    HStack {
                        Text(isExporting
                            ? "正在本机加密打包…"
                            : (backupPassword.isEmpty ? "导出备份包（未加密）" : "导出加密备份包"))
                        Spacer()
                        ZStack {
                            if isExporting {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(width: 20, height: 20)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primary)
                .disabled(isBusy)
                .accessibilityIdentifier("export_backup_button")
            } header: {
                Text("导出备份")
            } footer: {
                Text("导出时选择「存储到文件」可保存到本机或 iCloud。")
            }

            Section {
                Button {
                    guard state.guardWritableArchive() else { return }
                    showImporter = true
                } label: {
                    HStack {
                        Text(isImporting ? "正在后台解密…" : "从备份包恢复")
                        Spacer()
                        ZStack {
                            if isImporting {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(width: 20, height: 20)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primary)
                .disabled(isBusy)
                .accessibilityIdentifier("import_backup_button")
            } header: {
                Text("恢复备份")
            } footer: {
                Text("密码遗失无法解密；恢复会自动去重，不覆盖现有记录。")
            }

            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestEnableDebugBridges") {
                Section("自动化测试桥（仅调试版）") {
                    Button(debugGroupExportDone ? "导出加密备份到共享目录（已完成）" : "导出加密备份到共享目录") {
                        performDebugExportToGroup()
                    }
                    .accessibilityIdentifier("uitest_export_to_group_button")
                    .disabled(isBusy)
                    if debugGroupExportDone {
                        Text("加密备份包已写入共享目录")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("uitest_backup_exported_marker")
                    }
                }
            }
            #endif
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            KeyboardBarToolbar.dismissItem()
        }
        .alert("备份包将不加密", isPresented: $showPlaintextWarning) {
            Button("去设置密码", role: .cancel) {}
            Button("仍要明文导出", role: .destructive, action: performExport)
        } message: {
            Text("当前未设置备份密码，导出的文件可被直接解压查看全部病历原件与隐私信息。建议先填写备份密码再导出。")
        }
        // SwiftUI 在触发 onDismiss 前会先将 exportURL 置为 nil，必须按独立的 exportedTempFile 清理临时备份包
        .sheet(item: $exportURL, onDismiss: {
            cleanupExportedTempFile()
        }) { url in
            ShareSheet(items: [url]) { completed, error in
                let previous = lastExportTimestamp
                let updated = BackupExportShareTracker.updatedTimestamp(
                    previous: previous, completed: completed, error: error
                )
                if updated != previous {
                    lastExportTimestamp = updated
                    state.toastMessage = "备份分享已完成，请确认已存储到「文件」或安全位置"
                } else if let error {
                    state.toastMessage = "备份分享未完成：\(error.localizedDescription)"
                }
            }
        }
        .onDisappear {
            cleanupExportedTempFile()
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [
            UTType(exportedAs: "com.cdcloud.localmedicalarchive.backup"), .zip, .data
        ]) { result in
            guard case .success(let url) = result else {
                if case .failure(let error) = result,
                   (error as? CocoaError)?.code != .userCancelled {
                    state.toastMessage = "无法读取备份文件；若在 iCloud 云盘中，请先下载到本机"
                }
                return
            }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
                state.toastMessage = "无法读取备份文件；若在 iCloud 云盘中，请先下载到本机"
                return
            }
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

    #if DEBUG
    private func performDebugExportToGroup() {
        guard !isBusy else { return }
        isExporting = true
        let password = backupPassword
        Task { @MainActor in
            defer { isExporting = false }
            do {
                let tempURL = try await BackupService(context: context).exportBackup(password: password)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                guard let groupRoot = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupID) else {
                    state.toastMessage = "App Group 不可用"
                    return
                }
                let dir = groupRoot.appendingPathComponent("UITestBackups", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dst = dir.appendingPathComponent("exported_backup.lma-backup")
                if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
                try FileManager.default.copyItem(at: tempURL, to: dst)
                debugGroupExportDone = true
                print("[DEBUG-EXPORT] group backup ready")
            } catch {
                state.toastMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }
    #endif

    private func performExport() {
        guard !isBusy else { return }
        isExporting = true
        let password = backupPassword
        Task { @MainActor in
            defer { isExporting = false }
            do {
                let url = try await BackupService(context: context).exportBackup(password: password)
                exportedTempFile = url
                exportURL = url
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }

    private func cleanupExportedTempFile() {
        guard let url = exportedTempFile else { return }
        exportedTempFile = nil
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func performImport(data: Data, password: String) {
        guard state.guardWritableArchive(), !isBusy else { return }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let report = try await BackupService(context: context).importBackupWithReport(archiveData: data, password: password)
                var notices = report.warnings
                if let warning = BackupService.legacyPrivacyWarning(for: data) {
                    notices.append(warning)
                }
                DocumentIngestService.resumePending(context: context)
                BackupService.focusMemberWithRestoredDocumentsIfNeeded(context: context, state: state)
                if !notices.isEmpty {
                    PersistenceErrors.shared.message = notices.joined(separator: "\n")
                }
                state.toastMessage = (report.importedDocumentCount == 0 && report.importedCount == 0)
                    ? "备份已核对：本机已有相同档案，无新增记录"
                    : "备份恢复完成：新增 \(report.importedDocumentCount) 份单据、\(report.importedCount) 条记录"
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }
}

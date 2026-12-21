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
                Label("返回上一页，进入「AI 批量整理旧病历」，选择一次看病记录", systemImage: "1.circle")
                Label("点该记录下方的「用 AI 整理」，核对打码后的文字并点「复制提示词」", systemImage: "2.circle")
                Label("切换到手机里的 AI App 粘贴并发送，复制它的完整回复", systemImage: "3.circle")
                Label("回到就诊档案点「粘贴并导入」，核对提取结果后点「采用并写入」", systemImage: "4.circle")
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
    @Environment(AppLockService.self) private var lockService
    @Environment(AppState.self) private var state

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
                Link("打开系统权限设置", destination: URL(string: UIApplication.openSettingsURLString)!)
            } footer: {
                Text("资料默认仅存本机并随锁屏加密，无广告或统计 SDK，不申请通知或完整相册权限；用外部 AI 时只发你确认的脱敏文字。")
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

    private var isBusy: Bool { isExporting || isImporting }

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                LabeledContent("当前本机档案", value: "\(members.count) 位成员 · \(encounters.count) 次看病 · \(documents.count) 份单据")
                    .font(.subheadline)
                if lastExportTimestamp > 0 {
                    LabeledContent("上次完成分享", value: Date(timeIntervalSince1970: lastExportTimestamp).medicalDateString)
                        .font(.subheadline)
                } else {
                    Text("还没有导出过备份，建议导出一份加密备份保存到「文件」或 iCloud 云盘，防止换机或误删丢失。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            }

            Section {
                HStack {
                    if showPassword {
                        TextField("设置备份密码（恢复时需要）", text: $backupPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("backup_password_field")
                    } else {
                        SecureField("设置备份密码（恢复时需要）", text: $backupPassword)
                            .accessibilityIdentifier("backup_password_field")
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(AppTheme.secondary)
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
                        Text("导出加密备份包")
                        if isExporting {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isBusy)
                .accessibilityIdentifier("export_backup_button")
                if isExporting {
                    Text("正在本机加密打包病历与原始单据，请稍候…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                Button {
                    guard state.guardWritableArchive() else { return }
                    showImporter = true
                } label: {
                    HStack {
                        Text("从备份包恢复")
                        if isImporting {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isBusy)
                .accessibilityIdentifier("import_backup_button")
                if isImporting {
                    Text("正在后台解密并校验备份包，请稍候…")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            } header: {
                Text("导出与恢复")
            } footer: {
                Text("导出后选「存储到文件」可存 iCloud；请牢记密码（遗失无法解密）。换新机点开备份包即可自动去重恢复，不覆盖现有记录。")
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            KeyboardBarToolbar.dismissItem()
        }
        .toast($state.toastMessage)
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
                if !notices.isEmpty {
                    PersistenceErrors.shared.message = notices.joined(separator: "\n")
                }
                state.toastMessage = "备份导入完成，新增 \(report.importedCount) 条记录"
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }
}

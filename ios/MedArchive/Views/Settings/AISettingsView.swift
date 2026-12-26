import SwiftData
import SwiftUI

struct AISettingsPage: View {
    /// 以弹窗形式从单据核对页打开时隐藏批量整理跳转（避免脱离「我的」导航栈）
    var showsBatchOrganizeLink: Bool = true

    var body: some View {
        Form {
            Section {
                Text("不开 AI 也能识别常见指标；开启后可整理复杂单据，结果均需你确认。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
            .listRowBackground(Color.clear)
            AISettingsSection()
            if AISettingsStore.shared.enabled && !AISettingsStore.shared.isAPIReady {
                Section {
                    Label("尚未配置完整：请在上方填写并保存 API Key，并勾选同意发送脱敏文字。配置完成后，已成功识别出文字的核对页会出现「AI 帮我重读」按钮。",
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
                        .pickerStyle(.navigationLink)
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

                    if AISettingsStore.isLocalEndpoint(s.baseURL) {
                        Text("当前为局域网/本机地址：仅连接您填写的私有模型，首次连接时 iOS 可能询问「本地网络」权限。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    } else {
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
            Text("配置后仅发送脱敏后的识别文字（不上传原图），所有结果仍需你核对确认；未配置时不影响本机自动识别与手动归档。")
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

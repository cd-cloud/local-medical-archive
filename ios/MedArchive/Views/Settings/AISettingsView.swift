import SwiftData
import SwiftUI

struct AISettingsPage: View {
    /// 以弹窗形式从单据核对页打开时隐藏批量整理跳转（避免脱离「我的」导航栈）
    var showsBatchOrganizeLink: Bool = true
    @State private var store = AISettingsStore.shared

    var body: some View {
        Form {
            AISettingsSection()

            Section {
                if showsBatchOrganizeLink {
                    NavigationLink(value: MoreDestination.aiOrganize) {
                        Label("AI 批量整理旧病历", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("open_ai_batch_organize")
                    NavigationLink(value: MoreDestination.externalAIHandoffGuide) {
                        Label("免 Key 手机 AI App 帮看", systemImage: "arrow.up.forward.app")
                    }
                    .accessibilityIdentifier("open_external_ai_guide")
                } else {
                    NavigationLink {
                        ExternalAIHandoffGuideView()
                    } label: {
                        Label("免 Key 手机 AI App 帮看", systemImage: "arrow.up.forward.app")
                    }
                    .accessibilityIdentifier("open_external_ai_guide")
                }
            } header: {
                Text("批量整理与外部 AI")
            }

            if store.enabled {
                AISettingsDetailSection()
            }
        }
        .appListBackground()
        .navigationTitle("AI 辅助识别")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// AI 主开关与统一隐私知情说明（常显不折叠）
struct AISettingsSection: View {
    @State private var store = AISettingsStore.shared

    var body: some View {
        @Bindable var s = store
        Section {
            Toggle("使用自己的 API Key 识别", isOn: $s.enabled)
        } footer: {
            Text("开启后仅发送你确认的脱敏文字（不含原图），识别结果需核对后才会写入档案。")
        }
    }
}

/// 连接参数与 API Key 草稿编辑：显式保存才写入 store / Keychain，打字或测试连接不误清旧 Key
private struct AISettingsDetailSection: View {
    private enum FeedbackTone {
        case success
        case info
        case error

        var color: Color {
            switch self {
            case .success: return AppTheme.positive
            case .info: return AppTheme.secondary
            case .error: return AppTheme.abnormal
            }
        }
    }

    @State private var store = AISettingsStore.shared
    @State private var draftProvider: String
    @State private var draftBaseURL: String
    @State private var draftModel: String
    @State private var draftAllowRemote: Bool
    @State private var apiKeyInput = ""
    @State private var testing = false
    @State private var testMessage: String?
    @State private var feedbackTone: FeedbackTone = .info
    @State private var testTask: Task<Void, Never>?

    init() {
        let s = AISettingsStore.shared
        _draftProvider = State(initialValue: s.provider)
        _draftBaseURL = State(initialValue: s.baseURL)
        _draftModel = State(initialValue: s.model)
        _draftAllowRemote = State(initialValue: s.allowRemote)
    }

    private var providerDraftBinding: Binding<String> {
        Binding(
            get: { draftProvider },
            set: { newID in
                let oldOrigin = AIEndpointPolicy.origin(draftBaseURL)
                draftProvider = newID
                if let preset = AIPreset.all.first(where: { $0.id == newID }), !preset.baseURL.isEmpty {
                    draftBaseURL = preset.baseURL
                    draftModel = preset.model
                }
                if AIEndpointPolicy.origin(draftBaseURL) != oldOrigin {
                    draftAllowRemote = false
                    feedbackTone = .info
                    testMessage = "已切换服务草稿，保存后生效；新服务地址需重新填写并授权 API Key。"
                }
            }
        )
    }

    private var allowRemoteDraftBinding: Binding<Bool> {
        Binding(
            get: { draftAllowRemote },
            set: { draftAllowRemote = $0 }
        )
    }

    var body: some View {
        @Bindable var s = store
        Section("API 连接配置") {
            Picker("AI 服务", selection: providerDraftBinding) {
                ForEach(AIPreset.all, id: \.id) { p in
                    Text(p.label).tag(p.id)
                }
            }
            .pickerStyle(.navigationLink)

            if draftProvider == "custom" {
                TextField("API 地址 (Base URL)", text: $draftBaseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: draftBaseURL) { oldValue, newValue in
                        if AIEndpointPolicy.origin(oldValue) != AIEndpointPolicy.origin(newValue) {
                            draftAllowRemote = false
                            feedbackTone = .info
                            testMessage = "服务地址草稿已变更，保存后需重新授权并使用新服务对应的 API Key。"
                        }
                    }
                TextField("模型名称", text: $draftModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            SecureField("输入 API Key", text: $apiKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("ai_api_key_field")

            if store.hasAPIKey {
                LabeledContent("已保存密钥", value: store.maskedAPIKey)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }

            if AISettingsStore.isLocalEndpoint(draftBaseURL) {
                Text("当前为局域网/本机地址：仅连接你填写的私有模型，首次连接时 iOS 可能询问「本地网络」权限。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            } else {
                Toggle("我同意将脱敏后的单据文字发送给该服务（文字将离开本机，不上传原图）", isOn: allowRemoteDraftBinding)
                    .font(.caption)
            }

            Toggle("扫描后自动用 AI 补充提取", isOn: $s.autoExtractOnScan)
                .font(.subheadline)

            Button(action: saveConfiguration) {
                Text("保存配置")
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ai_save_config_button")

            Button(action: runTest) {
                Text(testing ? "测试中…" : "测试连接")
                    .foregroundStyle(AppTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(testing)

            if store.hasAPIKey {
                Button(role: .destructive, action: clearSavedKey) {
                    Text("清除已保存的 Key")
                        .foregroundStyle(AppTheme.abnormal)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let testMessage {
                Text(testMessage)
                    .font(.caption)
                    .foregroundStyle(feedbackTone.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !store.isAPIReady {
                Text("当前已保存的 AI 配置尚未生效。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
        .onDisappear {
            testTask?.cancel()
            testing = false
        }
    }

    private func saveConfiguration() {
        let trimmedBase = draftBaseURL.trimmingCharacters(in: .whitespaces)
        let trimmedModel = draftModel.trimmingCharacters(in: .whitespaces)
        guard AIEndpointPolicy.origin(trimmedBase) != nil else {
            feedbackTone = .error
            testMessage = "请填写有效的 API 地址（公网/远程服务须使用 HTTPS，仅本机或局域网地址可用 HTTP）"
            return
        }
        guard !trimmedModel.isEmpty else {
            feedbackTone = .error
            testMessage = "请填写模型名称"
            return
        }

        let originChanged = AIEndpointPolicy.origin(store.baseURL) != AIEndpointPolicy.origin(trimmedBase)
        store.provider = draftProvider
        store.baseURL = trimmedBase
        store.model = trimmedModel
        store.allowRemote = draftAllowRemote

        let pendingKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingKey.isEmpty {
            guard store.saveAPIKey(pendingKey) else {
                feedbackTone = .error
                testMessage = "钥匙串保存失败，请解锁设备后重试"
                return
            }
            apiKeyInput = ""
        }

        draftBaseURL = store.baseURL
        draftModel = store.model
        if store.isAPIReady {
            feedbackTone = .success
            testMessage = pendingKey.isEmpty ? "配置已保存" : "配置与 API Key 已保存到本机钥匙串（\(store.maskedAPIKey)）"
        } else if originChanged {
            feedbackTone = .info
            testMessage = "配置已保存；服务地址已变更，需填写新服务对应的 API Key 并勾选授权后启用。"
        } else {
            feedbackTone = .info
            testMessage = "配置已保存"
        }
    }

    private func clearSavedKey() {
        store.clearAPIKey()
        apiKeyInput = ""
        feedbackTone = .info
        testMessage = "已清除本机保存的 API Key"
    }

    private func runTest() {
        let base = draftBaseURL.trimmingCharacters(in: .whitespaces)
        let mdl = draftModel.trimmingCharacters(in: .whitespaces)
        let allow = draftAllowRemote
        let pending = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftOrigin = AIEndpointPolicy.origin(base)
        let sameOriginAsSaved = draftOrigin != nil && draftOrigin == AIEndpointPolicy.origin(store.baseURL)
        let keyToTest = pending.isEmpty ? (sameOriginAsSaved ? store.apiKey : "") : pending

        testTask?.cancel()
        testing = true
        testMessage = nil
        testTask = Task { @MainActor in
            do {
                let ms = try await AIService().testConnection(
                    baseURL: base, model: mdl,
                    apiKey: keyToTest, allowRemote: allow
                )
                guard !Task.isCancelled else { return }
                feedbackTone = .success
                testMessage = "连接成功（\(mdl)，耗时 \(ms) ms），保存配置后生效"
            } catch {
                guard !Task.isCancelled else { return }
                feedbackTone = .error
                testMessage = error.localizedDescription
            }
            testing = false
        }
    }
}

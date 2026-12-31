import SwiftUI
import UIKit

/// 免 API Key 的「AI App 接力识别」窗口:
/// ① 核对编辑内容并明确授权复制提取指令 → ② 跳转 Kimi/ChatGPT/豆包或系统分享粘贴发送 → ③ 复制回复回来粘贴导入。
struct ExternalAIAssistSheet: View {
    let reviewText: String
    let buildOutboundText: (String) -> String
    let onImportJSON: (String) throws -> Int
    let onDone: () -> Void

    @Environment(AppState.self) private var state
    @State private var copied = false
    @State private var reviewed = false
    @State private var editablePrompt: String
    @State private var installed: [ExternalAIBridgeService.InstalledApp] = []
    @State private var showShare = false
    @State private var pasteError: String?

    init(reviewText: String, buildOutboundText: @escaping (String) -> String,
         onImportJSON: @escaping (String) throws -> Int, onDone: @escaping () -> Void) {
        self.reviewText = reviewText
        self.buildOutboundText = buildOutboundText
        _editablePrompt = State(initialValue: reviewText)
        self.onImportJSON = onImportJSON
        self.onDone = onDone
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stepCard(
                        number: "1",
                        title: "核对待发送的单据文字",
                        desc: "已尝试隐藏姓名、电话等隐私，但仍可能遗漏，请删去不想发送的内容；发送文本会附带提取格式说明。"
                    ) {
                        TextEditor(text: $editablePrompt)
                            .font(.subheadline)
                            .frame(minHeight: 160)
                            .accessibilityLabel("将发送给外部 AI 的单据文字，可编辑")
                        Toggle("我已核对，允许复制或分享以上内容", isOn: $reviewed)
                            .font(.caption)
                        Button {
                            copyReviewedPrompt()
                        } label: {
                            Label(copied ? "重新复制" : "确认并复制", systemImage: "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.primary)
                        .disabled(!reviewed)
                    }

                    stepCard(
                        number: "2",
                        title: "打开你的 AI App，粘贴并发送",
                        desc: "使用本机已安装的 AI App，或改用系统分享发送。"
                    ) {
                        if installed.isEmpty {
                            Text("未检测到常见 AI App 的直达入口，可手动切换 App 粘贴。")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(installed) { app in
                                    Button {
                                        copyReviewedPrompt()
                                        ExternalAIBridgeService.open(app)
                                    } label: {
                                        Label("打开 \(app.name)", systemImage: "arrow.up.forward.app")
                                            .font(.subheadline.weight(.medium))
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(AppTheme.primary)
                                    .disabled(!reviewed)
                                }
                            }
                        }
                        Button {
                            guard ExternalAIBridgeService.isAvailable else { return }
                            showShare = true
                        } label: {
                            Label("通过系统分享发送给 AI App…", systemImage: "square.and.arrow.up")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.primary)
                        .disabled(!reviewed)
                    }

                    stepCard(
                        number: "3",
                        title: "复制 AI 的回复，回到这里粘贴",
                        desc: "在 AI App 里复制完整回复后，回到本页粘贴导入。"
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let pasteError {
                                Text(pasteError)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.abnormal)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("external_ai_paste_error")
                            }
                            PasteButton(payloadType: String.self) { strings in
                                importText(strings.first)
                            }
                            .labelStyle(.titleAndIcon)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .tint(AppTheme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.bg)
            .navigationTitle("用手机 AI App 帮看")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDone)
                }
            }
            .onAppear {
                installed = ExternalAIBridgeService.installedApps()
            }
            .onChange(of: editablePrompt) { _, _ in reviewed = false; copied = false }
            .toast($state.toastMessage)
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [buildOutboundText(editablePrompt)])
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private func copyReviewedPrompt() {
        guard ExternalAIBridgeService.isAvailable, reviewed else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: buildOutboundText(editablePrompt)]], options: [
            .localOnly: true, .expirationDate: Date().addingTimeInterval(300)
        ])
        copied = true
        state.toastMessage = "已复制，剪贴板内容将在 5 分钟后过期"
    }

    private func stepCard<Content: View>(
        number: String, title: String, desc: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(number)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.primary)
                    .lineLimit(1)
                    .padding(4)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(AppTheme.primarySoft, in: Circle())
                Text(title).font(.subheadline.weight(.semibold))
            }
            Text(desc).font(.caption).foregroundStyle(AppTheme.secondary)
            content()
        }
        .padding(14)
        .appCardBackground(cornerRadius: 14)
    }

    private func importText(_ raw: String?) {
        guard ExternalAIBridgeService.isAvailable else { return }
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pasteError = "剪贴板是空的，请先在 AI App 中复制它的回复"
            return
        }
        do {
            let count = try onImportJSON(raw)
            pasteError = nil
            state.toastMessage = "已从 AI App 导入 \(count) 项候选，请核对确认"
            onDone()
        } catch {
            pasteError = "导入未完成：\(error.localizedDescription)。请检查回复内容后重试。"
        }
    }
}

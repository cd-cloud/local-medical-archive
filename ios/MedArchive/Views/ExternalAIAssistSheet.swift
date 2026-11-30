import SwiftUI
import UIKit

/// 免 API Key 的「AI App 接力识别」窗口:
/// ① 自动脱敏并复制提取指令 → ② 跳转 Kimi/ChatGPT/豆包或系统分享粘贴发送 → ③ 复制回复回来点「粘贴并填入」。
struct ExternalAIAssistSheet: View {
    let promptText: String
    let onImportJSON: (String) throws -> Int
    let onDone: () -> Void

    @Environment(AppState.self) private var state
    @State private var copied = false
    @State private var didAutoCopy = false
    @State private var installed: [ExternalAIBridgeService.InstalledApp] = []
    @State private var showShare = false
    @State private var pasteError: String?
    @State private var showPreview = false

    init(promptText: String, onImportJSON: @escaping (String) throws -> Int, onDone: @escaping () -> Void) {
        self.promptText = promptText
        self.onImportJSON = onImportJSON
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stepCard(
                        number: "1",
                        title: copied ? "已自动复制脱敏后的提取指令" : "复制提取指令",
                        desc: "患者姓名、身份证号、手机号、病历号/条码号已自动打码，仅保留指标、数值与费用。"
                    ) {
                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = promptText
                                copied = true
                                state.toastMessage = "已重新复制到剪贴板"
                            } label: {
                                Label("重新复制", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(showPreview ? "收起内容" : "查看发送内容") {
                                showPreview.toggle()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(AppTheme.primary)
                        }
                        if showPreview {
                            ScrollView {
                                Text(promptText)
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 160)
                            .padding(8)
                            .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    stepCard(
                        number: "2",
                        title: "打开你的 AI App，粘贴并发送",
                        desc: "使用你自己已订阅的 AI App（消耗会员额度，无需 API Key）。"
                    ) {
                        if installed.isEmpty {
                            Text("未检测到常见 AI App 的直达协议，可点下方「系统分享」或手动切到任意 AI App 粘贴。")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(installed) { app in
                                    Button {
                                        UIPasteboard.general.string = promptText
                                        ExternalAIBridgeService.open(app)
                                    } label: {
                                        Label("打开 \(app.name)", systemImage: "arrow.up.forward.app")
                                            .font(.subheadline.weight(.medium))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                        Button {
                            showShare = true
                        } label: {
                            Label("通过系统分享发送给 AI App…", systemImage: "square.and.arrow.up")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    stepCard(
                        number: "3",
                        title: "复制 AI 的回复，回到这里粘贴",
                        desc: "在 AI App 里长按它的完整回复点「复制」，切回本窗口后点击下方按钮（跳出去期间此窗口会为你保留）。"
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let pasteError {
                                Text(pasteError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            PasteButton(payloadType: String.self) { strings in
                                importText(strings.first)
                            }
                            .labelStyle(.titleAndIcon)
                            .buttonBorderShape(.roundedRectangle(radius: 12))
                            .tint(AppTheme.primary)
                            .frame(maxWidth: .infinity, alignment: .center)

                            Button {
                                importText(UIPasteboard.general.string)
                            } label: {
                                Text("或点这里从剪贴板读取")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.bg)
            .navigationTitle("用 AI App 识别（免 Key）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDone)
                }
            }
            .onAppear {
                state.isExternalAIAssistActive = true
                installed = ExternalAIBridgeService.installedApps()
                if !didAutoCopy {
                    UIPasteboard.general.string = promptText
                    copied = true
                    didAutoCopy = true
                }
            }
            .onDisappear {
                state.isExternalAIAssistActive = false
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [promptText])
            }
        }
    }

    private func stepCard<Content: View>(
        number: String, title: String, desc: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(number)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(AppTheme.primary, in: Circle())
                Text(title).font(.subheadline.weight(.semibold))
            }
            Text(desc).font(.caption).foregroundStyle(AppTheme.secondary)
            content()
        }
        .padding(14)
        .appCardBackground(cornerRadius: 14)
    }

    private func importText(_ raw: String?) {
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
            pasteError = "未能识别出有效的 JSON 结果。请复制 AI 回复中包含 { ... } 的完整内容后再试。"
        }
    }
}

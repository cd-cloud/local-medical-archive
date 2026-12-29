import SwiftUI
import UIKit

/// 微信聊天导入指引：可独立以 sheet 弹出，也可内联在录入面板/加文件菜单同一容器内切换（传 `onClose` 时关闭指引只切回外层菜单）
struct WeChatImportGuideSheet: View {
    let onPickSavedFiles: () -> Void
    var onReturnFromWeChat: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var openWeChatFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("微信里的文件分享过来，只存在这台手机上，不上传云端。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 8) {
                        Label("已保存到「文件」App 的微信文件", systemImage: "folder.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                        Text("微信「保存到文件」的内容可多选导入，不受 10 个限制。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            onPickSavedFiles()
                        } label: {
                            Text("从「文件」App 选择")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.primary)
                        .accessibilityIdentifier("wechat_guide_pick_files")
                    }
                    .padding(14)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        Label("微信里直接分享", systemImage: "paperplane.fill")
                            .font(.headline)
                            .foregroundStyle(AppTheme.primary)

                        stepRow(1, "微信聊天里点开文件（PDF 先等下载完），点右上角「…」")
                        stepRow(2, "选「用其他应用打开」（图片点分享箭头或「分享」）")
                        stepRow(3, "选「存入就诊档案」（部分位置显示「就诊档案」）")

                        Text("找不到就往右滑点「更多」。微信一次最多分享 10 个文件，超过 10 个分两批分享。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            openWeChat()
                        } label: {
                            Label("打开微信去分享", systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.primary)
                        .accessibilityIdentifier("wechat_guide_open_wechat")

                        if openWeChatFailed {
                            Text("未能自动打开微信，请手动切到微信按上面步骤分享")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                                .accessibilityIdentifier("wechat_guide_open_failed_hint")
                        }
                    }
                    .padding(14)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(16)
            }
            .background(AppTheme.bg)
            .navigationTitle("从微信聊天导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if let onClose {
                            onClose()
                        } else {
                            dismiss()
                        }
                    }
                    .accessibilityIdentifier("wechat_guide_close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    returnToArchive()
                } label: {
                    Label("发好了，回到就诊档案", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.primary)
                .accessibilityIdentifier("wechat_guide_back_to_app")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.surface)
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(AppTheme.primary)
                .lineLimit(1)
                .padding(4)
                .frame(minWidth: 22, minHeight: 22)
                .background(AppTheme.primarySoft, in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(AppTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func openWeChat() {
        guard let url = URL(string: "weixin://"), UIApplication.shared.canOpenURL(url) else {
            openWeChatFailed = true
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private func returnToArchive() {
        if let onReturnFromWeChat {
            onReturnFromWeChat()
        } else {
            dismiss()
        }
        state.reviewInboxOpenToken &+= 1
    }
}

import SwiftUI
import UIKit

/// 微信聊天导入指引：iOS 沙盒不允许第三方 App 直接浏览微信聊天记录，给出最短可行的「微信内分享直达」与「文件 App 多选」两条路径
struct WeChatImportGuideSheet: View {
    let onPickSavedFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var openWeChatFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("iPhone 不允许其他 App 直接读取微信聊天记录，所以在微信里直接分享过来最快。")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 12) {
                        Label("微信里直接分享（推荐）", systemImage: "paperplane.fill")
                            .font(.headline)
                            .foregroundStyle(AppTheme.primary)

                        stepRow(1, "微信聊天里点开 PDF 或图片（PDF 先等下载完），点右上角「…」")
                        stepRow(2, "文件选「用其他应用打开」；图片点分享箭头或「分享」")
                        stepRow(3, "在列表里选「存入就诊档案」（部分位置显示为「就诊档案」）")

                        Text("列表里没看到就往右滑点「更多」。微信一次最多分享 10 个文件，超过 10 个分两批分享即可；分享后原件会先存进「待整理文件」，可直接按分组添加到就诊，也可稍后核对指标。")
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

                    VStack(alignment: .leading, spacing: 10) {
                        Label("已保存到「文件」App 的微信文件", systemImage: "folder.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                        Text("若已在微信里点过「… → 保存到文件」，可直接多选导入（支持 PDF 和图片）。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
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
                }
                .padding(16)
            }
            .background(AppTheme.bg)
            .navigationTitle("从微信聊天导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("wechat_guide_close")
                }
            }
        }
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
}

import SwiftUI

/// 点击中间「+」弹出的傻瓜式录入面板：1 个超大主按钮（拍照）+ 2 个轻量按钮（相册 / PDF）
struct QuickCaptureSheet: View {
    let memberName: String
    let onScan: () -> Void
    let onPhotos: () -> Void
    let onPDF: () -> Void
    let onManualVisit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showWeChatGuide = false
    @State private var pendingWeChatFiles = false

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            ZStack {
                VStack(spacing: 4) {
                    Text("添加就诊或单据")
                        .font(.headline)
                    if !memberName.isEmpty {
                        Text("将保存到「\(memberName)」的本机档案")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭添加面板")
                    .accessibilityIdentifier("close_capture_sheet")
                }
            }
            .padding(.top, 14)

            Button(action: onScan) {
                HStack(spacing: 12) {
                    Image(systemName: "doc.viewfinder.fill")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("拍照扫描单据")
                            .font(.headline)
                        Text("自动拉直去阴影，支持连拍多页")
                            .font(.caption)
                            .opacity(0.88)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(AppTheme.onPrimary)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                Button(action: onPhotos) {
                    Label("从相册选图", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                }
                .buttonStyle(.plain)

                Button(action: onPDF) {
                    Label("从文件导入", systemImage: "folder.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                }
                .buttonStyle(.plain)
            }

            Button {
                showWeChatGuide = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "message.fill")
                        .font(.title3)
                        .foregroundStyle(AppTheme.primary)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("从微信聊天导入")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                        Text("微信里直接分享过来，或选已存到文件的 PDF/图片")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.line.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open_wechat_guide_from_capture")

            Button(action: onManualVisit) {
                Label("添加就诊 / 检查检验", systemImage: "calendar.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("add_manual_visit")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        }
        .background(AppTheme.bg)
        .sheet(isPresented: $showWeChatGuide, onDismiss: {
            if pendingWeChatFiles {
                pendingWeChatFiles = false
                onPDF()
            }
        }) {
            WeChatImportGuideSheet(onPickSavedFiles: {
                pendingWeChatFiles = true
                showWeChatGuide = false
            })
        }
    }
}

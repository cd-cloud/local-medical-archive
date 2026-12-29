import SwiftUI

/// 点击底部「+」弹出的录入面板：首行并列「拍照存文件」与「记一次就诊」，下方为相册、文件与微信导入入口；微信指引在同一弹窗内原地切换
struct QuickCaptureSheet: View {
    let memberName: String
    let onScan: () -> Void
    let onPhotos: () -> Void
    let onPDF: () -> Void
    let onManualVisit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showWeChatGuide = false

    var body: some View {
        Group {
            if showWeChatGuide {
                WeChatImportGuideSheet(
                    onPickSavedFiles: { onPDF() },
                    onReturnFromWeChat: {
                        showWeChatGuide = false
                        dismiss()
                    },
                    onClose: { showWeChatGuide = false }
                )
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 8) {
                            Color.clear
                                .frame(width: 44, height: 44)
                            VStack(spacing: 4) {
                                Text("添加就诊或单据")
                                    .font(.headline)
                                if !memberName.isEmpty {
                                    Text("将保存到「\(memberName)」的本机档案")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            Button {
                                dismiss()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title3)
                                    .dynamicTypeSize(.large)
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭添加面板")
                            .accessibilityIdentifier("close_capture_sheet")
                        }
                        .padding(.top, 14)

                        if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                            HStack(alignment: .top, spacing: 12) {
                                Button(action: onScan) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "doc.viewfinder.fill")
                                            .font(.title2)
                                            .dynamicTypeSize(.large)
                                        Text("拍照存文件")
                                            .font(.headline)
                                            .lineLimit(2)
                                            .minimumScaleFactor(0.8)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.onPrimary)
                                .accessibilityIdentifier("capture_scan_entry")

                                Button(action: onManualVisit) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "calendar.badge.plus")
                                            .font(.title2)
                                            .dynamicTypeSize(.large)
                                        Text("记一次就诊")
                                            .font(.headline)
                                            .lineLimit(2)
                                            .minimumScaleFactor(0.8)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppTheme.primary.opacity(0.35), lineWidth: 1))
                                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.primary)
                                .accessibilityIdentifier("add_manual_visit")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            HStack(spacing: 12) {
                                Button(action: onScan) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "doc.viewfinder.fill")
                                            .font(.title2)
                                        Text("拍照存文件")
                                            .font(.headline)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.onPrimary)
                                .accessibilityIdentifier("capture_scan_entry")

                                Button(action: onManualVisit) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "calendar.badge.plus")
                                            .font(.title2)
                                        Text("记一次就诊")
                                            .font(.headline)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppTheme.primary.opacity(0.35), lineWidth: 1))
                                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(AppTheme.primary)
                                .accessibilityIdentifier("add_manual_visit")
                            }
                        }

                        if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                            VStack(spacing: 12) {
                                Button(action: onPhotos) {
                                    Label("从相册选图", systemImage: "photo.on.rectangle")
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(2)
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
                                        .lineLimit(2)
                                        .foregroundStyle(AppTheme.ink)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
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

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .background(AppTheme.bg)
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }
}

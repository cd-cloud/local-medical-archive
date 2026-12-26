import SwiftUI

/// 点击中间「+」弹出的傻瓜式录入面板：1 个超大主按钮（拍照）+ 2 个轻量按钮（相册 / PDF）
struct QuickCaptureSheet: View {
    let memberName: String
    let onScan: () -> Void
    let onPhotos: () -> Void
    let onPDF: () -> Void
    let onManualVisit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showWeChatGuide = false
    @State private var pendingWeChatFiles = false

    var body: some View {
        Group {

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
                            Text("拉直去阴影 · 支持连拍")
                                .font(.caption2)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .opacity(0.9)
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
                            Text("门诊/检查/体检先记一句")
                                .font(.caption2)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .opacity(0.9)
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
                            Text("拉直去阴影 · 支持连拍")
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .opacity(0.9)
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
                            Text("门诊/检查/体检先记一句")
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .opacity(0.9)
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
        .sheet(isPresented: $showWeChatGuide, onDismiss: {
            if pendingWeChatFiles {
                pendingWeChatFiles = false
                onPDF()
            }
        }) {
            WeChatImportGuideSheet(onPickSavedFiles: {
                pendingWeChatFiles = true
                showWeChatGuide = false
            }, onReturnFromWeChat: {
                pendingWeChatFiles = false
                showWeChatGuide = false
                dismiss()
            })
        }
    
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }
}

import ImageIO
import SwiftUI
import UIKit

enum PreviewTab: Int, Identifiable {
    case image = 0
    case text = 1
    var id: Int { rawValue }
}

/// 核对页顶部缩略原件：后台线程流式解码 180px 缩略图，避免主线程读盘
struct DocumentThumbnail: View {
    let storedFileName: String
    let mimeType: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            AppTheme.surface
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: mimeType == "application/pdf" ? "doc.richtext.fill" : "doc.text.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.primary)
            }
        }
        .task(id: storedFileName) {
            guard mimeType.hasPrefix("image/") else {
                image = nil
                return
            }
            let fileName = storedFileName
            let decoded: UIImage? = await Task.detached(priority: .utility) {
                guard let data = DocumentStore().data(for: fileName),
                      let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 180,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                    return UIImage(data: data)
                }
                return UIImage(cgImage: cg)
            }.value
            if !Task.isCancelled {
                image = decoded
            }
        }
    }
}

/// 原件与识别原文同屏切换:核对错漏时无需反复开关两个弹窗,原文支持选中复制
struct DocumentComparePreview: View {
    let doc: MedicalDocument
    let initialTab: PreviewTab
    @Environment(\.dismiss) private var dismiss
    @State private var tab: PreviewTab
    @State private var originalData: Data?
    @State private var didLoadOriginal = false

    init(doc: MedicalDocument, initialTab: PreviewTab) {
        self.doc = doc
        self.initialTab = initialTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !(doc.ocrText ?? "").isEmpty {
                    Picker("查看方式", selection: $tab) {
                        Text("原件图片").tag(PreviewTab.image)
                        Text("识别原文").tag(PreviewTab.text)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                if tab == .image || (doc.ocrText ?? "").isEmpty {
                    Group {
                        if let originalData {
                            DocumentPreview(data: originalData, mimeType: doc.mimeType)
                        } else if didLoadOriginal {
                            ContentUnavailableView(
                                "无法读取原件", systemImage: "doc.questionmark",
                                description: Text("本地原件可能已被移除或损坏，可重新导入原件")
                            )
                        } else {
                            ProgressView("正在加载原件…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .padding(12)
                } else {
                    ScrollView {
                        Text(doc.ocrText ?? "")
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
            .background(AppTheme.bg)
            .navigationTitle("原件与识别对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: doc.id) {
                let stored = doc.storedFileName
                let loaded = await Task.detached(priority: .userInitiated) {
                    DocumentStore().data(for: stored)
                }.value
                guard !Task.isCancelled else { return }
                originalData = loaded
                didLoadOriginal = true
            }
        }
    }
}

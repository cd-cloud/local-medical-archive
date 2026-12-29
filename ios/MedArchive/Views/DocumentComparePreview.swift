import ImageIO
import PDFKit
import SwiftUI
import UIKit

enum PreviewTab: Int, Identifiable {
    case image = 0
    case text = 1
    var id: Int { rawValue }
}

/// 单据缩略图：后台线程解码图片或渲染 PDF 首页缩略图，多页 PDF 右下角标注页数
struct DocumentThumbnail: View {
    let storedFileName: String
    let mimeType: String
    @State private var image: UIImage?
    @State private var pdfPages = 0

    private static let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private static let pageCountCache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 300
        return c
    }()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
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
            if pdfPages > 1 {
                Text("\(pdfPages)页")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                    .padding(2)
            }
        }
        .clipped()
        .task(id: storedFileName) {
            image = nil
            pdfPages = 0
            let key = storedFileName as NSString
            if let cached = Self.imageCache.object(forKey: key) {
                image = cached
                pdfPages = Self.pageCountCache.object(forKey: key)?.intValue ?? 0
                return
            }
            let fileName = storedFileName
            let mime = mimeType
            if mime == "application/pdf" {
                let rendered: (UIImage?, Int)? = await Task.detached(priority: .utility) {
                    guard let data = DocumentStore().data(for: fileName),
                          let pdf = PDFDocument(data: data) else { return nil }
                    let thumb = pdf.page(at: 0)?.thumbnail(of: CGSize(width: 132, height: 168), for: .cropBox)
                    return (thumb, pdf.pageCount)
                }.value
                guard !Task.isCancelled else { return }
                image = rendered?.0
                pdfPages = rendered?.1 ?? 0
                if let thumb = rendered?.0 {
                    let count = rendered?.1 ?? 0
                    let cost = max(1, Int(thumb.size.width * thumb.size.height * 4))
                    Self.imageCache.setObject(thumb, forKey: key, cost: cost)
                    Self.pageCountCache.setObject(NSNumber(value: count), forKey: key)
                }
            } else if mime.hasPrefix("image/") {
                let decoded: UIImage? = await Task.detached(priority: .utility) {
                    guard let data = DocumentStore().data(for: fileName),
                          let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 180,
                    ]
                    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                    return UIImage(cgImage: cg)
                }.value
                if !Task.isCancelled {
                    image = decoded
                    pdfPages = 0
                    if let decoded {
                        let cost = max(1, Int(decoded.size.width * decoded.size.height * 4))
                        Self.imageCache.setObject(decoded, forKey: key, cost: cost)
                        Self.pageCountCache.setObject(NSNumber(value: 0), forKey: key)
                    }
                }
            } else {
                image = nil
                pdfPages = 0
            }
        }
    }
}

/// 单据与识别原文对照：顶部保留分段切换，原件解码/PDF 与首帧渲染就绪前由外层常驻单一 loader 覆盖，切换 tab 不销毁原件视图
struct DocumentComparePreview: View {
    let doc: MedicalDocument
    let initialTab: PreviewTab
    var closeOverride: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var tab: PreviewTab
    @State private var originalData: Data?
    @State private var didLoadOriginal = false
    @State private var previewReady = false

    init(doc: MedicalDocument, initialTab: PreviewTab, closeOverride: (() -> Void)? = nil) {
        self.doc = doc
        self.initialTab = initialTab
        self.closeOverride = closeOverride
        _tab = State(initialValue: initialTab)
    }

    private func closeCurrent() {
        if let closeOverride { closeOverride() } else { dismiss() }
    }

    private var showsImage: Bool {
        tab == .image || (doc.ocrText ?? "").isEmpty
    }

    private var isPreviewSettled: Bool {
        previewReady || (didLoadOriginal && originalData == nil)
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
                ZStack {
                    ZStack {
                        if let originalData {
                            DocumentPreview(
                                data: originalData, mimeType: doc.mimeType,
                                cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-compare",
                                showsInternalLoadingPlaceholder: false,
                                onFirstFrameReady: { previewReady = true }
                            )
                        } else if didLoadOriginal {
                            ContentUnavailableView(
                                "无法读取原件", systemImage: "doc.questionmark",
                                description: Text("本地原件可能已被移除或损坏，可重新导入原件")
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
                    .opacity(showsImage ? 1 : 0)
                    .allowsHitTesting(showsImage)
                    .accessibilityHidden(!showsImage)

                    ZStack {
                        AppTheme.bg
                        ProgressView("正在加载原图…")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
                    .opacity(isPreviewSettled || !showsImage ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(isPreviewSettled || !showsImage)

                    ScrollView {
                        Text(doc.ocrText ?? "")
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.bg)
                    .opacity(showsImage ? 0 : 1)
                    .allowsHitTesting(!showsImage)
                    .accessibilityHidden(showsImage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppTheme.bg)
            .navigationTitle("原件与识别对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { closeCurrent() }
                }
            }
            .task(id: doc.id) {
                let stored = doc.storedFileName
                let docID = doc.id
                previewReady = false
                let loaded = await Task.detached(priority: .userInitiated) {
                    UnlockedPDFSessionStore.data(for: docID) ?? DocumentStore().data(for: stored)
                }.value
                guard !Task.isCancelled else { return }
                originalData = loaded
                didLoadOriginal = true
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }
}

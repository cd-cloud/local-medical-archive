import ImageIO
import PDFKit
import SwiftUI
import UIKit
import VisionKit

/// VisionKit 原生文档扫描相机:自动检测纸张边缘、透视矫正、去阴影、多页连拍,输出 JPEG 数据。
/// 注意:由外层 SwiftUI .sheet 通过绑定状态负责关闭,此处不直接调用 controller.dismiss,避免弹窗状态冲突。
@MainActor
struct DocumentScannerView: UIViewControllerRepresentable {
    var onFinish: @MainActor @Sendable ([Data]) -> Void
    var onCancel: @MainActor @Sendable () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    nonisolated func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish, onCancel: onCancel) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: @MainActor @Sendable ([Data]) -> Void
        let onCancel: @MainActor @Sendable () -> Void
        private let lock = NSLock()
        private var didComplete = false

        init(onFinish: @escaping @MainActor @Sendable ([Data]) -> Void, onCancel: @escaping @MainActor @Sendable () -> Void) {
            self.onFinish = onFinish
            self.onCancel = onCancel
        }

        private func claimCompletion() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if didComplete { return false }
            didComplete = true
            return true
        }

        nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            guard claimCompletion() else { return }
            let pages: [Data] = (0..<scan.pageCount).compactMap { idx in
                autoreleasepool { scan.imageOfPage(at: idx).jpegData(compressionQuality: 0.85) }
            }
            let finish = onFinish
            Task { @MainActor in finish(pages) }
        }

        nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            guard claimCompletion() else { return }
            let cancel = onCancel
            Task { @MainActor in cancel() }
        }

        nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            guard claimCompletion() else { return }
            let cancel = onCancel
            let message = error.localizedDescription
            Task { @MainActor in
                cancel()
                PersistenceErrors.shared.message = "扫描未完成：\(message)。可改用相册或 PDF；如相机权限被拒绝，可到「我的 → 设置 → 隐私锁 → 打开系统权限设置」恢复。"
            }
        }
    }
}

@MainActor private final class NonBlockingReviewPanGestureRecognizer: UIPanGestureRecognizer {
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
}

@MainActor private final class VerticalReviewPanDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

@MainActor private func pdfHasZoomedInnerScroll(_ view: UIView) -> Bool {
    for sub in view.subviews {
        if let sv = sub as? UIScrollView, sv.zoomScale > 1.05 { return true }
        if pdfHasZoomedInnerScroll(sub) { return true }
    }
    return false
}

struct PDFKitView: UIViewRepresentable {
    let data: Data
    var paged: Bool = false
    var currentPage: Binding<Int>? = nil
    var onPageCount: ((Int) -> Void)? = nil
    var onReviewDrag: ((ViewerReviewDragEvent) -> Void)? = nil
    var bottomContentInset: CGFloat = 0
    var onReady: (() -> Void)? = nil

    @MainActor final class Coordinator: NSObject {
        var loadedData: Data?
        var currentPage: Binding<Int>?
        var onPageCount: ((Int) -> Void)?
        var onReviewDrag: ((ViewerReviewDragEvent) -> Void)?
        weak var pdfView: PDFView?
        private weak var swipePan: UIPanGestureRecognizer?
        private let swipeDelegate = VerticalReviewPanDelegate()
        private var maxTouches = 0
        private var lockState: ViewerReviewLockDecision = .wait
        private var lockTranslation: CGPoint = .zero
        private var canStartFollow = true

        func bind(_ view: PDFView) {
            NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: pdfView)
            pdfView = view
            NotificationCenter.default.addObserver(
                self, selector: #selector(handlePageChanged(_:)), name: .PDFViewPageChanged, object: view
            )
        }

        func updateSwipePan(on view: PDFView) {
            if let swipePan {
                if onReviewDrag == nil {
                    view.removeGestureRecognizer(swipePan)
                    self.swipePan = nil
                    lockState = .wait
                    maxTouches = 0
                }
                return
            }
            guard onReviewDrag != nil else { return }
            let pan = NonBlockingReviewPanGestureRecognizer(target: self, action: #selector(handleSwipePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.delegate = swipeDelegate
            view.addGestureRecognizer(pan)
            swipePan = pan
        }

        @objc private func handleSwipePan(_ pan: UIPanGestureRecognizer) {
            guard onReviewDrag != nil, let view = pdfView else {
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
                return
            }
            switch pan.state {
            case .began:
                maxTouches = max(1, pan.numberOfTouches)
                lockState = .wait
                lockTranslation = .zero
                let zoomedAtStart = (view.minScaleFactor > 0 && view.scaleFactor > view.minScaleFactor * 1.05)
                    || pdfHasZoomedInnerScroll(view)
                canStartFollow = !zoomedAtStart
            case .changed:
                maxTouches = max(maxTouches, pan.numberOfTouches)
                guard lockState != .passThrough else { return }
                if lockState == .follow {
                    if pan.numberOfTouches > 1 {
                        lockState = .passThrough
                        onReviewDrag?(.cancelled)
                    } else {
                        let t = pan.translation(in: view)
                        onReviewDrag?(.changed(deltaY: t.y - lockTranslation.y))
                    }
                    return
                }
                let t = pan.translation(in: view)
                let zoomed = (view.minScaleFactor > 0 && view.scaleFactor > view.minScaleFactor * 1.05)
                    || pdfHasZoomedInnerScroll(view)
                let decision = ViewerReviewSwipe.directionLock(
                    translation: t,
                    maxTouches: maxTouches,
                    zoomScale: (canStartFollow && !zoomed) ? 1 : 2,
                    atBottom: true
                )
                if decision == .follow {
                    lockState = .follow
                    lockTranslation = t
                    onReviewDrag?(.followBegan)
                } else if decision == .passThrough {
                    lockState = .passThrough
                }
            case .ended:
                if lockState == .follow {
                    let v = pan.velocity(in: view)
                    onReviewDrag?(.ended(velocityY: v.y))
                }
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
            default:
                if lockState == .follow {
                    onReviewDrag?(.cancelled)
                }
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
            }
        }

        @objc private func handlePageChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView,
                  let doc = view.document, let page = view.currentPage else { return }
            let idx = doc.index(for: page) + 1
            if currentPage?.wrappedValue != idx {
                currentPage?.wrappedValue = idx
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor.systemGroupedBackground
        view.autoScales = true
        if paged {
            view.displayMode = .singlePage
            view.displayDirection = .horizontal
            view.usePageViewController(true, withViewOptions: nil)
        }
        let doc = PDFDocument(data: data)
        view.document = doc
        context.coordinator.loadedData = data
        context.coordinator.currentPage = currentPage
        context.coordinator.onPageCount = onPageCount
        context.coordinator.onReviewDrag = onReviewDrag
        context.coordinator.bind(view)
        context.coordinator.updateSwipePan(on: view)
        if let count = doc?.pageCount {
            DispatchQueue.main.async { onPageCount?(count) }
        }
        Task { @MainActor in
            view.layoutIfNeeded()
            Self.applyBottomInset(to: view, inset: bottomContentInset)
            onReady?()
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.currentPage = currentPage
        context.coordinator.onPageCount = onPageCount
        context.coordinator.onReviewDrag = onReviewDrag
        context.coordinator.updateSwipePan(on: uiView)
        // 直接比较原始 Data，避免每次 SwiftUI 刷新都在主线程调 dataRepresentation() 重序列化整份 PDF
        if context.coordinator.loadedData != data {
            let doc = PDFDocument(data: data)
            uiView.document = doc
            context.coordinator.loadedData = data
            if let count = doc?.pageCount { onPageCount?(count) }
            Task { @MainActor in
                uiView.layoutIfNeeded()
                Self.applyBottomInset(to: uiView, inset: bottomContentInset)
                onReady?()
            }
        } else {
            Self.applyBottomInset(to: uiView, inset: bottomContentInset)
        }
        if paged, let currentPage, let doc = uiView.document, !doc.isLocked, doc.pageCount > 0 {
            let target = min(max(currentPage.wrappedValue - 1, 0), doc.pageCount - 1)
            if let current = uiView.currentPage ?? doc.page(at: 0),
               doc.index(for: current) != target, let page = doc.page(at: target) {
                uiView.go(to: page)
            }
        }
    }

    private static func applyBottomInset(to view: UIView, inset: CGFloat) {
        guard inset > 0 else { return }
        for sub in view.subviews {
            if let scroll = sub as? UIScrollView {
                if abs(scroll.contentInset.bottom - inset) > 0.5 {
                    var contentInset = scroll.contentInset
                    contentInset.bottom = inset
                    scroll.contentInset = contentInset
                }
                if abs(scroll.verticalScrollIndicatorInsets.bottom - inset) > 0.5 {
                    var indicatorInsets = scroll.verticalScrollIndicatorInsets
                    indicatorInsets.bottom = inset
                    scroll.verticalScrollIndicatorInsets = indicatorInsets
                }
            } else {
                applyBottomInset(to: sub, inset: inset)
            }
        }
    }
}

extension UIImage {
    /// 顺时针旋转 90° 并交换宽高，保证缩放查看器的比例适配不受 transform 影响
    nonisolated func rotatedClockwise90() -> UIImage? {
        let size = CGSize(width: self.size.width * scale, height: self.size.height * scale)
        let target = CGSize(width: size.height, height: size.width)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            ctx.cgContext.translateBy(x: target.width / 2, y: target.height / 2)
            ctx.cgContext.rotate(by: .pi / 2)
            ctx.cgContext.translateBy(x: -size.width / 2, y: -size.height / 2)
            draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered
    }
}

/// 支持双指捏合缩放与双击放大/复原的原件图片查看器；fitWidth 用于长图按宽铺满后上下滑动阅读
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    var fitWidth: Bool = false
    var onReviewDrag: ((ViewerReviewDragEvent) -> Void)? = nil
    var bottomContentInset: CGFloat = 0

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 5.0
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear
        scroll.contentInsetAdjustmentBehavior = .never
        let initialBottomInset = fitWidth ? bottomContentInset : 0
        scroll.contentInset.bottom = initialBottomInset
        scroll.verticalScrollIndicatorInsets.bottom = initialBottomInset

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        context.coordinator.imageView = imageView
        context.coordinator.onReviewDrag = onReviewDrag
        context.coordinator.applyHeightConstraint(on: scroll, fitWidth: fitWidth, image: image)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        scroll.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        return scroll
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onReviewDrag = onReviewDrag
        let targetBottomInset = fitWidth ? bottomContentInset : 0
        if abs(uiView.contentInset.bottom - targetBottomInset) > 0.5 {
            uiView.contentInset.bottom = targetBottomInset
            uiView.verticalScrollIndicatorInsets.bottom = targetBottomInset
        }
        let imageChanged = context.coordinator.imageView?.image !== image
        let modeChanged = context.coordinator.fitWidth != fitWidth
        if imageChanged {
            context.coordinator.imageView?.image = image
        }
        if imageChanged || modeChanged {
            context.coordinator.applyHeightConstraint(on: uiView, fitWidth: fitWidth, image: image)
            uiView.setZoomScale(1.0, animated: false)
            uiView.contentOffset = .zero
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(fitWidth: fitWidth) }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        var fitWidth: Bool
        var onReviewDrag: ((ViewerReviewDragEvent) -> Void)?
        private var heightConstraint: NSLayoutConstraint?
        private var maxTouches = 0
        private var lockState: ViewerReviewLockDecision = .wait
        private var lockTranslation: CGPoint = .zero
        private var canStartFollow = false

        init(fitWidth: Bool) {
            self.fitWidth = fitWidth
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            guard onReviewDrag != nil, let scroll = pan.view as? UIScrollView else {
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
                return
            }
            let atBottomNow = ViewerReviewSwipe.isAtBottom(
                contentOffsetY: scroll.contentOffset.y,
                contentHeight: scroll.contentSize.height,
                viewportHeight: scroll.bounds.height,
                topInset: scroll.contentInset.top,
                bottomInset: scroll.contentInset.bottom
            )
            switch pan.state {
            case .began:
                maxTouches = max(1, pan.numberOfTouches)
                lockState = .wait
                lockTranslation = .zero
                canStartFollow = atBottomNow
            case .changed:
                maxTouches = max(maxTouches, pan.numberOfTouches)
                guard lockState != .passThrough else { return }
                if lockState == .follow {
                    if pan.numberOfTouches > 1 {
                        lockState = .passThrough
                        onReviewDrag?(.cancelled)
                    } else {
                        let t = pan.translation(in: scroll)
                        onReviewDrag?(.changed(deltaY: t.y - lockTranslation.y))
                    }
                    return
                }
                let t = pan.translation(in: scroll)
                let decision = ViewerReviewSwipe.directionLock(
                    translation: t,
                    maxTouches: maxTouches,
                    zoomScale: scroll.zoomScale,
                    atBottom: canStartFollow && atBottomNow
                )
                if decision == .follow {
                    lockState = .follow
                    lockTranslation = t
                    onReviewDrag?(.followBegan)
                } else if decision == .passThrough {
                    lockState = .passThrough
                }
            case .ended:
                if lockState == .follow {
                    let v = pan.velocity(in: scroll)
                    onReviewDrag?(.ended(velocityY: v.y))
                }
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
            default:
                if lockState == .follow {
                    onReviewDrag?(.cancelled)
                }
                maxTouches = 0
                lockState = .wait
                canStartFollow = false
            }
        }

        func applyHeightConstraint(on scroll: UIScrollView, fitWidth: Bool, image: UIImage) {
            self.fitWidth = fitWidth
            guard let imageView else { return }
            heightConstraint?.isActive = false
            let next: NSLayoutConstraint
            if fitWidth, image.size.width > 0 {
                let ratio = image.size.height / image.size.width
                next = imageView.heightAnchor.constraint(equalTo: imageView.widthAnchor, multiplier: max(ratio, 0.1))
            } else {
                next = imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
            }
            next.isActive = true
            heightConstraint = next
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.05 {
                scroll.setZoomScale(1.0, animated: true)
            } else {
                let pt = gesture.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                let rect = CGRect(x: pt.x - size.width / 2, y: pt.y - size.height / 2, width: size.width, height: size.height)
                scroll.zoom(to: rect, animated: true)
            }
        }
    }
}

struct DocumentPreview: View {
    let data: Data?
    let mimeType: String
    var pagedPDF: Bool = false
    var currentPDFPage: Binding<Int>? = nil
    var onPDFPageCount: ((Int) -> Void)? = nil
    var overrideImage: UIImage? = nil
    var cacheKey: String = ""
    var maxPreviewPixelSize: Int = 2200
    var longImageFitWidth: Bool = false
    var cornerRadius: CGFloat = 12
    var onReviewDrag: ((ViewerReviewDragEvent) -> Void)? = nil
    var onLongImageDetected: ((Bool) -> Void)? = nil
    var showsInternalLoadingPlaceholder: Bool = true
    var onFirstFrameReady: (() -> Void)? = nil
    var bottomContentInset: CGFloat = 0

    @State private var loadedKey: String?
    @State private var decodedImage: UIImage?
    @State private var decodeFailed = false
    @State private var isLockedPDF = false

    /// 仅采样首/中/尾少量字节与长度作为任务标识，绝不把几 MB 原图 Data 放进 `.task(id:)` 全量哈希比对
    private var contentKey: String {
        if !cacheKey.isEmpty { return cacheKey }
        guard let data else { return "nil-\(mimeType)" }
        var hasher = Hasher()
        hasher.combine(data.count)
        hasher.combine(mimeType)
        data.withUnsafeBytes { buf in
            let n = buf.count
            for offset in [0, n / 2, max(0, n - 16)] where n - offset >= 16 {
                hasher.combine(buf.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                hasher.combine(buf.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
            }
        }
        return "\(mimeType)-\(data.count)-\(hasher.finalize())"
    }

    /// 在后台线程按预览所需分辨率降采样并强制解码位图，避免 1200 万/4800 万像素原图在连翻多张时撑爆内存或在主线程卡顿
    nonisolated static func decodePreviewImage(from data: Data, maxPixelSize: Int) -> UIImage? {
        autoreleasepool {
            if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    let w = cg.width, h = cg.height
                    let colorSpace = cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
                    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
                    if let ctx = CGContext(
                        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: colorSpace, bitmapInfo: bitmapInfo
                    ) {
                        ctx.interpolationQuality = .high
                        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                        if let rendered = ctx.makeImage() {
                            return UIImage(cgImage: rendered)
                        }
                    }
                    return UIImage(cgImage: cg)
                }
            }
            return UIImage(data: data)
        }
    }

    nonisolated private static func isLongImageByHeader(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let wNum = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let hNum = props[kCGImagePropertyPixelHeight] as? NSNumber,
              wNum.doubleValue > 0 else { return false }
        return hNum.doubleValue / wNum.doubleValue > 1.9
    }

    var body: some View {
        let key = contentKey
        Group {
            if let data {
                if mimeType == "application/pdf" {
                    if loadedKey != key {
                        if showsInternalLoadingPlaceholder {
                            ProgressView("正在加载 PDF…")
                        } else {
                            AppTheme.bg
                        }
                    } else if isLockedPDF {
                        ContentUnavailableView(
                            "PDF 已加密", systemImage: "lock.doc.fill",
                            description: Text("请先输入打开密码解锁后查看")
                        )
                    } else {
                        PDFKitView(
                            data: data, paged: pagedPDF, currentPage: currentPDFPage,
                            onPageCount: onPDFPageCount, onReviewDrag: onReviewDrag,
                            bottomContentInset: bottomContentInset,
                            onReady: { onFirstFrameReady?() }
                        )
                    }
                } else if let image = overrideImage ?? (loadedKey == key ? decodedImage : nil) {
                    let isLong = image.size.width > 0 && (image.size.height / image.size.width) > 1.9
                    let fitWidth = longImageFitWidth && isLong
                    ZoomableImageView(
                        image: image, fitWidth: fitWidth, onReviewDrag: onReviewDrag,
                        bottomContentInset: fitWidth ? bottomContentInset : 0
                    )
                } else if loadedKey == key && decodeFailed {
                    ContentUnavailableView("暂不支持预览此格式", systemImage: "doc.questionmark")
                } else {
                    if showsInternalLoadingPlaceholder {
                        ProgressView("正在加载图片…")
                    } else {
                        AppTheme.bg
                    }
                }
            } else {
                ContentUnavailableView("原件读取失败", systemImage: "exclamationmark.triangle")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.bg)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: key) {
            decodeFailed = false
            guard let data else {
                loadedKey = key
                decodedImage = nil
                decodeFailed = true
                onLongImageDetected?(false)
                await Task.yield()
                guard !Task.isCancelled else { return }
                onFirstFrameReady?()
                return
            }
            if let overrideImage {
                loadedKey = key
                decodeFailed = false
                onLongImageDetected?(overrideImage.size.width > 0 && (overrideImage.size.height / overrideImage.size.width) > 1.9)
                await Task.yield()
                guard !Task.isCancelled else { return }
                onFirstFrameReady?()
                return
            }
            if mimeType == "application/pdf" {
                onLongImageDetected?(false)
                let locked = await Task.detached(priority: .utility) {
                    OCRService.isLockedPDF(data: data)
                }.value
                guard !Task.isCancelled else { return }
                isLockedPDF = locked
                loadedKey = key
                if locked {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    onFirstFrameReady?()
                }
                return
            }
            let limit = maxPreviewPixelSize
            async let headerLong: Bool = Task.detached(priority: .userInitiated) {
                Self.isLongImageByHeader(data)
            }.value
            async let decoded: UIImage? = Task.detached(priority: .userInitiated) {
                Self.decodePreviewImage(from: data, maxPixelSize: limit)
            }.value
            let earlyLong = await headerLong
            guard !Task.isCancelled else { return }
            onLongImageDetected?(earlyLong)
            let img = await decoded
            guard !Task.isCancelled else { return }
            decodedImage = img
            decodeFailed = (img == nil)
            loadedKey = key
            let isLong = img.map { $0.size.width > 0 && ($0.size.height / $0.size.width) > 1.9 } ?? false
            onLongImageDetected?(isLong)
            await Task.yield()
            guard !Task.isCancelled else { return }
            onFirstFrameReady?()
        }
    }
}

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

struct PDFKitView: UIViewRepresentable {
    let data: Data

    final class Coordinator {
        var loadedData: Data?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        context.coordinator.loadedData = data
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        // 直接比较原始 Data，避免每次 SwiftUI 刷新都在主线程调 dataRepresentation() 重序列化整份 PDF
        if context.coordinator.loadedData != data {
            uiView.document = PDFDocument(data: data)
            context.coordinator.loadedData = data
        }
    }
}

/// 支持双指捏合缩放与双击放大/复原的原件图片查看器
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 5.0
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear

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
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        context.coordinator.imageView = imageView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            uiView.setZoomScale(1.0, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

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

    @State private var decodedImage: UIImage?
    @State private var didDecode = false

    var body: some View {
        Group {
            if let data {
                if mimeType == "application/pdf" {
                    PDFKitView(data: data)
                } else if let decodedImage {
                    // 缓存解码后的 UIImage 实例，避免 SwiftUI 重绘时新建 UIImage 导致缩放倍数被重置
                    ZoomableImageView(image: decodedImage)
                } else if didDecode {
                    ContentUnavailableView("暂不支持预览此格式", systemImage: "doc.questionmark")
                } else {
                    ProgressView("正在加载图片…")
                }
            } else {
                ContentUnavailableView("原件读取失败", systemImage: "exclamationmark.triangle")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.gray.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: data) {
            decodedImage = nil
            didDecode = false
            guard let data, mimeType != "application/pdf" else { return }
            let img = await Task.detached(priority: .userInitiated) {
                UIImage(data: data)
            }.value
            guard !Task.isCancelled else { return }
            decodedImage = img
            didDecode = true
        }
    }
}

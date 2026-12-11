import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 微信 / 医院小程序 / 相册「分享 → 就诊档案」入口:
/// 仅将 PDF / 图片秒存至 App Group 投递箱,打开主 App 后自动完成本机识别。
final class ShareViewController: UIViewController {
    private static let appGroupID = "group.com.cdcloud.localmedicalarchive"
    private var hosting: UIHostingController<ShareAcceptView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.965, green: 0.969, blue: 0.972, alpha: 1)
        let acceptView = ShareAcceptView(onClose: { [weak self] in self?.complete() })
        let hc = UIHostingController(rootView: acceptView)
        addChild(hc)
        hc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hc.view)
        NSLayoutConstraint.activate([
            hc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hc.view.topAnchor.constraint(equalTo: view.topAnchor),
            hc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hc.didMove(toParent: self)
        self.hosting = hc
        loadAttachments()
    }

    private func inboxDirectory() throws -> URL {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) else {
            throw ShareError.containerUnavailable
        }
        let dir = base.appendingPathComponent("SharedInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        return dir
    }

    private func loadAttachments() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            hosting?.rootView.status = .failed("未检测到可导入的文件")
            return
        }
        let providers = items.compactMap(\.attachments).flatMap { $0 }
        guard !providers.isEmpty else {
            hosting?.rootView.status = .failed("未检测到可导入的图片或 PDF")
            return
        }

        Task {
            var saved = 0
            var failed = 0
            var lastError: String?
            for (seq, provider) in providers.enumerated() {
                do {
                    if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                        try await saveFileRepresentation(from: provider, type: .pdf, name: "分享病历.pdf", mime: "application/pdf", seq: seq)
                        saved += 1
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        let data = try await loadImageData(from: provider)
                        try save(data: data, name: "分享照片.jpg", mime: "image/jpeg", seq: seq)
                        saved += 1
                    } else {
                        failed += 1
                        lastError = "仅支持图片或 PDF 文件"
                    }
                } catch {
                    failed += 1
                    lastError = error.localizedDescription
                }
            }
            await MainActor.run {
                if saved > 0 && failed > 0 {
                    self.hosting?.rootView.status = .partial(saved: saved, failed: failed)
                } else if saved > 0 {
                    self.hosting?.rootView.status = .saved(saved)
                } else {
                    self.hosting?.rootView.status = .failed(lastError ?? "不支持的分享类型，仅支持图片或 PDF")
                }
            }
        }
    }

    /// 大 PDF 直接从系统提供的临时文件流式拷贝到投递箱，不在扩展 ~120MB 内存限额内整份读入内存。
    private func saveFileRepresentation(from provider: NSItemProvider, type: UTType, name: String, mime: String, seq: Int) async throws {
        let dir = try inboxDirectory()
        let id = UUID().uuidString
        let binURL = dir.appendingPathComponent("\(id).bin")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    cont.resume(throwing: error ?? ShareError.readFailed)
                    return
                }
                do {
                    if FileManager.default.fileExists(atPath: binURL.path) {
                        try FileManager.default.removeItem(at: binURL)
                    }
                    try FileManager.default.copyItem(at: url, to: binURL)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: binURL.path)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        do {
            let meta: [String: Any] = [
                "id": id, "originalFileName": name, "mimeType": mime,
                "createdAt": ISO8601DateFormatter().string(from: Date()),
                "seq": seq,
            ]
            let metaData = try JSONSerialization.data(withJSONObject: meta)
            try metaData.write(to: dir.appendingPathComponent("\(id).json"), options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: binURL)
            throw error
        }
    }

    private func save(data: Data, name: String, mime: String, seq: Int) throws {
        let dir = try inboxDirectory()
        let id = UUID().uuidString
        let meta: [String: Any] = [
            "id": id, "originalFileName": name, "mimeType": mime,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "seq": seq,
        ]
        try data.write(to: dir.appendingPathComponent("\(id).bin"), options: [.atomic, .completeFileProtection])
        let metaData = try JSONSerialization.data(withJSONObject: meta)
        try metaData.write(to: dir.appendingPathComponent("\(id).json"), options: [.atomic, .completeFileProtection])
    }

    private func loadImageData(from provider: NSItemProvider) async throws -> Data {
        // 优先用系统临时文件 URL + ImageIO 流式降采样,避免在扩展 ~120MB 内存限额内整份读入并解码 24MP/48MP 原图
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let typeID = provider.registeredTypeIdentifiers.first {
                UTType($0)?.conforms(to: .image) == true
            } ?? UTType.image.identifier
            if let data = try? await loadDownsampledImageFile(from: provider, typeIdentifier: typeID) {
                return data
            }
        }
        let img: UIImage = try await withCheckedThrowingContinuation { cont in
            provider.loadObject(ofClass: UIImage.self) { object, error in
                if let img = object as? UIImage { cont.resume(returning: img) }
                else { cont.resume(throwing: error ?? ShareError.readFailed) }
            }
        }
        let maxDim = max(img.size.width, img.size.height)
        let scale = maxDim > 3200 ? 3200 / maxDim : 1
        let target = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        // 必须固定 scale = 1：默认 3x 屏会按 9600x7200 分配约 276MB 位图，直接撑爆分享扩展内存上限
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = resized.jpegData(compressionQuality: 0.88) else { throw ShareError.readFailed }
        return data
    }

    private func loadDownsampledImageFile(from provider: NSItemProvider, typeIdentifier: String) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard let url else {
                    cont.resume(throwing: error ?? ShareError.readFailed)
                    return
                }
                if let jpeg = Self.downsampledJPEG(from: url, maxPixelSize: 3200) {
                    cont.resume(returning: jpeg)
                    return
                }
                // 先查文件大小再决定是否读入内存，避免超限文件先整份读进扩展进程
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
                guard let fileSize, fileSize <= 25 * 1024 * 1024,
                      let raw = try? Data(contentsOf: url) else {
                    cont.resume(throwing: ShareError.readFailed)
                    return
                }
                cont.resume(returning: raw)
            }
        }
    }

    nonisolated static func downsampledJPEG(from url: URL, maxPixelSize: Int) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return downsampledJPEG(source: src, maxPixelSize: maxPixelSize)
    }

    nonisolated static func downsampledJPEG(from data: Data, maxPixelSize: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return downsampledJPEG(source: src, maxPixelSize: maxPixelSize)
    }

    private nonisolated static func downsampledJPEG(source src: CGImageSource, maxPixelSize: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private func cancel() {
        extensionContext?.cancelRequest(withError: ShareError.cancelled)
    }

    private func complete() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private enum ShareError: LocalizedError {
        case containerUnavailable, readFailed, cancelled
        var errorDescription: String? {
            switch self {
            case .containerUnavailable: "共享存储不可用,请先打开一次就诊档案 App"
            case .readFailed: "读取分享内容失败"
            case .cancelled: "已取消"
            }
        }
    }
}

struct ShareAcceptView: View {
    enum Status: Equatable {
        case loading, saved(Int), partial(saved: Int, failed: Int), failed(String)
    }
    var status: Status = .loading
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer()
                switch status {
                case .loading:
                    ProgressView("正在存入收件箱…")
                case .saved(let count):
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(Color(red: 0.059, green: 0.463, blue: 0.412))
                    Text("已存入 \(count) 份单据").font(.title3.weight(.semibold))
                    Text("打开「就诊档案」后将自动在本机识别并进入核对，数据不会上传云端。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                case .partial(let saved, let failed):
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 52)).foregroundStyle(.orange)
                    Text("已存入 \(saved) 份，\(failed) 份未导入").font(.title3.weight(.semibold))
                    Text("仅支持图片和 PDF 文件，不支持的格式未能存入。打开「就诊档案」后可继续识别已存入的单据。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                case .failed(let msg):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundStyle(.orange)
                    Text(msg).font(.subheadline).multilineTextAlignment(.center)
                }
                Spacer()
                if case .saved = status {
                    doneButton
                } else if case .partial = status {
                    doneButton
                }
            }
            .navigationTitle("存入就诊档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onClose) }
            }
        }
    }

    private var doneButton: some View {
        VStack(spacing: 10) {
            Button(action: onClose) {
                Text("完成")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.059, green: 0.463, blue: 0.412))
            .padding(.horizontal, 28)
            Text("点「完成」返回后，打开桌面上的「就诊档案」即可自动识别核对")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 24)
    }
}

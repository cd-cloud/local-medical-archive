import ImageIO
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 微信 / 医院小程序 / 相册「分享 → 存入就诊档案」入口:
/// 保留原文件名将 PDF / 图片存入 App Group 投递箱,打开主 App 解锁后自动入库并弹出保存确认页。
final class ShareViewController: UIViewController {
    private static let appGroupID = "group.com.cdcloud.localmedicalarchive"

    private final class MonotonicStampClock: @unchecked Sendable {
        private let lock = NSLock()
        private var lastMillis: Int64 = 0
        private let formatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        func nextISOString() -> String {
            lock.lock()
            defer { lock.unlock() }
            let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
            let next = max(nowMillis, lastMillis + 1)
            lastMillis = next
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(next) / 1000.0))
        }
    }

    private static let stampClock = MonotonicStampClock()
    private var hosting: UIHostingController<ShareAcceptView>?
    private var didComplete = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.systemGroupedBackground
        let acceptView = ShareAcceptView(
            onOpenApp: { [weak self] in self?.openHostAppForOrganize() },
            onClose: { [weak self] in self?.complete() }
        )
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

        let totalCount = providers.count
        Task {
            var saved = 0
            var failed = 0
            var lastError: String?
            for (seq, provider) in providers.enumerated() {
                do {
                    if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                        let fallbackBase = totalCount > 1 ? "分享病历-\(seq + 1)" : "分享病历"
                        try await saveFileRepresentation(from: provider, type: .pdf, fallbackBase: fallbackBase, mime: "application/pdf", seq: seq)
                        saved += 1
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        let (data, sourceBase) = try await loadImageData(from: provider)
                        let base = sourceBase ?? (totalCount > 1 ? "分享照片-\(seq + 1)" : "分享照片")
                        try save(data: data, name: "\(base).jpg", mime: "image/jpeg", seq: seq)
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

    /// 从 suggestedName 或系统临时文件名中提取有意义的原文件名主体（拒绝 UUID/下载缓存临时名）。
    private nonisolated static func cleanedBaseName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let last = raw.components(separatedBy: "/").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !last.isEmpty else { return nil }
        let base = (last as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, UUID(uuidString: base) == nil else { return nil }
        let lower = base.lowercased()
        guard !lower.hasPrefix("cfnetworkdownload"), !lower.hasPrefix("nsitemprovider"), base.count <= 80 else { return nil }
        return String(base.prefix(80))
    }

    /// 大 PDF 直接从系统提供的临时文件流式拷贝到投递箱，不在扩展 ~120MB 内存限额内整份读入内存；保留原文件名。
    private func saveFileRepresentation(from provider: NSItemProvider, type: UTType, fallbackBase: String, mime: String, seq: Int) async throws {
        let dir = try inboxDirectory()
        let id = UUID().uuidString
        let binURL = dir.appendingPathComponent("\(id).bin")
        final class NameBox: @unchecked Sendable { var base: String? }
        let box = NameBox()
        box.base = Self.cleanedBaseName(provider.suggestedName)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url else {
                    cont.resume(throwing: error ?? ShareError.readFailed)
                    return
                }
                do {
                    if box.base == nil {
                        box.base = Self.cleanedBaseName(url.lastPathComponent)
                    }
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
            guard let pdf = PDFDocument(url: binURL), (pdf.isLocked || pdf.pageCount > 0) else {
                throw ShareError.readFailed
            }
            let name = "\(box.base ?? fallbackBase).pdf"
            let meta: [String: Any] = [
                "id": id, "originalFileName": name, "mimeType": mime,
                "createdAt": Self.stampClock.nextISOString(),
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
            "createdAt": Self.stampClock.nextISOString(),
            "seq": seq,
        ]
        let binURL = dir.appendingPathComponent("\(id).bin")
        let metaURL = dir.appendingPathComponent("\(id).json")
        do {
            try data.write(to: binURL, options: [.atomic, .completeFileProtection])
            let metaData = try JSONSerialization.data(withJSONObject: meta)
            try metaData.write(to: metaURL, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: metaURL)
            try? FileManager.default.removeItem(at: binURL)
            throw error
        }
    }

    private func loadImageData(from provider: NSItemProvider) async throws -> (data: Data, sourceBaseName: String?) {
        // 优先用系统临时文件 URL + ImageIO 流式降采样,避免在扩展 ~120MB 内存限额内整份读入并解码 24MP/48MP 原图
        let suggested = Self.cleanedBaseName(provider.suggestedName)
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let typeID = provider.registeredTypeIdentifiers.first {
                UTType($0)?.conforms(to: .image) == true
            } ?? UTType.image.identifier
            if let result = try? await loadDownsampledImageFile(from: provider, typeIdentifier: typeID) {
                return (result.data, suggested ?? result.baseName)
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
        return (data, suggested)
    }

    private func loadDownsampledImageFile(from provider: NSItemProvider, typeIdentifier: String) async throws -> (data: Data, baseName: String?) {
        try await withCheckedThrowingContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard let url else {
                    cont.resume(throwing: error ?? ShareError.readFailed)
                    return
                }
                let base = Self.cleanedBaseName(url.lastPathComponent)
                if let jpeg = Self.downsampledJPEG(from: url, maxPixelSize: 3200) {
                    cont.resume(returning: (jpeg, base))
                    return
                }
                // 先查文件大小再决定是否读入内存，避免超限文件先整份读进扩展进程
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
                guard let fileSize, fileSize <= 25 * 1024 * 1024,
                      let raw = try? Data(contentsOf: url) else {
                    cont.resume(throwing: ShareError.readFailed)
                    return
                }
                cont.resume(returning: (raw, base))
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
        guard !didComplete else { return }
        didComplete = true
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// 保存进共享投递箱后尝试拉起主 App 直达保存确认页（内联改名与归档）；系统若限制扩展拉起则正常关闭扩展，用户手动打开 App 也会弹出确认页
    private func openHostAppForOrganize() {
        guard let url = URL(string: "lmaarchive://shared-inbox") else { complete(); return }
        extensionContext?.open(url, completionHandler: { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.complete()
            }
        })
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            self?.complete()
        }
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
    var onOpenApp: () -> Void = {}
    var onClose: () -> Void

    private let sharePrimaryText = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.200, green: 0.780, blue: 0.690, alpha: 1)
            : UIColor(red: 0.059, green: 0.463, blue: 0.412, alpha: 1)
    })

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer()
                switch status {
                case .loading:
                    ProgressView("正在接收文件…")
                case .saved(let count):
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(sharePrimaryText)
                    Text("已接收 \(count) 份").font(.title3.weight(.semibold))
                    Text("尚未归档，回到 App 完成保存与归档。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                case .partial(let saved, let failed):
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 52)).foregroundStyle(.orange)
                    Text("已接收 \(saved) 份，\(failed) 份未接收").font(.title3.weight(.semibold))
                    Text("仅接收图片和 PDF。未接收的文件请检查格式后重新分享。")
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("存入就诊档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onClose) }
            }
        }
    }

    private var doneButton: some View {
        VStack(spacing: 10) {
            Button(action: onOpenApp) {
                Text("打开 App 保存归档")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.059, green: 0.463, blue: 0.412))
            .padding(.horizontal, 28)
            .accessibilityIdentifier("share_open_app_review")

            Button(action: onClose) {
                Text("稍后打开 App")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(sharePrimaryText)
                    .frame(minHeight: 32)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("share_open_later")
            Text("若未自动跳转，手动打开「就诊档案」即可继续改名归档")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 24)
    }
}

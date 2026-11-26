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
        let acceptView = ShareAcceptView(onCancel: { [weak self] in self?.cancel() })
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
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
            var lastError: String?
            for provider in providers {
                do {
                    if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                        let data = try await loadData(from: provider, type: UTType.pdf)
                        try save(data: data, name: "分享病历.pdf", mime: "application/pdf")
                        saved += 1
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                        let data = try await loadImageData(from: provider)
                        try save(data: data, name: "分享照片.jpg", mime: "image/jpeg")
                        saved += 1
                    }
                } catch {
                    lastError = error.localizedDescription
                }
            }
            await MainActor.run {
                if saved > 0 {
                    self.hosting?.rootView.status = .saved(saved)
                } else {
                    self.hosting?.rootView.status = .failed(lastError ?? "不支持的分享类型")
                }
            }
        }
    }

    private func save(data: Data, name: String, mime: String) throws {
        let dir = try inboxDirectory()
        let id = UUID().uuidString
        let meta: [String: String] = [
            "id": id, "originalFileName": name, "mimeType": mime,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
        ]
        try data.write(to: dir.appendingPathComponent("\(id).bin"), options: .atomic)
        let metaData = try JSONSerialization.data(withJSONObject: meta)
        try metaData.write(to: dir.appendingPathComponent("\(id).json"), options: .atomic)
    }

    private func loadData(from provider: NSItemProvider, type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                if let url, let data = try? Data(contentsOf: url) {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: error ?? ShareError.readFailed)
                }
            }
        }
    }

    private func loadImageData(from provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { object, error in
                    if let img = object as? UIImage, let data = img.jpegData(compressionQuality: 0.85) {
                        cont.resume(returning: data)
                        return
                    }
                    cont.resume(throwing: error ?? ShareError.readFailed)
                }
            } else {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    if let data {
                        cont.resume(returning: data)
                    } else {
                        cont.resume(throwing: error ?? ShareError.readFailed)
                    }
                }
            }
        }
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
        case loading, saved(Int), failed(String)
    }
    var status: Status = .loading
    var onCancel: () -> Void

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
                    Text("打开「就诊档案」后将自动在本机识别文字与检验指标，数据不会上传云端。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 28)
                case .failed(let msg):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundStyle(.orange)
                    Text(msg).font(.subheadline).multilineTextAlignment(.center)
                }
                Spacer()
                if case .saved = status {
                    OpenHostAppButton()
                }
            }
            .navigationTitle("存入就诊档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: onCancel) }
            }
        }
    }
}

/// 完成保存后自动关闭分享面板(苹果不允许扩展直接 openURL 拉起宿主 App)
private struct OpenHostAppButton: View {
    var body: some View {
        Text("点击右上角「关闭」返回，随时打开就诊档案查看识别结果")
            .font(.caption).foregroundStyle(.secondary).padding(.bottom, 24)
    }
}

import Foundation
import Photos
import UIKit

struct ScreenshotCandidate: Identifiable, Hashable {
    let id: String
    let asset: PHAsset
    let createdAt: Date

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// 微信/小程序截图自动感知:
/// 回到前台时检查最近 5 分钟内新增、且尚未提示过的系统截图,用户一键即可导入并本机识别。
@MainActor
enum ScreenshotSenseService {
    private static let enabledKey = "lma_screenshot_sense_enabled"
    private static let seenIDsKey = "lma_screenshot_seen_ids"
    static let defaultWindowSeconds: TimeInterval = 300

    static var isEnabled: Bool {
        get {
            // 新用户未授权照片时默认关闭,不显示虚假的"已开启";已授权老用户保持开启
            UserDefaults.standard.object(forKey: enabledKey) == nil
                ? isPhotoAccessGranted()
                : UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static func isPhotoAccessGranted() -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private static var disabledForUITests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-DisableScreenshotSense")
        #else
        false
        #endif
    }

    static func requestAccessIfNeeded() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let newStatus = await withCheckedContinuation { cont in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in
                    cont.resume(returning: s)
                }
            }
            return newStatus == .authorized || newStatus == .limited
        default:
            return false
        }
    }

    static func unseenIDs(among ids: [String]) -> [String] {
        let seen = Set(UserDefaults.standard.stringArray(forKey: seenIDsKey) ?? [])
        return ids.filter { !seen.contains($0) }
    }

    static func markSeen(_ ids: [String]) {
        let existing = UserDefaults.standard.stringArray(forKey: seenIDsKey) ?? []
        var merged: [String] = []
        var visited = Set<String>()
        for id in ids + existing where visited.insert(id).inserted {
            merged.append(id)
            if merged.count >= 80 { break }
        }
        UserDefaults.standard.set(merged, forKey: seenIDsKey)
    }

    static func fetchUnseenRecentScreenshots(
        within seconds: TimeInterval = defaultWindowSeconds,
        requestPermission: Bool = false
    ) async -> [ScreenshotCandidate] {
        guard isEnabled,
              !disabledForUITests else { return [] }
        let granted = requestPermission ? await requestAccessIfNeeded() : isPhotoAccessGranted()
        guard granted else { return [] }

        let cutoff = Date().addingTimeInterval(-seconds)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaSubtype & %d) != 0 AND creationDate >= %@",
            Int(PHAssetMediaSubtype.photoScreenshot.rawValue),
            cutoff as NSDate
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 12

        let result = PHAsset.fetchAssets(with: .image, options: options)
        guard result.count > 0 else { return [] }

        let seen = Set(UserDefaults.standard.stringArray(forKey: seenIDsKey) ?? [])
        var candidates: [ScreenshotCandidate] = []
        result.enumerateObjects { asset, _, _ in
            if !seen.contains(asset.localIdentifier) {
                candidates.append(
                    ScreenshotCandidate(
                        id: asset.localIdentifier,
                        asset: asset,
                        createdAt: asset.creationDate ?? Date()
                    )
                )
            }
        }
        return candidates
    }

    static func loadThumbnail(for asset: PHAsset, size: CGSize = CGSize(width: 300, height: 400)) async -> UIImage? {
        let box = PhotoRequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                box.attach(continuation: cont)
                if Task.isCancelled {
                    box.cancelAndResumeNil()
                    return
                }
                let opts = PHImageRequestOptions()
                // 使用单次高质量回调，避免 opportunistic 在 iCloud/错误场景下不回调非降级结果导致永久挂起
                opts.deliveryMode = .highQualityFormat
                opts.isNetworkAccessAllowed = false
                let reqID = PHImageManager.default().requestImage(
                    for: asset, targetSize: size, contentMode: .aspectFit, options: opts
                ) { image, _ in
                    box.resume(with: image)
                }
                box.setRequestID(reqID)
            }
        } onCancel: {
            box.cancelAndResumeNil()
        }
    }

    static func loadFullImageData(for asset: PHAsset) async -> Data? {
        let box = PhotoRequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                box.attach(continuation: cont)
                if Task.isCancelled {
                    box.cancelAndResumeNil()
                    return
                }
                let opts = PHImageRequestOptions()
                opts.deliveryMode = .highQualityFormat
                opts.isNetworkAccessAllowed = false
                let reqID = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    box.resume(with: data)
                }
                box.setRequestID(reqID)
            }
        } onCancel: {
            box.cancelAndResumeNil()
        }
    }
}

/// PhotoKit 请求生命周期保护：加锁保证单次 resume，支持任务取消时立即取消请求并返回 nil，杜绝数据竞争与永久挂起。
private final class PhotoRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHImageRequestID?
    private var resumed = false
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var dataContinuation: CheckedContinuation<Data?, Never>?

    func attach(continuation: CheckedContinuation<UIImage?, Never>) {
        lock.lock()
        if resumed {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func attach(continuation: CheckedContinuation<Data?, Never>) {
        lock.lock()
        if resumed {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.dataContinuation = continuation
        lock.unlock()
    }

    func setRequestID(_ id: PHImageRequestID) {
        lock.lock()
        if resumed {
            lock.unlock()
            PHImageManager.default().cancelImageRequest(id)
            return
        }
        requestID = id
        lock.unlock()
    }

    func resume(with image: UIImage?) {
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: image)
    }

    func resume(with data: Data?) {
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        let cont = dataContinuation
        dataContinuation = nil
        lock.unlock()
        cont?.resume(returning: data)
    }

    func cancelAndResumeNil() {
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        let id = requestID
        requestID = nil
        let cont = continuation
        let dataCont = dataContinuation
        continuation = nil
        dataContinuation = nil
        lock.unlock()
        if let id { PHImageManager.default().cancelImageRequest(id) }
        cont?.resume(returning: nil)
        dataCont?.resume(returning: nil)
    }
}

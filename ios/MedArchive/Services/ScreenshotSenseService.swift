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
    private static let introSeenKey = "lma_screenshot_sense_intro_seen"
    static let defaultWindowSeconds: TimeInterval = 300

    static var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: enabledKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var hasSeenIntro: Bool {
        get { UserDefaults.standard.bool(forKey: introSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: introSeenKey) }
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

    /// 首次尚未申请照片权限且未展示过功能说明时,先由界面展示说明卡片,用户主动点「开启」后再弹系统授权
    static func needsIntroBeforeRequest() -> Bool {
        isEnabled && !hasSeenIntro
            && PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined
            && !disabledForUITests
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
        await withCheckedContinuation { cont in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .opportunistic
            opts.isNetworkAccessAllowed = false
            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: size,
                contentMode: .aspectFit,
                options: opts
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !isDegraded && !resumed {
                    resumed = true
                    cont.resume(returning: image)
                }
            }
        }
    }

    static func loadFullImageData(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { cont in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                cont.resume(returning: data)
            }
        }
    }
}

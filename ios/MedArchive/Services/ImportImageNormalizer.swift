import Foundation
import UIKit

/// 图片导入归一化纯函数：成功转 JPEG 则标 image/jpeg；JPEG 重编码失败但图片本身可解码时保留原始字节与真实 mime/扩展名；
/// 完全无法解码或超尺寸保护阈值时返回 nil，绝不把非 JPEG 字节谎标为 image/jpeg。
enum ImportImageNormalizer {
    static let maxImportFileBytes = 128 * 1024 * 1024

    nonisolated static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "heic", "heif": return "image/heic"
        case "jpg", "jpeg": return "image/jpeg"
        default: return "application/octet-stream"
        }
    }

    nonisolated static func prepare(data raw: Data, originalName: String) -> (data: Data, name: String, mime: String)? {
        guard !raw.isEmpty, raw.count <= maxImportFileBytes else { return nil }
        if let jpeg = OCRService.normalizePhotoToJPEG(raw) {
            let stem = (originalName as NSString).deletingPathExtension
            let base = stem.isEmpty ? "图片" : stem
            return (jpeg, base + ".jpg", "image/jpeg")
        }
        let ext = (originalName as NSString).pathExtension.lowercased()
        let mime = mimeType(forExtension: ext)
        guard mime.hasPrefix("image/"), UIImage(data: raw) != nil else { return nil }
        return (raw, originalName, mime)
    }
}

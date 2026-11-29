import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision

/// 一个文字识别块(归一化坐标,左下角原点,与 Vision 坐标一致)
struct OCRTextBlock: Sendable, Equatable {
    var text: String
    var minX: CGFloat
    var midY: CGFloat
    var height: CGFloat
    var width: CGFloat

    init(text: String, minX: CGFloat, midY: CGFloat, height: CGFloat, width: CGFloat = 0) {
        self.text = text
        self.minX = minX
        self.midY = midY
        self.height = height
        self.width = width
    }
}

enum OCRServiceError: Error, LocalizedError {
    case unsupportedImage
    case recognitionFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: "无法读取该图片或 PDF 页面"
        case .recognitionFailed: "文字识别失败,请换一张更清晰的照片重试"
        }
    }
}

struct OCRService: Sendable {
    /// 扫描版长 PDF 最多识别页数(覆盖常规体检报告/出院病案,同时控制单次耗时与内存)
    static let maxVisionPDFPages = 30

    /// 将相册/外部导入的 HEIC / PNG / 超大照片统一转为标准 JPEG(保留 EXIF 方向、限制最大边 3200px),
    /// 避免把 HEIC 字节存成 .jpg 导致导出到桌面浏览器/Paperless 预览或 OCR 失败。
    static func normalizePhotoToJPEG(_ data: Data, maxPixelSize: Int = 3200, quality: CGFloat = 0.88) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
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
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// 检查 PDFKit 原生提取文本的可读性:若包含大量替换符/私用区乱码(缺 ToUnicode 映射的子集字体)
    /// 或几乎无中文/字母数字,应回退到 Apple Vision 渲染识别。
    static func isUsableNativePDFText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard trimmed.count >= 120, lines.count >= 3 else { return false }

        var total = 0
        var readable = 0
        var garbled = 0
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            total += 1
            let v = scalar.value
            if v == 0xFFFD || (0xE000...0xF8FF).contains(v) || (v < 0x20 && v != 0x09) {
                garbled += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x30...0x39).contains(v)
                || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                || (0x21...0x7E).contains(v) || (0x3000...0x303F).contains(v)
                || (0xFF00...0xFFEF).contains(v) {
                readable += 1
            }
        }
        guard total > 0 else { return false }
        let garbledRatio = Double(garbled) / Double(total)
        let readableRatio = Double(readable) / Double(total)
        return garbledRatio < 0.05 && readableRatio >= 0.65
    }

    /// 检测文字块是否整体旋转了约 90°(例如横版化验单竖着拍):
    /// 多数多字符块若呈现“高显著大于宽”(aspect < 0.65),则交换 X/Y 坐标重建行。
    static func appearsRotated90Degrees(_ blocks: [OCRTextBlock]) -> Bool {
        let multiChar = blocks.filter { $0.text.count >= 3 && $0.width > 0 && $0.height > 0 }
        guard multiChar.count >= 4 else { return false }
        let verticalCount = multiChar.filter { $0.height > $0.width * 1.4 }.count
        return Double(verticalCount) / Double(multiChar.count) >= 0.6
    }

    /// 估计页面整体倾斜斜率(dy/dx):手机斜拍时,长行左右两端高度差可能超过单行高度,需先去倾斜再聚类。
    static func estimateSkewSlope(of blocks: [OCRTextBlock]) -> CGFloat {
        var slopes: [CGFloat] = []
        for (i, a) in blocks.enumerated() {
            for b in blocks[(i + 1)...] {
                let dx = b.minX - a.minX
                let dy = b.midY - a.midY
                if abs(dx) > 0.18 && abs(dy) < 0.08 {
                    slopes.append(dy / dx)
                }
            }
        }
        guard !slopes.isEmpty else { return 0 }
        slopes.sort()
        let median = slopes[slopes.count / 2]
        return max(-0.35, min(0.35, median))
    }

    /// 先做 90° 横竖拍自适应与去倾斜校正,再按垂直中心聚类成行、按水平坐标从左到右拼接,保留斜拍多列表格的行结构。
    static func reconstructLines(from rawBlocks: [OCRTextBlock]) -> String {
        guard !rawBlocks.isEmpty else { return "" }
        let blocks: [OCRTextBlock]
        if appearsRotated90Degrees(rawBlocks) {
            // 将竖排旋转块映射到标准横向阅读坐标系
            blocks = rawBlocks.map { b in
                OCRTextBlock(
                    text: b.text,
                    minX: b.midY,
                    midY: 1.0 - b.minX,
                    height: b.width,
                    width: b.height
                )
            }
        } else {
            blocks = rawBlocks
        }

        let slope = estimateSkewSlope(of: blocks)
        let deskewed = blocks.map { (block: $0, adjY: $0.midY - slope * $0.minX) }
        let sorted = deskewed.sorted {
            abs($0.adjY - $1.adjY) > 0.002 ? $0.adjY > $1.adjY : $0.block.minX < $1.block.minX
        }
        var rows: [[(block: OCRTextBlock, adjY: CGFloat)]] = []
        var rowHeights: [CGFloat] = []

        for item in sorted {
            if let lastIdx = rows.indices.last {
                let currentRow = rows[lastIdx]
                let avgY = currentRow.map(\.adjY).reduce(0, +) / CGFloat(currentRow.count)
                let refHeight = max(rowHeights[lastIdx], item.block.height, 0.008)
                if abs(item.adjY - avgY) <= refHeight * 0.55 {
                    rows[lastIdx].append(item)
                    rowHeights[lastIdx] = max(rowHeights[lastIdx], item.block.height)
                    continue
                }
            }
            rows.append([item])
            rowHeights.append(item.block.height)
        }

        return rows.map { row in
            let ordered = row.sorted { $0.block.minX < $1.block.minX }
            return ordered.map { $0.block.text }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    func recognize(data: Data, mimeType: String) async throws -> (text: String, engine: String) {
        if mimeType == "application/pdf" {
            if let pdf = PDFDocument(data: data) {
                let native = (pdf.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.isUsableNativePDFText(native) {
                    return (native, "pdfkit_native")
                }
                var pages: [String] = []
                let limit = min(pdf.pageCount, Self.maxVisionPDFPages)
                for idx in 0..<limit {
                    let cgImage: CGImage? = autoreleasepool {
                        guard let page = pdf.page(at: idx) else { return nil }
                        return render(page: page)
                    }
                    guard let image = cgImage else { continue }
                    let text = try await recognizeCGImage(image)
                    if !text.isEmpty {
                        pages.append(text)
                    }
                }
                var visionText = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if pdf.pageCount > limit {
                    visionText += "\n\n[提示:该扫描 PDF 共 \(pdf.pageCount) 页,本次已自动识别前 \(limit) 页]"
                }
                if visionText.count >= native.count || !Self.isUsableNativePDFText(native) {
                    return (visionText, "apple_vision")
                }
                return (native, "pdfkit_native")
            }
        }
        guard let uiImage = UIImage(data: data) else { throw OCRServiceError.unsupportedImage }
        let cg = try normalizedCGImage(from: uiImage)
        let text = try await recognizeCGImage(cg)
        return (text, "apple_vision")
    }

    private func normalizedCGImage(from image: UIImage) throws -> CGImage {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let cg = rendered.cgImage else { throw OCRServiceError.unsupportedImage }
        return cg
    }

    private func render(page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let maxDim = max(bounds.width, bounds.height)
        // 控制超大尺寸 PDF 渲染分辨率,避免长报告内存飙升
        let scale: CGFloat = maxDim > 0 ? min(2.5, 2600.0 / maxDim) : 2.0
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.saveGState()
            ctx.cgContext.scaleBy(x: scale, y: scale)
            ctx.cgContext.translateBy(x: 0, y: bounds.height)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: ctx.cgContext)
            ctx.cgContext.restoreGState()
        }
        return img.cgImage
    }

    private func recognizeCGImage(_ cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let blocks: [OCRTextBlock] = observations.compactMap { obs in
                    guard let candidate = obs.topCandidates(1).first else { return nil }
                    let box = obs.boundingBox
                    return OCRTextBlock(
                        text: candidate.string.trimmingCharacters(in: .whitespaces),
                        minX: box.minX, midY: box.midY, height: box.height, width: box.width
                    )
                }
                continuation.resume(returning: Self.reconstructLines(from: blocks))
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: OCRServiceError.recognitionFailed)
            }
        }
    }
}

import CoreGraphics
import Foundation
import PDFKit
import UIKit
import Vision

/// 一个文字识别块(归一化坐标,左下角原点,与 Vision 坐标一致)
struct OCRTextBlock: Sendable, Equatable {
    var text: String
    var minX: CGFloat
    var midY: CGFloat
    var height: CGFloat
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

    /// 先对坐标做去倾斜校正,再按垂直中心聚类成行、按水平坐标从左到右拼接,保留斜拍多列表格的行结构。
    static func reconstructLines(from blocks: [OCRTextBlock]) -> String {
        guard !blocks.isEmpty else { return "" }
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
                let nativeLines = native.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                // 扫描版 PDF 可能只带有少量页眉/水印文字层,过短则仍需走 Vision OCR 以免漏掉正文
                if native.count >= 150 && nativeLines.count >= 3 {
                    return (native, "pdfkit_native")
                }
                var pages: [String] = []
                for idx in 0..<min(pdf.pageCount, 8) {
                    guard let page = pdf.page(at: idx), let image = render(page: page) else { continue }
                    let text = try await recognizeCGImage(image)
                    pages.append(text)
                }
                let visionText = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if visionText.count >= native.count {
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
        let scale: CGFloat = 2.5
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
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
                        minX: box.minX, midY: box.midY, height: box.height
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

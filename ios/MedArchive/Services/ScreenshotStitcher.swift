import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// 连续手机截图垂直重叠自动拼接：
/// - 仅拼接同宽度竖屏截图，排除状态栏与纯白边，要求重叠区含足够有效文字像素且高相关，绝不误拼无关单据；
/// - 先低分辨率灰度粗匹配，再在原图分辨率精修接缝，输出像素对齐的长图（最大高度与 OCR 长图策略一致为 12000px）。
enum ScreenshotStitcher {
    static let maxStitchedHeight = 12000

    struct StitchOutput: Sendable {
        let images: [Data]
        /// 被合并进长图的原始截图总张数（如 3 张拼成 1 张则为 3；两组各 2 张则为 4）
        let mergedScreenshotCount: Int
        var didStitch: Bool { mergedScreenshotCount > 0 }
    }

    private struct DecodedImage {
        let cgImage: CGImage
        let width: Int
        let height: Int
    }

    private struct GrayThumb {
        let width: Int
        let height: Int
        let pixels: [UInt8]
        let informativeRows: Int
    }

    nonisolated static func stitchSequentialImages(_ inputs: [Data], jpegQuality: CGFloat = 0.9) -> StitchOutput {
        guard inputs.count > 1 else { return StitchOutput(images: inputs, mergedScreenshotCount: 0) }

        var result: [Data] = []
        var currentData: Data? = nil
        var currentDecoded: DecodedImage? = nil
        var currentThumb: GrayThumb? = nil
        var currentGroupCount = 0
        var mergedTotal = 0

        for raw in inputs {
            autoreleasepool {
                guard let nextDecoded = decodeOriented(raw, maxDimension: maxStitchedHeight),
                      let nextThumb = makeGrayThumb(nextDecoded.cgImage, targetWidth: 160) else {
                    if let currentData { result.append(currentData) }
                    currentData = raw
                    currentDecoded = decodeOriented(raw, maxDimension: maxStitchedHeight)
                    currentThumb = currentDecoded.flatMap { makeGrayThumb($0.cgImage, targetWidth: 160) }
                    currentGroupCount = 1
                    return
                }

                if currentData != nil, let curDec = currentDecoded, let curThumb = currentThumb,
                   isStitchablePair(curDec, curThumb, nextDecoded, nextThumb),
                   let overlapPx = findFullResolutionOverlap(curDec, curThumb, nextDecoded, nextThumb),
                   curDec.height + nextDecoded.height - overlapPx <= maxStitchedHeight,
                   let rendered = renderStitched(top: curDec.cgImage, bottom: nextDecoded.cgImage, overlapPx: overlapPx, quality: jpegQuality) {
                    // 直接复用绘制好的位图生成下一轮灰度缩略图，不再把输出 JPEG 二次解码，降低长截图连拼内存峰值
                    let stitchedCG = rendered.image
                    currentData = rendered.data
                    currentDecoded = DecodedImage(cgImage: stitchedCG, width: stitchedCG.width, height: stitchedCG.height)
                    currentThumb = makeGrayThumb(stitchedCG, targetWidth: 160)
                    currentGroupCount += 1
                    mergedTotal = max(mergedTotal, 0) + 1 + (currentGroupCount == 2 ? 1 : 0)
                } else {
                    if let curData = currentData { result.append(curData) }
                    currentData = raw
                    currentDecoded = nextDecoded
                    currentThumb = nextThumb
                    currentGroupCount = 1
                }
            }
        }
        if let currentData { result.append(currentData) }
        return StitchOutput(images: result, mergedScreenshotCount: mergedTotal)
    }

    private nonisolated static func isStitchablePair(
        _ a: DecodedImage, _ aThumb: GrayThumb, _ b: DecodedImage, _ bThumb: GrayThumb
    ) -> Bool {
        // 仅处理竖屏截图且原图宽度基本一致（同一台手机连续截屏）
        guard a.height > Int(Double(a.width) * 1.25), b.height > Int(Double(b.width) * 1.25) else { return false }
        let widthDiff = abs(a.width - b.width)
        guard widthDiff <= max(4, Int(Double(max(a.width, b.width)) * 0.03)) else { return false }
        guard aThumb.width == bThumb.width else { return false }
        let topInset = min(Int(Double(bThumb.height) * 0.06), 40)
        guard bThumb.height - topInset >= 36, aThumb.height >= 36 else { return false }
        return true
    }

    private nonisolated static func findFullResolutionOverlap(
        _ a: DecodedImage, _ aThumb: GrayThumb, _ b: DecodedImage, _ bThumb: GrayThumb
    ) -> Int? {
        let topInset = min(Int(Double(bThumb.height) * 0.06), 40)
        let usableB = bThumb.height - topInset
        let maxK = min(aThumb.height, Int(Double(usableB) * 0.80))
        let minK = max(topInset + 36, min(aThumb.height, usableB) / 6)

        // 化验单大面积为白底，若按全图算平均误差会被白底稀释导致误拼；
        // 只在「任一侧有文字笔画」的像素上计算重合率，并在所有候选高度中取文字重合度最高者
        var bestThumbK: Int? = nil
        var bestScore = 0.0
        if maxK >= minK {
            for k in minK...maxK {
                if let score = thumbInkOverlapScore(aThumb, bThumb, k: k, topInset: topInset), score > bestScore {
                    bestScore = score
                    bestThumbK = k
                }
            }
        }
        guard let k = bestThumbK, bestScore >= 0.72 else { return nil }

        let estimated = Int((Double(k) / Double(bThumb.height) * Double(b.height)).rounded())
        let scale = Double(b.height) / Double(bThumb.height)
        let searchRadius = max(8, Int((scale * 2.5).rounded()))

        // 中分辨率（宽 480）在估计值附近按文字重合率精修接缝，兼顾速度与像素级对齐
        guard let midA = makeGrayThumb(a.cgImage, targetWidth: 480),
              let midB = makeGrayThumb(b.cgImage, targetWidth: 480),
              midA.width == midB.width else { return estimated }
        let midEst = Int((Double(estimated) / Double(b.height) * Double(midB.height)).rounded())
        let midRadius = max(4, Int((Double(searchRadius) / Double(b.height) * Double(midB.height)).rounded()) + 2)
        let midMin = max(12, midEst - midRadius)
        let midMax = min(midB.height - 12, midA.height - 8, midEst + midRadius)
        var bestMid = midEst
        var bestMidScore = 0.0
        if midMin <= midMax {
            let xStep = max(1, midA.width / 160)
            let w = midA.width
            for candidate in midMin...midMax {
                var eitherInk = 0
                var bothInk = 0
                for row in 0..<candidate {
                    let ay = midA.height - candidate + row
                    for x in stride(from: 0, to: w, by: xStep) {
                        let av = midA.pixels[ay * w + x]
                        let bv = midB.pixels[row * w + x]
                        let aInk = av < 210
                        let bInk = bv < 210
                        if aInk || bInk {
                            eitherInk += 1
                            if aInk && bInk { bothInk += 1 }
                        }
                    }
                }
                guard eitherInk >= 200 else { continue }
                let score = Double(bothInk) / Double(eitherInk)
                if score > bestMidScore {
                    bestMidScore = score
                    bestMid = candidate
                }
            }
        }
        guard bestMidScore >= 0.78 else { return nil }
        let refined = Int((Double(bestMid) / Double(midB.height) * Double(b.height)).rounded())
        return min(max(refined, 24), min(a.height - 16, b.height - 32))
    }

    /// 返回重叠区文字像素 IoU（0~1）；有效文字像素不足时返回 nil
    private nonisolated static func thumbInkOverlapScore(
        _ a: GrayThumb, _ b: GrayThumb, k: Int, topInset: Int
    ) -> Double? {
        let w = a.width
        let compareRows = k - topInset
        guard compareRows >= 24 else { return nil }
        var contentRows = 0
        var eitherInk = 0
        var bothInk = 0
        var inkDiff = 0
        let xStep = 2

        for row in 0..<compareRows {
            let ay = a.height - compareRows + row
            let by = topInset + row
            if ay < 0 || by >= b.height { return nil }
            var rowInk = 0
            for x in stride(from: 0, to: w, by: xStep) {
                let av = Int(a.pixels[ay * w + x])
                let bv = Int(b.pixels[by * w + x])
                let aInk = av < 215
                let bInk = bv < 215
                if aInk || bInk {
                    eitherInk += 1
                    rowInk += 1
                    inkDiff += abs(av - bv)
                    if aInk && bInk { bothInk += 1 }
                }
            }
            if rowInk >= 3 { contentRows += 1 }
        }
        guard contentRows >= 8, eitherInk >= 120 else { return nil }
        let iou = Double(bothInk) / Double(eitherInk)
        let inkMad = Double(inkDiff) / Double(eitherInk)
        guard iou >= 0.68, inkMad <= 32.0 else { return nil }
        return iou - inkMad / 2550.0
    }

    private nonisolated static func decodeOriented(_ data: Data, maxDimension: Int) -> DecodedImage? {
        autoreleasepool {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let pw = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let ph = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let longest = max(pw, ph)
            let target = longest > maxDimension ? maxDimension : longest
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(target, 1),
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return DecodedImage(cgImage: cg, width: cg.width, height: cg.height)
        }
    }

    private nonisolated static func makeGrayThumb(_ image: CGImage, targetWidth: Int) -> GrayThumb? {
        autoreleasepool {
            let w = min(targetWidth, image.width)
            guard w >= 32 else { return nil }
            let h = max(1, Int((Double(image.height) / Double(image.width) * Double(w)).rounded()))
            guard h <= 2400 else { return nil }
            var pixels = [UInt8](repeating: 255, count: w * h)
            let colorSpace = CGColorSpaceCreateDeviceGray()
            let ok: Bool = pixels.withUnsafeMutableBytes { buf in
                guard let base = buf.baseAddress,
                      let ctx = CGContext(
                        data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                        space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
                      ) else { return false }
                ctx.interpolationQuality = .medium
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            var informative = 0
            for y in 0..<h {
                var hasInk = false
                for x in 0..<w where pixels[y * w + x] < 235 {
                    hasInk = true
                    break
                }
                if hasInk { informative += 1 }
            }
            return GrayThumb(width: w, height: h, pixels: pixels, informativeRows: informative)
        }
    }

    private nonisolated static func renderStitched(
        top: CGImage, bottom: CGImage, overlapPx: Int, quality: CGFloat
    ) -> (data: Data, image: CGImage)? {
        autoreleasepool {
            let width = min(top.width, bottom.width)
            let bottomKeep = bottom.height - overlapPx
            guard bottomKeep > 16 else { return nil }
            let totalHeight = top.height + bottomKeep
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil, width: width, height: totalHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: totalHeight))
            ctx.interpolationQuality = .high

            // CGImage.cropping 原点为图像左上角（y 向下），去掉 bottom 顶部 overlapPx 的重复区；
            // CGContext.draw 使用 Quartz 坐标（原点在左下角），bottom 剩余部分画在画布下方，top 画在画布上方
            if let croppedBottom = bottom.cropping(to: CGRect(x: 0, y: overlapPx, width: width, height: bottomKeep)) {
                ctx.draw(croppedBottom, in: CGRect(x: 0, y: 0, width: width, height: bottomKeep))
            }
            ctx.draw(top, in: CGRect(x: 0, y: bottomKeep, width: width, height: top.height))
            guard let output = ctx.makeImage(),
                  let data = UIImage(cgImage: output).jpegData(compressionQuality: quality) else { return nil }
            return (data, output)
        }
    }
}

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
@preconcurrency import Vision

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
    case encryptedPDF
    case invalidPDF

    var errorDescription: String? {
        switch self {
        case .unsupportedImage: "无法读取该图片或 PDF 页面"
        case .recognitionFailed: "文字识别失败,请换一张更清晰的照片重试"
        case .encryptedPDF: "这份 PDF 设有打开密码，请在下方输入密码解锁识别"
        case .invalidPDF: "PDF 文件已损坏或格式不受支持"
        }
    }
}

struct OCRService: Sendable {
    /// 扫描版长 PDF 最多识别页数(覆盖常规体检报告/出院病案,同时控制单次耗时与内存)
    static let maxVisionPDFPages = 30

    /// 将相册/外部导入的 HEIC / PNG / 超大照片统一转为标准 JPEG(保留 EXIF 方向):
    /// 普通照片限制最大边 3200px;微信小程序超长竖图(高宽比 > 2.4)按宽度<=1800px、高度<=12000px 保留清晰字号,
    /// 避免长截图被压窄成糊图导致分片 OCR 失真。
    static func normalizePhotoToJPEG(_ data: Data, maxPixelSize: Int = 3200, quality: CGFloat = 0.88) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var effectiveMax = maxPixelSize
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = props[kCGImagePropertyPixelWidth] as? Int,
           let ph = props[kCGImagePropertyPixelHeight] as? Int,
           pw > 0, ph > 0 {
            let orient = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            let isSwapped = (5...8).contains(orient)
            let w = isSwapped ? ph : pw
            let h = isSwapped ? pw : ph
            if Double(h) / Double(w) > 2.4 && h > maxPixelSize {
                let targetW = min(w, 1800)
                let scaledH = Int(Double(h) * (Double(targetW) / Double(w)))
                effectiveMax = min(max(scaledH, maxPixelSize), 12000)
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: effectiveMax,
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

    /// 估计页面整体倾斜斜率(dy/dx):排除超高斜向水印后,仅把「垂直区间重叠(垂直差 ≤ 0.65 倍行高)」的块对
    /// 作为同行锚点(跨行块对垂直间距 > 1.3 倍行高,无法混入),再用一致性投票寻找最优斜率。
    /// 可避免宽列距表格中「上一行左列 ↔ 下一行中列」构成的伪对角线压过真实水平行。
    static func estimateSkewSlope(of blocks: [OCRTextBlock]) -> CGFloat {
        let normalBlocks = blocks.filter { $0.height > 0 && $0.height < 0.06 }
        var anchors: [(dx: CGFloat, dy: CGFloat, minHeight: CGFloat)] = []
        var allPairs: [(dx: CGFloat, dy: CGFloat, maxHeight: CGFloat)] = []
        for (i, a) in normalBlocks.enumerated() {
            for b in normalBlocks[(i + 1)...] {
                let dx = b.minX - a.minX
                let dy = b.midY - a.midY
                let minH = min(a.height, b.height)
                let maxH = max(a.height, b.height)
                if abs(dx) >= 0.04, abs(dy) <= minH * 0.65, abs(dy) < abs(dx) * 0.20 {
                    anchors.append((dx, dy, minH))
                }
                if abs(dx) >= 0.08, abs(dy) < 0.09 {
                    allPairs.append((dx, dy, maxH))
                }
            }
        }
        guard !anchors.isEmpty else { return 0 }

        var candidates: [CGFloat] = [0]
        candidates.append(contentsOf: anchors.map { $0.dy / $0.dx })
        let step = max(1, candidates.count / 250)
        var bestSlope: CGFloat = 0
        var bestAnchorScore = -1
        var bestTotalScore = -1
        for idx in stride(from: 0, to: candidates.count, by: step) {
            let slope = candidates[idx]
            guard abs(slope) < 0.20 else { continue }
            var anchorScore = 0
            for p in anchors where abs(p.dy - slope * p.dx) <= min(0.006, p.minHeight * 0.35) {
                anchorScore += 1
            }
            var totalScore = 0
            for p in allPairs where abs(p.dy - slope * p.dx) <= min(0.010, p.maxHeight * 0.55) {
                totalScore += 1
            }
            if anchorScore > bestAnchorScore
                || (anchorScore == bestAnchorScore && totalScore > bestTotalScore)
                || (anchorScore == bestAnchorScore && totalScore == bestTotalScore && abs(slope) < abs(bestSlope)) {
                bestAnchorScore = anchorScore
                bestTotalScore = totalScore
                bestSlope = slope
            }
        }
        return max(-0.35, min(0.35, bestSlope))
    }

    /// 先做 90° 横竖拍自适应与去倾斜校正,再按垂直中心聚类成行、按水平坐标从左到右拼接,保留斜拍多列表格的行结构。
    static func reconstructLines(from rawBlocks: [OCRTextBlock]) -> String {
        guard !rawBlocks.isEmpty else { return "" }
        if appearsRotated90Degrees(rawBlocks) {
            // 横拍可能是顺时针或逆时针 90°：分别映射到横向阅读坐标系，按医疗字段可解析度与版式启发式择优
            let ccwBlocks = reoriented90Blocks(rawBlocks, clockwise: false)
            let cwBlocks = reoriented90Blocks(rawBlocks, clockwise: true)
            let ccwText = assembleLines(from: ccwBlocks)
            let cwText = assembleLines(from: cwBlocks)
            return rotatedReconstructionScore(cwText) > rotatedReconstructionScore(ccwText) ? cwText : ccwText
        }
        return assembleLines(from: rawBlocks)
    }

    /// 将整体旋转 90° 的文字块映射回标准横向阅读坐标系（Vision 坐标原点在左下角，midY 越大越靠上）。
    private static func reoriented90Blocks(_ rawBlocks: [OCRTextBlock], clockwise: Bool) -> [OCRTextBlock] {
        rawBlocks.map { b in
            if clockwise {
                // 页面顶部朝右：行首在上方（midY 大），首行在右侧（minX 大）
                return OCRTextBlock(
                    text: b.text,
                    minX: 1.0 - b.midY,
                    midY: b.minX,
                    height: b.width,
                    width: b.height
                )
            }
            // 页面顶部朝左：行首在下方（midY 小），首行在左侧（minX 小）
            return OCRTextBlock(
                text: b.text,
                minX: b.midY,
                midY: 1.0 - b.minX,
                height: b.width,
                width: b.height
            )
        }
    }

    private static let unitPrefixRegex = rx(#"^(?:mmol/L|μmol/L|umol/L|mg/L|g/L|10\^?(?:9|12)/L|ng/mL|pg/mL|mIU/L|uIU/mL|IU/mL|U/L|mmHg|fL|pg|%)(?:\s|$)"#, caseInsensitive: true)
    private static let rangePrefixRegex = rx(#"^\d+(?:\.\d+)?\s*[-~～—]\s*\d+(?:\s|$)"#)
    private static let headerPrefixRegex = rx(#"^(?:医院|报告|检验|处方|诊断|姓名|科室|费用|票据)"#)

    /// 评估 90° 旋转候选文本：优先看能否解析出指标/就诊字段，其次惩罚以单位或参考区间开头的倒序行、奖励顶部标题行。
    private static func rotatedReconstructionScore(_ text: String) -> Double {
        let candidates = MedicalTextParser().parse(text: text)
        let obsCount = candidates.filter { $0.kind == .observation }.count
        let fieldCount = candidates.filter { $0.kind == .conditionLink || $0.kind == .medication || $0.kind == .expense }.count
        var score = Double(obsCount) * 10.0 + Double(fieldCount) * 3.0
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        for (idx, line) in lines.enumerated() {
            let range = NSRange(location: 0, length: (line as NSString).length)
            if unitPrefixRegex.firstMatch(in: line, range: range) != nil { score -= 4.0 }
            if rangePrefixRegex.firstMatch(in: line, range: range) != nil { score -= 3.0 }
            if headerPrefixRegex.firstMatch(in: line, range: range) != nil {
                score += idx < max(1, lines.count / 3) ? 2.0 : 0.5
            }
        }
        return score
    }

    private static func rx(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        (try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []))
            ?? NSRegularExpression()
    }

    private static func assembleLines(from blocks: [OCRTextBlock]) -> String {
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
                let sortedYs = currentRow.map(\.adjY).sorted()
                let anchorY = sortedYs[sortedYs.count / 2]
                let refHeight = max(rowHeights[lastIdx], item.block.height, 0.008)
                if abs(item.adjY - anchorY) <= refHeight * 0.75 {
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

    /// 医院电子 PDF 常按“列”输出文字流：字数足够但项目名与数值错位。
    /// 先用规则解析器试跑：若化验单一项指标都未解析出，或文中检验单位数明显多于已解析指标数（存在漏行/错位），才回退 Vision；
    /// 单项/双项复查等本身项数少但行列对齐的电子报告直接走快速原生文字通道。
    static func shouldFallbackToVisionForNativePDF(_ text: String) -> Bool {
        let parsed = MedicalTextParser().parse(text: text)
        let obsCount = parsed.filter { $0.kind == .observation }.count
        if obsCount >= 3 { return false }
        let isLabDoc = parsed.contains { $0.kind == .documentType && $0.documentType == DocumentKind.labReport.rawValue }
            || text.contains("检验报告") || text.contains("化验单") || text.contains("参考范围") || text.contains("参考区间")
        if isLabDoc && obsCount == 0 { return true }
        guard let unitRegex = try? NSRegularExpression(
            pattern: #"mmol/L|umol/L|μmol/L|mg/L|g/L|10\^9/L|10\^12/L|U/L|IU/L|ng/mL|pg/mL"#,
            options: [.caseInsensitive]
        ) else { return false }
        let unitHits = unitRegex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        if isLabDoc { return unitHits > obsCount }
        return unitHits >= 4 && unitHits > obsCount
    }

    /// 判断原生文字是否可靠：除长文本可读性检查外，单项/双项短报告虽不足 120 字，但只要无乱码且能解析出有效指标，同样可靠。
    static func hasReliableNativePDFContent(_ text: String) -> Bool {
        if isUsableNativePDFText(text) { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let hasGarbled = trimmed.unicodeScalars.contains {
            $0.value == 0xFFFD || (0xE000...0xF8FF).contains($0.value)
        }
        guard !hasGarbled else { return false }
        return MedicalTextParser().parse(text: trimmed).contains { $0.kind == .observation }
    }

    /// 回退 Vision 后与原生文字择优：只有 Vision 实际解析出更多指标（或原生文本本身不可用）时才替换，绝不丢弃原生已读准的指标。
    static func shouldPreferVisionText(_ visionText: String, overNative native: String) -> Bool {
        let trimmedVision = visionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVision.isEmpty else { return false }
        let parser = MedicalTextParser()
        let nativeObs = parser.parse(text: native).filter { $0.kind == .observation }.count
        let visionObs = parser.parse(text: trimmedVision).filter { $0.kind == .observation }.count
        if nativeObs > 0 { return visionObs > nativeObs }
        guard hasReliableNativePDFContent(native) else { return true }
        return visionObs > 0 || trimmedVision.count >= native.count
    }

    static func isLockedPDF(data: Data) -> Bool {
        guard let pdf = PDFDocument(data: data) else { return false }
        return pdf.isEncrypted && pdf.isLocked
    }

    private static func cfDataRect(_ rect: CGRect) -> CFData {
        var value = rect
        return withUnsafeBytes(of: &value) { Data($0) } as CFData
    }

    /// 用密码解锁 PDF 并返回真正无密码的明文 PDF 数据；密码错误返回 nil。
    /// 对“用户密码+所有者密码”PDF，PDFKit 的 dataRepresentation() 仍可能保留加密；此时用 CGPDFDocument + drawPDFPage
    /// 原样嵌入页面流，并以 CFData 传入 MediaBox/CropBox 与 Rotate，完整保留原生文字层、非零裁剪框偏移和旋转角。
    static func unlockPDF(data: Data, password: String) -> Data? {
        guard !password.isEmpty, let pdf = PDFDocument(data: data) else { return nil }
        if !pdf.isEncrypted { return data }
        guard !pdf.isLocked || pdf.unlock(withPassword: password) else { return nil }
        if let rep = pdf.dataRepresentation(), !isLockedPDF(data: rep) {
            return rep
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let cgDoc = CGPDFDocument(provider),
              cgDoc.unlockWithPassword(password),
              cgDoc.numberOfPages > 0,
              let firstPage = cgDoc.page(at: 1) else { return nil }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData) else { return nil }
        var firstMediaBox = firstPage.getBoxRect(.mediaBox)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &firstMediaBox, nil) else { return nil }
        for index in 1...cgDoc.numberOfPages {
            guard let cgPage = cgDoc.page(at: index) else { continue }
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: cfDataRect(cgPage.getBoxRect(.mediaBox)),
                kCGPDFContextCropBox: cfDataRect(cgPage.getBoxRect(.cropBox)),
                "Rotate" as CFString: cgPage.rotationAngle
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)
            ctx.saveGState()
            ctx.drawPDFPage(cgPage)
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let result = out as Data
        guard let rewritten = PDFDocument(data: result), !rewritten.isEncrypted, !rewritten.isLocked else { return nil }
        return result
    }

    func recognize(data: Data, mimeType: String) async throws -> (text: String, engine: String) {
        if mimeType == "application/pdf" {
            guard let pdf = PDFDocument(data: data) else { throw OCRServiceError.invalidPDF }
            if pdf.isEncrypted && pdf.isLocked {
                throw OCRServiceError.encryptedPDF
            }
            let native = (pdf.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.hasReliableNativePDFContent(native), !Self.shouldFallbackToVisionForNativePDF(native) {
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
            if Self.shouldPreferVisionText(visionText, overNative: native) {
                return (visionText, "apple_vision")
            }
            return (native, "pdfkit_native")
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

    /// 渲染 PDF 页面用于 Vision 识别：
    /// - 使用可见区域 cropBox（PDFKit draw 内部已将 cropBox 原点归零，无需重复平移）；
    /// - bounds(for:) 返回未旋转尺寸，/Rotate 为 90°/270° 时须交换宽高，避免旋转页被裁切。
    func render(page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let quarterTurns = ((page.rotation % 360) + 360) % 360
        let swapsAxes = quarterTurns == 90 || quarterTurns == 270
        let pageSize = swapsAxes ? CGSize(width: box.height, height: box.width) : box.size
        let maxDim = max(pageSize.width, pageSize.height)
        // 控制超大尺寸 PDF 渲染分辨率,避免长报告内存飙升
        let scale: CGFloat = maxDim > 0 ? min(2.5, 2600.0 / maxDim) : 2.0
        let size = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.cgContext.saveGState()
            ctx.cgContext.scaleBy(x: scale, y: scale)
            ctx.cgContext.translateBy(x: 0, y: pageSize.height)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            page.draw(with: .cropBox, to: ctx.cgContext)
            ctx.cgContext.restoreGState()
        }
        return img.cgImage
    }

    /// 医疗高频词汇表(注入 Apple Vision customWords,显著降低 10^9/L、HbA1c、umol/L 等误识率)
    static let medicalCustomWords: [String] = {
        var words: Set<String> = [
            "10^9/L", "10^12/L", "mmol/L", "umol/L", "mg/L", "g/L", "U/L", "U/mL",
            "ng/mL", "pg/mL", "mIU/L", "uIU/mL", "IU/mL", "mmHg", "fL", "pg",
            "阴性", "阳性", "弱阳性", "未检出", "参考值", "参考范围", "检验科报告单",
            "费用合计", "医疗费总额", "统筹基金支付", "个人自付", "超声提示", "影像印象",
        ]
        for seed in IndicatorCatalog.defaults {
            words.insert(seed.canonical)
            for alias in seed.aliases { words.insert(alias) }
            for u in seed.units { words.insert(u) }
        }
        return Array(words)
    }()

    /// 复用单个 CIContext 避免批量 OCR 时反复创建销毁 Metal 上下文
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 对淡字热敏纸/低对比度照片做轻量对比度与锐化增强(仅作用于 OCR 内存副本,不改用户原图)
    static func enhanceImageForOCR(_ cgImage: CGImage) -> CGImage {
        let ciImage = CIImage(cgImage: cgImage)
        guard let colorFilter = CIFilter(name: "CIColorControls") else { return cgImage }
        colorFilter.setValue(ciImage, forKey: kCIInputImageKey)
        colorFilter.setValue(1.12, forKey: kCIInputContrastKey)
        colorFilter.setValue(0.0, forKey: kCIInputSaturationKey)
        guard let contrasted = colorFilter.outputImage else { return cgImage }
        let sharpened: CIImage
        if let sharp = CIFilter(name: "CISharpenLuminance") {
            sharp.setValue(contrasted, forKey: kCIInputImageKey)
            sharp.setValue(0.35, forKey: kCIInputSharpnessKey)
            sharpened = sharp.outputImage ?? contrasted
        } else {
            sharpened = contrasted
        }
        return sharedCIContext.createCGImage(sharpened, from: sharpened.extent) ?? cgImage
    }

    /// 合并长截图相邻分片的重叠行:匹配上一片末尾与下一片开头的最长连续重叠段,避免误删非重叠表头行。
    static func mergeTiledTexts(_ chunks: [String]) -> String {
        var mergedLines: [String] = []
        for chunk in chunks {
            let lines = chunk.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if mergedLines.isEmpty {
                mergedLines = lines
                continue
            }
            let maxOverlap = min(8, mergedLines.count, lines.count)
            var overlapLen = 0
            if maxOverlap > 0 {
                for len in stride(from: maxOverlap, through: 1, by: -1) {
                    if Array(mergedLines.suffix(len)) == Array(lines.prefix(len)) {
                        overlapLen = len
                        break
                    }
                }
            }
            mergedLines.append(contentsOf: lines.dropFirst(overlapLen))
        }
        return mergedLines.joined(separator: "\n")
    }

    private func recognizeImageMaybeTiled(_ cgImage: CGImage) async throws -> String {
        let w = cgImage.width
        let h = cgImage.height
        // 超长竖图(如微信小程序长报告截图,高宽比 > 2.4 且高度 > 2600px)自动按带重叠的分片识别再拼接,
        // 避免整图塞给 Vision 被压缩成糊图导致丢字。
        if w > 0, h > 2600, Double(h) / Double(w) > 2.4 {
            let tileH = max(Int(Double(w) * 1.8), 1600)
            let overlap = 180
            var y = 0
            var chunks: [String] = []
            while y < h {
                let sliceH = min(tileH, h - y)
                let rect = CGRect(x: 0, y: y, width: w, height: sliceH)
                if let cropped = cgImage.cropping(to: rect) {
                    let enhanced = Self.enhanceImageForOCR(cropped)
                    let text = try await recognizeSingleCGImage(enhanced)
                    if !text.isEmpty { chunks.append(text) }
                }
                if y + sliceH >= h { break }
                y += max(tileH - overlap, 400)
            }
            return Self.mergeTiledTexts(chunks)
        }
        let enhanced = Self.enhanceImageForOCR(cgImage)
        return try await recognizeSingleCGImage(enhanced)
    }

    private func recognizeCGImage(_ cgImage: CGImage) async throws -> String {
        try await recognizeImageMaybeTiled(cgImage)
    }

    private func recognizeSingleCGImage(_ cgImage: CGImage) async throws -> String {
        try Task.checkCancellation()
        let requestBox = VisionRequestBox()
        let contBox = OCRContinuationBox<String>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                contBox.store(continuation)
                let request = VNRecognizeTextRequest { request, error in
                    if let error {
                        contBox.resumeOnce(with: .failure(error))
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
                    contBox.resumeOnce(with: .success(Self.reconstructLines(from: blocks)))
                }
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = true
                request.customWords = Self.medicalCustomWords
                if #available(iOS 16.0, *) {
                    request.revision = VNRecognizeTextRequestRevision3
                }
                requestBox.attach(request)
                // 同步 Vision 推理放到专用队列，避免占用 Swift 并发协同线程池；handler 在队列内创建，取消时中断推理
                Self.visionQueue.async {
                    do {
                        // GCD 队列无 Swift Task 上下文，必须读取加锁的 requestBox 取消标志
                        if requestBox.isCancelled { throw CancellationError() }
                        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                        try handler.perform([request])
                        // onCancel 或 Vision 回调已恢复时此处为安全空操作；否则在 perform 返回后兜底恢复一次
                        contBox.resumeOnce(with: .failure(CancellationError()))
                    } catch {
                        contBox.resumeOnce(with: .failure(error))
                    }
                }
            }
        } onCancel: {
            // 取消必须立即恢复 continuation：Vision 在取消后可能跳过回调或延迟返回，不能只等 perform 兜底，
            // 否则上层 onFinish / 重试状态会被拖住数十秒。后续回调/兜底由 contBox 保证只恢复一次。
            requestBox.cancel()
            contBox.resumeOnce(with: .failure(CancellationError()))
        }
    }

    private static let visionQueue = DispatchQueue(
        label: "com.cdcloud.localmedicalarchive.vision", qos: .userInitiated, attributes: .concurrent
    )
}

/// 持有当前 Vision 请求，使 Swift Task 取消时能同步调用 VNRequest.cancel() 中断正在执行的 OCR。
private final class VisionRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ request: VNRecognizeTextRequest) {
        lock.lock()
        if cancelled {
            lock.unlock()
            request.cancel()
            return
        }
        self.request = request
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = request
        request = nil
        lock.unlock()
        current?.cancel()
    }
}

/// 保证 continuation 仅恢复一次（Vision 回调报错与 perform 抛错不会双重 resume 崩溃）。
/// 线程安全的 continuation 一次性恢复盒：兼容「onCancel 先于 continuation store 到达」与「store 已存在后被并发取消/回调」两种时序，且总在锁外恢复 continuation 防重入死锁。
private final class OCRContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var finishedResult: Result<T, any Error>?

    func store(_ continuation: CheckedContinuation<T, any Error>) {
        lock.lock()
        if let finishedResult {
            lock.unlock()
            continuation.resume(with: finishedResult)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resumeOnce(with result: Result<T, any Error>) {
        lock.lock()
        guard finishedResult == nil else {
            lock.unlock()
            return
        }
        finishedResult = result
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

final class OCRResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    func resumeOnce(_ body: () -> Void) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        lock.unlock()
        body()
    }
}

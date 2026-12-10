import Foundation
import PDFKit
import UIKit

/// 按需将同一份多页报告的图片或 PDF 原件合并为单份多页 PDF（由核对页「与上一张合并」触发）。
enum ScannedPDFAssembler {
    /// 按顺序把多份图片或 PDF 原件合并为一份 PDF；已有 PDF 保留原始页面与文字层，图片逐张解码避免峰值内存
    static func combineDocuments(_ payloads: [(data: Data, mimeType: String)]) -> Data? {
        let combined = PDFDocument()
        var insertIndex = 0
        for payload in payloads {
            if payload.mimeType == "application/pdf" {
                guard let pdf = PDFDocument(data: payload.data) else { return nil }
                for pageIndex in 0..<pdf.pageCount {
                    guard let page = pdf.page(at: pageIndex) else { return nil }
                    combined.insert(page, at: insertIndex)
                    insertIndex += 1
                }
            } else {
                let page: PDFPage? = autoreleasepool {
                    guard let img = UIImage(data: payload.data), img.size.width > 0, img.size.height > 0 else { return nil }
                    return PDFPage(image: img)
                }
                guard let page else { return nil }
                combined.insert(page, at: insertIndex)
                insertIndex += 1
            }
        }
        guard combined.pageCount > 0 else { return nil }
        return combined.dataRepresentation()
    }
}

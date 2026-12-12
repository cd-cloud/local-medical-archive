import Foundation
import PDFKit
import UIKit

/// 按需将同一份多页报告的图片或 PDF 原件合并为单份多页 PDF（由核对页「与上一张合并」触发）。
enum ScannedPDFAssembler {
    enum AssemblyError: Error, LocalizedError, Equatable {
        case encryptedPDF
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .encryptedPDF: "PDF 设有打开密码，请先输入密码解锁后再合并"
            case .invalidPayload: "合并原件失败，请确认原件文件完整后重试"
            }
        }
    }

    /// 按顺序把多份图片或 PDF 原件合并为一份 PDF；已有 PDF 保留原始页面与文字层，图片逐张解码避免峰值内存
    static func combineDocuments(_ payloads: [(data: Data, mimeType: String)]) -> Data? {
        try? combineDocumentsThrowing(payloads)
    }

    static func combineDocumentsThrowing(_ payloads: [(data: Data, mimeType: String)]) throws -> Data {
        let combined = PDFDocument()
        var insertIndex = 0
        for payload in payloads {
            if payload.mimeType == "application/pdf" {
                guard let pdf = PDFDocument(data: payload.data) else { throw AssemblyError.invalidPayload }
                if pdf.isEncrypted && pdf.isLocked { throw AssemblyError.encryptedPDF }
                guard pdf.pageCount > 0 else { throw AssemblyError.invalidPayload }
                for pageIndex in 0..<pdf.pageCount {
                    guard let page = pdf.page(at: pageIndex) else { throw AssemblyError.invalidPayload }
                    combined.insert(page, at: insertIndex)
                    insertIndex += 1
                }
            } else {
                let page: PDFPage? = autoreleasepool {
                    guard let img = UIImage(data: payload.data), img.size.width > 0, img.size.height > 0 else { return nil }
                    return PDFPage(image: img)
                }
                guard let page else { throw AssemblyError.invalidPayload }
                combined.insert(page, at: insertIndex)
                insertIndex += 1
            }
        }
        guard combined.pageCount > 0, let data = combined.dataRepresentation() else {
            throw AssemblyError.invalidPayload
        }
        return data
    }
}

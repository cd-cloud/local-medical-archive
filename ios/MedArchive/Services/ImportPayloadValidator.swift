import Foundation
import PDFKit

/// 入库前原件格式校验：图片已由 `ImportImageNormalizer` 解码校验；PDF 需具备 PDF 头且 PDFKit 可打开（加密锁住的 PDF 允许入库后解锁）。
/// 损坏或非 PDF 字节明确报错，绝不作为「新存成功」计数，也不静默写入 `ocrEngine == failed` 伪装成功。
enum ImportPayloadValidator {
    static func pdfFailureReason(_ data: Data) -> String? {
        guard data.count >= 8,
              data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
              let document = PDFDocument(data: data) else {
            return "PDF 文件已损坏或格式不完整，无法导入（原文件未删除，可修复后重试）"
        }
        guard document.isLocked || document.pageCount > 0 else {
            return "PDF 文件没有可读取页面，无法导入（原文件未删除，可修复后重试）"
        }
        return nil
    }
}

import Foundation
import UIKit

/// 将 VisionKit 一次连拍的多页扫描图合并为单份多页 PDF：
/// 同一份多页化验单/病历只需核对一次、归档一次，不再拆成 N 份独立单据逐张确认。
enum ScannedPDFAssembler {
    static func makePDF(fromJPEGPages pages: [Data]) -> Data? {
        guard !pages.isEmpty else { return nil }
        if pages.count == 1 { return pages[0] }
        let images = pages.compactMap { UIImage(data: $0) }
        guard images.count == pages.count,
              let firstSize = images.first?.size, firstSize.width > 0, firstSize.height > 0 else {
            return nil
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: firstSize))
        return renderer.pdfData { ctx in
            for img in images {
                let size = img.size
                guard size.width > 0, size.height > 0 else { continue }
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                img.draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }
}

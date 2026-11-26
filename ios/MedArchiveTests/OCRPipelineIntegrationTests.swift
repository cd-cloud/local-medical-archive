import Foundation
import Testing
import UIKit
@testable import MedArchive

/// 真实 Apple Vision + PDFKit 端到端识别测试(使用虚构高仿真样本)
struct OCRPipelineIntegrationTests {
    private func fixtureURL(_ name: String) throws -> URL {
        let bundle = Bundle(for: BundleToken.self)
        if let url = bundle.url(forResource: name, withExtension: nil)
            ?? bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") {
            return url
        }
        // Fallback: 工程目录下的 Fixtures
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
    }

    @Test func pdfkitExtractsNativeTableAndParserFindsAllKeyIndicators() async throws {
        let data = try Data(contentsOf: try fixtureURL("biochem.pdf"))
        let (text, engine) = try await OCRService().recognize(data: data, mimeType: "application/pdf")
        #expect(engine == "pdfkit_native")
        let cands = MedicalTextParser().parse(text: text)
        let obs = cands.filter { $0.kind == .observation }
        #expect(obs.count >= 12)
        #expect(obs.contains { $0.name == "糖化血红蛋白" && $0.valueNumeric == 7.8 })
        #expect(obs.contains { $0.name == "肌酐" && $0.valueNumeric == 68.5 })
        #expect(obs.contains { $0.name == "钠" && $0.unit == "mmol/L" })
    }

    @Test func appleVisionRecognizesTiltedCBCPhotoAndExtractsRows() async throws {
        let data = try Data(contentsOf: try fixtureURL("cbc-photo.jpg"))
        let (text, engine) = try await OCRService().recognize(data: data, mimeType: "image/jpeg")
        #expect(engine == "apple_vision")
        #expect(!text.isEmpty)
        let cands = MedicalTextParser().parse(text: text)
        let obs = cands.filter { $0.kind == .observation }
        let hb = obs.first { $0.name == "血红蛋白" }
        let wbc = obs.first { $0.name == "白细胞计数" }
        #expect(hb?.valueNumeric == 128.0)
        #expect(wbc?.valueNumeric == 6.82)
        #expect(wbc?.unit == "10^9/L")
    }
}

private final class BundleToken {}

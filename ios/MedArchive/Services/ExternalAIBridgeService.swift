import Foundation
import UIKit

/// 免 API Key 的「AI App 接力识别」工具:
/// 1) 复制前尝试遮盖常见隐私字段，供用户核对; 2) 打包与 API 模式一致的结构化提取指令;
/// 3) 解析用户从 Kimi / 豆包 / ChatGPT 等消费级 App 复制回来的 JSON 回复。
enum ExternalAIBridgeService {
    struct InstalledApp: Identifiable, Sendable {
        let id: String
        let name: String
        let scheme: String
    }

    static let knownApps: [InstalledApp] = [
        .init(id: "kimi", name: "Kimi", scheme: "kimi://"),
        .init(id: "chatgpt", name: "ChatGPT", scheme: "chatgpt://"),
        .init(id: "doubao", name: "豆包", scheme: "doubao://"),
        .init(id: "deepseek", name: "DeepSeek", scheme: "deepseek://"),
    ]

    static var isAvailable: Bool { LaunchCapabilities.externalAIEnabled }

    @MainActor
    static func installedApps() -> [InstalledApp] {
        guard isAvailable else { return [] }
        return knownApps.filter { item in
            guard let url = URL(string: item.scheme) else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    @MainActor
    static func open(_ app: InstalledApp) {
        guard isAvailable else { return }
        if let url = URL(string: app.scheme) {
            UIApplication.shared.open(url)
        }
    }

    static func deidentify(_ text: String) -> String { TextRedactor.deidentify(text) }

    /// 界面只展示需要用户核对隐私的单据文字,不让几百字系统指令和 JSON 模板淹没正文
    static func reviewableDocumentText(ocrText: String) -> String {
        String(deidentify(ocrText).prefix(8000))
    }

    static func reviewableEncounterText(ocrText: String) -> String {
        String(deidentify(ocrText).prefix(12000))
    }

    /// 用户核对并授权复制/分享时,再自动拼上提取指令与 JSON 格式要求
    static func wrapDocumentPrompt(reviewedText: String) -> String {
        let pack = AIService.sharedPromptPack
        let body = pack.document_prompt_template.replacingOccurrences(of: "{{OCR_TEXT}}", with: reviewedText)
        return pack.system + "\n\n" + body
    }

    static func wrapEncounterPrompt(reviewedText: String) -> String {
        let pack = AIService.sharedPromptPack
        let body = pack.encounter_prompt_template.replacingOccurrences(of: "{{OCR_TEXT}}", with: reviewedText)
        return pack.system + "\n\n" + body
    }

    private static func isValidJSONObject(_ s: String) -> Bool {
        guard let data = s.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    /// 从 AI 回复中稳健提取 JSON 对象:
    /// 1) 优先提取 ```json ... ``` 围栏块;
    /// 2) 其次做花括号平衡扫描,避免正文解释中的 "{示例}" 干扰。
    static func extractJSONObjectString(from raw: String) -> String? {
        if let rx = try? NSRegularExpression(pattern: #"```(?:json)?\s*([\s\S]*?)```"#) {
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            for m in rx.matches(in: raw, range: range) {
                guard let r = Range(m.range(at: 1), in: raw) else { continue }
                let inside = raw[r].trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidJSONObject(inside) { return inside }
            }
        }
        let cleaned = AIService.stripCodeFences(raw)
        if isValidJSONObject(cleaned) { return cleaned }

        // 平衡括号扫描(尊重字符串引号与转义),选最长的合法 JSON 对象
        var best: String?
        let chars = Array(cleaned)
        var i = 0
        while i < chars.count {
            if chars[i] == "{" {
                var depth = 0
                var inStr = false
                var escaped = false
                var j = i
                while j < chars.count {
                    let ch = chars[j]
                    if inStr {
                        if escaped { escaped = false }
                        else if ch == "\\" { escaped = true }
                        else if ch == "\"" { inStr = false }
                    } else {
                        if ch == "\"" { inStr = true }
                        else if ch == "{" { depth += 1 }
                        else if ch == "}" {
                            depth -= 1
                            if depth == 0 {
                                let candidate = String(chars[i...j])
                                if isValidJSONObject(candidate), candidate.count > (best?.count ?? 0) {
                                    best = candidate
                                }
                                i = j
                                break
                            }
                        }
                    }
                    j += 1
                }
            }
            i += 1
        }
        return best
    }

    static func parseDocumentReply(_ raw: String, provider: String = "external_ai_app") throws -> [ParsedCandidate] {
        guard let jsonStr = extractJSONObjectString(from: raw),
              let data = jsonStr.data(using: .utf8) else {
            throw AIConfigError.invalidResponse
        }
        let decoded = try JSONDecoder().decode(AIDocumentExtraction.self, from: data)
        let cands = AIService.candidates(from: decoded, provider: provider)
        if cands.isEmpty { throw AIConfigError.invalidResponse }
        return cands
    }

    static func parseEncounterReply(_ raw: String) throws -> AIEncounterDraft {
        guard let jsonStr = extractJSONObjectString(from: raw),
              let data = jsonStr.data(using: .utf8) else {
            throw AIConfigError.invalidResponse
        }
        let draft = try JSONDecoder().decode(AIEncounterDraft.self, from: data)
        guard draft.hasContent else { throw AIConfigError.invalidResponse }
        return draft
    }
}

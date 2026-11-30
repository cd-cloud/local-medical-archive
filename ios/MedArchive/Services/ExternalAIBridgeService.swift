import Foundation
import UIKit

/// 免 API Key 的「AI App 接力识别」工具:
/// 1) 复制前自动脱敏患者隐私信息; 2) 打包与 API 模式一致的结构化提取指令;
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

    @MainActor
    static func installedApps() -> [InstalledApp] {
        knownApps.filter { item in
            guard let url = URL(string: item.scheme) else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    @MainActor
    static func open(_ app: InstalledApp) {
        if let url = URL(string: app.scheme) {
            UIApplication.shared.open(url)
        }
    }

    private static func replaceRegex(_ pattern: String, in text: String, template: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return rx.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// 脱敏规则:隐藏患者姓名、18位身份证号、手机号、>=7位的病历号/条码号/票据号;
    /// 保留日期、医院、科室、指标名、数值、单位、参考区间与费用金额。
    static func deidentify(_ text: String) -> String {
        var s = text
        // 1. 身份证(18位)
        s = replaceRegex(#"\b\d{17}[\dXx]\b"#, in: s, template: "[证件号已隐藏]")
        // 2. 手机号
        s = replaceRegex(#"\b1[3-9]\d{9}\b"#, in: s, template: "[电话已隐藏]")
        // 3. 患者姓名(匹配"姓名/患者姓名/病人姓名/患者"标签后的2~4个汉字,避免误伤"送检医生"等)
        s = replaceRegex(
            #"((?:患者姓名|病人姓名|姓名|患者)\s*[:：]\s*)[\p{Han}·]{2,4}"#,
            in: s,
            template: "$1***"
        )
        s = replaceRegex(
            #"((?:患者姓名|病人姓名|姓名)\s+)[\p{Han}·]{2,4}(?=\s|$)"#,
            in: s,
            template: "$1***"
        )
        // 4. >=7位的长数字编号(病历号/门诊号/条码号/发票号码等),但保留8位有效日期(如 20230320)
        s = replaceRegex(
            #"(?<![\d])(?!(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?![\d]))\d{7,}"#,
            in: s,
            template: "[编号已隐藏]"
        )
        return s
    }

    static func buildDocumentPrompt(ocrText: String) -> String {
        let pack = AIService.sharedPromptPack
        let safeText = deidentify(ocrText)
        let body = pack.document_prompt_template.replacingOccurrences(
            of: "{{OCR_TEXT}}", with: String(safeText.prefix(8000))
        )
        return pack.system + "\n\n" + body
    }

    static func buildEncounterPrompt(ocrText: String) -> String {
        let pack = AIService.sharedPromptPack
        let safeText = deidentify(ocrText)
        let body = pack.encounter_prompt_template.replacingOccurrences(
            of: "{{OCR_TEXT}}", with: String(safeText.prefix(12000))
        )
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
        return try JSONDecoder().decode(AIEncounterDraft.self, from: data)
    }
}

import Foundation
import Security

enum AIConfigError: Error, LocalizedError, Equatable {
    case disabled
    case launchCapabilityDisabled
    case missingBaseURL
    case missingModel
    case remoteNotAuthorized
    case missingAPIKey
    case invalidResponse
    case redirectBlocked
    case httpError(Int)
    case insufficientBalance
    case rateLimited
    case retiredModel(String)
    case emptyContent
    case truncatedOutput

    var errorDescription: String? {
        switch self {
        case .disabled: "AI 未启用，请先在「设置 → AI 辅助识别」中开启并配置"
        case .launchCapabilityDisabled: "当前版本仅支持本机识别与整理，未开放外部 AI"
        case .missingBaseURL: "请填写有效的 AI API 地址（公网/远程服务须使用 HTTPS，仅本机或局域网私有地址可用 HTTP）"
        case .missingModel: "请填写模型名称"
        case .remoteNotAuthorized: "远程服务需勾选授权：脱敏后的单据文本将发送至该服务"
        case .missingAPIKey: "远程服务需要填写 API Key"
        case .invalidResponse: "AI 返回格式异常，请检查模型是否支持 JSON 输出"
        case .redirectBlocked: "AI 服务返回了跨域或降级重定向，已拦截以保护 API Key 与病历隐私"
        case .httpError(let code): "AI 服务返回 HTTP \(code)，请检查 API Key、模型名称与额度"
        case .insufficientBalance: "AI 服务账户余额不足（HTTP 402），请前往对应平台充值后重试"
        case .rateLimited: "AI 服务请求过于频繁（HTTP 429），请稍后重试"
        case .retiredModel(let model): "模型 \(model) 已从 DeepSeek 官方下线，请改用 deepseek-flash 或 deepseek-v4-pro"
        case .emptyContent: "AI 返回内容为空，请确认模型支持 JSON 输出且提示词包含 JSON 要求"
        case .truncatedOutput: "AI 输出达到长度上限被截断，请减少单次整理的单据数量后重试"
        }
    }
}

/// API Key 仅存 iOS Keychain,不进入 UserDefaults / SwiftData / 备份包
enum AIKeychainStore {
    private static let service = "com.cdcloud.localmedicalarchive.ai"
    private static let account = "api_key"

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if key.isEmpty {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(key.utf8)
        let status = SecItemCopyMatching(base as CFDictionary, nil)
        if status == errSecSuccess {
            return SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        } else {
            var attrs = base
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
        }
    }
}

struct AIPreset: Sendable {
    let id: String
    let label: String
    let baseURL: String
    let model: String

    static let all: [AIPreset] = [
        .init(id: "kimi", label: "Kimi (Moonshot)", baseURL: "https://api.moonshot.cn/v1", model: "kimi-k2-0905-preview"),
        .init(id: "deepseek", label: "DeepSeek", baseURL: "https://api.deepseek.com", model: "deepseek-flash"),
        .init(id: "openai", label: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
        .init(id: "custom", label: "自定义 OpenAI 兼容端点", baseURL: "", model: ""),
    ]
}

@MainActor
@Observable
final class AISettingsStore {
    static let shared = AISettingsStore()

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "lma_ai_enabled") }
    }
    var provider: String {
        didSet { UserDefaults.standard.set(provider, forKey: "lma_ai_provider") }
    }
    var baseURL: String {
        didSet {
            if AIEndpointPolicy.origin(oldValue) != AIEndpointPolicy.origin(baseURL) {
                clearAPIKey()
                allowRemote = false
            }
            UserDefaults.standard.set(baseURL, forKey: "lma_ai_base_url")
        }
    }
    var model: String {
        didSet { UserDefaults.standard.set(model, forKey: "lma_ai_model") }
    }
    var allowRemote: Bool {
        didSet { UserDefaults.standard.set(allowRemote, forKey: "lma_ai_allow_remote") }
    }
    var autoExtractOnScan: Bool {
        didSet { UserDefaults.standard.set(autoExtractOnScan, forKey: "lma_ai_auto_extract") }
    }

    /// Keychain 变更版本号,让 SwiftUI 在保存/清除 API Key 时自动刷新界面
    private(set) var keyRevision: Int = 0

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: "lma_ai_enabled")
        provider = d.string(forKey: "lma_ai_provider") ?? "kimi"
        baseURL = d.string(forKey: "lma_ai_base_url") ?? "https://api.moonshot.cn/v1"
        model = d.string(forKey: "lma_ai_model") ?? "kimi-k2-0905-preview"
        allowRemote = d.bool(forKey: "lma_ai_allow_remote")
        autoExtractOnScan = d.bool(forKey: "lma_ai_auto_extract")
    }

    @discardableResult
    func saveAPIKey(_ key: String) -> Bool {
        guard let origin = AIEndpointPolicy.origin(baseURL),
              AIKeychainStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        UserDefaults.standard.set(origin, forKey: "lma_ai_key_origin")
        keyRevision += 1
        return true
    }

    @discardableResult
    func clearAPIKey() -> Bool {
        let removed = AIKeychainStore.save("")
        UserDefaults.standard.removeObject(forKey: "lma_ai_key_origin")
        keyRevision += 1
        if !removed { PersistenceErrors.shared.message = "旧密钥已停用，但钥匙串删除失败。请解锁设备后再次清除。" }
        return removed
    }

    var apiKey: String {
        guard let origin = AIEndpointPolicy.origin(baseURL),
              UserDefaults.standard.string(forKey: "lma_ai_key_origin") == origin else { return "" }
        return AIKeychainStore.load()
    }

    var hasAPIKey: Bool {
        _ = keyRevision
        return !apiKey.isEmpty
    }

    var maskedAPIKey: String {
        _ = keyRevision
        let k = apiKey
        if k.isEmpty { return "" }
        if k.count <= 6 { return "****" }
        return "\(k.prefix(3))****\(k.suffix(4))"
    }

    /// 开关开启且配置完整可用才算就绪；未就绪时核对页会优先引导完成配置，或由用户手动选择免 Key 手机 AI 帮看
    var isAPIReady: Bool {
        _ = keyRevision
        guard LaunchCapabilities.externalAIEnabled else { return false }
        return Self.isConfigurationReady(
            enabled: enabled, baseURL: baseURL, model: model,
            hasAPIKey: hasAPIKey, allowRemote: allowRemote
        )
    }

    nonisolated static func isConfigurationReady(
        enabled: Bool, baseURL: String, model: String, hasAPIKey: Bool, allowRemote: Bool
    ) -> Bool {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespaces)
        guard enabled,
              AIEndpointPolicy.origin(trimmedURL) != nil,
              !model.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if !AIEndpointPolicy.isLocal(trimmedURL) {
            return allowRemote && hasAPIKey
        }
        return true
    }

    nonisolated static func isLocalEndpoint(_ raw: String) -> Bool {
        AIEndpointPolicy.isLocal(raw)
    }

    nonisolated static func validate(baseURL: String, model: String, apiKey: String, allowRemote: Bool) throws {
        let url = baseURL.trimmingCharacters(in: .whitespaces)
        guard AIEndpointPolicy.origin(url) != nil else { throw AIConfigError.missingBaseURL }
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { throw AIConfigError.missingModel }
        if !Self.isLocalEndpoint(url) {
            guard allowRemote else { throw AIConfigError.remoteNotAuthorized }
            guard !apiKey.isEmpty else { throw AIConfigError.missingAPIKey }
        }
    }
}

private extension KeyedDecodingContainer {
    /// 兼容大模型返回数字或字符串形式的数值(例如 6.35 与 "6.35")
    func decodeFlexibleDouble(forKey key: Key) -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: "")
            return Double(cleaned)
        }
        return nil
    }

    /// 兼容大模型返回字符串或数字形式的文本/金额(例如 "128.50" 与 128.5)
    func decodeFlexibleString(forKey key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
}

struct AIDocumentExtraction: Codable, Sendable {
    struct Obs: Codable, Sendable {
        var name: String?
        var value_numeric: Double?
        var value_text: String?
        var unit: String?
        var reference_low: Double?
        var reference_high: Double?
        var flag: String?

        init(
            name: String? = nil, value_numeric: Double? = nil, value_text: String? = nil,
            unit: String? = nil, reference_low: Double? = nil, reference_high: Double? = nil, flag: String? = nil
        ) {
            self.name = name
            self.value_numeric = value_numeric
            self.value_text = value_text
            self.unit = unit
            self.reference_low = reference_low
            self.reference_high = reference_high
            self.flag = flag
        }

        enum CodingKeys: String, CodingKey {
            case name, value_numeric, value_text, unit, reference_low, reference_high, flag
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.decodeFlexibleString(forKey: .name)
            value_numeric = c.decodeFlexibleDouble(forKey: .value_numeric)
            value_text = c.decodeFlexibleString(forKey: .value_text)
            unit = c.decodeFlexibleString(forKey: .unit)
            reference_low = c.decodeFlexibleDouble(forKey: .reference_low)
            reference_high = c.decodeFlexibleDouble(forKey: .reference_high)
            flag = c.decodeFlexibleString(forKey: .flag)
        }
    }
    struct Exp: Codable, Sendable {
        var total_yuan: String?
        var self_pay_yuan: String?
        var insurance_paid_yuan: String?

        init(total_yuan: String? = nil, self_pay_yuan: String? = nil, insurance_paid_yuan: String? = nil) {
            self.total_yuan = total_yuan
            self.self_pay_yuan = self_pay_yuan
            self.insurance_paid_yuan = insurance_paid_yuan
        }

        enum CodingKeys: String, CodingKey {
            case total_yuan, self_pay_yuan, insurance_paid_yuan
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total_yuan = c.decodeFlexibleString(forKey: .total_yuan)
            self_pay_yuan = c.decodeFlexibleString(forKey: .self_pay_yuan)
            insurance_paid_yuan = c.decodeFlexibleString(forKey: .insurance_paid_yuan)
        }
    }
    struct Med: Codable, Sendable {
        var name: String?
        var dosage: String?
        var frequency: String?
        var duration_text: String?

        init(name: String? = nil, dosage: String? = nil, frequency: String? = nil, duration_text: String? = nil) {
            self.name = name
            self.dosage = dosage
            self.frequency = frequency
            self.duration_text = duration_text
        }

        enum CodingKeys: String, CodingKey {
            case name, dosage, frequency, duration_text
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.decodeFlexibleString(forKey: .name)
            dosage = c.decodeFlexibleString(forKey: .dosage)
            frequency = c.decodeFlexibleString(forKey: .frequency)
            duration_text = c.decodeFlexibleString(forKey: .duration_text)
        }
    }

    var document_type: String?
    var document_date: String?
    var hospital: String?
    var department: String?
    var diagnoses: [String]?
    var observations: [Obs]?
    var expense: Exp?
    var medications: [Med]? = nil
}

struct AIEncounterDraft: Codable, Sendable {
    var encounter_date: String?
    var hospital: String?
    var department: String?
    var diagnosis_text: String?
    var summary_text: String?
    var conditions: [String]?
    var observations: [AIDocumentExtraction.Obs]?
    var expenses: [AIDocumentExtraction.Exp]?
    var medications: [AIDocumentExtraction.Med]? = nil

    var hasContent: Bool {
        let hasScalar = [encounter_date, hospital, department, diagnosis_text, summary_text]
            .contains { !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
        let hasList = [
            conditions?.isEmpty == false,
            observations?.isEmpty == false,
            expenses?.isEmpty == false,
            medications?.isEmpty == false,
        ].contains(true)
        return hasScalar || hasList
    }
}

/// iOS 端 OpenAI 兼容 AI 提取服务:仅发送 OCR 文本(不发原图),所有结果先作为候选经人工确认后入库
struct AIService: Sendable {
    let externalAIAllowed: Bool

    init(externalAIAllowed: Bool = LaunchCapabilities.externalAIEnabled) {
        self.externalAIAllowed = externalAIAllowed
    }

    struct PromptPack: Codable {
        let system: String
        let document_prompt_template: String
        let encounter_prompt_template: String
    }

    static let sharedPromptPack: PromptPack = {
        for bundle in ([Bundle.main] + Bundle.allBundles) {
            if let url = bundle.url(forResource: "ai_extraction_prompt", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let pack = try? JSONDecoder().decode(PromptPack.self, from: data) {
                return pack
            }
        }
        return PromptPack(
            system: "你是医疗档案结构化整理助手。仅输出合法 JSON,不做诊断建议,不臆测数值。",
            document_prompt_template: "提取单据类型、日期、医院、诊断、检验指标、费用、用药为 JSON:\n{{OCR_TEXT}}",
            encounter_prompt_template: "整理本次就诊的诊断、摘要、疾病、指标、用药、费用为 JSON:\n{{OCR_TEXT}}"
        )
    }()

    static func candidates(from result: AIDocumentExtraction, provider: String) -> [ParsedCandidate] {
        var out: [ParsedCandidate] = []
        if let raw = result.document_type, DocumentKind(rawValue: raw) != nil {
            out.append(ParsedCandidate(kind: .documentType, provider: provider, documentType: raw))
        }
        if let d = result.document_date, CachedDateFormatters.parseISODate(d) != nil {
            out.append(ParsedCandidate(kind: .date, provider: provider, dateString: d))
        }
        if let h = result.hospital?.trimmingCharacters(in: .whitespaces), !h.isEmpty {
            out.append(ParsedCandidate(kind: .hospital, provider: provider, hospital: h))
        }
        for diag in result.diagnoses ?? [] {
            let name = diag.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                out.append(ParsedCandidate(kind: .conditionLink, provider: provider, name: name))
            }
        }
        for o in result.observations ?? [] {
            guard let cand = observationCandidate(o, provider: provider) else { continue }
            out.append(cand)
        }
        if let exp = result.expense, let total = exp.total_yuan, MoneyParser.toCents(total) != nil {
            out.append(ParsedCandidate(
                kind: .expense, provider: provider,
                amountYuan: total,
                selfPayYuan: exp.self_pay_yuan,
                insurancePaidYuan: exp.insurance_paid_yuan
            ))
        }
        for m in result.medications ?? [] {
            guard let cand = medicationCandidate(m, provider: provider) else { continue }
            out.append(cand)
        }
        return out
    }

    static func observationCandidate(_ o: AIDocumentExtraction.Obs, provider: String) -> ParsedCandidate? {
        let name = o.name?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty, o.value_numeric != nil || !(o.value_text ?? "").isEmpty,
              [o.value_numeric, o.reference_low, o.reference_high].allSatisfy({ $0?.isFinite != false }),
              !(o.reference_low != nil && o.reference_high != nil && o.reference_low! > o.reference_high!) else { return nil }
        let seed = MedicalTextParser.matchIndicatorSeed(code: nil, name: name, unit: o.unit)
        let canonicalName = seed?.canonical ?? name
        guard ObservationValueParser.isPlausibleLabResult(
            numeric: o.value_numeric, text: o.value_text, indicatorName: canonicalName
        ) else { return nil }
        var unit = o.unit?.trimmingCharacters(in: .whitespaces)
        if (unit == nil || unit?.isEmpty == true), let only = seed?.units.first, seed?.units.count == 1 {
            unit = only
        }
        var flag = o.flag
        if flag == nil, let v = o.value_numeric {
            if let high = o.reference_high, v > high { flag = "↑" }
            else if let low = o.reference_low, v < low { flag = "↓" }
        }
        return ParsedCandidate(
            kind: .observation, provider: provider,
            name: canonicalName, valueNumeric: o.value_numeric, valueText: o.value_text,
            unit: unit,
            referenceLow: o.reference_low, referenceHigh: o.reference_high,
            loinc: seed?.loinc, flag: flag
        )
    }

    static func medicationCandidate(_ m: AIDocumentExtraction.Med, provider: String) -> ParsedCandidate? {
        let name = (m.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120 else { return nil }
        func clean(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return String(trimmed.prefix(100))
        }
        var dosage = clean(m.dosage)
        if let d = dosage, d.hasPrefix("每次") {
            let stripped = d.dropFirst(2).trimmingCharacters(in: .whitespaces)
            dosage = stripped.isEmpty ? nil : stripped
        }
        return ParsedCandidate(
            kind: .medication, provider: provider,
            name: name, dosage: dosage,
            frequency: clean(m.frequency), durationText: clean(m.duration_text)
        )
    }

    /// 将 AI 提取结果与本地规则候选按指纹合并去重,AI 补充规则漏掉的项目
    /// - supersededFingerprints: 用户在本次核对中改掉的旧候选指纹（改前 fingerprint），仅用于精准拦截「被用户改掉的旧值复活」，
    ///   绝不按类别一刀切屏蔽 AI 新发现的其它费用/项目。
    static func mergeCandidates(rule: [ParsedCandidate], ai: [ParsedCandidate], supersededFingerprints: Set<String> = []) -> [ParsedCandidate] {
        var merged: [ParsedCandidate] = []
        var seenTypes = Set<String>()
        var seenFingerprints = Set<String>()

        // 单据类型:若规则已命中明确印刷标题(swift_rules 且非 other)或用户手动指定(user_picked/manual_add 且非占位 other),
        // 以印刷标题/用户选择为准,避免 AI 把「导引单」「收费票据」按正文项目猜成检验/影像报告;
        // 例外:规则判为 invoice 而 AI 识别为更具体的 reimbursement(医保结算/报销单)时允许细分;
        // 若规则未识别或仅为正文弱兜底(swift_rules_body),则优先采用 AI 语义判断;AI 未返回类型时保留规则兜底类型候选不丢项。
        let strongRuleDocType = rule.first {
            $0.kind == .documentType
                && ($0.provider == "user_picked"
                    || ($0.provider == "manual_add" && $0.documentType != DocumentKind.other.rawValue)
                    || ($0.provider == "swift_rules" && $0.documentType != nil && $0.documentType != "other"))
        }
        let aiDocType = ai.first { $0.kind == .documentType }
        if let strong = strongRuleDocType {
            let refineToReimbursement = strong.provider == "swift_rules"
                && strong.documentType == DocumentKind.invoice.rawValue
                && aiDocType?.documentType == DocumentKind.reimbursement.rawValue
            let chosen = (refineToReimbursement ? aiDocType : strong) ?? strong
            merged.append(chosen)
            seenTypes.insert(CandidateKind.documentType.rawValue)
            seenFingerprints.insert(chosen.fingerprint)
        } else if let aiType = aiDocType {
            merged.append(aiType)
            seenTypes.insert(CandidateKind.documentType.rawValue)
            seenFingerprints.insert(aiType.fingerprint)
        } else if let fallbackType = rule.first(where: { $0.kind == .documentType }) {
            merged.append(fallbackType)
            seenTypes.insert(CandidateKind.documentType.rawValue)
            seenFingerprints.insert(fallbackType.fingerprint)
        }

        // 日期/医院：用户手动改过/补写的锁定值最优先，其次是明确清空(user_cleared)隐藏标记（防 AI 回填）；都未锁定时优先 AI 再回退规则
        for kind in [CandidateKind.date, .hospital] {
            let locked = rule.first { $0.kind == kind && isUserLockedCandidate($0) }
            let cleared = rule.first(where: { $0.kind == kind && $0.provider == "user_cleared" })
            // 用户刚手动点「补一条」尚未填完的空 manual_add 行也要保留不被 AI 顶掉；非空 manual_add 已走 locked
            let manualOpen = rule.first { $0.kind == kind && $0.provider == "manual_add" }
            if let chosen = locked ?? cleared ?? manualOpen ?? ai.first(where: { $0.kind == kind }) ?? rule.first(where: { $0.kind == kind }) {
                merged.append(chosen)
                seenTypes.insert(kind.rawValue)
                seenFingerprints.insert(chosen.fingerprint)
            }
        }

        // 用户锁定项按语义键去重 AI 同项（fingerprint 含数值，手改值后与 AI 旧值指纹不同，否则会并存成两条）；
        // 费用一单可有多笔，不参与名称/单值键抑制，只通过 supersededFingerprints 定向屏蔽被用户改掉的旧费用。
        let otherRule = rule.filter { $0.kind != .documentType && !seenTypes.contains($0.kind.rawValue) }
        let lockedOthers = otherRule.filter { isUserLockedCandidate($0) }
        let lockedKeys = Set(lockedOthers.filter { $0.kind != .expense }.map(semanticMergeKey))
        var addedLockedFingerprints = Set<String>()
        for c in lockedOthers where addedLockedFingerprints.insert(c.fingerprint).inserted {
            merged.append(c)
            seenFingerprints.insert(c.fingerprint)
        }

        for r in otherRule where !isUserLockedCandidate(r) {
            if seenFingerprints.insert(r.fingerprint).inserted {
                merged.append(r)
            }
        }
        for a in ai where !seenTypes.contains(a.kind.rawValue) {
            if supersededFingerprints.contains(a.fingerprint) { continue }
            if lockedKeys.contains(semanticMergeKey(a)) { continue }
            if seenFingerprints.insert(a.fingerprint).inserted {
                merged.append(a)
            }
        }
        return merged
    }

    static func isUserLockedCandidate(_ c: ParsedCandidate) -> Bool {
        guard ObservationValueParser.isUserAssertedProvider(c.provider) else { return false }
        switch c.kind {
        case .date:
            return !(c.dateString ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .hospital:
            return !(c.hospital ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .observation, .medication, .conditionLink:
            return !(c.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .expense:
            return !(c.amountYuan ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .documentType:
            return true
        }
    }

    static func semanticMergeKey(_ c: ParsedCandidate) -> String {
        func norm(_ s: String?) -> String { (s ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        switch c.kind {
        case .observation: return "obs:\(norm(c.name))"
        case .medication: return "med:\(norm(c.name))"
        case .expense: return "exp:\(norm(c.amountYuan))"
        case .conditionLink: return "cond:\(norm(c.name))"
        case .date: return "date"
        case .hospital: return "hospital"
        case .documentType: return "type"
        }
    }

    /// 远程 API 与免 Key 接力一致先做本机脱敏；本机/局域网私有端点（如 Ollama）保留完整上下文
    nonisolated static func outboundOCRText(_ raw: String, baseURL: String) -> String {
        AIEndpointPolicy.isLocal(baseURL) ? raw : TextRedactor.deidentify(raw)
    }

    @MainActor
    func extractDocument(ocrText: String) async throws -> AIDocumentExtraction {
        guard externalAIAllowed else { throw AIConfigError.launchCapabilityDisabled }
        let safeText = Self.outboundOCRText(ocrText, baseURL: AISettingsStore.shared.baseURL)
        let prompt = Self.sharedPromptPack.document_prompt_template.replacingOccurrences(
            of: "{{OCR_TEXT}}", with: String(safeText.prefix(8000))
        )
        return try await chatJSON(prompt: prompt)
    }

    @MainActor
    func organizeEncounter(ocrText: String) async throws -> AIEncounterDraft {
        guard externalAIAllowed else { throw AIConfigError.launchCapabilityDisabled }
        let safeText = Self.outboundOCRText(ocrText, baseURL: AISettingsStore.shared.baseURL)
        let prompt = Self.sharedPromptPack.encounter_prompt_template.replacingOccurrences(
            of: "{{OCR_TEXT}}", with: String(safeText.prefix(12000))
        )
        return try await chatJSON(prompt: prompt)
    }

    @MainActor
    func testConnection(baseURL: String, model: String, apiKey: String, allowRemote: Bool) async throws -> Int {
        guard externalAIAllowed else { throw AIConfigError.launchCapabilityDisabled }
        let start = Date()
        let _: [String: Bool] = try await chatJSON(
            system: "你是连通性测试助手,只输出 JSON。",
            prompt: "请仅返回 JSON {\"ok\": true}。",
            baseURL: baseURL, model: model, apiKey: apiKey, allowRemote: allowRemote
        )
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    @MainActor
    private func chatJSON<T: Decodable>(system: String? = nil, prompt: String) async throws -> T {
        let s = AISettingsStore.shared
        guard externalAIAllowed else { throw AIConfigError.launchCapabilityDisabled }
        guard s.enabled else { throw AIConfigError.disabled }
        return try await chatJSON(
            system: system ?? Self.sharedPromptPack.system,
            prompt: prompt,
            baseURL: s.baseURL, model: s.model, apiKey: s.apiKey, allowRemote: s.allowRemote
        )
    }

    static func isDeepSeekOfficial(_ baseURL: String) -> Bool {
        URL(string: baseURL.trimmingCharacters(in: .whitespaces))?.host?.lowercased() == "api.deepseek.com"
    }

    static func chatCompletionsURL(baseURL: String) -> String {
        baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            + "/chat/completions"
    }

    static func requestBody(system: String, prompt: String, model: String, baseURL: String) -> [String: Any] {
        let trimmedModel = model.trimmingCharacters(in: .whitespaces)
        var body: [String: Any] = [
            "model": trimmedModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": prompt],
            ],
            "response_format": ["type": "json_object"],
        ]
        if isDeepSeekOfficial(baseURL),
           !trimmedModel.hasPrefix("deepseek-reasoner"),
           !trimmedModel.lowercased().contains("r1") {
            body["thinking"] = ["type": "disabled"]
        }
        return body
    }

    static func mapHTTPError(statusCode: Int, baseURL: String, model: String) -> AIConfigError {
        switch statusCode {
        case 402: return .insufficientBalance
        case 429: return .rateLimited
        case 400, 422:
            let trimmed = model.trimmingCharacters(in: .whitespaces)
            if isDeepSeekOfficial(baseURL), ["deepseek-chat", "deepseek-reasoner"].contains(trimmed) {
                return .retiredModel(trimmed)
            }
            return .httpError(statusCode)
        default: return .httpError(statusCode)
        }
    }

    @MainActor
    private func chatJSON<T: Decodable>(
        system: String, prompt: String, baseURL: String, model: String, apiKey: String, allowRemote: Bool
    ) async throws -> T {
        guard externalAIAllowed else { throw AIConfigError.launchCapabilityDisabled }
        try AISettingsStore.validate(baseURL: baseURL, model: model, apiKey: apiKey, allowRemote: allowRemote)
        guard let url = URL(string: Self.chatCompletionsURL(baseURL: baseURL)) else { throw AIConfigError.missingBaseURL }

        var req = URLRequest(url: url, timeoutInterval: 75)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(
            system: system, prompt: prompt, model: model, baseURL: baseURL
        ))

        let (data, resp) = try await Self.secureSession.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AIConfigError.invalidResponse }
        if (300..<400).contains(http.statusCode) { throw AIConfigError.redirectBlocked }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.mapHTTPError(statusCode: http.statusCode, baseURL: baseURL, model: model)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            throw AIConfigError.invalidResponse
        }
        let finishReason = choices.first?["finish_reason"] as? String
        let cleaned = Self.stripCodeFences(content)
        if cleaned.isEmpty {
            throw finishReason == "length" ? AIConfigError.truncatedOutput : AIConfigError.emptyContent
        }
        guard let jsonData = cleaned.data(using: .utf8) else { throw AIConfigError.invalidResponse }
        do {
            return try JSONDecoder().decode(T.self, from: jsonData)
        } catch {
            if finishReason == "length" { throw AIConfigError.truncatedOutput }
            throw error
        }
    }

    static func stripCodeFences(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            s = s.replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
        }
        return s
    }

    /// 医疗请求专用会话：不落盘缓存、不带 Cookie/凭据，且禁止跨源或 HTTPS→HTTP 重定向（防止 API Key 与病历外泄）
    static let secureSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: AISessionDelegate(), delegateQueue: nil)
    }()
}

private final class AISessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url,
              let target = request.url,
              let from = AIEndpointPolicy.origin(original.absoluteString),
              let to = AIEndpointPolicy.origin(target.absoluteString),
              from == to,
              target.scheme?.lowercased() == original.scheme?.lowercased() else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

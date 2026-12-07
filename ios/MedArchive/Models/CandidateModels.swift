import Foundation

enum CandidateKind: String, Codable, Sendable {
    case documentType = "document_type"
    case date
    case hospital
    case observation
    case expense
    case conditionLink = "condition_link"
    case actionItem = "action_item"
    case medication
}

struct ParsedCandidate: Codable, Sendable, Identifiable, Equatable {
    var id = UUID()
    var kind: CandidateKind
    var provider: String

    var documentType: String?
    var dateString: String?
    var hospital: String?

    var name: String?
    var rawName: String?
    var valueNumeric: Double?
    var valueText: String?
    var unit: String?
    var referenceLow: Double?
    var referenceHigh: Double?
    var referenceText: String?
    var loinc: String?
    var flag: String?

    var amountYuan: String?
    var selfPayYuan: String?
    var insurancePaidYuan: String?

    var actionType: String?

    var dosage: String?
    var frequency: String?
    var durationText: String?

    var snippet: String?

    init(id: UUID = UUID(), kind: CandidateKind, provider: String, documentType: String? = nil,
         dateString: String? = nil, hospital: String? = nil, name: String? = nil, rawName: String? = nil,
         valueNumeric: Double? = nil, valueText: String? = nil, unit: String? = nil,
         referenceLow: Double? = nil, referenceHigh: Double? = nil, referenceText: String? = nil,
         loinc: String? = nil, flag: String? = nil, amountYuan: String? = nil,
         selfPayYuan: String? = nil, insurancePaidYuan: String? = nil, actionType: String? = nil,
         dosage: String? = nil, frequency: String? = nil, durationText: String? = nil,
         snippet: String? = nil) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.documentType = documentType
        self.dateString = dateString
        self.hospital = hospital
        self.name = name
        self.rawName = rawName
        self.valueNumeric = valueNumeric
        self.valueText = valueText
        self.unit = unit
        self.referenceLow = referenceLow
        self.referenceHigh = referenceHigh
        self.referenceText = referenceText
        self.loinc = loinc
        self.flag = flag
        self.amountYuan = amountYuan
        self.selfPayYuan = selfPayYuan
        self.insurancePaidYuan = insurancePaidYuan
        self.actionType = actionType
        self.dosage = dosage
        self.frequency = frequency
        self.durationText = durationText
        self.snippet = snippet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(CandidateKind.self, forKey: .kind)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "desktop"
        documentType = try c.decodeIfPresent(String.self, forKey: .documentType)
        dateString = try c.decodeIfPresent(String.self, forKey: .dateString)
        hospital = try c.decodeIfPresent(String.self, forKey: .hospital)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        rawName = try c.decodeIfPresent(String.self, forKey: .rawName)
        valueNumeric = try c.decodeIfPresent(Double.self, forKey: .valueNumeric)
        valueText = try c.decodeIfPresent(String.self, forKey: .valueText)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        referenceLow = try c.decodeIfPresent(Double.self, forKey: .referenceLow)
        referenceHigh = try c.decodeIfPresent(Double.self, forKey: .referenceHigh)
        referenceText = try c.decodeIfPresent(String.self, forKey: .referenceText)
        loinc = try c.decodeIfPresent(String.self, forKey: .loinc)
        flag = try c.decodeIfPresent(String.self, forKey: .flag)
        amountYuan = try c.decodeIfPresent(String.self, forKey: .amountYuan)
        selfPayYuan = try c.decodeIfPresent(String.self, forKey: .selfPayYuan)
        insurancePaidYuan = try c.decodeIfPresent(String.self, forKey: .insurancePaidYuan)
        actionType = try c.decodeIfPresent(String.self, forKey: .actionType)
        dosage = try c.decodeIfPresent(String.self, forKey: .dosage)
        frequency = try c.decodeIfPresent(String.self, forKey: .frequency)
        durationText = try c.decodeIfPresent(String.self, forKey: .durationText)
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet)
    }

    var displaySummary: String {
        switch kind {
        case .documentType:
            return DocumentKind(rawValue: documentType ?? "")?.label ?? (documentType ?? "未知类型")
        case .date:
            return dateString ?? ""
        case .hospital:
            return hospital ?? ""
        case .observation:
            let val = valueText ?? (valueNumeric.map { $0.cleanNumberString } ?? "")
            let unitText = unit.map { " \($0)" } ?? ""
            var ref = ""
            if let low = referenceLow, let high = referenceHigh {
                ref = " (参考 \(low.cleanNumberString)–\(high.cleanNumberString))"
            } else if let high = referenceHigh {
                ref = " (参考 <\(high.cleanNumberString))"
            } else if let low = referenceLow {
                ref = " (参考 >\(low.cleanNumberString))"
            } else if let referenceText {
                ref = " (参考 \(referenceText))"
            }
            let flagText = flag.map { " \($0)" } ?? ""
            return "\(name ?? "指标") \(val)\(unitText)\(flagText)\(ref)"
        case .expense:
            var s = "总费用 ¥\(amountYuan ?? "?")"
            if let selfPayYuan { s += " · 自付 ¥\(selfPayYuan)" }
            if let insurancePaidYuan { s += " · 医保 ¥\(insurancePaidYuan)" }
            return s
        case .conditionLink:
            return name ?? ""
        case .actionItem:
            let due = dateString.map { "（\($0)）" } ?? ""
            return "\(name ?? "待办")\(due)"
        case .medication:
            let details = [dosage, frequency, durationText].compactMap { s in
                guard let s, !s.isEmpty else { return nil }
                return s
            }.joined(separator: " · ")
            return details.isEmpty ? (name ?? "") : "\(name ?? "药品") · \(details)"
        }
    }

    /// 用于重新识别后继承人工确认/忽略状态的稳定指纹(按语义内容而非数组下标)
    var fingerprint: String {
        switch kind {
        case .documentType: return "type:\(documentType ?? "")"
        case .date: return "date:\(dateString ?? "")"
        case .hospital: return "hospital:\(hospital ?? "")"
        case .observation:
            let val = "\(valueNumeric.map(String.init(describing:)) ?? "")|\(valueText ?? "")"
            return "obs:\(name ?? "")|\(val)|\(unit ?? "")|\(referenceLow.map(String.init(describing:)) ?? "")|\(referenceHigh.map(String.init(describing:)) ?? "")|\(referenceText ?? "")|\(flag ?? "")|\(loinc ?? "")"
        case .expense:
            return "exp:\(amountYuan ?? "")|\(selfPayYuan ?? "")|\(insurancePaidYuan ?? "")"
        case .conditionLink: return "cond:\(name ?? "")"
        case .actionItem: return "todo:\(name ?? "")|\(dateString ?? "")"
        case .medication: return "med:\(name ?? "")|\(dosage ?? "")|\(frequency ?? "")|\(durationText ?? "")"
        }
    }
}

extension Double {
    var cleanNumberString: String {
        if self.rounded() == self && abs(self) < 1e15 {
            return String(Int64(self))
        }
        return String(format: "%.6f", self)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }
}

enum MoneyParser {
    /// Per-entry limit: 1 billion yuan. Larger values must not wrap into plausible costs.
    static let maximumCents = 100_000_000_000
    /// 元 → 整数分,禁止二进制浮点累计
    static func toCents(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 仅允许标准千分位格式(如 12,480.50),拒绝非法小数逗号("48,6")
        let normalized: String
        if trimmed.contains(",") {
            guard trimmed.range(of: #"^\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?$"#, options: .regularExpression) != nil else {
                return nil
            }
            normalized = trimmed.replacingOccurrences(of: ",", with: "")
        } else {
            normalized = trimmed
        }
        // Decimal(string:) 会忽略尾部非法字符(如 "48,6" 截断为 48),必须先做整串格式校验
        guard normalized.range(of: #"^\d+(?:\.\d{1,4})?$"#, options: .regularExpression) != nil,
              let dec = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), dec >= 0 else {
            return nil
        }
        var scaled = dec * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        // Bound before converting: NSDecimalNumber.intValue silently wraps on overflow.
        guard !rounded.isNaN, rounded >= 0, rounded <= Decimal(maximumCents) else { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// Decimal totals also cover historical values near Int.max without trapping on addition.
    static func sumCents(_ amounts: [Int?]) -> Decimal {
        amounts.reduce(Decimal.zero) { $0 + Decimal($1 ?? 0) }
    }

    static func formatYuan(_ cents: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return "¥" + (formatter.string(from: NSDecimalNumber(decimal: cents / 100)) ?? "—")
    }

    static func formatYuan(_ cents: Int?) -> String {
        guard let cents else { return "—" }
        return formatYuan(Decimal(cents))
    }
}

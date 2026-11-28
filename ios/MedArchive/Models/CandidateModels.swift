import Foundation

enum CandidateKind: String, Codable, Sendable {
    case documentType = "document_type"
    case date
    case hospital
    case observation
    case expense
    case conditionLink = "condition_link"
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

    var snippet: String?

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
        }
    }

    /// 用于重新识别后继承人工确认/忽略状态的稳定指纹(按语义内容而非数组下标)
    var fingerprint: String {
        switch kind {
        case .documentType: return "type:\(documentType ?? "")"
        case .date: return "date:\(dateString ?? "")"
        case .hospital: return "hospital:\(hospital ?? "")"
        case .observation:
            let val = valueText ?? valueNumeric?.cleanNumberString ?? ""
            return "obs:\(name ?? "")|\(val)|\(unit ?? "")"
        case .expense:
            return "exp:\(amountYuan ?? "")|\(selfPayYuan ?? "")|\(insurancePaidYuan ?? "")"
        case .conditionLink: return "cond:\(name ?? "")"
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
    /// 元 → 整数分,禁止二进制浮点累计
    static func toCents(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
        guard !trimmed.isEmpty else { return nil }
        // Decimal(string:) 会忽略尾部非法字符(如 "48,6" 截断为 48),必须先做整串格式校验
        guard trimmed.range(of: #"^\d+(?:\.\d{1,4})?$"#, options: .regularExpression) != nil,
              let dec = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")), dec >= 0 else {
            return nil
        }
        var scaled = dec * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    static func formatYuan(_ cents: Int?) -> String {
        guard let cents else { return "—" }
        return String(format: "¥%.2f", Double(cents) / 100.0)
    }
}

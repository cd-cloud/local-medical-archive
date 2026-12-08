import Foundation

enum ObservationInputError: Error, LocalizedError {
    case invalidValue, invalidReference, reversedReference
    var errorDescription: String? {
        switch self {
        case .invalidValue: "请填写有效结果；数值必须有限，文本不超过 500 字"
        case .invalidReference: "参考范围请填写有限数值，或留空"
        case .reversedReference: "参考下限不能大于上限"
        }
    }
}

enum ObservationValueParser {
    static func parse(_ raw: String) -> (numeric: Double?, text: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500 else { return (nil, nil) }
        if let num = Double(trimmed) { return num.isFinite ? (num, nil) : (nil, nil) }
        if let first = trimmed.first, ["<", ">", "≤", "≥"].contains(first) {
            let afterFirst = trimmed.dropFirst()
            // 仅 ASCII < / > 允许紧挨一个 =（如 <=0.05、>= 100）；不允许 < = 夹空格，也不允许 ≤= / ≥=
            let numberPart: String
            if (first == "<" || first == ">"), afterFirst.first == "=" {
                numberPart = afterFirst.dropFirst().trimmingCharacters(in: .whitespaces)
            } else {
                numberPart = afterFirst.trimmingCharacters(in: .whitespaces)
            }
            // 比较符后必须跟随有限数值；单独的 "<"、"<="、">= 5" 中夹带多余比较符或 "<inf" 均不合法
            guard !numberPart.isEmpty, numberPart.first != "=",
                  !numberPart.contains(where: { "<>≤≥".contains($0) }),
                  let num = Double(numberPart), num.isFinite else {
                return (nil, nil)
            }
            return (num, trimmed)
        }
        // 比较符只能出现在结果开头；以 "=" 开头或在文本中间夹杂比较符均判为格式错误
        if trimmed.first == "=" || trimmed.contains(where: { "<>≤≥".contains($0) }) {
            return (nil, nil)
        }
        return (nil, trimmed)
    }

    static func validated(_ value: String, low: String, high: String) throws
        -> (numeric: Double?, text: String?, low: Double?, high: Double?) {
        let parsed = parse(value)
        guard parsed.numeric != nil || parsed.text != nil else { throw ObservationInputError.invalidValue }
        func bound(_ raw: String) throws -> Double? {
            let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return nil }
            guard let number = Double(raw), number.isFinite else { throw ObservationInputError.invalidReference }
            return number
        }
        let lo = try bound(low), hi = try bound(high)
        try validate(numeric: parsed.numeric, text: parsed.text, low: lo, high: hi)
        return (parsed.numeric, parsed.text, lo, hi)
    }

    static func validate(numeric: Double?, text: String?, low: Double?, high: Double?) throws {
        guard numeric?.isFinite != false, text?.count ?? 0 <= 500,
              numeric != nil || !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ObservationInputError.invalidValue
        }
        guard low?.isFinite != false, high?.isFinite != false else { throw ObservationInputError.invalidReference }
        if let low, let high, low > high { throw ObservationInputError.reversedReference }
    }
}

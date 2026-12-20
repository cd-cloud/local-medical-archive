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
    private static let standardQualitativeTokens: Set<String> = [
        "阴性", "阳性", "弱阳性", "可疑阳性", "未检出", "检出", "阴性(-)", "阳性(+)", "阴性（-）", "阳性（+）",
        "(-)", "(+)", "（-）", "（+）", "+", "-", "±", "++", "+++", "++++", "+-", "－",
        "1+", "2+", "3+", "4+", "正常", "未见异常", "未见明显异常", "无异常", "未见阳性", "微量", "少许",
    ]
    private static let noiseResultWords = ["可以", "额外", "色的", "建议", "注意", "医生", "患者", "姓名", "标本", "详见", "复查", "缴费", "收费"]

    /// 判断自动提取/入库的指标结果是否像真实检验结果：
    /// 定量指标（词典中带物理单位，如 25-羟维生素D ng/mL、B型钠尿肽 pg/mL）不接受「额外 可以的」「色的 额」等对话或手写备注残片；
    /// 定性指标仅接受标准定性词或简短结果，避免把表格备注列误当检验值。
    /// 用户明确录入或改写确认的来源（非原始 OCR/AI 自动猜测），不应被防噪词表过滤或被 AI 重读覆盖
    static func isUserAssertedProvider(_ provider: String) -> Bool {
        provider == "manual" || provider == "user_picked" || provider == "manual_add"
    }

    /// 指标列表/趋势展示口径：用户明确录入或改写的记录始终展示（如手填「偏高」），原始自动识别记录仍防 OCR 噪音混入
    static func isVisibleInIndicatorList(sourceType: String, numeric: Double?, text: String?, indicatorName: String?) -> Bool {
        if isUserAssertedProvider(sourceType) {
            if let numeric { return numeric.isFinite }
            return !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return isPlausibleLabResult(numeric: numeric, text: text, indicatorName: indicatorName)
    }

    static func isPlausibleLabResult(numeric: Double?, text rawText: String?, indicatorName: String?) -> Bool {
        if let numeric { return numeric.isFinite }
        let t = (rawText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 30 else { return false }
        if t.hasPrefix("<") || t.hasPrefix(">") || t.hasPrefix("≤") || t.hasPrefix("≥") {
            return parse(t).numeric != nil
        }
        if standardQualitativeTokens.contains(t) { return true }
        if noiseResultWords.contains(where: { t.contains($0) }) { return false }
        let seed = indicatorName.flatMap { MedicalTextParser.matchIndicatorSeed(code: nil, name: $0) }
        if let seed, !seed.units.isEmpty { return false }
        if t.contains(" ") && !t.hasPrefix("阴性") && !t.hasPrefix("阳性") { return false }
        return t.count <= 16
    }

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

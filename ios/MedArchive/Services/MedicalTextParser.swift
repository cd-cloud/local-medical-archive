import Foundation

/// 自研中文医疗单据解析器(无第三方 Copyleft 代码):
/// 基于行结构的规则提取 + 医学通用术语别名归一 + 常见 OCR 单位误识修正。
struct MedicalTextParser: Sendable {

    private static let docTypeRules: [(NSRegularExpression, DocumentKind)] = [
        (rx(#"发票|收费票据|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据"#), .invoice),
        (rx(#"检验报告|化验单|检验单"#), .labReport),
        (rx(#"门诊病历|门诊记录"#), .outpatientRecord),
        (rx(#"急诊病历|急诊记录"#), .emergencyRecord),
        (rx(#"出院小结|出院记录|住院病历|入院记录|住院病案"#), .dischargeSummary),
        (rx(#"处方|医嘱"#), .prescription),
        (rx(#"CT|MRI|磁共振|超声|影像|X线|DR报告"#), .imagingReport),
        (rx(#"病理"#), .pathologyReport),
        (rx(#"报销|医保结算|异地就医|理赔"#), .reimbursement),
    ]

    private static let dateRegex = rx(#"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"#)
    private static let hospitalRegex = rx(#"[\p{Han}]{2,20}(?:医院|卫生院|社区卫生服务中心|妇幼保健院)"#)
    private static let diagnosisRegex = rx(#"(?:初步诊断|临床诊断|出院诊断|诊断)[:：]\s*([^\n]+)"#)

    // 检验行:英文缩写+中文名 / 中文名+英文缩写 / 纯英文缩写 + 不等号 + 数值 + 箭头 + 单位 + 参考区间
    // ICU 正则不支持 Python 风格 (?P<name>) 命名捕获组,统一使用数字分组 1...9
    private static let labLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,11}\s+[\p{Han}]{1,14}|[A-Za-z][\p{Han}]{1,14}(?:\s+[A-Za-z][A-Za-z0-9%]{0,10})?|[\p{Han}]{2,14}(?:\s*[A-Za-z][A-Za-z0-9%]{0,10})?|[A-Za-z][A-Za-z0-9\-]{1,11})\s*[:：]?\s+([<>≤≥])?\s*([-+]?\d+(?:\.\d+)?)\s*([↑↓])?\s*([a-zA-Zμµ/%\.\^°*×²⁹0-9\]]+)?\s*(?:[(（]?\s*(\d+(?:\.\d+)?)\s*[\-~～—]\s*(\d+(?:\.\d+)?)\s*[)）]?|[(（]?\s*([<>])\s*(\d+(?:\.\d+)?)\s*[)）]?)?"#
    )

    private static let totalRegex = rx(#"(?:总费用|费用合计|合计金额|总计|合计|总金额|实收金额|应收金额|缴费金额|支付金额|实付金额)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)
    private static let selfPayRegex = rx(#"(?:个人自付|个人现金支付|自付金额|自付|自费|现金支付|个人账户支付|个账支付)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)
    private static let insuranceRegex = rx(#"(?:医保统筹支付|统筹支付|医保支付|医保基金支付|统筹基金支付)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)

    private static let noiseTokens = ["日期", "时间", "年龄", "条码", "编号", "序号", "参考范围", "参考值", "门诊号", "电话", "结果", "提示", "项目", "单位", "诊断", "检查"]
    private static let vitalNames: Set<String> = ["bp", "血压", "收缩压", "舒张压", "脉搏", "心率", "体温", "呼吸"]

    private static func rx(_ pattern: String) -> NSRegularExpression {
        // 静态常量模式,编译失败属编程错误
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    func parse(text: String) -> [ParsedCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var out: [ParsedCandidate] = []

        for (regex, kind) in Self.docTypeRules {
            if let m = regex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
                out.append(ParsedCandidate(
                    kind: .documentType, provider: "swift_rules", documentType: kind.rawValue,
                    snippet: trimmed.substring(nsRange: m.range)
                ))
                break
            }
        }

        if let m = Self.dateRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange),
           let y = Int(trimmed.substring(nsRange: m.range(at: 1))),
           let mo = Int(trimmed.substring(nsRange: m.range(at: 2))),
           let d = Int(trimmed.substring(nsRange: m.range(at: 3))),
           (1...12).contains(mo), (1...31).contains(d) {
            out.append(ParsedCandidate(
                kind: .date, provider: "swift_rules",
                dateString: String(format: "%04d-%02d-%02d", y, mo, d),
                snippet: trimmed.substring(nsRange: m.range)
            ))
        }

        if let m = Self.hospitalRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
            let name = trimmed.substring(nsRange: m.range)
            out.append(ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: name, snippet: name))
        }

        // 逐行提取检验指标,保持表格行边界,避免跨行误匹配
        var seenLineKeys = Set<String>()
        for rawLine in trimmed.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count >= 4, line.count <= 160 else { continue }
            for m in Self.labLineRegex.matches(in: line, range: line.fullNSRange) {
                guard let cand = buildObservation(match: m, in: line) else { continue }
                let key = "\(cand.name ?? "")|\(cand.valueNumeric ?? -999999)"
                if seenLineKeys.insert(key).inserted {
                    out.append(cand)
                }
            }
        }

        // 发票:总费用 + 自付 + 医保合并为单条候选
        if let tm = Self.totalRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
            var snippets = [trimmed.substring(nsRange: tm.range)]
            var selfPay: String?
            var insurance: String?
            if let sm = Self.selfPayRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
                selfPay = trimmed.substring(nsRange: sm.range(at: 1))
                snippets.append(trimmed.substring(nsRange: sm.range))
            }
            if let im = Self.insuranceRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
                insurance = trimmed.substring(nsRange: im.range(at: 1))
                snippets.append(trimmed.substring(nsRange: im.range))
            }
            out.append(ParsedCandidate(
                kind: .expense, provider: "swift_rules",
                amountYuan: trimmed.substring(nsRange: tm.range(at: 1)),
                selfPayYuan: selfPay, insurancePaidYuan: insurance,
                snippet: snippets.joined(separator: "; ")
            ))
        }

        // 诊断条目提取为疾病关联候选
        for m in Self.diagnosisRegex.matches(in: trimmed, range: trimmed.fullNSRange) {
            let body = trimmed.substring(nsRange: m.range(at: 1))
            let cleaned = body.replacingOccurrences(of: #"\d+\s*[\.、]"#, with: ";", options: .regularExpression)
            for part in cleaned.split(whereSeparator: { ";；,，、\n".contains($0) }) {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if (2...24).contains(name.count) {
                    out.append(ParsedCandidate(
                        kind: .conditionLink, provider: "swift_rules", name: name, snippet: body
                    ))
                }
            }
        }

        return out
    }

    private func buildObservation(match m: NSTextCheckingResult, in line: String) -> ParsedCandidate? {
        let rawName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let lowerName = rawName.lowercased()
        if Self.vitalNames.contains(lowerName) || Self.noiseTokens.contains(where: { rawName.contains($0) }) {
            return nil
        }
        let valueStr = line.substring(nsRange: m.range(at: 3))
        guard let valueNum = Double(valueStr) else { return nil }
        let unitStr = m.range(at: 5).location != NSNotFound ? line.substring(nsRange: m.range(at: 5)) : ""
        // 排除血压等比值(138/84mmHg),以及把 "." 等标点误识别为单位(合法单位至少含字母/%/μ)
        if unitStr.range(of: #"^/\d"#, options: .regularExpression) != nil {
            return nil
        }
        if !unitStr.isEmpty && unitStr.range(of: #"[a-zA-Zμ%]"#, options: .regularExpression) == nil {
            return nil
        }
        // 无单位且无参考区间的数字不视为指标候选
        let refLowStr = m.range(at: 6).location != NSNotFound ? line.substring(nsRange: m.range(at: 6)) : nil
        let refHighStr = m.range(at: 7).location != NSNotFound ? line.substring(nsRange: m.range(at: 7)) : nil
        let refIneq = m.range(at: 8).location != NSNotFound ? line.substring(nsRange: m.range(at: 8)) : nil
        let refBoundStr = m.range(at: 9).location != NSNotFound ? line.substring(nsRange: m.range(at: 9)) : nil
        if unitStr.isEmpty && refLowStr == nil && refBoundStr == nil {
            return nil
        }

        let canonical = Self.canonicalIndicator(for: rawName)
        var unit = Self.normalizeUnit(unitStr, name: canonical?.canonical ?? rawName)
        if unit.isEmpty, let common = canonical?.units.first { unit = "" } // 无单位时不静默猜测,留空供用户确认

        var refLow = refLowStr.flatMap(Double.init)
        var refHigh = refHighStr.flatMap(Double.init)
        if let ineq = refIneq, let bound = refBoundStr.flatMap(Double.init) {
            if ineq == "<" { refHigh = bound } else { refLow = bound }
        }

        var flag = m.range(at: 4).location != NSNotFound ? line.substring(nsRange: m.range(at: 4)) : nil
        if flag == nil {
            if let high = refHigh, valueNum > high { flag = "↑" }
            else if let low = refLow, valueNum < low { flag = "↓" }
        }

        let ineq = m.range(at: 2).location != NSNotFound ? line.substring(nsRange: m.range(at: 2)) : ""
        return ParsedCandidate(
            kind: .observation, provider: "swift_rules",
            name: canonical?.canonical ?? rawName, rawName: rawName,
            valueNumeric: valueNum, valueText: ineq.isEmpty ? nil : "\(ineq)\(valueStr)",
            unit: unit.isEmpty ? nil : unit,
            referenceLow: refLow, referenceHigh: refHigh,
            referenceText: refLowStr != nil && refHighStr != nil ? "\(refLowStr!)-\(refHighStr!)" : nil,
            loinc: canonical?.loinc, flag: flag,
            snippet: line.substring(nsRange: m.range)
        )
    }

    static func canonicalIndicator(for rawName: String) -> IndicatorSeed? {
        let tokens = rawName
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
        let full = rawName.lowercased()
        for seed in IndicatorCatalog.defaults {
            let names = ([seed.canonical] + seed.aliases).map { $0.lowercased() }
            if names.contains(full) { return seed }
            if tokens.contains(where: { names.contains($0) }) { return seed }
        }
        return nil
    }

    static func normalizeUnit(_ raw: String, name: String) -> String {
        let u = raw.trimmingCharacters(in: .whitespaces)
        if u.range(of: #"^(?:[O0]|\]O|10[24“"°*]?|1O)[\^⁹°*]?9/L$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "10^9/L"
        }
        if u.range(of: #"^(?:10[\^°*x×]?)?12/L$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "10^12/L"
        }
        if name.contains("红细胞") && !name.contains("白细胞") && ["le", "1e"].contains(u.lowercased()) {
            return "10^12/L"
        }
        if u.range(of: #"^(?:u|μ|µ)molML$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "umol/L"
        }
        if u.range(of: #"^mmolML$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "mmol/L"
        }
        if u.range(of: #"^mL/min/1\.73m[MAA]?[2²]$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "mL/min/1.73m^2"
        }
        return u
    }
}

private extension String {
    var fullNSRange: NSRange { NSRange(startIndex..<endIndex, in: self) }
    func substring(nsRange: NSRange) -> String {
        guard let range = Range(nsRange, in: self) else { return "" }
        return String(self[range])
    }
}

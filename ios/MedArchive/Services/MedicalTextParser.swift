import Foundation

private struct SharedRulesPayload: Codable {
    struct DocTypeRule: Codable { let type: String; let pattern: String }
    struct UnitFix: Codable { let pattern: String; let replacement: String }
    struct ExpensePatterns: Codable { let total: String; let self_pay: String; let insurance: String }

    let doc_type_rules: [DocTypeRule]
    let ocr_unit_fixes: [UnitFix]
    let noise_lab_tokens: [String]
    let vital_names: [String]
    let expense_patterns: ExpensePatterns
}

/// 自研中文医疗单据解析器(无第三方 Copyleft 代码):
/// 规则优先从与桌面端共享的 rules.json 加载,保证双端一致。
struct MedicalTextParser: Sendable {

    private static let sharedRules: SharedRulesPayload? = {
        for bundle in ([Bundle.main] + Bundle.allBundles) {
            if let url = bundle.url(forResource: "rules", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let parsed = try? JSONDecoder().decode(SharedRulesPayload.self, from: data) {
                return parsed
            }
        }
        return nil
    }()

    private static let docTypeRules: [(NSRegularExpression, DocumentKind)] = {
        if let rules = sharedRules?.doc_type_rules {
            return rules.compactMap { item in
                guard let kind = DocumentKind(rawValue: item.type) else { return nil }
                return (rx(item.pattern), kind)
            }
        }
        return [
            (rx(#"发票|收费票据|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据"#), .invoice),
            (rx(#"检验报告|化验单|检验单"#), .labReport),
            (rx(#"门诊病历|门诊记录"#), .outpatientRecord),
            (rx(#"急诊病历|急诊记录"#), .emergencyRecord),
            (rx(#"出院小结|出院记录|住院病历|入院记录|住院病案"#), .dischargeSummary),
            (rx(#"处方|医嘱"#), .prescription),
            (rx(#"影像|CT|MRI|磁共振|超声|X线|DR报告"#), .imagingReport),
            (rx(#"病理"#), .pathologyReport),
            (rx(#"报销|医保结算|异地就医|理赔"#), .reimbursement),
        ]
    }()

    private static let unitFixRules: [(NSRegularExpression, String)] = {
        if let fixes = sharedRules?.ocr_unit_fixes {
            return fixes.map { (rx($0.pattern, caseInsensitive: true), $0.replacement) }
        }
        return [
            (rx(#"^(?:[O0]|\]O|10[24“"°*]?|1O)[\^⁹°*]?9/L$"#, caseInsensitive: true), "10^9/L"),
            (rx(#"^(?:10[\^°*x×]?)?12/L$"#, caseInsensitive: true), "10^12/L"),
            (rx(#"^(?:u|μ|µ)molML$"#, caseInsensitive: true), "umol/L"),
            (rx(#"^mmolML$"#, caseInsensitive: true), "mmol/L"),
            (rx(#"^mL/min/1\.73m[MAA]?[2²]$"#, caseInsensitive: true), "mL/min/1.73m^2"),
        ]
    }()

    private static let dateRegex = rx(#"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"#)
    private static let hospitalRegex = rx(#"[\p{Han}]{2,20}(?:医院|卫生院|社区卫生服务中心|妇幼保健院)"#)
    private static let diagnosisRegex = rx(#"(?:初步诊断|临床诊断|出院诊断|诊断)[:：]\s*([^\n]+)"#)

    private static let labLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,11}\s+[\p{Han}]{1,14}|[A-Za-z][\p{Han}]{1,14}(?:\s+[A-Za-z][A-Za-z0-9%]{0,10})?|[\p{Han}]{2,14}(?:\s*[A-Za-z][A-Za-z0-9%]{0,10})?|[A-Za-z][A-Za-z0-9\-]{1,11})\s*[:：]?\s+([<>≤≥])?\s*([-+]?\d+(?:\.\d+)?)\s*([↑↓])?\s*([a-zA-Zμµ/%\.\^°*×²⁹0-9\]]+)?\s*(?:[(（]?\s*(\d+(?:\.\d+)?)\s*[\-~～—]\s*(\d+(?:\.\d+)?)\s*[)）]?|[(（]?\s*([<>])\s*(\d+(?:\.\d+)?)\s*[)）]?)?"#
    )

    private static let totalRegex = rx(sharedRules?.expense_patterns.total ?? #"(?:总费用|费用合计|合计金额|总计|合计|总金额|实收金额|应收金额|缴费金额|支付金额|实付金额)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)
    private static let selfPayRegex = rx(sharedRules?.expense_patterns.self_pay ?? #"(?:个人自付|个人现金支付|自付金额|自付|自费|现金支付|个人账户支付|个账支付)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)
    private static let insuranceRegex = rx(sharedRules?.expense_patterns.insurance ?? #"(?:医保统筹支付|统筹支付|医保支付|医保基金支付|统筹基金支付)[:：]?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*元?"#)

    private static let noiseTokens: [String] = sharedRules?.noise_lab_tokens ?? [
        "日期", "时间", "年龄", "条码", "编号", "序号", "参考范围", "参考值", "门诊号", "电话", "结果", "提示", "项目", "单位", "诊断", "检查",
    ]
    private static let vitalNames: Set<String> = Set(sharedRules?.vital_names ?? [
        "bp", "血压", "收缩压", "舒张压", "脉搏", "心率", "体温", "呼吸",
    ])

    private static func rx(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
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
        if unitStr.range(of: #"^/\d"#, options: .regularExpression) != nil {
            return nil
        }
        if !unitStr.isEmpty && unitStr.range(of: #"[a-zA-Zμ%]"#, options: .regularExpression) == nil {
            return nil
        }
        let refLowStr = m.range(at: 6).location != NSNotFound ? line.substring(nsRange: m.range(at: 6)) : nil
        let refHighStr = m.range(at: 7).location != NSNotFound ? line.substring(nsRange: m.range(at: 7)) : nil
        let refIneq = m.range(at: 8).location != NSNotFound ? line.substring(nsRange: m.range(at: 8)) : nil
        let refBoundStr = m.range(at: 9).location != NSNotFound ? line.substring(nsRange: m.range(at: 9)) : nil
        if unitStr.isEmpty && refLowStr == nil && refBoundStr == nil {
            return nil
        }

        let canonical = Self.canonicalIndicator(for: rawName)
        let unit = Self.normalizeUnit(unitStr, name: canonical?.canonical ?? rawName)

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
        for (regex, replacement) in Self.unitFixRules {
            if regex.firstMatch(in: u, range: u.fullNSRange) != nil {
                return replacement
            }
        }
        if name.contains("红细胞") && !name.contains("白细胞") && ["le", "1e"].contains(u.lowercased()) {
            return "10^12/L"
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

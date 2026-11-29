import Foundation

private struct SharedRulesPayload: Codable {
    struct DocTypeRule: Codable { let type: String; let pattern: String }
    struct UnitFix: Codable { let pattern: String; let replacement: String }
    struct ExpensePatterns: Codable { let total: String; let self_pay: String; let insurance: String }

    let doc_type_rules: [DocTypeRule]
    let ocr_unit_fixes: [UnitFix]
    let noise_lab_tokens: [String]
    let drug_form_suffixes: [String]?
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
            (rx(#"发票|收费票据|电子票据|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据"#), .invoice),
            (rx(#"检验报告|化验单|检验单|检验结果报告"#), .labReport),
            (rx(#"门诊病历|门诊记录|门急诊病历"#), .outpatientRecord),
            (rx(#"急诊病历|急诊记录"#), .emergencyRecord),
            (rx(#"出院小结|出院记录|住院病历|入院记录|住院病案|出院诊断证明"#), .dischargeSummary),
            (rx(#"处方笺|处方单|处方|医嘱单|医嘱"#), .prescription),
            (rx(#"影像诊断报告|影像报告|CT报告|MRI报告|磁共振|超声检查报告|超声报告|彩超|X线|DR报告|心电图报告|内镜报告|胃镜|肠镜|影像|CT|MRI|超声"#), .imagingReport),
            (rx(#"病理诊断报告|病理报告|病理检查|病理"#), .pathologyReport),
            (rx(#"医保结算单|异地就医结算|报销单|理赔单|报销|医保结算|异地就医|理赔"#), .reimbursement),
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

    private static let dateCore = #"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"#
    private static let dateRegex = rx(dateCore)
    private static let labeledDateRegex = rx(
        #"(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|开票日期|收费日期|结算日期|出院日期|检查日期|体检日期|打印日期|(?<![出生])日期)[:：]?\s*"# + dateCore
    )
    private static let birthDateRegex = rx(#"(?:出生日期|出生年月|生日)[:：]?\s*"# + dateCore)

    private static let hospitalRegex = rx(
        #"[\p{Han}A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][\p{Han}A-Za-z0-9]{1,8}[)）])?"#
    )
    private static let diagnosisRegex = rx(#"(?:初步诊断|临床诊断|出院诊断|诊断)[:：]\s*([^\n]+)"#)

    private static let labLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,11}\s+[\p{Han}]{1,14}|[A-Za-z][\p{Han}]{1,14}(?:\s+[A-Za-z][A-Za-z0-9%]{0,10})?|[\p{Han}]{2,14}(?:\s*[A-Za-z][A-Za-z0-9%]{0,10})?|[A-Za-z][A-Za-z0-9\-]{1,11})\s*[:：]?\s+([<>≤≥])?\s*([-+]?\d+(?:\.\d+)?)\s*([↑↓])?\s*([a-zA-Zμµ/%\.\^°*×²⁹0-9\]]+)?\s*(?:[(（]?\s*(\d+(?:\.\d+)?)\s*[\-~～—]\s*(\d+(?:\.\d+)?)\s*[)）]?|[(（]?\s*([<>])\s*(\d+(?:\.\d+)?)\s*[)）]?)?"#
    )

    // 定性/文本检验结果(尿常规、乙肝五项、病原体、便常规等);定性值后须接空白或行尾,避免把负数(-0.5)误拆为"-"
    private static let qualLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,10}\s+[\p{Han}]{2,14}|[\p{Han}]{2,14}(?:\s*[A-Za-z][A-Za-z0-9\-]{1,8})?)\s*[:：]?\s+(阴性(?:\(\-\))?|阳性(?:\(\+\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\-]{1,4}|\(\-\)|\(\+\)|\+\-|[1-4]\+)(?=\s|$)(?:\s+(阴性(?:\(\-\))?|正常|未检出|\(-\)))?"#
    )

    private static let totalRegex = rx(sharedRules?.expense_patterns.total ?? #"(?:总费用|费用合计|合计金额|金额合计(?:[（(]小写[）)])?|小写|总计|合计|总金额|实收金额|应收金额|缴费金额|支付金额|实付金额)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#)
    private static let selfPayRegex = rx(sharedRules?.expense_patterns.self_pay ?? #"(?:个人自付|个人现金支付|个人自费|自付金额|自付|自费|现金支付|个人账户支付|个人医保账户支付|个账支付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#)
    private static let insuranceRegex = rx(sharedRules?.expense_patterns.insurance ?? #"(?:医保统筹基金支付|医保统筹支付|统筹基金支付|统筹支付|医保基金支付|医保支付|基本医疗统筹)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#)

    private static let noiseTokens: [String] = sharedRules?.noise_lab_tokens ?? [
        "日期", "时间", "年龄", "条码", "编号", "序号", "参考范围", "参考值", "门诊号", "住院号", "病历号",
        "电话", "结果", "提示", "项目", "单位", "诊断", "检查", "姓名", "性别", "科室", "床号", "标本", "样本",
    ]
    private static let vitalNames: Set<String> = Set(sharedRules?.vital_names ?? [
        "bp", "血压", "收缩压", "舒张压", "脉搏", "心率", "体温", "呼吸",
    ])
    private static let drugSuffixes: [String] = sharedRules?.drug_form_suffixes ?? [
        "片", "胶囊", "颗粒", "丸", "散", "膏", "栓", "口服液", "注射液", "注射用", "针", "喷雾", "滴眼液", "滴鼻液", "洗剂", "贴剂", "混悬液", "糖浆", "管",
    ]
    private static let guidanceTitleRegex = rx(#"导引单|导诊单|申请单|预约单|挂号单|报到单|指引单"#)

    private static func rx(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func cleanYuan(_ raw: String) -> String {
        raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// 标题区(前 2 行 → 前 6 行 → 全文)逐级匹配单据类型,避免正文提及"处方/费用清单"干扰主类型判定
    private func detectDocType(in text: String) -> (DocumentKind, String)? {
        let nonEmpty = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // 导引单/申请单/预约单常含"超声检查""CT"等预约项目词,在标题区(前 6 行)优先识别为导引/申请单
        let header6 = nonEmpty.prefix(6).joined(separator: "\n")
        if let gm = Self.guidanceTitleRegex.firstMatch(in: header6, range: header6.fullNSRange) {
            return (.guidance, header6.substring(nsRange: gm.range))
        }
        let scopes = [
            nonEmpty.prefix(2).joined(separator: "\n"),
            nonEmpty.prefix(6).joined(separator: "\n"),
            text,
        ]
        for scope in scopes where !scope.isEmpty {
            for (regex, kind) in Self.docTypeRules {
                if let m = regex.firstMatch(in: scope, range: scope.fullNSRange) {
                    return (kind, scope.substring(nsRange: m.range))
                }
            }
        }
        return nil
    }

    /// 优先提取带语义标签的就诊/报告/开票日期;兜底时跳过明确标注为出生日期的日期
    private func extractDocDate(in text: String) -> (String, String)? {
        for m in Self.labeledDateRegex.matches(in: text, range: text.fullNSRange) {
            if let iso = Self.buildISODate(match: m, in: text) {
                return (iso, text.substring(nsRange: m.range))
            }
        }
        let birthRanges = Self.birthDateRegex.matches(in: text, range: text.fullNSRange).map(\.range)
        for m in Self.dateRegex.matches(in: text, range: text.fullNSRange) {
            let insideBirth = birthRanges.contains { br in
                m.range.location >= br.location && NSMaxRange(m.range) <= NSMaxRange(br)
            }
            if insideBirth { continue }
            if let iso = Self.buildISODate(match: m, in: text) {
                return (iso, text.substring(nsRange: m.range))
            }
        }
        return nil
    }

    private static func buildISODate(match m: NSTextCheckingResult, in text: String) -> String? {
        guard let y = Int(text.substring(nsRange: m.range(at: 1))),
              let mo = Int(text.substring(nsRange: m.range(at: 2))),
              let d = Int(text.substring(nsRange: m.range(at: 3))),
              (1...12).contains(mo), (1...31).contains(d) else { return nil }
        return String(format: "%04d-%02d-%02d", y, mo, d)
    }

    func parse(text: String) -> [ParsedCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var out: [ParsedCandidate] = []

        let detected = detectDocType(in: trimmed)
        if let (kind, snippet) = detected {
            out.append(ParsedCandidate(
                kind: .documentType, provider: "swift_rules", documentType: kind.rawValue,
                snippet: snippet
            ))
        }

        if let (iso, snippet) = extractDocDate(in: trimmed) {
            out.append(ParsedCandidate(
                kind: .date, provider: "swift_rules",
                dateString: iso, snippet: snippet
            ))
        }

        if let m = Self.hospitalRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
            let name = trimmed.substring(nsRange: m.range)
            out.append(ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: name, snippet: name))
        }

        var seenLineKeys = Set<String>()
        for rawLine in trimmed.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.count >= 4, line.count <= 320 else { continue }
            for m in Self.labLineRegex.matches(in: line, range: line.fullNSRange) {
                guard let cand = buildObservation(match: m, in: line, docKind: detected?.0) else { continue }
                let key = "num|\(cand.name ?? "")|\(cand.valueNumeric ?? -999999)"
                if seenLineKeys.insert(key).inserted {
                    out.append(cand)
                }
            }
            for qm in Self.qualLineRegex.matches(in: line, range: line.fullNSRange) {
                guard let cand = buildQualitativeObservation(match: qm, in: line) else { continue }
                let key = "qual|\(cand.name ?? "")|\(cand.valueText ?? "")"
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
                selfPay = Self.cleanYuan(trimmed.substring(nsRange: sm.range(at: 1)))
                snippets.append(trimmed.substring(nsRange: sm.range))
            }
            if let im = Self.insuranceRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
                insurance = Self.cleanYuan(trimmed.substring(nsRange: im.range(at: 1)))
                snippets.append(trimmed.substring(nsRange: im.range))
            }
            out.append(ParsedCandidate(
                kind: .expense, provider: "swift_rules",
                amountYuan: Self.cleanYuan(trimmed.substring(nsRange: tm.range(at: 1))),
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

    private func buildObservation(match m: NSTextCheckingResult, in line: String, docKind: DocumentKind?) -> ParsedCandidate? {
        let rawName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let lowerName = rawName.lowercased()
        if Self.vitalNames.contains(lowerName) || Self.noiseTokens.contains(where: { rawName.contains($0) }) {
            return nil
        }
        // 药品剂型/采血管(如 阿司匹林肠溶片 100mg、血凝管 2ml)不是检验指标
        if Self.drugSuffixes.contains(where: { rawName.hasSuffix($0) }) {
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
        // 非检验报告单据上,无参考区间且不在标准指标词典中的数字行多为药品剂量/管量/数量
        if docKind != .labReport && refLowStr == nil && refBoundStr == nil
            && Self.canonicalIndicator(for: rawName) == nil {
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

    private func buildQualitativeObservation(match m: NSTextCheckingResult, in line: String) -> ParsedCandidate? {
        let rawName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let lowerName = rawName.lowercased()
        if Self.vitalNames.contains(lowerName) || Self.noiseTokens.contains(where: { rawName.contains($0) }) {
            return nil
        }
        let valText = line.substring(nsRange: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        let refText = m.range(at: 3).location != NSNotFound
            ? line.substring(nsRange: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            : nil
        let canonical = Self.canonicalIndicator(for: rawName)
        return ParsedCandidate(
            kind: .observation, provider: "swift_rules",
            name: canonical?.canonical ?? rawName, rawName: rawName,
            valueNumeric: nil, valueText: valText, unit: nil,
            referenceLow: nil, referenceHigh: nil, referenceText: refText,
            loinc: canonical?.loinc, flag: nil,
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

import Foundation

private struct SharedRulesPayload: Codable {
    struct DocTypeRule: Codable { let type: String; let pattern: String }
    struct UnitFix: Codable { let pattern: String; let replacement: String }
    struct ExpensePatterns: Codable {
        let total_primary: String?
        let total: String
        let self_pay: String
        let insurance: String
    }

    let doc_type_rules: [DocTypeRule]
    let ocr_unit_fixes: [UnitFix]
    let noise_lab_tokens: [String]
    let drug_form_suffixes: [String]?
    let vital_names: [String]
    let expense_patterns: ExpensePatterns
}

/// 自研中文医疗单据解析器(无第三方 Copyleft 代码):
/// 规则与指标词典从与桌面端共享的 rules.json / indicators.json 加载,保证双端解析一致。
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
            (rx(#"导引单|导诊单|申请单|预约单|挂号单|报到单|指引单"#), .guidance),
            (rx(#"发票|收费票据|电子票据|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据"#), .invoice),
            (rx(#"检验科报告|检验报告单|检验报告|化验单|检验单|检验结果报告|临床检验报告|生化报告|血常规报告|尿常规报告"#), .labReport),
            (rx(#"门诊病历|门诊记录|门急诊病历|体检报告|健康体检报告"#), .outpatientRecord),
            (rx(#"急诊病历|急诊记录"#), .emergencyRecord),
            (rx(#"出院小结|出院记录|住院病历|入院记录|住院病案|出院诊断证明|出院证明"#), .dischargeSummary),
            (rx(#"处方笺|处方单|处方|医嘱单|医嘱|用药指导单"#), .prescription),
            (rx(#"影像诊断报告|影像报告|CT报告|MRI报告|磁共振报告|超声检查报告|超声报告|彩超报告|B超报告|X线报告|DR报告|心电图报告|内镜报告|胃镜报告|肠镜报告|骨密度报告|磁共振|彩超|影像|CT|MRI|超声|X线"#), .imagingReport),
            (rx(#"病理诊断报告|病理报告|病理检查|活检报告|病理"#), .pathologyReport),
            (rx(#"医保结算单|异地就医结算|报销单|理赔单|理赔通知书|报销|医保结算|异地就医|理赔"#), .reimbursement),
        ]
    }()

    private static let unitFixRules: [(NSRegularExpression, String)] = {
        if let fixes = sharedRules?.ocr_unit_fixes {
            return fixes.map { (rx($0.pattern, caseInsensitive: true), $0.replacement) }
        }
        return [
            (rx(#"^(?:[x×*]\s*)?(?:[O0]|\]O|10[24“"°*]?|1O)[\^⁹°*]?9/[Ll]$"#, caseInsensitive: true), "10^9/L"),
            (rx(#"^(?:[x×*]\s*)?(?:10[\^°*x×]?)?12/[Ll]$"#, caseInsensitive: true), "10^12/L"),
            (rx(#"^(?:u|μ|µ)mo[l1][M/][Ll]$"#, caseInsensitive: true), "umol/L"),
            (rx(#"^mmo[l1][M/][Ll]$"#, caseInsensitive: true), "mmol/L"),
            (rx(#"^m[gq]/[Ll]$"#, caseInsensitive: true), "mg/L"),
            (rx(#"^mL/min/1\.73m[MAA]?[2²]$"#, caseInsensitive: true), "mL/min/1.73m^2"),
        ]
    }()

    private static let dateCore = #"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"#
    private static let compactDateCore = #"(20\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])(?!\d)"#
    private static let dateRegex = rx(dateCore)
    private static let labeledDateRegex = rx(
        #"(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|开票日期|收费日期|结算日期|缴费日期|出院日期|入院日期|检查日期|体检日期|开具日期|处方日期|挂号日期|报告时间|标本接收时间|接收时间|(?<![出生])日期)[:：]?\s*(?:"# + dateCore + "|" + compactDateCore + ")"
    )
    private static let printDateRegex = rx(#"(?:打印日期|打印时间)[:：]?\s*(?:"# + dateCore + "|" + compactDateCore + ")")
    private static let birthDateRegex = rx(#"(?:出生日期|出生年月|生日)[:：]?\s*(?:"# + dateCore + "|" + compactDateCore + ")")

    private static let hospitalRegex = rx(
        #"[\p{Han}A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][\p{Han}A-Za-z0-9]{1,8}[)）])?"#
    )
    private static let diagnosisRegex = rx(
        #"(?:初步诊断|临床诊断|出院诊断|主要诊断|门急诊诊断|超声提示|彩超提示|影像印象|影像诊断|检查提示|检查结论|镜下诊断|病理诊断|体检结论|主要阳性发现|诊断)[:：]\s*([^\n]+)"#
    )

    // 复杂指标名支持：C反应蛋白、γ-谷氨酰转肽酶、25-羟维生素D、总胆固醇(TC)、糖类抗原125/19-9、维生素B12、细胞角蛋白19片段；
    // 同时不吞掉紧贴在中文后的裸检测值(如 平均红细胞血红蛋白浓度295)
    private static let nameCore = #"(?:糖类抗原\d{2,3}(?:-\d)?|(?:25|β2|α|γ|C|D)[\-\p{Han}A-Za-z()（）]{1,18}|[\p{Han}αβγ](?:[\p{Han}A-Za-zαβγ/\-()（）]|\d{1,2}(?=[\p{Han}])|(?<=[A-Za-zβα\-])\d{1,2}){0,20})"#
    private static let labHeadRegex = rx(
        #"^(?:\d{1,3}\s+)?(?:([A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+\*?\s*("# + nameCore + #")|\*?\s*("# + nameCore + #"))(?:\s+([A-Za-z][A-Za-z0-9\-#%/()]{0,11}))?\s*[:：]?\s*([<>≤≥])?\s*([-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])(.*)$"#
    )
    private static let enLabHeadRegex = rx(
        #"^(?:\d{1,3}\s+)?([A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+([<>≤≥])?\s*([-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])(.*)$"#
    )
    private static let refInRestRegex = rx(#"([-+]?\d+(?:[.,]\d+)?)\s*[\-~～—]\s*([-+]?\d+(?:[.,]\d+)?)"#)
    private static let oneSidedRefRegex = rx(#"(<=|>=|<|>|≤|≥)\s*([-+]?\d+(?:[.,]\d+)?)"#)
    private static let unitTokenRegex = rx(#"^[a-zA-Zμµ/%\.\^°*×²⁹0-9\]\[“"()]+$"#)
    private static let letterOrPercentRegex = rx(#"[a-zA-Zμµ%]"#)
    private static let parensCodeRegex = rx(#"[（(]\s*([A-Za-z][A-Za-z0-9\-#%/]{0,11})\s*[)）]"#)
    private static let gluedNameRegex = rx(#"^([\p{Han}αβγ][\p{Han}αβγ/\-]{0,15})([A-Za-z][A-Za-z0-9#%\-]{0,7})$"#)

    private static let flagOnlyTokens: Set<String> = ["↑", "↓", "↑↑", "↓↓", "+", "-", "*", "H", "L", "h", "l", "1", "I", "|", "!", "高", "低", "偏高", "偏低"]
    private static let highFlags: Set<String> = ["↑", "↑↑", "H", "h", "+", "高", "偏高"]
    private static let lowFlags: Set<String> = ["↓", "↓↓", "L", "l", "-", "低", "偏低"]
    private static let singleCharUnits: Set<String> = ["s", "%"]

    // 血压专用正则(如 血压 138/86 mmHg)
    private static let bpRegex = rx(#"(?:血压|BP)\s*[:：]?\s*(\d{2,3})\s*/\s*(\d{2,3})\s*(?:mmHg)?"#, caseInsensitive: true)

    // 定性/文本检验结果(尿常规、乙肝五项、病原体、便常规等)
    private static let qualLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,10}\s+[\p{Han}]{2,14}|[\p{Han}][\p{Han}A-Za-z0-9\-()（）]{1,16}(?:\s*[A-Za-z][A-Za-z0-9\-]{1,8})?)\s*[:：]?\s+(阴性(?:\(\-\))?|阳性(?:\(\+\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\-]{1,4}|\(\-\)|\(\+\)|\+\-|[1-4]\+)(?=\s|$)(?:\s+(阴性(?:\(\-\))?|正常|未检出|\(-\)))?"#
    )

    // 复查 / 随访待办提取
    private static let relativeTodoRegex = rx(
        #"(?:建议|请于|需于|嘱)?\s*(\d{1,2}|[一二两三四五六七八九十半])\s*(天|日|周|星期|个月|月|年)\s*(?:后|内|左右)?\s*((?:复查|复诊|随访|回院|门诊随诊|再来院|拆线|换药)[^。；;\n]{0,24})"#
    )
    private static let datedTodoRegex = rx(
        #"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?\s*(?:左右|前后)?\s*((?:门诊|回院|来院)?(?:复查|复诊|随访|拆线|换药|取报告)[^。；;\n]{0,24})"#
    )
    private static let cnNums: [String: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]

    private static let totalPrimaryRegex = rx(
        sharedRules?.expense_patterns.total_primary ?? sharedRules?.expense_patterns.total
        ?? #"(?:医疗费总额|费用总额|费用合计|总费用|金额合计(?:[（(]小写[）)])?|金额[（(]小写[）)]|合计金额|价税合计|总计金额|本次医疗费用|发生费用|总金额|实收金额|实付金额|缴费金额|支付金额)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let totalRegex = rx(
        sharedRules?.expense_patterns.total
        ?? #"(?:总费用|费用合计|合计金额|金额合计(?:[（(]小写[）)])?|小写|总计|合计|总金额|实收金额|应收金额|应付金额|缴费金额|本次缴费|支付金额|实付金额|消费金额|总收费)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let selfPayRegex = rx(
        sharedRules?.expense_patterns.self_pay
        ?? #"(?:个人现金支付|本次现金支付|个人自付|个人自费|个人支付|个人负担|自付金额|自费金额|自付一|自付二|现金自付|现金支付|个人医保账户支付|个人账户支付|医保个人账户|个账支付|微信支付|支付宝支付|自付|自费)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let insuranceRegex = rx(
        sharedRules?.expense_patterns.insurance
        ?? #"(?:医保统筹基金支付|医保统筹支付|统筹基金支付|基本医疗统筹|大病保险支付|医保基金支付|基金支付|医保报销|统筹支付|统筹基金|医保支付|医疗救助|商保理赔|报销金额)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )

    private static let noiseTokens: [String] = sharedRules?.noise_lab_tokens ?? [
        "日期", "时间", "年龄", "条码", "编号", "序号", "参考范围", "参考值", "门诊号", "住院号", "病历号",
        "电话", "结果", "提示", "项目", "单位", "诊断", "检查", "姓名", "性别", "科室", "床号", "标本", "样本",
        "患者", "医保", "采血管", "血凝管", "抗凝管", "促凝管", "试管", "医师", "医生", "送检", "用法", "用量",
        "发票", "票据", "代码", "校验码", "流水号",
    ]
    private static let vitalNames: Set<String> = Set(sharedRules?.vital_names ?? [
        "bp", "血压", "脉搏", "心率", "体温", "呼吸",
    ])
    private static let drugSuffixes: [String] = sharedRules?.drug_form_suffixes ?? [
        "片", "胶囊", "颗粒", "丸", "散", "膏", "栓", "口服液", "注射液", "注射用", "针", "喷雾", "滴眼液", "滴鼻液", "洗剂", "贴剂", "混悬液", "糖浆", "管",
    ]
    private static let guidanceTitleRegex = rx(#"导引单|导诊单|申请单|预约单|挂号单|报到单|指引单"#)

    private static let drugFeeRegex = rx(
        #"(?:药费金额|药费合计|药品金额|药品总额|药费)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let examItemRegex = rx(#"(?:检查项目|检验项目|申请项目|预约项目|项目名称|检查名称|治疗项目)[:：]\s*([^\n]+)"#)
    private static let examApptRegex = rx(
        #"(?:预约时间|检查时间|预约日期|检查日期|报到时间|手术时间|到检时间)[:：]?\s*((?:20\d{2})\s*[年\-/\.]\s*\d{1,2}\s*[月\-/\.]\s*\d{1,2}\s*日?[^\n]{0,24})"#
    )
    private static let examPlaceRegex = rx(#"(?:检查地点|检查地址|检查科室|报到地点|就诊地点|检查位置|检查诊室)[:：]\s*([^\n]+)"#)
    private static let examNotesRegex = rx(#"(?:注意事项|检查须知|准备事项|温馨提示)[:：]?\s*\n?((?:[^\n]+\n?){1,4})"#)

    private static let drugLineRegex = rx(
        #"^(?:\d{1,2}\s*[\.、）\)](?!\d)\s*)?((?:\d+(?:\.\d+)?\s*%\s*)?[^\s:：\d][^\n:：]{1,38}?(?:缓释片|控释片|肠溶片|分散片|咀嚼片|含片|软胶囊|胶囊|颗粒|丸|口服液|注射液|注射用[^\s×*]{0,12}|粉针|片|散|膏|栓|针|喷雾|滴眼液|滴鼻液|洗剂|贴剂|混悬液|糖浆|溶液))(?:\s*([\d\.]+\s*(?:mg|g|μg|ug|ml|mL|IU|U|万单位|单位|%)(?:\s*[×x*\/]\s*[^\s×x*]{1,12}){0,2}))?(?:\s+(.*))?$"#,
        caseInsensitive: true
    )
    private static let usageLabelRegex = rx(#"^(?:用法用量|用法|用量|Sig\.?|用法与用量)[:：]?\s*(.+)$"#, caseInsensitive: true)
    private static let eachDoseRegex = rx(#"每次\s*([^\s，,；;]+)"#)
    private static let durationRegex = rx(#"(?:共|连用|服用|疗程)\s*(\d+\s*(?:天|日|周|个月|月))"#)

    private static func rx(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func cleanYuan(_ raw: String) -> String {
        raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func decimalValue(_ raw: String?) -> Decimal? {
        guard let raw else { return nil }
        return Decimal(string: cleanYuan(raw))
    }

    private func detectDocType(in text: String) -> (DocumentKind, String)? {
        let nonEmpty = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let header6 = nonEmpty.prefix(6).joined(separator: "\n")
        if let gm = Self.guidanceTitleRegex.firstMatch(in: header6, range: header6.fullNSRange) {
            return (.guidance, header6.substring(nsRange: gm.range))
        }
        let scopes = [
            nonEmpty.prefix(2).joined(separator: "\n"),
            header6,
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

    private func extractDocDate(in text: String) -> (String, String)? {
        for m in Self.labeledDateRegex.matches(in: text, range: text.fullNSRange) {
            if let iso = Self.buildISODate(match: m, in: text) {
                return (iso, text.substring(nsRange: m.range))
            }
        }
        for m in Self.printDateRegex.matches(in: text, range: text.fullNSRange) {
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
        var nums: [Int] = []
        for idx in 1..<m.numberOfRanges {
            let r = m.range(at: idx)
            if r.location != NSNotFound, let n = Int(text.substring(nsRange: r)) {
                nums.append(n)
            }
        }
        guard nums.count >= 3 else { return nil }
        let (y, mo, d) = (nums[0], nums[1], nums[2])
        guard (2000...2099).contains(y), (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = cal.date(from: DateComponents(year: y, month: mo, day: d)) else { return nil }
        let check = cal.dateComponents([.year, .month, .day], from: date)
        guard check.year == y, check.month == mo, check.day == d else { return nil }
        return String(format: "%04d-%02d-%02d", y, mo, d)
    }

    private static func pickBestAmount(_ regex: NSRegularExpression, in text: String, preferLast: Bool) -> (String, String)? {
        let matches = regex.matches(in: text, range: text.fullNSRange)
        guard !matches.isEmpty else { return nil }
        let nonZero = matches.filter { m in
            let v = decimalValue(text.substring(nsRange: m.range(at: 1))) ?? 0
            return v > 0
        }
        let pool = nonZero.isEmpty ? matches : nonZero
        guard let chosen = preferLast ? pool.last : pool.first else { return nil }
        return (cleanYuan(text.substring(nsRange: chosen.range(at: 1))), text.substring(nsRange: chosen.range))
    }

    private func extractExpense(in text: String, docKind: DocumentKind? = nil) -> ParsedCandidate? {
        let primaryPick = Self.pickBestAmount(Self.totalPrimaryRegex, in: text, preferLast: true)
            ?? Self.pickBestAmount(Self.totalRegex, in: text, preferLast: true)
        let drugPick = docKind == .prescription ? Self.pickBestAmount(Self.drugFeeRegex, in: text, preferLast: true) : nil
        let totalPick = primaryPick ?? drugPick
        let selfPick = Self.pickBestAmount(Self.selfPayRegex, in: text, preferLast: true)
        let insPick = Self.pickBestAmount(Self.insuranceRegex, in: text, preferLast: true)

        var snippets: [String] = []
        var totalStr = totalPick?.0
        if let t = totalPick { snippets.append(t.1) }
        if let s = selfPick { snippets.append(s.1) }
        if let i = insPick { snippets.append(i.1) }

        if totalStr == nil {
            let ds = Self.decimalValue(selfPick?.0)
            let di = Self.decimalValue(insPick?.0)
            if let ds, let di {
                totalStr = NSDecimalNumber(decimal: ds + di).stringValue
            } else if let ds, ds > 0 {
                totalStr = selfPick?.0
            } else if let di, di > 0 {
                totalStr = insPick?.0
            } else {
                return nil
            }
        }
        return ParsedCandidate(
            kind: .expense, provider: "swift_rules",
            amountYuan: totalStr,
            selfPayYuan: selfPick?.0,
            insurancePaidYuan: insPick?.0,
            snippet: snippets.joined(separator: "; ")
        )
    }

    private func extractActionItems(in text: String, baseDateISO: String?) -> [ParsedCandidate] {
        let baseDate = baseDateISO.flatMap { CachedDateFormatters.parseISODate($0) }
        var out: [ParsedCandidate] = []
        var seen = Set<String>()
        let cal = Calendar.current

        let disclaimerWords = ["如有疑问", "有疑问", "有异议", "对本标本", "本标本负责", "仅对本次", "结果仅对", "免责"]

        for m in Self.relativeTodoRegex.matches(in: text, range: text.fullNSRange) {
            if let r = Range(m.range, in: text) {
                let prefixStart = text.index(r.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
                let prefixCtx = String(text[prefixStart..<r.lowerBound])
                if disclaimerWords.contains(where: { prefixCtx.contains($0) }) { continue }
            }
            let rawNum = text.substring(nsRange: m.range(at: 1))
            let unit = text.substring(nsRange: m.range(at: 2))
            let action = text.substring(nsRange: m.range(at: 3)).trimmingCharacters(in: CharacterSet(charactersIn: " ，,、:："))
            guard action.count >= 2 else { continue }
            let title = action.hasPrefix(rawNum) ? action : "\(rawNum)\(unit)后\(action)"
            guard seen.insert(title).inserted else { continue }

            var dueStr: String?
            if let baseDate {
                var days = 0
                if rawNum == "半" {
                    days = unit.contains("月") ? 15 : (unit == "年" ? 180 : 3)
                } else if let n = Int(rawNum) ?? Self.cnNums[rawNum], n > 0 {
                    switch unit {
                    case "天", "日": days = n
                    case "周", "星期": days = n * 7
                    case "个月", "月": days = n * 30
                    case "年": days = n * 365
                    default: days = 0
                    }
                }
                if days > 0, let d = cal.date(byAdding: .day, value: days, to: baseDate) {
                    dueStr = d.medicalDateString
                }
            }
            let kind = action.contains("复查") ? ActionKind.exam.rawValue : ActionKind.followup.rawValue
            out.append(ParsedCandidate(
                kind: .actionItem, provider: "swift_rules",
                dateString: dueStr, name: String(title.prefix(60)),
                actionType: kind, snippet: text.substring(nsRange: m.range)
            ))
        }

        for m in Self.datedTodoRegex.matches(in: text, range: text.fullNSRange) {
            guard let iso = Self.buildISODate(match: m, in: text) else { continue }
            let action = text.substring(nsRange: m.range(at: 4)).trimmingCharacters(in: CharacterSet(charactersIn: " ，,、:："))
            guard action.count >= 2, seen.insert(action).inserted else { continue }
            let kind: String
            if action.contains("复查") { kind = ActionKind.exam.rawValue }
            else if action.contains("取报告") { kind = ActionKind.document.rawValue }
            else { kind = ActionKind.followup.rawValue }
            out.append(ParsedCandidate(
                kind: .actionItem, provider: "swift_rules",
                dateString: iso, name: String(action.prefix(60)),
                actionType: kind, snippet: text.substring(nsRange: m.range)
            ))
        }

        return out
    }

    private static func cleanColumnValue(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: #"\s{2,}|(?:申请医生|申请医师|科室|姓名|门诊号|住院号|申请日期|开单日期|执行科室)[:：]?"#, options: .regularExpression) {
            s = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ，,、;；"))
    }

    private func extractGuidanceExam(in text: String) -> ParsedCandidate? {
        guard let im = Self.examItemRegex.firstMatch(in: text, range: text.fullNSRange) else { return nil }
        let rawItem = Self.cleanColumnValue(text.substring(nsRange: im.range(at: 1)))
        guard (2...40).contains(rawItem.count) else { return nil }
        let item = String(rawItem.prefix(40))

        var dueISO: String?
        var apptText: String?
        if let am = Self.examApptRegex.firstMatch(in: text, range: text.fullNSRange) {
            let rawAppt = text.substring(nsRange: am.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if let dm = Self.dateRegex.firstMatch(in: rawAppt, range: rawAppt.fullNSRange),
               let swiftRange = Range(dm.range, in: rawAppt) {
                dueISO = Self.buildISODate(match: dm, in: rawAppt)
                let tailRange = NSRange(swiftRange.upperBound..<rawAppt.endIndex, in: rawAppt)
                let timePart = Self.cleanColumnValue(rawAppt.substring(nsRange: tailRange))
                apptText = timePart.isEmpty ? dueISO : "\(dueISO ?? "") \(timePart)".trimmingCharacters(in: .whitespaces)
            }
        }
        let place = Self.examPlaceRegex.firstMatch(in: text, range: text.fullNSRange)
            .map { Self.cleanColumnValue(text.substring(nsRange: $0.range(at: 1))) }

        var notes: [String] = []
        if let nm = Self.examNotesRegex.firstMatch(in: text, range: text.fullNSRange) {
            let stopWords = ["报告时间", "送检", "医师", "医生签名", "审核", "收费", "此结果", "如有疑问", "打印时间"]
            for line in text.substring(nsRange: nm.range(at: 1)).components(separatedBy: .newlines) {
                let clean = line.trimmingCharacters(in: .whitespaces)
                if clean.isEmpty || stopWords.contains(where: { clean.contains($0) }) { break }
                notes.append(clean)
                if notes.count >= 3 { break }
            }
        }

        let hasExamWord = item.range(of: #"检查|检验|彩超|CT|MRI|B超|镜|造影|手术|心电图|测定|筛查|拍片"#, options: .regularExpression) != nil
        let title = hasExamWord ? item : "\(item)检查"
        var details: [String] = []
        if let apptText, !apptText.isEmpty { details.append("预约时间：\(apptText)") }
        if let place, !place.isEmpty { details.append("地点：\(place)") }
        if !notes.isEmpty { details.append("注意事项：\n" + notes.joined(separator: "\n")) }
        let snippet = details.isEmpty ? text.substring(nsRange: im.range) : details.joined(separator: "\n")

        return ParsedCandidate(
            kind: .actionItem, provider: "swift_rules",
            dateString: dueISO, name: title,
            actionType: ActionKind.exam.rawValue,
            snippet: String(snippet.prefix(240))
        )
    }

    private func extractMedications(in text: String, docKind: DocumentKind?) -> [ParsedCandidate] {
        let looksLikeRx = docKind == .prescription
            || text.range(of: #"\bRp\.?|用法用量|用法[:：]"#, options: .regularExpression) != nil
        guard looksLikeRx else { return [] }

        let skipWords = ["姓名", "性别", "年龄", "科室", "诊断", "日期", "门诊号", "住院号", "医师", "医生", "药师", "审核", "金额", "费用", "处方笺", "注意", "Rp", "rp"]
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [ParsedCandidate] = []
        var seen = Set<String>()

        for (idx, line) in lines.enumerated() {
            guard (4...160).contains(line.count), !skipWords.contains(where: { line.contains($0) }) else { continue }
            guard let m = Self.drugLineRegex.firstMatch(in: line, range: line.fullNSRange) else { continue }
            var drugName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            drugName = drugName.replacingOccurrences(of: #"^[\[【(（][甲乙丙\d]+[\]】)）]\s*"#, with: "", options: .regularExpression)
            drugName = drugName.replacingOccurrences(of: #"^\d+(?:\.\d+)?\s*%\s*"#, with: "", options: .regularExpression)
            guard (2...36).contains(drugName.count),
                  !Self.noiseTokens.contains(where: { drugName.contains($0) }) else { continue }

            let spec = m.range(at: 2).location != NSNotFound
                ? line.substring(nsRange: m.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            let inlineRest = m.range(at: 3).location != NSNotFound
                ? line.substring(nsRange: m.range(at: 3)).trimmingCharacters(in: .whitespaces) : ""

            var usageParts: [String] = []
            if inlineRest.range(of: #"每次|每日|一天|口服|外用|皮下|静脉|qd|bid|tid"#, options: .regularExpression) != nil {
                usageParts.append(inlineRest)
            }
            if idx + 1 < lines.count {
                for nextIdx in (idx + 1)...min(idx + 2, lines.count - 1) {
                    let next = lines[nextIdx]
                    if next.isEmpty { continue }
                    if let um = Self.usageLabelRegex.firstMatch(in: next, range: next.fullNSRange) {
                        usageParts.append(next.substring(nsRange: um.range(at: 1)))
                        break
                    }
                    if next.range(of: #"^(?:每次|每日|一天|口服|外用)"#, options: .regularExpression) != nil {
                        usageParts.append(next)
                        break
                    }
                    break
                }
            }

            let isNumbered = line.range(of: #"^\d{1,2}\s*[\.、）\)](?!\d)"#, options: .regularExpression) != nil
            guard !usageParts.isEmpty || isNumbered else { continue }

            let usage = usageParts.joined(separator: " ")
            var dosage = Self.eachDoseRegex.firstMatch(in: usage, range: usage.fullNSRange)
                .map { usage.substring(nsRange: $0.range(at: 1)) }
            if dosage == nil, !spec.isEmpty, !spec.contains("×"), !spec.contains("x"), !spec.contains("*"),
               !usage.isEmpty {
                dosage = spec
            }
            var frequency = usage.replacingOccurrences(of: #"每次\s*[^\s，,；;]+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ，,；;"))
            if !frequency.isEmpty {
                for (en, zh) in [("qd", "每日1次"), ("bid", "每日2次"), ("tid", "每日3次"), ("qid", "每日4次"), ("po", "口服"), ("ih", "皮下注射"), ("iv", "静脉注射")] {
                    frequency = frequency.replacingOccurrences(of: #"\b"# + en + #"\b"#, with: zh, options: [.regularExpression, .caseInsensitive])
                }
                frequency = frequency.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            }
            let duration = Self.durationRegex.firstMatch(in: usage, range: usage.fullNSRange)
                .map { usage.substring(nsRange: $0.range(at: 1)) }

            let key = "\(drugName)|\(dosage ?? "")|\(frequency)"
            guard seen.insert(key).inserted else { continue }
            let snip = ([line] + usageParts).joined(separator: " ")
            out.append(ParsedCandidate(
                kind: .medication, provider: "swift_rules",
                name: drugName,
                dosage: dosage, frequency: frequency.isEmpty ? nil : frequency,
                durationText: duration, snippet: String(snip.prefix(160))
            ))
        }
        return out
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

        let detectedDate = extractDocDate(in: trimmed)
        if let (iso, snippet) = detectedDate {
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

        // 血压专用提取(如 血压 138/86 mmHg → 收缩压 138 + 舒张压 86)
        for bpm in Self.bpRegex.matches(in: trimmed, range: trimmed.fullNSRange) {
            guard let sbp = Int(trimmed.substring(nsRange: bpm.range(at: 1))),
                  let dbp = Int(trimmed.substring(nsRange: bpm.range(at: 2))),
                  (60...260).contains(sbp), (30...160).contains(dbp), sbp > dbp else { continue }
            let snip = trimmed.substring(nsRange: bpm.range)
            for (cname, val, lo, hi, loinc) in [
                ("收缩压", Double(sbp), 90.0, 140.0, "8480-6"),
                ("舒张压", Double(dbp), 60.0, 90.0, "8462-4"),
            ] {
                let key = "num|\(cname)|\(val)|mmHg"
                guard seenLineKeys.insert(key).inserted else { continue }
                let flag: String? = val >= hi ? "↑" : (val < lo ? "↓" : nil)
                out.append(ParsedCandidate(
                    kind: .observation, provider: "swift_rules",
                    name: cname, rawName: cname,
                    valueNumeric: val, unit: "mmHg",
                    referenceLow: lo, referenceHigh: hi,
                    referenceText: "\(Int(lo))-\(Int(hi))",
                    loinc: loinc, flag: flag, snippet: snip
                ))
            }
        }

        let rawLines = Self.mergeOrphanLabelLines(trimmed.components(separatedBy: .newlines))
        for line in rawLines {
            guard line.count >= 4, line.count <= 320 else { continue }

            var segment = Substring(line)
            while !segment.isEmpty {
                let current = String(segment).trimmingCharacters(in: .whitespaces)
                if current.isEmpty { break }
                guard let parsed = buildNumericObservation(from: current, docKind: detected?.0) else { break }
                let key = "num|\(parsed.candidate.name ?? "")|\(parsed.candidate.valueNumeric ?? -999999)|\(parsed.candidate.unit ?? "")"
                if seenLineKeys.insert(key).inserted {
                    out.append(parsed.candidate)
                }
                segment = parsed.nextSegment
            }
            for qm in Self.qualLineRegex.matches(in: line, range: line.fullNSRange) {
                guard let cand = buildQualitativeObservation(match: qm, in: line) else { continue }
                let key = "qual|\(cand.name ?? "")|\(cand.valueText ?? "")"
                if seenLineKeys.insert(key).inserted {
                    out.append(cand)
                }
            }
        }

        if let expense = extractExpense(in: trimmed, docKind: detected?.0) {
            out.append(expense)
        }

        out.append(contentsOf: extractMedications(in: trimmed, docKind: detected?.0))

        var seenConds = Set<String>()
        for m in Self.diagnosisRegex.matches(in: trimmed, range: trimmed.fullNSRange) {
            let body = trimmed.substring(nsRange: m.range(at: 1))
            // 仅剥离行首或空白/分号后的列表序号（如「1. 高血压」），避免把「甲状腺结节1.2cm」误拆成两段
            let cleaned = body.replacingOccurrences(
                of: #"(?m)(?:^|(?<=[\s；;，,、]))\d+\s*[\.、](?!\d)"#,
                with: ";", options: .regularExpression
            )
            for part in cleaned.split(whereSeparator: { ";；,，、。\n".contains($0) }) {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if (2...28).contains(name.count),
                   !Self.noiseTokens.contains(where: { name.contains($0) }),
                   seenConds.insert(name).inserted {
                    out.append(ParsedCandidate(
                        kind: .conditionLink, provider: "swift_rules", name: name, snippet: String(body.prefix(120))
                    ))
                }
            }
        }

        if detected?.0 == .guidance, let exam = extractGuidanceExam(in: trimmed) {
            out.append(exam)
        }
        out.append(contentsOf: extractActionItems(in: trimmed, baseDateISO: detectedDate?.0))
        return out
    }

    private static let orphanValueLineRegex = rx(#"^([-+]?\d+(?:[.,]\d+)?)\s*(?:([a-zA-Zμµ%/][a-zA-Zμµ/%\.\^°*×²⁹0-9\]\[“"()]*)|[<>≤≥])"#)

    /// 安全合并被表格行高错位拆开的「孤儿项目名行 + 下一行数值单位行」:
    /// 仅当项目名能命中标准指标词典,且下一行以数值开头、单位与该指标常用单位兼容时才合并,防止跨指标错配。
    static func mergeOrphanLabelLines(_ rawLines: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < rawLines.count {
            let current = rawLines[i].trimmingCharacters(in: .whitespaces)
            if (2...26).contains(current.count),
               current.range(of: #"\d"#, options: .regularExpression) == nil,
               !current.hasSuffix(":"), !current.hasSuffix("："),
               !noiseTokens.contains(where: { current.contains($0) }),
               let seed = matchIndicatorSeed(code: nil, name: current),
               i + 1 < rawLines.count {
                let next = rawLines[i + 1].trimmingCharacters(in: .whitespaces)
                if let m = orphanValueLineRegex.firstMatch(in: next, range: next.fullNSRange) {
                    let unitToken = m.range(at: 2).location != NSNotFound ? next.substring(nsRange: m.range(at: 2)) : ""
                    let normalized = unitToken.isEmpty ? "" : normalizeUnit(unitToken, name: seed.canonical)
                    let units = seed.units.map { $0.lowercased() }
                    if unitToken.isEmpty || units.isEmpty || units.contains(normalized.lowercased()) {
                        out.append("\(current) \(next)")
                        i += 2
                        continue
                    }
                }
            }
            out.append(current)
            i += 1
        }
        return out
    }

    private func buildNumericObservation(from line: String, docKind: DocumentKind?) -> (candidate: ParsedCandidate, nextSegment: Substring)? {
        var code = ""
        var cname = ""
        var ineq = ""
        var valStr = ""
        var rest = ""

        if let m = Self.labHeadRegex.firstMatch(in: line, range: line.fullNSRange) {
            let c1 = m.range(at: 1).location != NSNotFound ? line.substring(nsRange: m.range(at: 1)) : ""
            let c2 = m.range(at: 4).location != NSNotFound ? line.substring(nsRange: m.range(at: 4)) : ""
            code = !c1.isEmpty ? c1 : c2
            let n1 = m.range(at: 2).location != NSNotFound ? line.substring(nsRange: m.range(at: 2)) : ""
            let n2 = m.range(at: 3).location != NSNotFound ? line.substring(nsRange: m.range(at: 3)) : ""
            cname = (!n1.isEmpty ? n1 : (!n2.isEmpty ? n2 : code)).trimmingCharacters(in: .whitespaces)
            ineq = m.range(at: 5).location != NSNotFound ? line.substring(nsRange: m.range(at: 5)) : ""
            valStr = line.substring(nsRange: m.range(at: 6))
            rest = line.substring(nsRange: m.range(at: 7))
        } else if let em = Self.enLabHeadRegex.firstMatch(in: line, range: line.fullNSRange) {
            code = line.substring(nsRange: em.range(at: 1))
            cname = code
            ineq = em.range(at: 2).location != NSNotFound ? line.substring(nsRange: em.range(at: 2)) : ""
            valStr = line.substring(nsRange: em.range(at: 3))
            rest = line.substring(nsRange: em.range(at: 4))
        } else {
            return nil
        }

        let (unitRaw, refLow, refHigh, refText, explicitFlag, nextSegment) = Self.parseRest(rest)
        let seed = Self.matchIndicatorSeed(code: code.isEmpty ? nil : code, name: cname, unit: unitRaw)
        let lowerName = cname.lowercased()
        if seed == nil && (
            Self.vitalNames.contains(lowerName)
            || Self.noiseTokens.contains(where: { cname.contains($0) })
            || Self.drugSuffixes.contains(where: { cname.hasSuffix($0) })
        ) {
            return nil
        }
        guard let valueNum = Double(valStr.replacingOccurrences(of: ",", with: ".")) else { return nil }

        let hasRef = refLow != nil || refHigh != nil
        guard unitRaw != nil || hasRef else { return nil }
        if docKind != .labReport && !hasRef && seed == nil {
            return nil
        }

        let canonicalName = seed?.canonical ?? cname
        var unit = unitRaw.map { Self.normalizeUnit($0, name: canonicalName) }
        if (unit == nil || unit?.isEmpty == true), let onlyUnit = seed?.units.first, seed?.units.count == 1 {
            unit = onlyUnit
        }

        var flag = explicitFlag
        if hasRef {
            if let high = refHigh, valueNum > high { flag = "↑" }
            else if let low = refLow, valueNum < low { flag = "↓" }
            else if let f = flag, ["+", "1", "I", "l", "|", "!"].contains(f) { flag = nil }
        }

        let rawLabel = [code, cname].filter { !$0.isEmpty }.joined(separator: " ")
        let cand = ParsedCandidate(
            kind: .observation, provider: "swift_rules",
            name: canonicalName, rawName: rawLabel,
            valueNumeric: valueNum, valueText: ineq.isEmpty ? nil : "\(ineq)\(valStr)",
            unit: unit,
            referenceLow: refLow, referenceHigh: refHigh,
            referenceText: refText,
            loinc: seed?.loinc, flag: flag,
            snippet: String(line.prefix(120))
        )
        return (cand, nextSegment)
    }

    private static func isValidUnitToken(_ tok: String) -> Bool {
        if tok.isEmpty || flagOnlyTokens.contains(tok) { return false }
        if singleCharUnits.contains(tok) { return true }
        if tok.hasPrefix("/") { return false }
        return unitTokenRegex.firstMatch(in: tok, range: tok.fullNSRange) != nil
            && letterOrPercentRegex.firstMatch(in: tok, range: tok.fullNSRange) != nil
    }

    private static func extractUnitAndFlag(from between: String, initialFlag: String?) -> (String?, String?) {
        let trimSet = CharacterSet(charactersIn: "()（）•·,，")
        let tokens = between.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: trimSet)
        }.filter { !$0.isEmpty }
        var unit: String?
        var flag = initialFlag
        for tok in tokens {
            if flagOnlyTokens.contains(tok) {
                if highFlags.contains(tok) { flag = flag ?? "↑" }
                else if lowFlags.contains(tok) { flag = flag ?? "↓" }
                continue
            }
            if unit == nil && isValidUnitToken(tok) {
                unit = tok
            }
        }
        return (unit, flag)
    }

    private static func parseRest(_ rest: String) -> (unit: String?, low: Double?, high: Double?, refText: String?, flag: String?, next: Substring) {
        var s = rest.trimmingCharacters(in: .whitespaces)
        var explicitFlag: String?
        if let first = s.first, first == "↑" || first == "↓" {
            explicitFlag = String(first)
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        let rm = refInRestRegex.firstMatch(in: s, range: s.fullNSRange)
        let om = oneSidedRefRegex.firstMatch(in: s, range: s.fullNSRange)

        if let rm, om == nil || rm.range.location <= om!.range.location, let rr = Range(rm.range, in: s) {
            let between = String(s[s.startIndex..<rr.lowerBound])
            let lowRaw = s.substring(nsRange: rm.range(at: 1)).replacingOccurrences(of: ",", with: ".")
            let highRaw = s.substring(nsRange: rm.range(at: 2)).replacingOccurrences(of: ",", with: ".")
            let (unit, flag) = extractUnitAndFlag(from: between, initialFlag: explicitFlag)
            return (unit, Double(lowRaw), Double(highRaw), "\(lowRaw)-\(highRaw)", flag, s[rr.upperBound...])
        }

        if let om, let or = Range(om.range, in: s) {
            let between = String(s[s.startIndex..<or.lowerBound])
            let op = s.substring(nsRange: om.range(at: 1))
            let boundRaw = s.substring(nsRange: om.range(at: 2)).replacingOccurrences(of: ",", with: ".")
            let bound = Double(boundRaw)
            let (unit, flag) = extractUnitAndFlag(from: between, initialFlag: explicitFlag)
            if ["<", "<=", "≤"].contains(op) {
                return (unit, nil, bound, "\(op)\(boundRaw)", flag, s[or.upperBound...])
            }
            return (unit, bound, nil, "\(op)\(boundRaw)", flag, s[or.upperBound...])
        }

        let head3 = s.split(whereSeparator: \.isWhitespace).prefix(3).joined(separator: " ")
        let (unit, flag) = extractUnitAndFlag(from: head3, initialFlag: explicitFlag)
        return (unit, nil, nil, nil, flag, "")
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
        let seed = Self.matchIndicatorSeed(code: nil, name: rawName)
        return ParsedCandidate(
            kind: .observation, provider: "swift_rules",
            name: seed?.canonical ?? rawName, rawName: rawName,
            valueNumeric: nil, valueText: valText, unit: nil,
            referenceLow: nil, referenceHigh: nil, referenceText: refText,
            loinc: seed?.loinc, flag: nil,
            snippet: line.substring(nsRange: m.range)
        )
    }

    private static func stripParensCode(_ name: String) -> (outer: String, code: String?) {
        guard let m = parensCodeRegex.firstMatch(in: name, range: name.fullNSRange),
              let r = Range(m.range, in: name) else {
            return (name.trimmingCharacters(in: .whitespaces), nil)
        }
        let code = name.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let outer = (String(name[..<r.lowerBound]) + String(name[r.upperBound...])).trimmingCharacters(in: .whitespaces)
        return (outer.isEmpty ? name.trimmingCharacters(in: .whitespaces) : outer, code)
    }

    static func matchIndicatorSeed(code: String?, name: String?, unit: String? = nil) -> IndicatorSeed? {
        func matches(for key: String) -> [IndicatorSeed] {
            let k = key.trimmingCharacters(in: .whitespaces).lowercased()
            guard !k.isEmpty else { return [] }
            return IndicatorCatalog.defaults.filter { seed in
                let names = ([seed.canonical] + seed.aliases).map { $0.lowercased() }
                return names.contains(k)
            }
        }
        func pick(_ hits: [IndicatorSeed]) -> IndicatorSeed? {
            guard !hits.isEmpty else { return nil }
            if hits.count == 1 { return hits[0] }
            if let unit, !unit.isEmpty {
                let uNorm = normalizeUnit(unit, name: "").lowercased()
                if let matched = hits.first(where: { seed in
                    seed.units.contains { $0.lowercased() == uNorm }
                }) {
                    return matched
                }
            }
            return hits[0]
        }

        var resolvedCode = code
        // 1. 优先用含中文的完整名/去括号名精确匹配(区分 PCT 血小板比积 vs 降钙素原、TG 甘油三酯 vs 甲状腺球蛋白)
        if let name {
            let (outer, parenCode) = stripParensCode(name)
            for cand in [name.trimmingCharacters(in: .whitespaces), outer] {
                if cand.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                   let picked = pick(matches(for: cand)) {
                    return picked
                }
            }
            if resolvedCode == nil || resolvedCode?.isEmpty == true {
                resolvedCode = parenCode
            }
        }

        // 2. 按英文缩写匹配(区分 RDW-CV/RDW-SD、EO%/EO#),多义缩写用单位消歧
        if let resolvedCode, let picked = pick(matches(for: resolvedCode)) {
            return picked
        }

        // 2.5 中文与英文缩写无空格连写拆分(如 肌酐Cr / 血红蛋白Hb / 白细胞WBC)
        if let name, name.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if let gm = gluedNameRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) {
                let prefix = trimmed.substring(nsRange: gm.range(at: 1))
                let suffix = trimmed.substring(nsRange: gm.range(at: 2))
                let suffixHits = matches(for: suffix)
                if let picked = pick(suffixHits) {
                    if suffixHits.count == 1 || unit == nil || picked.units.contains(where: { $0.lowercased() == normalizeUnit(unit ?? "", name: picked.canonical).lowercased() }) {
                        return picked
                    }
                }
                if let picked = pick(matches(for: prefix)) {
                    return picked
                }
            }
        }

        // 3. 兜底:完整名与分词匹配
        if let name {
            if let picked = pick(matches(for: name)) { return picked }
            let tokens = name
                .replacingOccurrences(of: "(", with: " ")
                .replacingOccurrences(of: ")", with: " ")
                .replacingOccurrences(of: "（", with: " ")
                .replacingOccurrences(of: "）", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            for tok in tokens {
                if let picked = pick(matches(for: tok)) { return picked }
            }
        }
        return nil
    }

    static func canonicalIndicator(for rawName: String) -> IndicatorSeed? {
        matchIndicatorSeed(code: nil, name: rawName)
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
        guard let r = Range(nsRange, in: self) else { return "" }
        return String(self[r])
    }
}

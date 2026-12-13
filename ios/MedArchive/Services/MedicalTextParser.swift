import Foundation

private struct SharedRulesPayload: Codable {
    struct DocTypeRule: Codable { let type: String; let pattern: String }
    struct UnitFix: Codable { let pattern: String; let replacement: String }
    struct ExpensePatterns: Codable {
        let total_primary: String?
        let total: String
        let self_pay: String
        let insurance: String
        let other_insurance: String?
        let account_pay: String?
        let cash_pay: String?
        let self_fee: String?
    }

    let doc_type_rules: [DocTypeRule]
    let header_short_rules: [DocTypeRule]?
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
            (rx(#"导引单|导诊单|申请单|预约单|预约通知|挂号单|报到单|指引单|候诊凭条|取号凭条|分诊单|入院通知单|住院通知单|检查通知单"#), .guidance),
            (rx(#"收费票据|电子票据|增值税[^\n]{0,8}发票|电子发票|发票|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|费用汇总清单|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据|诊间支付|自助缴费"#), .invoice),
            (rx(#"病理[^\n]{0,6}(?:报告|诊断|会诊)|细胞病理|液基细胞|TCT[^\n]{0,6}报告|免疫组化[^\n]{0,6}报告|冰冻[^\n]{0,6}病理报告|活检报告"#), .pathologyReport),
            (rx(#"检验[^\n]{0,8}报告|化验[^\n]{0,6}(?:单|报告)|检验单|检测报告单?|检查检验报告|血常规报告|尿常规报告|便常规报告|生化[^\n]{0,6}(?:检验|报告)|免疫[^\n]{0,6}检验|血液学检验|微生物检验|分子生物[^\n]{0,6}报告|核酸检测报告|血气分析报告|过敏原[^\n]{0,6}报告"#), .labReport),
            (rx(#"门诊病历|门诊记录|门[（(]?急[)）]?诊病历|门诊就诊记录|门诊诊疗记录|体检报告|健康体检报告|健康检查报告|入职体检报告|年度体检报告|体检总结报告"#), .outpatientRecord),
            (rx(#"急诊病历|急诊记录|急诊留观|门[（(]?急[)）]?诊抢救记录"#), .emergencyRecord),
            (rx(#"出院小结|出院记录|住院病历|入院记录|住院病案|病案首页|出院诊断证明|出院证明|诊断证明书?|疾病诊断证明|手术记录|麻醉记录|病程记录|24小时内入出院"#), .dischargeSummary),
            (rx(#"处方笺|处方单|门诊处方|急诊处方|儿科处方|中药处方|长期医嘱单|临时医嘱单|医嘱单|用药指导单|出院带药|用药清单|取药凭证|配药清单"#), .prescription),
            (rx(#"影像[^\n]{0,6}报告|CT[^\n]{0,6}报告|CT检查单|MR[^\n]{0,6}报告|MRI[^\n]{0,6}报告|磁共振[^\n]{0,6}报告|超声[^\n]{0,6}报告|彩超[^\n]{0,6}报告|B超[^\n]{0,6}报告|X线[^\n]{0,6}报告|DR[^\n]{0,6}报告|放射[^\n]{0,6}报告|数字化摄影[^\n]{0,4}报告|心电图[^\n]{0,6}报告|脑电图[^\n]{0,6}报告|肌电图[^\n]{0,6}报告|内镜[^\n]{0,6}(?:报告|诊断)|胃镜[^\n]{0,6}报告|肠镜[^\n]{0,6}报告|电子(?:胃|肠)镜[^\n]{0,4}(?:报告|诊断)|支气管镜[^\n]{0,6}报告|宫腔镜[^\n]{0,6}报告|喉镜[^\n]{0,6}报告|骨密度[^\n]{0,6}报告|肺功能[^\n]{0,6}报告"#), .imagingReport),
            (rx(#"医保结算单|异地就医结算|报销单|理赔单|理赔通知书|医保费用结算|门诊慢特病结算"#), .reimbursement),
        ]
    }()

    private static let headerShortRules: [(NSRegularExpression, DocumentKind)] = {
        if let rules = sharedRules?.header_short_rules {
            return rules.compactMap { item in
                guard let kind = DocumentKind(rawValue: item.type) else { return nil }
                return (rx(item.pattern), kind)
            }
        }
        return [
            (rx(#"导引|导诊|申请|预约|挂号|报到|候诊|取号|分诊"#), .guidance),
            (rx(#"(?:^|[\s医院大学中心市省县区])(?:病理|免疫组化|TCT)(?:$|[\s单报告检查])"#), .pathologyReport),
            (rx(#"(?:血常规|尿常规|便常规|生化全套|肝功能|肾功能|血脂四项|甲功五项|性激素六项|糖耐量|凝血四项|乙肝五项|肿瘤标志物)(?:$|[\s单报告检查])"#), .labReport),
            (rx(#"(?:^|[\s医院大学中心市省县区])(?:CT|MRI|MR|彩超|B超|超声|心电图|脑电图|胃镜|肠镜|X线|DR)(?:$|[\s单报告检查])|^(?:胸部|腹部|头颅|颈椎|腰椎|盆腔|甲状腺|乳腺|心脏|妇科|泌尿系)(?:CT|MR|MRI|彩超|B超|超声)(?:平扫|增强)?$"#), .imagingReport),
            (rx(#"(?:处方|医嘱|带药)(?:$|[\s单笺])"#), .prescription),
            (rx(#"出院|病案首页"#), .dischargeSummary),
            (rx(#"^急诊$"#), .emergencyRecord),
            (rx(#"^(?:门诊|体检|健康检查)$"#), .outpatientRecord),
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
        #"(?:初步诊断|临床诊断|出院诊断|主要诊断|门急诊诊断|超声提示|彩超提示|超声印象|影像印象|影像诊断|检查提示|检查结论|检查诊断|诊断意见|诊断结论|内镜诊断|镜下诊断|病理诊断|总检结论|体检结论|体检综述|主要阳性发现|阳性体征|异常结果汇总|印象|诊断)[:：]\s*([^\n]+)"#
    )
    private static let findingsStartRegex = rx(
        #"(?:检查所见|超声所见|影像所见|镜下所见|内镜所见|病理所见|大体所见|检查描述|超声描述|主诉|现病史)[:：]\s*([^\n]+)"#
    )
    private static let historyColumnRegex = rx(#"上次结果|历史结果|前次结果|上次值|既往结果|上次检测|对比结果"#)

    // 复杂指标名支持：C反应蛋白、γ-谷氨酰转肽酶、25-羟维生素D、总胆固醇(TC)、糖类抗原125/19-9、维生素B12、细胞角蛋白19片段；
    // 同时不吞掉紧贴在中文后的裸检测值(如 平均红细胞血红蛋白浓度295)
    private static let nameCore = #"(?:糖类抗原\d{2,3}(?:-\d)?|(?:25|β2|α|γ|C|D)[\-\p{Han}A-Za-z()（）]{1,18}|[\p{Han}αβγ](?:[\p{Han}A-Za-zαβγ/\-()（）]|\d{1,2}(?=[\p{Han}])|(?<=[A-Za-zβα\-])\d{1,2}){0,20})"#
    private static let labHeadRegex = rx(
        #"^(?:\d{1,3}\s+)?(?:([A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+\*?\s*("# + nameCore + #")|\*?\s*("# + nameCore + #"))(?:\s+([A-Za-z][A-Za-z0-9\-#%/()]{0,11}))?\s*[:：]?\s*((?:<=|>=|<|>|≤|≥))?\s*([-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])(.*)$"#
    )
    private static let enLabHeadRegex = rx(
        #"^(?:\d{1,3}\s+)?([A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+((?:<=|>=|<|>|≤|≥))?\s*([-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])(.*)$"#
    )
    private static let refInRestRegex = rx(#"([-+]?\d+(?:[.,]\d+)?\.?)\s*[\-~～—–]\s*([-+]?\d+(?:[.,]\d+)?)"#)
    private static let sciHyphenUnitRegex = rx(#"(10)[\-~～—](9|12)(?=\s*/\s*[Ll])"#, caseInsensitive: true)
    private static let sciGluedUnitRegex = rx(#"(?<![\d.])([x×*]?\s*10)(9|12)(?=\s*/\s*[Ll])"#, caseInsensitive: true)
    private static let sciSpacedUnitRegex = rx(#"([x×*]?\s*10)\s+(9|12)\s*(?=\s*/\s*[Ll])"#, caseInsensitive: true)
    private static let sciSlashSpaceRegex = rx(#"(10[\^°*]?(?:9|12))\s+/\s*([Ll])(?=\s|$|[\d.,\-~～—–])"#, caseInsensitive: true)
    private static let doubleHyphenRangeRegex = rx(#"(\d)\s*-\s*-(?=\s*\d)"#)
    private static let leadingPrevValueRegex = rx(#"^[-+]?\d+(?:[.,]\d+)?\s+(?=[A-Za-zμµ%(]|10[\^°*]?(?:9|12))"#)
    private static let leadingTailTokenRegex = rx(#"^\s*([^\s]+)(?:\s+|$)"#)
    private static let trailingNameFlagRegex = rx(#"\s+([HLhl↑↓])$"#)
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

    // 定性/文本检验结果(尿常规、乙肝五项、病原体、便常规等；第一分支排除把「检出/未检出/阴性」误当中文名，第三分支支持 HPV/HBsAg 等纯英文缩写)
    private static let qualLineRegex = rx(
        #"([A-Za-z][A-Za-z0-9\-]{1,10}\s+(?!(?:未检出|检出|阴性|阳性|弱阳性|可疑阳性|正常|异常|微量|少许)(?:\s|$|[（(]))[\p{Han}]{2,14}|[\p{Han}][\p{Han}A-Za-z0-9\-()（）]{1,16}(?:\s*[A-Za-z][A-Za-z0-9\-]{1,8})?|[A-Za-z][A-Za-z0-9\-]{1,15})\s*[:：]?\s+(阴性(?:\(\-\))?|阳性(?:\(\+\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\-]{1,4}|\(\-\)|\(\+\)|\+\-|[1-4]\+)(?=\s|$)(?:\s+(阴性(?:\(\-\))?|正常|未检出|\(-\)))?"#
    )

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
    private static let otherInsuranceRegex = rx(
        sharedRules?.expense_patterns.other_insurance
        ?? #"(?:其他支付|大病保险支付|大病统筹支付|大病保险|公务员医疗补助|公务员补助|医疗救助支付|医疗救助|补充医疗保险|退休互助|其他保险支付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let accountPayRegex = rx(
        sharedRules?.expense_patterns.account_pay
        ?? #"(?:个人账户支付|个人医保账户支付|医保个人账户支付|个账支付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let cashPayRegex = rx(
        sharedRules?.expense_patterns.cash_pay
        ?? #"(?:个人现金支付|本次现金支付|现金支付|现金自付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let selfFeeRegex = rx(
        sharedRules?.expense_patterns.self_fee
        ?? #"(?:个人自费|全自费|自费金额)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let selfZifuRegex = rx(
        #"(?:个人自付|自付一|自付二|分类自负|个人自理|自付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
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
    /// 体格检查/超声/内镜描述中的解剖与体征名词：词典未命中时不作为检验指标（避免「阴毛 正常」「精神状态 正常」混入指标曲线）
    private static let nonLabAnatomyNames: Set<String> = [
        "阴毛", "精神状态", "精神", "神志", "意识", "发育", "营养", "体位", "步态", "面容",
        "皮肤", "黏膜", "巩膜", "口唇", "咽部", "扁桃体", "淋巴结", "浅表淋巴结", "颈部", "颈静脉", "气管",
        "胸部", "胸廓", "肺部", "双肺", "肺", "呼吸音", "心界", "心率", "心律", "心音", "心脏", "心包",
        "腹部", "腹壁", "肝", "肝脏", "胆囊", "胆总管", "脾", "脾脏", "胰腺", "胰", "肾", "双肾", "左肾", "右肾",
        "输尿管", "膀胱", "子宫", "宫体", "宫颈", "内膜", "子宫内膜", "附件", "双侧附件", "卵巢", "左卵巢", "右卵巢",
        "前列腺", "睾丸", "附睾", "阴囊", "外阴", "阴道", "乳房", "双侧乳腺", "乳腺", "甲状腺", "甲状旁腺",
        "脊柱", "四肢", "关节", "肌力", "肌张力", "生理反射", "病理反射", "反射", "瞳孔", "眼球", "视力", "听力",
        "外耳道", "鼓膜", "鼻腔", "鼻窦", "口腔", "牙齿", "牙龈", "舌", "颈部血管", "血管杂音", "肠鸣音", "移动性浊音",
        "胃", "食管", "十二指肠", "结肠", "直肠", "阑尾", "头颅", "脑", "脑实质", "脑室", "中线结构", "骨", "骨质",
        "胸腔", "腹腔", "盆腔", "胸水", "腹水", "心电", "窦性心律"
    ]
    private static let drugBoxMarkerRegex = rx(#"国药准字|OTC|非处方药|处方药|【药品名称】|药品通用名称|【用法用量】|【规格】|【成份】|【适应症】|批准文号"#)
    private static let drugBoxSpecLabelRegex = rx(#"(?:【?规格】?|【?包装规格】?)[:：]?\s*([0-9.]+\s*(?:mg|g|μg|ug|ml|mL|IU|U|万单位|单位|%)(?:\s*[×x*\/]\s*[^\s，,；;]{1,14}){0,2})"#, caseInsensitive: true)
    private static let drugBoxNameLabelRegex = rx(#"(?:【?药品名称】?|【?通用名称】?|通用名|商品名)[:：]?\s*([^\n【】]{2,40}?)(?=\s*(?:【?(?:规格|包装规格|包装|成份|性状|适应症|用法用量|用法|用量|数量|生产企业|批准文号|国药准字)】?[:：]|$))"#)
    private static let guidanceTitleRegex = rx(#"导引单|导诊单|申请单|预约单|预约通知|挂号单|报到单|指引单|候诊凭条|取号凭条|分诊单|入院通知单|住院通知单|检查通知单"#)
    private static let headerMetadataLabelRegex = rx(
        #"姓名|性别|年龄|科室|病区|床号|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|患者编号|标本|样本|送检|申请单号|处方号|费别|电话|手机|身份证|条码|编号|流水号|申请医生|送检医生|审核|检验者|检查者|打印时间|打印日期|开票日期|就诊日期|检验日期|检查日期|报告日期|采样时间|接收时间|临床诊断|医嘱执行"#
    )
    private static let headerMetadataPrefixRegex = rx(
        #"^(?:姓名|患者|病人|性别|年龄|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|标本号|样本号|条码号|申请单号|申请医生|送检医生|处方号|费别|临床诊断|医嘱执行|打印时间|打印日期|开票日期|就诊日期|检验日期|检查日期|报告日期|采样时间|接收时间|预约时间|检查时间|检查地点|报到时间)\s*[:：]"#
    )
    private static let headerDocTypeFieldPrefixRegex = rx(#"^(?:单据类型|报告类型|文件类型)\s*[:：]"#)
    private static let headerTitleSuffixRegex = rx(
        #"(?:报告单|检验报告|检查报告|检测报告|收费票据|电子票据|医疗收据|处方笺|处方单|门诊病历|急诊病历|出院小结|出院记录|入院记录|病案首页|导引单|导诊单|申请单|预约单|预约通知单|通知单|发票|收费凭条|缴费凭条|诊断证明书?|体检报告|费用清单|结算单)$"#
    )
    private static let whitespaceRunRegex = rx(#"\s+"#)
    private static let titleOCRFixes: [(String, String)] = [
        ("捡验", "检验"), ("拣验", "检验"), ("捡查", "检查"), ("检査", "检查"),
        ("门珍", "门诊"), ("急珍", "急诊"), ("处万", "处方"), ("处力", "处方"),
        ("票椐", "票据"), ("报告単", "报告单"), ("诊斷", "诊断"), ("珍断", "诊断"),
        ("彩起", "彩超"), ("申請", "申请"), ("預約", "预约"), ("導引", "导引"),
        ("單", "单"), ("書", "书"), ("證", "证"), ("費", "费"), ("據", "据"),
        ("檢", "检"), ("醫", "医"), ("藥", "药"), ("結", "结"),
    ]

    private static let bodyPathologyStrongRegex = rx(#"病理号|病理诊断|免疫组化|送检组织|TCT\s*诊断|液基细胞"#)
    private static let bodyPathologyWeakRegex = rx(#"镜下所见|大体所见"#)
    private static let bodyDischargeBothRegex = rx(#"入院诊断"#)
    private static let bodyDischargeOutRegex = rx(#"出院诊断"#)
    private static let bodyDischargeAdviceRegex = rx(#"出院医嘱"#)
    private static let bodyDischargeCourseRegex = rx(#"入院情况|诊疗经过"#)
    private static let bodyOutpatientSummaryRegex = rx(#"总检结论|体检综述|科室小结"#)
    private static let bodyChiefComplaintRegex = rx(#"主诉\s*[:：]"#)
    private static let bodyPresentIllnessRegex = rx(#"现病史\s*[:：]"#)
    private static let bodyImagingStrongRegex = rx(#"超声所见|超声提示|彩超提示|超声诊断|影像所见|影像诊断|内镜所见|内镜诊断|镜下诊断|放射学表现|放射学诊断"#)
    private static let bodyImagingWeakRegex = rx(#"检查所见|检查提示|CDFI|TI-RADS|BI-RADS"#)
    private static let bodyInvoiceTokens = [
        "金额合计", "医保统筹", "个人自付", "个人现金", "票据代码", "票据号码",
        "校验码", "价税合计", "合计金额", "收款单位", "开票人",
    ]
    private static let bodyPrescriptionHintRegex = rx(#"(?<![A-Za-z])(?:Rp|Sig)\.?[:：]?|用法用量\s*[:：]|每日[一二三四1234]\d*次"#)
    private static let bodyLabHeaderRegex = rx(#"参考范围|参考区间|参考值"#)
    private static let nonLabVitalNames: Set<String> = [
        "收缩压", "舒张压", "血压", "身高", "体重", "腰围", "体质指数", "脉搏", "心率", "体温", "呼吸",
    ]

    private static let drugFeeRegex = rx(
        #"(?:药费金额|药费合计|药品金额|药品总额|药费)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"#
    )
    private static let drugLineRegex = rx(
        #"^(?:\d{1,2}\s*[\.、）\)](?!\d)\s*)?((?:\d+(?:\.\d+)?\s*%\s*)?[^\s:：\d][^\n:：]{1,38}?(?:缓释片|控释片|肠溶片|分散片|咀嚼片|含片|软胶囊|胶囊|颗粒|丸|口服液|注射液|注射用[^\s×*]{0,12}|粉针|片|散|膏|栓|针|喷雾|滴眼液|滴鼻液|洗剂|贴剂|混悬液|糖浆|溶液))(?:\s*([\d\.]+\s*(?:mg|g|μg|ug|ml|mL|IU|U|万单位|单位|%)(?:\s*[×x*\/]\s*[^\s×x*]{1,12}){0,2}))?(?:\s+(.*))?$"#,
        caseInsensitive: true
    )
    private static let usageLabelRegex = rx(#"^(?:【?用法用量】?|【?用法】?|【?用量】?|Sig\.?|S\.?|用法与用量)[:：]?\s*(.+)$"#, caseInsensitive: true)
    private static let eachDoseRegex = rx(#"每次\s*([^\s，,；;。]+)"#)
    private static let onceDoseRegex = rx(#"一次\s*([^\s，,；;。]+)"#)
    private static let sigLeadingDoseRegex = rx(
        #"^(?:Sig\.?|S\.?)?\s*(\d+(?:\.\d+)?\s*(?:mg|g|μg|ug|ml|mL|IU|U|万U|万单位|单位|片|粒|袋|包|支|丸|滴))(?=\s|$|[，,；;])"#,
        caseInsensitive: true
    )
    private static let packCountSuffixRegex = rx(#"(?:[×x*]\s*\d+\s*(?:盒|瓶|袋|支|板|包|罐|桶))+\s*$"#)
    private static let rxAbbrevRegex = rx(
        #"(?<![A-Za-z])(?:i\.?\s?v\.?\s?gtt|i\.?\s?v\.?\s?drip|i\.?\s?v\.?\s?g\.?d|p\.?\s?r\.?\s?n|s\.?\s?o\.?\s?s|q\.?\s?i\.?\s?d|b\.?\s?i\.?\s?d|t\.?\s?i\.?\s?d|q\.?\s?o\.?\s?d|q\.?\s?(?:4|6|8|12)h|q\.?\s?d|q\.?\s?n|q\.?\s?w|h\.?\s?s|a\.?\s?c|p\.?\s?c|p\.?\s?o|i\.?\s?m|i\.?\s?v|i\.?\s?h|i\.?\s?d|qd|bid|tid|qid|qod|qn|qw|prn|sos|hs|ac|pc|po|im|iv|ih|id|q(?:4|6|8|12)h)\b\.?"#,
        caseInsensitive: true
    )
    private static let rxInlineUsageHintRegex = rx(#"每次|每日|一天|一次|一日|口服|外用|皮下|静脉|肌注|肌肉注射|Sig\.?|(?<![A-Za-z])(?:q\.?d|b\.?i\.?d|t\.?i\.?d|p\.?o|i\.?m|i\.?v)\b"#, caseInsensitive: true)
    private static let durationRegex = rx(#"(?:共|连用|服用|疗程)\s*(\d+\s*(?:天|日|周|个月|月))"#)

    /// 永不匹配的兜底正则（`$` 后再要求行首 `^`），用于跨端正则语法差异时安全降级而非启动即崩
    private static let neverMatchRegex: NSRegularExpression = {
        (try? NSRegularExpression(pattern: #"$^"#)) ?? NSRegularExpression()
    }()

    private static func rx(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        if let compiled = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) {
            return compiled
        }
        assertionFailure("MedicalTextParser 正则无法编译: \(pattern)")
        return neverMatchRegex
    }

    private static func cleanYuan(_ raw: String) -> String {
        raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func decimalValue(_ raw: String?) -> Decimal? {
        guard let raw else { return nil }
        return Decimal(string: cleanYuan(raw))
    }

    private static func normalizeTitleOCR(_ text: String) -> String {
        var out = text
        for (from, to) in titleOCRFixes where out.contains(from) {
            out = out.replacingOccurrences(of: from, with: to)
        }
        return out
    }

    private static func compactHeader(_ line: String) -> String {
        whitespaceRunRegex.stringByReplacingMatches(
            in: line, options: [], range: line.fullNSRange, withTemplate: ""
        )
    }

    private static func isPatientMetadataLine(_ normalized: String, compact: String) -> Bool {
        if compact.count <= 32,
           headerTitleSuffixRegex.firstMatch(in: compact, range: compact.fullNSRange) != nil {
            return false
        }
        let labelCount = headerMetadataLabelRegex.matches(in: normalized, range: normalized.fullNSRange).count
        if labelCount >= 2 { return true }
        if headerMetadataPrefixRegex.firstMatch(in: normalized, range: normalized.fullNSRange) != nil {
            return true
        }
        if headerDocTypeFieldPrefixRegex.firstMatch(in: normalized, range: normalized.fullNSRange) != nil {
            return false
        }
        if normalized.contains(":") || normalized.contains("：") { return true }
        return false
    }

    /// 第一层(顶部非患者栏标题纠错与短标题) + 第二层(全文严格单据标题/药盒标记)。
    /// 只认印刷标题与药盒专有标识，不再把正文里顺带提到的「CT检查」「病理反射」「处方号」当成单据类型。
    private func detectDocType(in text: String) -> (DocumentKind, String)? {
        let nonEmpty = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var headerVariants: [String] = []
        var compactShortLines: [String] = []
        for raw in nonEmpty.prefix(8) {
            let norm = Self.normalizeTitleOCR(raw)
            let compact = Self.compactHeader(norm)
            if Self.isPatientMetadataLine(norm, compact: compact) { continue }
            headerVariants.append(norm)
            if !compact.isEmpty, compact.count <= 36, compact != norm {
                headerVariants.append(compact)
            }
            if !compact.isEmpty, compact.count <= 20 {
                compactShortLines.append(compact)
            }
        }
        let headerScope = headerVariants.joined(separator: "\n")
        if !headerScope.isEmpty {
            if let gm = Self.guidanceTitleRegex.firstMatch(in: headerScope, range: headerScope.fullNSRange) {
                return (.guidance, headerScope.substring(nsRange: gm.range))
            }
            for (regex, kind) in Self.docTypeRules {
                if let m = regex.firstMatch(in: headerScope, range: headerScope.fullNSRange) {
                    return (kind, headerScope.substring(nsRange: m.range))
                }
            }
            for compact in compactShortLines {
                for (regex, kind) in Self.headerShortRules {
                    if let m = regex.firstMatch(in: compact, range: compact.fullNSRange) {
                        return (kind, compact.substring(nsRange: m.range))
                    }
                }
            }
        }

        let normalizedFull = Self.normalizeTitleOCR(text)
        if let gm = Self.guidanceTitleRegex.firstMatch(in: normalizedFull, range: normalizedFull.fullNSRange) {
            return (.guidance, normalizedFull.substring(nsRange: gm.range))
        }
        for (regex, kind) in Self.docTypeRules {
            if let m = regex.firstMatch(in: normalizedFull, range: normalizedFull.fullNSRange) {
                return (kind, normalizedFull.substring(nsRange: m.range))
            }
        }
        if let dm = Self.drugBoxMarkerRegex.firstMatch(in: text, range: text.fullNSRange) {
            return (.prescription, text.substring(nsRange: dm.range))
        }
        return nil
    }

    /// 无印刷标题时的轻量预判，仅用于引导后续指标/费用/药品提取(如有「参考范围」表头按检验单提取无单位指标)。
    private func detectTextBodyHintKind(in text: String) -> DocumentKind? {
        let norm = Self.normalizeTitleOCR(text)
        if Self.bodyPathologyStrongRegex.firstMatch(in: norm, range: norm.fullNSRange) != nil {
            return .pathologyReport
        }
        let invoiceHits = Self.bodyInvoiceTokens.filter { norm.contains($0) }.count
        if invoiceHits >= 2 { return .invoice }
        if Self.bodyPrescriptionHintRegex.firstMatch(in: norm, range: norm.fullNSRange) != nil {
            return .prescription
        }
        if Self.bodyLabHeaderRegex.firstMatch(in: norm, range: norm.fullNSRange) != nil {
            return .labReport
        }
        return nil
    }

    /// 第三层：小程序截图/裁剪截图缺少标题时，按正文结构化字段与已提取指标/药品综合兜底分类。
    private func detectBodyFallbackDocType(
        in text: String, observationCount: Int, observationsWithRef: Int, medicationCount: Int
    ) -> (DocumentKind, String)? {
        let norm = Self.normalizeTitleOCR(text)
        let range = norm.fullNSRange
        func firstSnippet(_ regex: NSRegularExpression) -> String? {
            guard let m = regex.firstMatch(in: norm, range: range) else { return nil }
            return norm.substring(nsRange: m.range)
        }

        if let s = firstSnippet(Self.bodyPathologyStrongRegex) {
            return (.pathologyReport, s)
        }
        if Self.bodyPathologyWeakRegex.matches(in: norm, range: range).count >= 2,
           let s = firstSnippet(Self.bodyPathologyWeakRegex) {
            return (.pathologyReport, s)
        }

        let hasAdmitDx = Self.bodyDischargeBothRegex.firstMatch(in: norm, range: range) != nil
        let hasDischargeDx = Self.bodyDischargeOutRegex.firstMatch(in: norm, range: range) != nil
        if (hasAdmitDx && hasDischargeDx) || Self.bodyDischargeAdviceRegex.firstMatch(in: norm, range: range) != nil {
            let s = firstSnippet(Self.bodyDischargeAdviceRegex)
                ?? firstSnippet(Self.bodyDischargeOutRegex) ?? "出院记录"
            return (.dischargeSummary, s)
        }
        if hasAdmitDx, Self.bodyDischargeCourseRegex.firstMatch(in: norm, range: range) != nil {
            return (.dischargeSummary, "入院诊断")
        }

        if let s = firstSnippet(Self.bodyOutpatientSummaryRegex) {
            return (.outpatientRecord, s)
        }
        if let s = firstSnippet(Self.bodyChiefComplaintRegex),
           Self.bodyPresentIllnessRegex.firstMatch(in: norm, range: range) != nil {
            return (.outpatientRecord, s)
        }

        if let token = Self.bodyInvoiceTokens.first(where: { norm.contains($0) }),
           Self.bodyInvoiceTokens.filter({ norm.contains($0) }).count >= 2 {
            return (.invoice, token)
        }

        if let s = firstSnippet(Self.bodyImagingStrongRegex) {
            return (.imagingReport, s)
        }
        if Self.bodyImagingWeakRegex.firstMatch(in: norm, range: range) != nil,
           let s = firstSnippet(Self.bodyImagingWeakRegex) {
            return (.imagingReport, s)
        }

        if medicationCount >= 1, let s = firstSnippet(Self.bodyPrescriptionHintRegex) {
            return (.prescription, s)
        }

        if observationCount >= 1, let s = firstSnippet(Self.bodyLabHeaderRegex) {
            return (.labReport, s)
        }
        if observationsWithRef >= 2 || observationCount >= 3 {
            return (.labReport, "检验指标")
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

    /// 全国财政医疗票据两大平衡关系：
    /// 1) 金额合计 = 医保统筹基金支付 + 其他支付（大病/公务员补助/医疗救助） + 个人账户支付 + 个人现金支付
    /// 2) 个人承担（自付 + 自费） = 个人账户支付 + 个人现金支付
    /// 直接读到的单项保留原始字符串；多桶合并或缺项反推时用 Decimal 精确计算。
    private func extractExpense(in text: String, docKind: DocumentKind? = nil) -> ParsedCandidate? {
        let primaryPick = Self.pickBestAmount(Self.totalPrimaryRegex, in: text, preferLast: true)
            ?? Self.pickBestAmount(Self.totalRegex, in: text, preferLast: true)
        let drugPick = docKind == .prescription ? Self.pickBestAmount(Self.drugFeeRegex, in: text, preferLast: true) : nil
        let totalPick = primaryPick ?? drugPick

        let insPick = Self.pickBestAmount(Self.insuranceRegex, in: text, preferLast: true)
        let otherInsRaw = Self.pickBestAmount(Self.otherInsuranceRegex, in: text, preferLast: true)
        // 防止「大病保险支付/医疗救助」同时命中统筹与其他支付导致重复累加
        let otherInsPick = otherInsRaw.flatMap { cand -> (String, String)? in
            if let insPick, cand.1 == insPick.1 { return nil }
            return cand
        }
        let zifuPick = Self.pickBestAmount(Self.selfZifuRegex, in: text, preferLast: true)
        let feePick = Self.pickBestAmount(Self.selfFeeRegex, in: text, preferLast: true)
        let selfPick = Self.pickBestAmount(Self.selfPayRegex, in: text, preferLast: true)
        let accountPick = Self.pickBestAmount(Self.accountPayRegex, in: text, preferLast: true)
        let cashPick = Self.pickBestAmount(Self.cashPayRegex, in: text, preferLast: true)

        func dec(_ s: String?) -> Decimal? { Self.decimalValue(s) }
        func str(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).stringValue }

        var insStr: String? = insPick?.0
        if let base = dec(insPick?.0), let other = dec(otherInsPick?.0) {
            insStr = str(base + other)
        } else if insStr == nil {
            insStr = otherInsPick?.0
        }

        var selfStr: String?
        if let zifu = dec(zifuPick?.0), let fee = dec(feePick?.0) {
            selfStr = str(zifu + fee)
        } else if let selfPick {
            selfStr = selfPick.0
        } else if let acc = dec(accountPick?.0), let cash = dec(cashPick?.0) {
            selfStr = str(acc + cash)
        } else {
            selfStr = accountPick?.0 ?? cashPick?.0
        }

        var totalStr = totalPick?.0
        if totalStr == nil {
            if let ds = dec(selfStr), let di = dec(insStr) {
                totalStr = str(ds + di)
            } else if let ds = dec(selfStr), ds > 0 {
                totalStr = selfStr
            } else if let di = dec(insStr), di > 0 {
                totalStr = insStr
            } else {
                return nil
            }
        }
        if selfStr == nil, let t = dec(totalStr), let i = dec(insStr), t >= i {
            selfStr = str(t - i)
        }
        if insStr == nil, let t = dec(totalStr), let s = dec(selfStr), t > s {
            insStr = str(t - s)
        }

        let snippets = [
            totalPick?.1, insPick?.1, otherInsPick?.1,
            zifuPick?.1 ?? selfPick?.1, feePick?.1, accountPick?.1, cashPick?.1
        ].compactMap { $0 }
        return ParsedCandidate(
            kind: .expense, provider: "swift_rules",
            amountYuan: totalStr,
            selfPayYuan: selfStr,
            insurancePaidYuan: insStr,
            snippet: snippets.joined(separator: "; ")
        )
    }

    /// 将处方中常见带点号拉丁缩写（b.i.d. / p.o. / i.v.gtt. / q.n. / q.8h / p.r.n. 等）统一翻成中文频次与给药途径
    private static func normalizeRxFrequency(_ raw: String) -> String {
        let mapping: [String: String] = [
            "qd": "每日1次", "bid": "每日2次", "tid": "每日3次", "qid": "每日4次",
            "qn": "每晚1次", "qod": "隔日1次", "qw": "每周1次",
            "q4h": "每4小时1次", "q6h": "每6小时1次", "q8h": "每8小时1次", "q12h": "每12小时1次",
            "prn": "必要时", "sos": "必要时", "hs": "临睡前", "ac": "餐前", "pc": "餐后",
            "po": "口服", "im": "肌内注射", "iv": "静脉注射",
            "ivgtt": "静脉滴注", "ivdrip": "静脉滴注", "ivgd": "静脉滴注",
            "ih": "皮下注射", "id": "皮内注射",
        ]
        let ns = raw as NSString
        let matches = rxAbbrevRegex.matches(in: raw, range: raw.fullNSRange)
        var out = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            let token = ns.substring(with: m.range).lowercased()
                .replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: " ", with: "")
            if let zh = mapping[token] {
                if !out.isEmpty && !out.hasSuffix(" ") && !(out.last?.isWhitespace == true) { out += " " }
                out += zh
            } else {
                out += ns.substring(with: m.range)
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { out += ns.substring(from: cursor) }
        return out
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ，,；;。"))
    }
    private func extractMedications(in text: String, docKind: DocumentKind?) -> [ParsedCandidate] {
        let isDrugBox = Self.drugBoxMarkerRegex.firstMatch(in: text, range: text.fullNSRange) != nil
        let looksLikeRx = docKind == .prescription || isDrugBox
            || text.range(of: #"(?<![A-Za-z])(?:Rp\.?|Sig\.?)\b|用法用量|用法[:：]"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard looksLikeRx else { return [] }

        let skipWords = ["姓名", "性别", "年龄", "科室", "诊断", "日期", "门诊号", "住院号", "医师", "医生", "药师", "审核", "金额", "费用", "处方笺", "注意", "Rp", "rp"]
        let boxNoiseWords = ["国药准字", "批准文号", "生产企业", "生产地址", "产品批号", "生产日期", "有效期", "贮藏", "包装", "成份", "性状", "适应症", "禁忌", "不良反应", "注意事项", "药物相互作用", "药理毒理", "药代动力学", "执行标准", "说明书", "OTC", "注册商标"]
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [ParsedCandidate] = []
        var seen = Set<String>()

        for (idx, rawLine) in lines.enumerated() {
            var line = rawLine
            if let nm = Self.drugBoxNameLabelRegex.firstMatch(in: line, range: line.fullNSRange) {
                let extracted = line.substring(nsRange: nm.range(at: 1))
                if let specM = Self.drugBoxSpecLabelRegex.firstMatch(in: line, range: line.fullNSRange) {
                    let spec = line.substring(nsRange: specM.range(at: 1))
                    line = "\(extracted) \(spec)"
                } else {
                    line = extracted
                }
            }
            guard (4...160).contains(line.count),
                  !skipWords.contains(where: { line.contains($0) }),
                  !boxNoiseWords.contains(where: { line.hasPrefix($0) }) else { continue }
            guard let m = Self.drugLineRegex.firstMatch(in: line, range: line.fullNSRange) else { continue }
            var drugName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            drugName = drugName.replacingOccurrences(of: #"^[\[【(（][甲乙丙\d]+[\]】)）]\s*"#, with: "", options: .regularExpression)
            drugName = drugName.replacingOccurrences(of: #"^\d+(?:\.\d+)?\s*%\s*"#, with: "", options: .regularExpression)
            drugName = drugName.replacingOccurrences(of: #"^(?:【?药品名称】?|【?通用名称】?|通用名|商品名)[:：]?\s*"#, with: "", options: .regularExpression)
            drugName = drugName.replacingOccurrences(of: #"[®™©]"#, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " （(【[®™"))
            guard (2...36).contains(drugName.count),
                  !Self.noiseTokens.contains(where: { drugName.contains($0) }),
                  !boxNoiseWords.contains(where: { drugName.contains($0) }) else { continue }

            let rawSpec = m.range(at: 2).location != NSNotFound
                ? line.substring(nsRange: m.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            let spec = rawSpec.replacingOccurrences(of: Self.packCountSuffixRegex.pattern, with: "", options: .regularExpression)
            let inlineRest = m.range(at: 3).location != NSNotFound
                ? line.substring(nsRange: m.range(at: 3)).trimmingCharacters(in: .whitespaces) : ""

            var usageParts: [String] = []
            if Self.rxInlineUsageHintRegex.firstMatch(in: inlineRest, range: inlineRest.fullNSRange) != nil {
                usageParts.append(inlineRest)
            }
            if idx + 1 < lines.count {
                let lookAheadEnd = isDrugBox ? min(idx + 5, lines.count - 1) : min(idx + 2, lines.count - 1)
                for nextIdx in (idx + 1)...lookAheadEnd {
                    let next = lines[nextIdx]
                    if next.isEmpty { continue }
                    if let um = Self.usageLabelRegex.firstMatch(in: next, range: next.fullNSRange) {
                        var usageLine = next.substring(nsRange: um.range(at: 1))
                        if isDrugBox, nextIdx + 1 < lines.count, !usageLine.hasSuffix("。"), usageLine.count < 18 {
                            let cont = lines[nextIdx + 1]
                            if !cont.isEmpty, cont.range(of: #"^(?:口服|外用|成人|儿童|一次|一日|每日|每次|温开水)"#, options: .regularExpression) != nil {
                                usageLine += cont
                            }
                        }
                        usageParts.append(usageLine)
                        break
                    }
                    if next.range(of: #"^(?:每次|每日|一天|一次|一日|口服|外用)"#, options: .regularExpression) != nil {
                        usageParts.append(next)
                        break
                    }
                    // 药盒包装上【成份】【适应症】【规格】等栏目可能排在【用法用量】之前，跨栏继续找；普通处方仍只看紧邻行
                    if isDrugBox && (boxNoiseWords.contains(where: { next.hasPrefix($0) }) || next.hasPrefix("【")) {
                        continue
                    }
                    break
                }
            }

            let isNumbered = line.range(of: #"^\d{1,2}\s*[\.、）\)](?!\d)"#, options: .regularExpression) != nil
            // 药盒拍摄：有明确药品名+规格或国药准字标识即可建档，不强制要求处方编号
            guard !usageParts.isEmpty || isNumbered || (isDrugBox && !spec.isEmpty) else { continue }

            var usage = usageParts.joined(separator: " ")
                .replacingOccurrences(of: #"【|】"#, with: "", options: .regularExpression)
            var dosage = Self.eachDoseRegex.firstMatch(in: usage, range: usage.fullNSRange)
                .map { usage.substring(nsRange: $0.range(at: 1)) }
            if dosage == nil, let onceM = Self.onceDoseRegex.firstMatch(in: usage, range: usage.fullNSRange) {
                dosage = usage.substring(nsRange: onceM.range(at: 1))
            }
            if dosage == nil, let sigM = Self.sigLeadingDoseRegex.firstMatch(in: usage, range: usage.fullNSRange) {
                dosage = usage.substring(nsRange: sigM.range(at: 1)).replacingOccurrences(of: " ", with: "")
                if let r = Range(sigM.range, in: usage) { usage = String(usage[r.upperBound...]) }
            }
            if dosage == nil, !spec.isEmpty, !spec.contains("×"), !spec.contains("x"), !spec.contains("*"),
               (!usage.isEmpty || isDrugBox) {
                dosage = spec
            }
            var frequency = usage.replacingOccurrences(of: #"(?:每次|一次)\s*[^\s，,；;。]+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^\s*(?:Sig\.?|S\.?)[:：]?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: " ，,；;。"))
            if !frequency.isEmpty {
                frequency = Self.normalizeRxFrequency(frequency)
                for (cn, zh) in [("一日1次", "每日1次"), ("一日2次", "每日2次"), ("一日3次", "每日3次"), ("一日4次", "每日4次"), ("一天1次", "每日1次"), ("一天2次", "每日2次"), ("一天3次", "每日3次")] {
                    frequency = frequency.replacingOccurrences(of: cn, with: zh)
                }
                frequency = frequency.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            }
            let duration = Self.durationRegex.firstMatch(in: usage, range: usage.fullNSRange)
                .map { usage.substring(nsRange: $0.range(at: 1)) }

            let key = "\(drugName)|\(dosage ?? "")|\(frequency)"
            guard seen.insert(key).inserted else { continue }
            let snip = ([rawLine] + usageParts).joined(separator: " ")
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
        let effectiveDocKind = detected?.0 ?? detectTextBodyHintKind(in: trimmed)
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

        let hasHistoryCol = Self.historyColumnRegex.firstMatch(in: trimmed, range: trimmed.fullNSRange) != nil
        let rawLines = Self.mergeOrphanLabelLines(trimmed.components(separatedBy: .newlines))
        for line in rawLines {
            guard line.count >= 4, line.count <= 320 else { continue }

            var segment = Substring(line)
            while !segment.isEmpty {
                let current = String(segment).trimmingCharacters(in: .whitespaces)
                if current.isEmpty { break }
                guard let parsed = buildNumericObservation(from: current, docKind: effectiveDocKind, hasHistoryColumn: hasHistoryCol) else { break }
                let key = "num|\(parsed.candidate.name ?? "")|\(parsed.candidate.valueNumeric ?? -999999)|\(parsed.candidate.unit ?? "")"
                if seenLineKeys.insert(key).inserted {
                    out.append(parsed.candidate)
                } else if let existingIdx = out.firstIndex(where: {
                    $0.kind == .observation && $0.name == parsed.candidate.name
                        && $0.valueNumeric == parsed.candidate.valueNumeric && ($0.unit ?? "") == (parsed.candidate.unit ?? "")
                }) {
                    // 连续截图重叠区域重复识别到同一指标时，合并更完整的参考范围与异常标记，不重复添加
                    let existing = out[existingIdx]
                    let richer = (parsed.candidate.referenceLow != nil || parsed.candidate.referenceHigh != nil)
                        && existing.referenceLow == nil && existing.referenceHigh == nil
                    if richer { out[existingIdx] = parsed.candidate }
                }
                segment = parsed.nextSegment
            }
            for qm in Self.qualLineRegex.matches(in: line, range: line.fullNSRange) {
                guard let cand = buildQualitativeObservation(match: qm, in: line, docKind: effectiveDocKind) else { continue }
                let key = "qual|\(cand.name ?? "")|\(cand.valueText ?? "")"
                if seenLineKeys.insert(key).inserted {
                    out.append(cand)
                }
            }
        }

        if let expense = extractExpense(in: trimmed, docKind: effectiveDocKind) {
            out.append(expense)
        }

        out.append(contentsOf: extractMedications(in: trimmed, docKind: effectiveDocKind))

        var seenConds = Set<String>()
        for m in Self.diagnosisRegex.matches(in: trimmed, range: trimmed.fullNSRange) {
            let body = trimmed.substring(nsRange: m.range(at: 1))
            // 仅剥离行首或空白/分号后的列表序号（如「1. 高血压」），避免把「甲状腺结节1.2cm」误拆成两段
            var cleaned = body.replacingOccurrences(
                of: #"(?m)(?:^|(?<=[\s；;，,、]))\d+\s*[\.、](?!\d)"#,
                with: ";", options: .regularExpression
            )
            // OCR 吞掉序号点号的多项并列诊断（如「1体癣［钱癣］ 2花斑癣［花斑糠疹］」）：剥掉序号并分项，不影响「2型糖尿病」
            if !cleaned.contains(";") && !cleaned.contains("；"),
               cleaned.range(of: #"^\d+\s*\p{Han}"#, options: .regularExpression) != nil,
               cleaned.range(of: #"\s+\d+\s*\p{Han}"#, options: .regularExpression) != nil {
                cleaned = cleaned.replacingOccurrences(
                    of: #"(?:^|(?<=\s))\d+\s*(?=\p{Han})"#,
                    with: ";", options: .regularExpression
                )
            }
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

        if detected == nil {
            let nonVitalObs = out.filter {
                $0.kind == .observation && !Self.nonLabVitalNames.contains($0.name ?? "")
            }
            let obsWithRef = nonVitalObs.filter { $0.referenceLow != nil || $0.referenceHigh != nil }.count
            let medCount = out.filter { $0.kind == .medication }.count
            if let (kind, snippet) = detectBodyFallbackDocType(
                in: trimmed, observationCount: nonVitalObs.count, observationsWithRef: obsWithRef, medicationCount: medCount
            ) {
                out.insert(ParsedCandidate(
                    kind: .documentType, provider: "swift_rules_body", documentType: kind.rawValue,
                    snippet: snippet
                ), at: 0)
            }
        }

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

    private func buildNumericObservation(from line: String, docKind: DocumentKind?, hasHistoryColumn: Bool = false) -> (candidate: ParsedCandidate, nextSegment: Substring)? {
        var code = ""
        var cname = ""
        var ineq = ""
        var valStr = ""
        var rest = ""
        var preValueFlag: String?

        if let m = Self.labHeadRegex.firstMatch(in: line, range: line.fullNSRange) {
            let c1 = m.range(at: 1).location != NSNotFound ? line.substring(nsRange: m.range(at: 1)) : ""
            let c2 = m.range(at: 4).location != NSNotFound ? line.substring(nsRange: m.range(at: 4)) : ""
            let n1 = m.range(at: 2).location != NSNotFound ? line.substring(nsRange: m.range(at: 2)) : ""
            let n2 = m.range(at: 3).location != NSNotFound ? line.substring(nsRange: m.range(at: 3)) : ""
            cname = (!n1.isEmpty ? n1 : (!n2.isEmpty ? n2 : (!c1.isEmpty ? c1 : c2))).trimmingCharacters(in: .whitespaces)
            // 独立报警列写在数值前（如 WBC 白细胞数目 L 10.4 10^9/L）：识别为异常标记而非英文代号
            if Self.flagOnlyTokens.contains(c2) {
                if Self.highFlags.contains(c2) { preValueFlag = "↑" }
                else if Self.lowFlags.contains(c2) { preValueFlag = "↓" }
            } else {
                code = !c1.isEmpty ? c1 : c2
            }
            if let fm = Self.trailingNameFlagRegex.firstMatch(in: cname, range: cname.fullNSRange) {
                let f = cname.substring(nsRange: fm.range(at: 1))
                if Self.highFlags.contains(f) { preValueFlag = preValueFlag ?? "↑" }
                else if Self.lowFlags.contains(f) { preValueFlag = preValueFlag ?? "↓" }
                cname = cname.replacingOccurrences(of: Self.trailingNameFlagRegex.pattern, with: "", options: .regularExpression)
            }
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

        let (unitRaw, refLow, refHigh, refText, explicitFlag, nextSegment) = Self.parseRest(
            rest, hasHistoryColumn: hasHistoryColumn, initialFlag: preValueFlag
        )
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
        // 处方/票据上的「体重 15kg」多为儿科给药参考或包装重量，不作为体检体征入库
        if ["身高", "体重", "腰围"].contains(canonicalName),
           docKind == .prescription || docKind == .invoice || docKind == .guidance {
            return nil
        }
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

    /// 独立后置单位白名单校验：指标英文缩写（PCT/RBC/WBC 等）或全大写仪器参数代号（DIFF 等）绝不能被当成单位吞掉
    private static func isTrailingUnitCandidate(_ tok: String) -> Bool {
        guard isValidUnitToken(tok) else { return false }
        if matchIndicatorSeed(code: tok, name: nil) != nil { return false }
        let letters = tok.filter(\.isLetter)
        if letters.count >= 3 && letters == tok && tok == tok.uppercased() { return false }
        return true
    }

    /// 提取紧跟在参考区间右侧的单位或异常标记（兼容「350 320--360 g/L」「4.0-10.0 ↑」版式），并返回消费后的剩余文本
    private static func consumeTrailingUnitAndFlag(
        from next: Substring, unit: String?, flag: String?
    ) -> (String?, String?, Substring) {
        var u = unit
        var f = flag
        var remaining = next
        for _ in 0..<2 {
            let tailStr = String(remaining)
            guard let tm = leadingTailTokenRegex.firstMatch(in: tailStr, range: tailStr.fullNSRange),
                  let r = Range(tm.range, in: remaining) else { break }
            let tok = tailStr.substring(nsRange: tm.range(at: 1))
            if flagOnlyTokens.contains(tok) {
                if f == nil {
                    if highFlags.contains(tok) { f = "↑" }
                    else if lowFlags.contains(tok) { f = "↓" }
                }
                remaining = remaining[r.upperBound...]
            } else if u == nil && isTrailingUnitCandidate(tok) {
                u = tok
                remaining = remaining[r.upperBound...]
            } else {
                break
            }
        }
        return (u, f, remaining)
    }

    private static func parseRest(
        _ rest: String, hasHistoryColumn: Bool = false, initialFlag: String? = nil
    ) -> (unit: String?, low: Double?, high: Double?, refText: String?, flag: String?, next: Substring) {
        var s = rest.trimmingCharacters(in: .whitespaces)
        var explicitFlag: String? = initialFlag
        if let first = s.first, first == "↑" || first == "↓" {
            explicitFlag = String(first)
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        // 科学计数单位与参考区间规范化：
        // 1) 10-9/L / 109/L / 10 9 /L / x109/L 等 OCR 变体统一还原为 10^9/L / 10^12/L，避免误拆成参考范围
        // 2) 双横线参考区间（如 3.5--9.5）规范为 3.5– 9.5
        let mutable = NSMutableString(string: s)
        sciSpacedUnitRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "$1^$2")
        sciHyphenUnitRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "$1^$2")
        sciGluedUnitRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "$1^$2")
        sciSlashSpaceRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "$1/$2")
        doubleHyphenRangeRegex.replaceMatches(in: mutable, range: NSRange(location: 0, length: mutable.length), withTemplate: "$1– ")
        s = mutable as String

        // 体检机构「本次结果 + 上次结果」历史对比列：跳过紧邻单位前的上次旧值，防止旧值被误当参考范围
        if hasHistoryColumn, let pm = leadingPrevValueRegex.firstMatch(in: s, range: s.fullNSRange),
           let pr = Range(pm.range, in: s) {
            s = String(s[pr.upperBound...])
        }

        let rm = refInRestRegex.firstMatch(in: s, range: s.fullNSRange)
        let om = oneSidedRefRegex.firstMatch(in: s, range: s.fullNSRange)

        if let rm, om == nil || rm.range.location <= om!.range.location, let rr = Range(rm.range, in: s) {
            let between = String(s[s.startIndex..<rr.lowerBound])
            let lowRaw = s.substring(nsRange: rm.range(at: 1)).replacingOccurrences(of: ",", with: ".")
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let highRaw = s.substring(nsRange: rm.range(at: 2)).replacingOccurrences(of: ",", with: ".")
            let (unit, flag) = extractUnitAndFlag(from: between, initialFlag: explicitFlag)
            let (finalUnit, finalFlag, next) = consumeTrailingUnitAndFlag(from: s[rr.upperBound...], unit: unit, flag: flag)
            var lo = Double(lowRaw), hi = Double(highRaw)
            if let l = lo, let h = hi, l > h {
                // 化验单下限前的 ↑/↓ 箭头常被 OCR 误识为前导数字 1（如 120.0~40.0 实为 ↑20.0~40.0、14.09~5.74 实为 ↑4.09~5.74）
                if lowRaw.hasPrefix("1"), lowRaw.count > 1,
                   let stripped = Double(String(lowRaw.dropFirst())), stripped > 0, stripped < h {
                    lo = stripped
                } else {
                    swap(&lo, &hi)
                }
            }
            return (finalUnit, lo, hi, "\(lowRaw)-\(highRaw)", finalFlag, next)
        }

        if let om, let or = Range(om.range, in: s) {
            let between = String(s[s.startIndex..<or.lowerBound])
            let op = s.substring(nsRange: om.range(at: 1))
            let boundRaw = s.substring(nsRange: om.range(at: 2)).replacingOccurrences(of: ",", with: ".")
            let bound = Double(boundRaw)
            let (unit, flag) = extractUnitAndFlag(from: between, initialFlag: explicitFlag)
            let (finalUnit, finalFlag, next) = consumeTrailingUnitAndFlag(from: s[or.upperBound...], unit: unit, flag: flag)
            if ["<", "<=", "≤"].contains(op) {
                return (finalUnit, nil, bound, "\(op)\(boundRaw)", finalFlag, next)
            }
            return (finalUnit, bound, nil, "\(op)\(boundRaw)", finalFlag, next)
        }

        let head3 = s.split(whereSeparator: \.isWhitespace).prefix(3).joined(separator: " ")
        let (unit, flag) = extractUnitAndFlag(from: head3, initialFlag: explicitFlag)
        return (unit, nil, nil, nil, flag, "")
    }

    /// 提取影像/超声/内镜/病理报告中的客观描述段（检查所见/超声所见/镜下所见等）或病历主诉，用于归档时自动填充就诊摘要
    static func extractReportSummary(from text: String) -> String? {
        let stopPrefixes = ["超声提示", "彩超提示", "超声印象", "影像印象", "影像诊断", "检查提示", "检查结论", "检查诊断",
                            "诊断意见", "诊断结论", "诊断", "内镜诊断", "镜下诊断", "病理诊断", "总检结论", "体检结论",
                            "健康建议", "医学建议", "建议", "医师", "医生", "报告医师", "审核", "报告日期", "检查日期", "打印"]
        let lines = text.components(separatedBy: .newlines)
        for (idx, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let m = findingsStartRegex.firstMatch(in: line, range: line.fullNSRange) else { continue }
            let header = String(line[line.startIndex..<line.index(line.startIndex, offsetBy: min(4, line.count))])
            var parts = [line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)]
            for nextIdx in (idx + 1)..<min(idx + 4, lines.count) {
                let next = lines[nextIdx].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || stopPrefixes.contains(where: { next.hasPrefix($0) }) { break }
                if parts.joined().count >= 200 { break }
                parts.append(next)
            }
            let body = parts.joined(separator: " ")
            guard body.count >= 6 else { continue }
            let label = String(header.prefix(4)).trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
            return "\(label)：\(String(body.prefix(220)))"
        }
        return nil
    }

    private func buildQualitativeObservation(match m: NSTextCheckingResult, in line: String, docKind: DocumentKind?) -> ParsedCandidate? {
        let rawName = line.substring(nsRange: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let lowerName = rawName.lowercased()
        if Self.vitalNames.contains(lowerName) || Self.noiseTokens.contains(where: { rawName.contains($0) }) {
            return nil
        }
        let valText = line.substring(nsRange: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
        let refText = m.range(at: 3).location != NSNotFound
            ? line.substring(nsRange: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            : nil
        let hasHan = rawName.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let seed = Self.matchIndicatorSeed(code: hasHan ? nil : rawName, name: rawName)
        if seed == nil {
            if Self.nonLabAnatomyNames.contains(rawName) { return nil }
            // 非检验单（超声/病历/导引单等）中词典外的「XX 正常 / XX 异常」多为体格检查或影像描述，不作为检验指标；
            // 但「支原体 阴性」「真菌 未检出」等明确检验定性词仍保留
            if (valText == "正常" || valText == "异常"), docKind != .labReport { return nil }
        }
        // 纯英文缩写（如 HPV 检出、HPV-16 阳性、HBsAg 阴性）：须命中指标词典或常见病原体/筛查缩写且结果为明确中文定性词，防止误抓英文普通单词
        if !hasHan && seed == nil {
            let upper = rawName.uppercased()
            let pathogenPrefixes = ["HPV", "HIV", "HBV", "HCV", "TPPA", "TRUST", "RPR", "TP", "TCT", "HSV", "EBV", "CMV", "MP", "CP", "NG", "UU", "MH", "TB", "T-SPOT", "COVID", "SARS"]
            let chineseQualValues: Set<String> = ["阴性", "阴性(-)", "阳性", "阳性(+)", "弱阳性", "可疑阳性", "未检出", "检出"]
            let matchesPathogen = pathogenPrefixes.contains { prefix in
                if upper == prefix || upper.hasPrefix(prefix + "-") || upper.hasPrefix(prefix + "_") { return true }
                return upper.hasPrefix(prefix) && !upper.dropFirst(prefix.count).isEmpty && upper.dropFirst(prefix.count).allSatisfy(\.isNumber)
            }
            guard chineseQualValues.contains(valText), matchesPathogen else { return nil }
        }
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

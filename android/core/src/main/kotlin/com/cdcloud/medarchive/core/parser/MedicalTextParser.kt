package com.cdcloud.medarchive.core.parser

import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.model.IndicatorSeed
import com.cdcloud.medarchive.core.model.ParsedCandidate
import java.math.BigDecimal
import java.time.LocalDate

/**
 * 与 iOS MedicalTextParser / 桌面端 rules.py 对齐的中文医疗单据解析器（v0.2.60 口径）。
 * 规则与指标词典直接读取共享的 shared/rules.json 与 shared/indicators.json，并通过 shared/parser_cases.json 跨端契约校验。
 */
class MedicalTextParser {

    companion object {
        private val rules get() = SharedResources.rules

        private fun rx(pattern: String, ignoreCase: Boolean = false): Regex =
            if (ignoreCase) Regex(pattern, RegexOption.IGNORE_CASE) else Regex(pattern)

        private val docTypeRules: List<Pair<Regex, DocumentKind>> by lazy {
            rules.docTypeRules.mapNotNull { item ->
                DocumentKind.fromRaw(item.type)?.let { rx(item.pattern) to it }
            }
        }
        private val headerShortRules: List<Pair<Regex, DocumentKind>> by lazy {
            rules.headerShortRules.mapNotNull { item ->
                DocumentKind.fromRaw(item.type)?.let { rx(item.pattern) to it }
            }
        }
        private val unitFixRules: List<Pair<Regex, String>> by lazy {
            rules.ocrUnitFixes.map { rx(it.pattern, ignoreCase = true) to it.replacement }
        }

        private const val HAN = "\\p{IsHan}"
        private const val DATE_CORE = "(20\\d{2})\\s*[年\\-/\\.]\\s*(\\d{1,2})\\s*[月\\-/\\.]\\s*(\\d{1,2})\\s*日?"
        private const val COMPACT_DATE_CORE = "(20\\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\\d|3[01])(?!\\d)"

        private val dateRegex = rx(DATE_CORE)
        private val labeledDateRegex = rx(
            "(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|开票日期|收费日期|结算日期|缴费日期|出院日期|入院日期|检查日期|体检日期|开具日期|处方日期|挂号日期|报告时间|标本接收时间|接收时间|(?<![出生])日期)[:：]?\\s*(?:$DATE_CORE|$COMPACT_DATE_CORE)"
        )
        private val printDateRegex = rx("(?:打印日期|打印时间)[:：]?\\s*(?:$DATE_CORE|$COMPACT_DATE_CORE)")
        private val birthDateRegex = rx("(?:出生日期|出生年月|生日)[:：]?\\s*(?:$DATE_CORE|$COMPACT_DATE_CORE)")

        private val hospitalRegex = rx(
            "[$HAN" + "A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][" + HAN + "A-Za-z0-9]{1,8}[)）])?"
        )
        private val diagnosisRegex = rx(
            "(?:初步诊断|临床诊断|出院诊断|主要诊断|门急诊诊断|超声提示|彩超提示|超声印象|影像印象|影像诊断|检查提示|检查结论|检查诊断|诊断意见|诊断结论|内镜诊断|镜下诊断|病理诊断|总检结论|体检结论|体检综述|主要阳性发现|阳性体征|异常结果汇总|印象|诊断)[:：]\\s*([^\\n]+)"
        )
        private val findingsStartRegex = rx(
            "(?:检查所见|超声所见|影像所见|镜下所见|内镜所见|病理所见|大体所见|检查描述|超声描述|主诉|现病史)[:：]\\s*([^\\n]+)"
        )
        private val historyColumnRegex = rx("上次结果|历史结果|前次结果|上次值|既往结果|上次检测|对比结果")

        private val nameCore =
            "(?:糖类抗原\\d{2,3}(?:-\\d)?|(?:25|β2|α|γ|C|D)[\\-$HAN" + "A-Za-z()（）]{1,18}|[" + HAN + "αβγ](?:[" + HAN + "A-Za-zαβγ/\\-()（）]|\\d{1,2}(?=[" + HAN + "])|(?<=[A-Za-zβα\\-])\\d{1,2}){0,20})"
        private val labHeadRegex = rx(
            "^(?:\\d{1,3}\\s+)?(?:([A-Za-zαβγ][A-Za-z0-9\\-#%/()]{0,13})\\s+\\*?\\s*(" + nameCore + ")|\\*?\\s*(" + nameCore + "))(?:\\s+([A-Za-z][A-Za-z0-9\\-#%/()]{0,11}))?\\s*[:：]?\\s*((?:<=|>=|<|>|≤|≥))?\\s*([-+]?\\d+(?:[.,]\\d+)?)(?![\\-~～—\\d.,])(.*)$"
        )
        private val enLabHeadRegex = rx(
            "^(?:\\d{1,3}\\s+)?([A-Za-zαβγ][A-Za-z0-9\\-#%/()]{0,13})\\s+((?:<=|>=|<|>|≤|≥))?\\s*([-+]?\\d+(?:[.,]\\d+)?)(?![\\-~～—\\d.,])(.*)$"
        )
        private val refInRestRegex = rx("([-+]?\\d+(?:[.,]\\d+)?\\.?)\\s*[\\-~～—–]\\s*([-+]?\\d+(?:[.,]\\d+)?)")
        private val sciHyphenUnitRegex = rx("(10)[\\-~～—](9|12)(?=\\s*/\\s*[Ll])", ignoreCase = true)
        private val sciGluedUnitRegex = rx("(?<![\\d.])([x×*]?\\s*10)(9|12)(?=\\s*/\\s*[Ll])", ignoreCase = true)
        private val sciSpacedUnitRegex = rx("([x×*]?\\s*10)\\s+(9|12)\\s*(?=\\s*/\\s*[Ll])", ignoreCase = true)
        private val sciSlashSpaceRegex = rx("(10[\\^°*]?(?:9|12))\\s+/\\s*([Ll])(?=\\s|$|[\\d.,\\-~～—–])", ignoreCase = true)
        private val doubleHyphenRangeRegex = rx("(\\d)\\s*-\\s*-(?=\\s*\\d)")
        private val leadingPrevValueRegex = rx("^[-+]?\\d+(?:[.,]\\d+)?\\s+(?=[A-Za-zμµ%(]|10[\\^°*]?(?:9|12))")
        private val leadingTailTokenRegex = rx("^\\s*([^\\s]+)(?:\\s+|$)")
        private val trailingNameFlagRegex = rx("\\s+([HLhl↑↓])$")
        private val oneSidedRefRegex = rx("(<=|>=|<|>|≤|≥)\\s*([-+]?\\d+(?:[.,]\\d+)?)")
        private val unitTokenRegex = rx("^[a-zA-Zμµ/%.\\^°*×²⁹0-9\\]\\[“\"()]+$")
        private val letterOrPercentRegex = rx("[a-zA-Zμµ%]")
        private val parensCodeRegex = rx("[（(]\\s*([A-Za-z][A-Za-z0-9\\-#%/]{0,11})\\s*[)）]")
        private val gluedNameRegex = rx("^([" + HAN + "αβγ][" + HAN + "αβγ/\\-]{0,15})([A-Za-z][A-Za-z0-9#%\\-]{0,7})$")

        private val flagOnlyTokens = setOf("↑", "↓", "↑↑", "↓↓", "+", "-", "*", "H", "L", "h", "l", "1", "I", "|", "!", "高", "低", "偏高", "偏低")
        private val highFlags = setOf("↑", "↑↑", "H", "h", "+", "高", "偏高")
        private val lowFlags = setOf("↓", "↓↓", "L", "l", "-", "低", "偏低")
        private val singleCharUnits = setOf("s", "%")

        private val bpRegex = rx("(?:血压|BP)\\s*[:：]?\\s*(\\d{2,3})\\s*/\\s*(\\d{2,3})\\s*(?:mmHg)?", ignoreCase = true)
        private val qualLineRegex = rx(
            "([A-Za-z][A-Za-z0-9\\-]{1,10}\\s+(?!(?:未检出|检出|阴性|阳性|弱阳性|可疑阳性|正常|异常|微量|少许)(?:\\s|$|[（(]))[" + HAN + "]{2,14}|[" + HAN + "][" + HAN + "A-Za-z0-9\\-()（）]{1,16}(?:\\s*[A-Za-z][A-Za-z0-9\\-]{1,8})?|[A-Za-z][A-Za-z0-9\\-]{1,15})\\s*[:：]?\\s+(阴性(?:\\(\\-\\))?|阳性(?:\\(\\+\\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\\-]{1,4}|\\(\\-\\)|\\(\\+\\)|\\+\\-|[1-4]\\+)(?=\\s|$)(?:\\s+(阴性(?:\\(\\-\\))?|正常|未检出|\\(-\\)))?"
        )
        private val gluedQualLineRegex = rx(
            "(?:^|[\\s，,、;；:：])([" + HAN + "]{2,10})(阴性|阳性|弱阳性|可疑阳性|未检出|检出)$"
        )

        private val totalPrimaryRegex by lazy { rx(rules.expensePatterns.totalPrimary ?: rules.expensePatterns.total) }
        private val totalRegex by lazy { rx(rules.expensePatterns.total) }
        private val selfPayRegex by lazy { rx(rules.expensePatterns.selfPay) }
        private val insuranceRegex by lazy { rx(rules.expensePatterns.insurance) }
        private val otherInsuranceRegex by lazy { rules.expensePatterns.otherInsurance?.let { rx(it) } }
        private val accountPayRegex by lazy { rules.expensePatterns.accountPay?.let { rx(it) } }
        private val cashPayRegex by lazy { rules.expensePatterns.cashPay?.let { rx(it) } }
        private val selfFeeRegex by lazy { rules.expensePatterns.selfFee?.let { rx(it) } }
        private val selfZifuRegex = rx("(?:个人自付|自付一|自付二|分类自负|个人自理|自付)[:：]?\\s*[¥￥]?\\s*((?:\\d{1,3}(?:,\\d{3})+|\\d+)(?:\\.\\d{1,2})?)\\s*元?")
        private val drugFeeRegex = rx("(?:药费金额|药费合计|药品金额|药品总额|药费)[:：]?\\s*[¥￥]?\\s*((?:\\d{1,3}(?:,\\d{3})+|\\d+)(?:\\.\\d{1,2})?)\\s*元?")

        private val noiseTokens: List<String> get() = rules.noiseLabTokens
        private val vitalNames: Set<String> get() = rules.vitalNames.map { it.lowercase() }.toSet()
        private val drugSuffixes: List<String> get() = rules.drugFormSuffixes

        private val nonLabAnatomyNames = setOf(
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
        )
        private val nonLabVitalNames = setOf("收缩压", "舒张压", "血压", "身高", "体重", "腰围", "体质指数", "脉搏", "心率", "体温", "呼吸")

        private val drugBoxMarkerRegex = rx("国药准字|OTC|非处方药|处方药|【药品名称】|药品通用名称|【用法用量】|【规格】|【成份】|【适应症】|批准文号")
        private val drugBoxSpecLabelRegex = rx("(?:【?规格】?|【?包装规格】?)[:：]?\\s*([0-9.]+\\s*(?:mg|g|μg|ug|ml|mL|IU|U|万单位|单位|%)(?:\\s*[×x*/]\\s*[^\\s，,；;]{1,14}){0,2})", ignoreCase = true)
        private val drugBoxNameLabelRegex = rx("(?:【?药品名称】?|【?通用名称】?|通用名|商品名)[:：]?\\s*([^\\n【】]{2,40}?)(?=\\s*(?:【?(?:规格|包装规格|包装|成份|性状|适应症|用法用量|用法|用量|数量|生产企业|批准文号|国药准字)】?[:：]|$))")
        private val guidanceTitleRegex = rx("导引单|导诊单|申请单|预约单|预约通知|挂号单|报到单|指引单|候诊凭条|取号凭条|分诊单|入院通知单|住院通知单|检查通知单")
        private val headerMetadataLabelRegex = rx("姓名|性别|年龄|科室|病区|床号|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|患者编号|标本|样本|送检|申请单号|处方号|费别|电话|手机|身份证|条码|编号|流水号|申请医生|送检医生|审核|检验者|检查者|打印时间|打印日期|开票日期|就诊日期|检验日期|检查日期|报告日期|采样时间|接收时间|临床诊断|医嘱执行")
        private val headerMetadataPrefixRegex = rx("^(?:姓名|患者|病人|性别|年龄|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|标本号|样本号|条码号|申请单号|申请医生|送检医生|处方号|费别|临床诊断|医嘱执行|打印时间|打印日期|开票日期|就诊日期|检验日期|检查日期|报告日期|采样时间|接收时间|预约时间|检查时间|检查地点|报到时间)\\s*[:：]")
        private val headerDocTypeFieldPrefixRegex = rx("^(?:单据类型|报告类型|文件类型)\\s*[:：]")
        private val headerTitleSuffixRegex = rx("(?:报告单|检验报告|检查报告|检测报告|收费票据|电子票据|医疗收据|处方笺|处方单|门诊病历|急诊病历|出院小结|出院记录|入院记录|病案首页|导引单|导诊单|申请单|预约单|预约通知单|通知单|发票|收费凭条|缴费凭条|诊断证明书?|体检报告|费用清单|结算单)$")
        private val whitespaceRunRegex = rx("\\s+")
        private val titleOCRFixes = listOf(
            "捡验" to "检验", "拣验" to "检验", "捡查" to "检查", "检査" to "检查",
            "门珍" to "门诊", "急珍" to "急诊", "处万" to "处方", "处力" to "处方",
            "票椐" to "票据", "报告単" to "报告单", "诊斷" to "诊断", "珍断" to "诊断",
            "彩起" to "彩超", "申請" to "申请", "預約" to "预约", "導引" to "导引",
            "單" to "单", "書" to "书", "證" to "证", "費" to "费", "據" to "据",
            "檢" to "检", "醫" to "医", "藥" to "药", "結" to "结"
        )

        private val bodyPathologyStrongRegex = rx("病理号|病理诊断|免疫组化|送检组织|TCT\\s*诊断|液基细胞")
        private val bodyPathologyWeakRegex = rx("镜下所见|大体所见")
        private val bodyDischargeBothRegex = rx("入院诊断")
        private val bodyDischargeOutRegex = rx("出院诊断")
        private val bodyDischargeAdviceRegex = rx("出院医嘱")
        private val bodyDischargeCourseRegex = rx("入院情况|诊疗经过")
        private val bodyOutpatientSummaryRegex = rx("总检结论|体检综述|科室小结")
        private val bodyChiefComplaintRegex = rx("主诉\\s*[:：]")
        private val bodyPresentIllnessRegex = rx("现病史\\s*[:：]")
        private val bodyImagingStrongRegex = rx("超声所见|超声提示|彩超提示|超声诊断|影像所见|影像诊断|内镜所见|内镜诊断|镜下诊断|放射学表现|放射学诊断")
        private val bodyImagingWeakRegex = rx("检查所见|检查提示|CDFI|TI-RADS|BI-RADS")
        private val bodyInvoiceTokens = listOf("金额合计", "医保统筹", "个人自付", "个人现金", "票据代码", "票据号码", "校验码", "价税合计", "合计金额", "收款单位", "开票人")
        private val bodyPrescriptionHintRegex = rx("(?m)^\\s*(?:Rp|Sig)\\.?\\s*[:：]|^\\s*用法用量\\s*[:：]")
        private val bodyReimbursementHintRegex = rx("异地就医|医保[^\\n]{0,4}结算|门诊慢特病|报销")
        private val bodyLabHeaderRegex = rx("参考范围|参考区间|参考值")

        private val drugLineRegex = rx(
            "^(?:\\d{1,2}\\s*[\\.、）\\)](?!\\d)\\s*)?((?:\\d+(?:\\.\\d+)?\\s*%\\s*)?[^\\s:：\\d][^\\n:：]{1,38}?(?:缓释片|控释片|肠溶片|分散片|咀嚼片|含片|软胶囊|胶囊|颗粒|丸|口服液|注射液|注射用[^\\s×*]{0,12}|粉针|片|散|膏|栓|针|喷雾|滴眼液|滴鼻液|洗剂|贴剂|混悬液|糖浆|溶液))(?:\\s*([\\d.]+\\s*(?:mg|g|μg|ug|ml|mL|IU|U|万单位|单位|%)(?:\\s*[×x*/]\\s*[^\\s×x*]{1,12}){0,2}))?(?:\\s+(.*))?$",
            ignoreCase = true
        )
        private val usageLabelRegex = rx("^(?:【?用法用量】?|【?用法】?|【?用量】?|Sig\\.?|S\\.?|用法与用量)[:：]?\\s*(.+)$", ignoreCase = true)
        private val eachDoseRegex = rx("每次\\s*([^\\s，,；;。]+)")
        private val onceDoseRegex = rx("一次\\s*([^\\s，,；;。]+)")
        private val sigLeadingDoseRegex = rx("^(?:Sig\\.?|S\\.?)?\\s*(\\d+(?:\\.\\d+)?\\s*(?:mg|g|μg|ug|ml|mL|IU|U|万U|万单位|单位|片|粒|袋|包|支|丸|滴))(?=\\s|$|[，,；;])", ignoreCase = true)
        private val packCountSuffixRegex = rx("(?:[×x*]\\s*\\d+\\s*(?:盒|瓶|袋|支|板|包|罐|桶))+\\s*$")
        private val rxAbbrevRegex = rx(
            "(?<![A-Za-z])(?:i\\.?\\s?v\\.?\\s?gtt|i\\.?\\s?v\\.?\\s?drip|i\\.?\\s?v\\.?\\s?g\\.?d|p\\.?\\s?r\\.?\\s?n|s\\.?\\s?o\\.?\\s?s|q\\.?\\s?i\\.?\\s?d|b\\.?\\s?i\\.?\\s?d|t\\.?\\s?i\\.?\\s?d|q\\.?\\s?o\\.?\\s?d|q\\.?\\s?(?:4|6|8|12)h|q\\.?\\s?d|q\\.?\\s?n|q\\.?\\s?w|h\\.?\\s?s|a\\.?\\s?c|p\\.?\\s?c|p\\.?\\s?o|i\\.?\\s?m|i\\.?\\s?v|i\\.?\\s?h|i\\.?\\s?d|qd|bid|tid|qid|qod|qn|qw|prn|sos|hs|ac|pc|po|im|iv|ih|id|q(?:4|6|8|12)h)\\b\\.?",
            ignoreCase = true
        )
        private val rxInlineUsageHintRegex = rx("每次|每日|一天|一次|一日|口服|外用|皮下|静脉|肌注|肌肉注射|Sig\\.?|(?<![A-Za-z])(?:q\\.?d|b\\.?i\\.?d|t\\.?i\\.?d|p\\.?o|i\\.?m|i\\.?v)\\b", ignoreCase = true)
        private val rxTriggerRegex = rx("(?<![A-Za-z])(?:Rp\\.?|Sig\\.?)\\b|用法用量|用法[:：]", ignoreCase = true)
        private val durationRegex = rx("(?:共|连用|服用|疗程)\\s*(\\d+\\s*(?:天|日|周|个月|月))")
        private val orphanValueLineRegex = rx("^([-+]?\\d+(?:[.,]\\d+)?)\\s*(?:([a-zA-Zμµ%/][a-zA-Zμµ/%.\\^°*×²⁹0-9\\]\\[“\"()]*)|[<>≤≥])")

        private fun normalizeTitleOCR(text: String): String {
            var out = text
            for ((from, to) in titleOCRFixes) if (out.contains(from)) out = out.replace(from, to)
            return out
        }

        private fun isPatientMetadataLine(normalized: String, compact: String): Boolean {
            if (compact.length <= 32 && headerTitleSuffixRegex.containsMatchIn(compact)) return false
            if (headerMetadataLabelRegex.findAll(normalized).count() >= 2) return true
            if (headerMetadataPrefixRegex.containsMatchIn(normalized)) return true
            if (headerDocTypeFieldPrefixRegex.containsMatchIn(normalized)) return false
            return normalized.contains(":") || normalized.contains("：")
        }

        private fun cleanYuan(raw: String): String = raw.replace(",", "").trim()
        private fun decimalValue(raw: String?): BigDecimal? = raw?.let { cleanYuan(it).toBigDecimalOrNull() }

        private fun stripParensCode(name: String): Pair<String, String?> {
            val m = parensCodeRegex.find(name) ?: return name.trim() to null
            val code = m.groupValues[1].trim()
            val outer = (name.removeRange(m.range)).trim()
            return (if (outer.isEmpty()) name.trim() else outer) to code
        }

        fun matchIndicatorSeed(code: String?, name: String?, unit: String? = null): IndicatorSeed? {
            fun matches(key: String): List<IndicatorSeed> = SharedResources.lookupIndicators(key)
            fun pick(hits: List<IndicatorSeed>): IndicatorSeed? {
                if (hits.isEmpty()) return null
                if (hits.size == 1) return hits[0]
                if (!unit.isNullOrEmpty()) {
                    val uNorm = normalizeUnit(unit, "").lowercase()
                    hits.firstOrNull { s -> s.units.any { it.lowercase() == uNorm } }?.let { return it }
                }
                return hits[0]
            }

            var resolvedCode = code
            if (name != null) {
                val (outer, parenCode) = stripParensCode(name)
                for (cand in listOf(name.trim(), outer)) {
                    if (cand.any { it.code in 0x4E00..0x9FFF }) {
                        pick(matches(cand))?.let { return it }
                    }
                }
                if (resolvedCode.isNullOrEmpty()) resolvedCode = parenCode
            }
            if (!resolvedCode.isNullOrEmpty()) {
                pick(matches(resolvedCode))?.let { return it }
            }
            if (name != null && name.any { it.code in 0x4E00..0x9FFF }) {
                val gm = gluedNameRegex.find(name.trim())
                if (gm != null) {
                    val prefix = gm.groupValues[1]
                    val suffix = gm.groupValues[2]
                    val suffixHits = matches(suffix)
                    val pickedSuffix = pick(suffixHits)
                    if (pickedSuffix != null && (suffixHits.size == 1 || unit == null || pickedSuffix.units.any {
                            it.lowercase() == normalizeUnit(unit, pickedSuffix.canonical).lowercase()
                        })) {
                        return pickedSuffix
                    }
                    pick(matches(prefix))?.let { return it }
                }
            }
            if (name != null) {
                pick(matches(name))?.let { return it }
                val tokens = name.replace("(", " ").replace(")", " ").replace("（", " ").replace("）", " ")
                    .split(Regex("\\s+")).filter { it.isNotEmpty() }
                for (tok in tokens) pick(matches(tok))?.let { return it }
            }
            return null
        }

        fun normalizeUnit(raw: String, name: String): String {
            val u = raw.trim()
            for ((regex, replacement) in unitFixRules) {
                if (regex.containsMatchIn(u)) return replacement
            }
            if (name.contains("红细胞") && !name.contains("白细胞") && u.lowercase() in listOf("le", "1e")) {
                return "10^12/L"
            }
            return u
        }

        fun mergeOrphanLabelLines(rawLines: List<String>): List<String> {
            val out = ArrayList<String>()
            var i = 0
            while (i < rawLines.size) {
                val current = rawLines[i].trim()
                if (current.length in 2..26 && !current.any { it.isDigit() } &&
                    !current.endsWith(":") && !current.endsWith("：") &&
                    noiseTokens.none { current.contains(it) } && i + 1 < rawLines.size
                ) {
                    val seed = matchIndicatorSeed(null, current)
                    if (seed != null) {
                        val next = rawLines[i + 1].trim()
                        val m = orphanValueLineRegex.find(next)
                        if (m != null) {
                            val unitToken = if (m.groups[2] != null) m.groupValues[2] else ""
                            val normalized = if (unitToken.isEmpty()) "" else normalizeUnit(unitToken, seed.canonical)
                            val units = seed.units.map { it.lowercase() }
                            if (unitToken.isEmpty() || units.isEmpty() || units.contains(normalized.lowercase())) {
                                out.add("$current $next")
                                i += 2
                                continue
                            }
                        }
                    }
                }
                out.add(current)
                i += 1
            }
            return out
        }

        private fun isValidUnitToken(tok: String): Boolean {
            if (tok.isEmpty() || tok in flagOnlyTokens) return false
            if (tok in singleCharUnits) return true
            if (tok.startsWith("/")) return false
            return unitTokenRegex.containsMatchIn(tok) && letterOrPercentRegex.containsMatchIn(tok)
        }

        private fun extractUnitAndFlag(between: String, initialFlag: String?): Pair<String?, String?> {
            val trimChars = "()（）•·,，".toCharArray()
            val tokens = between.split(Regex("\\s+")).map { it.trim(*trimChars) }.filter { it.isNotEmpty() }
            var unit: String? = null
            var flag = initialFlag
            for (tok in tokens) {
                if (tok in flagOnlyTokens) {
                    if (flag == null) {
                        if (tok in highFlags) flag = "↑" else if (tok in lowFlags) flag = "↓"
                    }
                    continue
                }
                if (unit == null && isValidUnitToken(tok)) unit = tok
            }
            return unit to flag
        }

        private fun isTrailingUnitCandidate(tok: String): Boolean {
            if (!isValidUnitToken(tok)) return false
            if (matchIndicatorSeed(tok, null) != null) return false
            val letters = tok.filter { it.isLetter() }
            if (letters.length >= 3 && letters == tok && tok == tok.uppercase()) return false
            return true
        }

        private data class RestParse(
            val unit: String?, val low: Double?, val high: Double?,
            val refText: String?, val flag: String?, val next: String
        )

        private fun consumeTrailingUnitAndFlag(next: String, unit: String?, flag: String?): Triple<String?, String?, String> {
            var u = unit
            var f = flag
            var remaining = next
            repeat(2) {
                val tm = leadingTailTokenRegex.find(remaining) ?: return@repeat
                val tok = tm.groupValues[1]
                if (tok in flagOnlyTokens) {
                    if (f == null) {
                        if (tok in highFlags) f = "↑" else if (tok in lowFlags) f = "↓"
                    }
                    remaining = remaining.substring(tm.range.last + 1)
                } else if (u == null && isTrailingUnitCandidate(tok)) {
                    u = tok
                    remaining = remaining.substring(tm.range.last + 1)
                } else {
                    return Triple(u, f, remaining)
                }
            }
            return Triple(u, f, remaining)
        }

        private fun parseRest(rest: String, hasHistoryColumn: Boolean, initialFlag: String?): RestParse {
            var s = rest.trim()
            var explicitFlag = initialFlag
            if (s.startsWith("↑") || s.startsWith("↓")) {
                explicitFlag = s.take(1)
                s = s.drop(1).trim()
            }
            s = sciSpacedUnitRegex.replace(s, "$1^$2")
            s = sciHyphenUnitRegex.replace(s, "$1^$2")
            s = sciGluedUnitRegex.replace(s, "$1^$2")
            s = sciSlashSpaceRegex.replace(s, "$1/$2")
            s = doubleHyphenRangeRegex.replace(s, "$1– ")

            if (hasHistoryColumn) {
                leadingPrevValueRegex.find(s)?.let { pm -> s = s.substring(pm.range.last + 1) }
            }

            val rm = refInRestRegex.find(s)
            val om = oneSidedRefRegex.find(s)
            if (rm != null && (om == null || rm.range.first <= om.range.first)) {
                val between = s.substring(0, rm.range.first)
                val lowRaw = rm.groupValues[1].replace(",", ".").trim('.')
                val highRaw = rm.groupValues[2].replace(",", ".")
                val (unit, flag) = extractUnitAndFlag(between, explicitFlag)
                val (finalUnit, finalFlag, next) = consumeTrailingUnitAndFlag(s.substring(rm.range.last + 1), unit, flag)
                var lo = lowRaw.toDoubleOrNull()
                var hi = highRaw.toDoubleOrNull()
                if (lo != null && hi != null && lo > hi) {
                    val stripped = if (lowRaw.startsWith("1") && lowRaw.length > 1) lowRaw.drop(1).toDoubleOrNull() else null
                    if (stripped != null && stripped > 0 && stripped < hi) {
                        lo = stripped
                    } else {
                        val tmp = lo; lo = hi; hi = tmp
                    }
                }
                return RestParse(finalUnit, lo, hi, "$lowRaw-$highRaw", finalFlag, next)
            }
            if (om != null) {
                val between = s.substring(0, om.range.first)
                val op = om.groupValues[1]
                val boundRaw = om.groupValues[2].replace(",", ".")
                val bound = boundRaw.toDoubleOrNull()
                val (unit, flag) = extractUnitAndFlag(between, explicitFlag)
                val (finalUnit, finalFlag, next) = consumeTrailingUnitAndFlag(s.substring(om.range.last + 1), unit, flag)
                return if (op in listOf("<", "<=", "≤")) {
                    RestParse(finalUnit, null, bound, "$op$boundRaw", finalFlag, next)
                } else {
                    RestParse(finalUnit, bound, null, "$op$boundRaw", finalFlag, next)
                }
            }
            val head3 = s.split(Regex("\\s+")).take(3).joinToString(" ")
            val (unit, flag) = extractUnitAndFlag(head3, explicitFlag)
            return RestParse(unit, null, null, null, flag, "")
        }
    }

    private fun detectDocType(text: String): Pair<Pair<DocumentKind, String>?, String?> {
        val nonEmpty = text.split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        val compactShortLines = ArrayList<String>()
        for (raw in nonEmpty.take(8)) {
            val norm = normalizeTitleOCR(raw)
            val compact = whitespaceRunRegex.replace(norm, "")
            if (isPatientMetadataLine(norm, compact)) continue
            val candidates = if (compact.isNotEmpty() && compact.length <= 36 && compact != norm) listOf(norm, compact) else listOf(norm)
            for (line in candidates) {
                guidanceTitleRegex.find(line)?.let { return (DocumentKind.GUIDANCE to it.value) to null }
                for ((regex, kind) in docTypeRules) {
                    regex.find(line)?.let { return (kind to it.value) to null }
                }
            }
            if (compact.isNotEmpty() && compact.length <= 24) compactShortLines.add(compact)
        }
        for (compact in compactShortLines) {
            for ((regex, kind) in headerShortRules) {
                regex.find(compact)?.let { return (kind to it.value) to null }
            }
        }
        val normalizedFull = normalizeTitleOCR(text)
        guidanceTitleRegex.find(normalizedFull)?.let { return (DocumentKind.GUIDANCE to it.value) to normalizedFull }
        for ((regex, kind) in docTypeRules) {
            regex.find(normalizedFull)?.let { return (kind to it.value) to normalizedFull }
        }
        drugBoxMarkerRegex.find(text)?.let { return (DocumentKind.PRESCRIPTION to it.value) to normalizedFull }
        return null to normalizedFull
    }

    private fun detectBodyFallbackDocType(norm: String, observationCount: Int, observationsWithRef: Int): Pair<DocumentKind, String>? {
        fun firstSnippet(regex: Regex): String? = regex.find(norm)?.value

        firstSnippet(bodyPathologyStrongRegex)?.let { return DocumentKind.PATHOLOGY_REPORT to it }
        if (bodyPathologyWeakRegex.findAll(norm).count() >= 2) {
            firstSnippet(bodyPathologyWeakRegex)?.let { return DocumentKind.PATHOLOGY_REPORT to it }
        }
        val hasAdmitDx = bodyDischargeBothRegex.containsMatchIn(norm)
        val hasDischargeDx = bodyDischargeOutRegex.containsMatchIn(norm)
        if ((hasAdmitDx && hasDischargeDx) || bodyDischargeAdviceRegex.containsMatchIn(norm)) {
            val s = firstSnippet(bodyDischargeAdviceRegex) ?: firstSnippet(bodyDischargeOutRegex) ?: "出院记录"
            return DocumentKind.DISCHARGE_SUMMARY to s
        }
        if (hasAdmitDx && bodyDischargeCourseRegex.containsMatchIn(norm)) {
            return DocumentKind.DISCHARGE_SUMMARY to "入院诊断"
        }
        firstSnippet(bodyOutpatientSummaryRegex)?.let { return DocumentKind.OUTPATIENT_RECORD to it }
        firstSnippet(bodyChiefComplaintRegex)?.let { s ->
            if (bodyPresentIllnessRegex.containsMatchIn(norm)) return DocumentKind.OUTPATIENT_RECORD to s
        }
        val invoiceHits = bodyInvoiceTokens.filter { norm.contains(it) }
        if (invoiceHits.size >= 2) {
            firstSnippet(bodyReimbursementHintRegex)?.let { return DocumentKind.REIMBURSEMENT to it }
            return DocumentKind.INVOICE to invoiceHits.first()
        }
        firstSnippet(bodyImagingStrongRegex)?.let { return DocumentKind.IMAGING_REPORT to it }
        firstSnippet(bodyImagingWeakRegex)?.let { return DocumentKind.IMAGING_REPORT to it }
        firstSnippet(bodyPrescriptionHintRegex)?.let { return DocumentKind.PRESCRIPTION to it }
        if (observationCount >= 1) {
            firstSnippet(bodyLabHeaderRegex)?.let { return DocumentKind.LAB_REPORT to it }
        }
        if (observationsWithRef >= 2 || observationCount >= 3) return DocumentKind.LAB_REPORT to "检验指标"
        return null
    }

    private fun buildISODate(m: MatchResult): String? {
        val nums = (1 until m.groupValues.size).mapNotNull { m.groups[it]?.value?.toIntOrNull() }
        if (nums.size < 3) return null
        val (y, mo, d) = Triple(nums[0], nums[1], nums[2])
        if (y !in 2000..2099 || mo !in 1..12 || d !in 1..31) return null
        return try {
            val dt = LocalDate.of(y, mo, d)
            "%04d-%02d-%02d".format(dt.year, dt.monthValue, dt.dayOfMonth)
        } catch (_: Exception) { null }
    }

    private fun extractDocDate(text: String): Pair<String, String>? {
        for (m in labeledDateRegex.findAll(text)) buildISODate(m)?.let { return it to m.value }
        for (m in printDateRegex.findAll(text)) buildISODate(m)?.let { return it to m.value }
        val birthRanges = birthDateRegex.findAll(text).map { it.range }.toList()
        for (m in dateRegex.findAll(text)) {
            if (birthRanges.any { br -> m.range.first >= br.first && m.range.last <= br.last }) continue
            buildISODate(m)?.let { return it to m.value }
        }
        return null
    }

    private fun pickBestAmount(regex: Regex?, text: String, preferLast: Boolean): Pair<String, String>? {
        if (regex == null) return null
        val matches = regex.findAll(text).toList()
        if (matches.isEmpty()) return null
        val nonZero = matches.filter { m -> (decimalValue(m.groupValues[1]) ?: BigDecimal.ZERO) > BigDecimal.ZERO }
        val pool = if (nonZero.isEmpty()) matches else nonZero
        val chosen = if (preferLast) pool.last() else pool.first()
        return cleanYuan(chosen.groupValues[1]) to chosen.value
    }

    private fun extractExpense(text: String, docKind: DocumentKind?): ParsedCandidate? {
        val primaryPick = pickBestAmount(totalPrimaryRegex, text, true) ?: pickBestAmount(totalRegex, text, true)
        val drugPick = if (docKind == DocumentKind.PRESCRIPTION) pickBestAmount(drugFeeRegex, text, true) else null
        val totalPick = primaryPick ?: drugPick
        val insPick = pickBestAmount(insuranceRegex, text, true)
        val otherInsRaw = pickBestAmount(otherInsuranceRegex, text, true)
        val otherInsPick = otherInsRaw?.takeIf { cand -> insPick == null || cand.second != insPick.second }
        val zifuPick = pickBestAmount(selfZifuRegex, text, true)
        val feePick = pickBestAmount(selfFeeRegex, text, true)
        val selfPick = pickBestAmount(selfPayRegex, text, true)
        val accountPick = pickBestAmount(accountPayRegex, text, true)
        val cashPick = pickBestAmount(cashPayRegex, text, true)

        fun dec(s: String?): BigDecimal? = decimalValue(s)
        fun str(d: BigDecimal): String = d.stripTrailingZeros().toPlainString()

        var insStr: String? = insPick?.first
        val baseIns = dec(insPick?.first)
        val otherIns = dec(otherInsPick?.first)
        if (baseIns != null && otherIns != null) {
            insStr = str(baseIns + otherIns)
        } else if (insStr == null) {
            insStr = otherInsPick?.first
        }

        var selfStr: String? = null
        val zifu = dec(zifuPick?.first)
        val fee = dec(feePick?.first)
        val acc = dec(accountPick?.first)
        val cash = dec(cashPick?.first)
        if (zifu != null && fee != null) {
            selfStr = str(zifu + fee)
        } else if (selfPick != null) {
            selfStr = selfPick.first
        } else if (acc != null && cash != null) {
            selfStr = str(acc + cash)
        } else {
            selfStr = accountPick?.first ?: cashPick?.first
        }

        var totalStr = totalPick?.first
        if (totalStr == null) {
            val ds = dec(selfStr)
            val di = dec(insStr)
            totalStr = when {
                ds != null && di != null -> str(ds + di)
                ds != null && ds > BigDecimal.ZERO -> selfStr
                di != null && di > BigDecimal.ZERO -> insStr
                else -> return null
            }
        }
        val tDec = dec(totalStr)
        val iDec = dec(insStr)
        if (selfStr == null && tDec != null && iDec != null && tDec >= iDec) selfStr = str(tDec - iDec)
        val sDec = dec(selfStr)
        if (insStr == null && tDec != null && sDec != null && tDec > sDec) insStr = str(tDec - sDec)

        val snippets = listOfNotNull(
            totalPick?.second, insPick?.second, otherInsPick?.second,
            zifuPick?.second ?: selfPick?.second, feePick?.second, accountPick?.second, cashPick?.second
        )
        return ParsedCandidate(
            kind = CandidateKind.EXPENSE, provider = "swift_rules",
            amountYuan = totalStr, selfPayYuan = selfStr, insurancePaidYuan = insStr,
            snippet = snippets.joinToString("; ")
        )
    }

    private fun normalizeRxFrequency(raw: String): String {
        val mapping = mapOf(
            "qd" to "每日1次", "bid" to "每日2次", "tid" to "每日3次", "qid" to "每日4次",
            "qn" to "每晚1次", "qod" to "隔日1次", "qw" to "每周1次",
            "q4h" to "每4小时1次", "q6h" to "每6小时1次", "q8h" to "每8小时1次", "q12h" to "每12小时1次",
            "prn" to "必要时", "sos" to "必要时", "hs" to "临睡前", "ac" to "餐前", "pc" to "餐后",
            "po" to "口服", "im" to "肌内注射", "iv" to "静脉注射",
            "ivgtt" to "静脉滴注", "ivdrip" to "静脉滴注", "ivgd" to "静脉滴注",
            "ih" to "皮下注射", "id" to "皮内注射"
        )
        val sb = StringBuilder()
        var cursor = 0
        for (m in rxAbbrevRegex.findAll(raw)) {
            if (m.range.first > cursor) sb.append(raw.substring(cursor, m.range.first))
            val token = m.value.lowercase().replace(".", "").replace(" ", "")
            val zh = mapping[token]
            if (zh != null) {
                if (sb.isNotEmpty() && !sb.endsWith(" ") && !sb.last().isWhitespace()) sb.append(" ")
                sb.append(zh)
            } else {
                sb.append(m.value)
            }
            cursor = m.range.last + 1
        }
        if (cursor < raw.length) sb.append(raw.substring(cursor))
        return sb.toString().replace(Regex("\\s{2,}"), " ").trim(' ', '，', ',', '；', ';', '。')
    }

    private fun extractMedications(text: String, docKind: DocumentKind?): List<ParsedCandidate> {
        val isDrugBox = drugBoxMarkerRegex.containsMatchIn(text)
        val looksLikeRx = docKind == DocumentKind.PRESCRIPTION || isDrugBox || rxTriggerRegex.containsMatchIn(text)
        if (!looksLikeRx) return emptyList()

        val skipWords = listOf("姓名", "性别", "年龄", "科室", "诊断", "日期", "门诊号", "住院号", "医师", "医生", "药师", "审核", "金额", "费用", "处方笺", "注意", "Rp", "rp")
        val boxNoiseWords = listOf("国药准字", "批准文号", "生产企业", "生产地址", "产品批号", "生产日期", "有效期", "贮藏", "包装", "成份", "性状", "适应症", "禁忌", "不良反应", "注意事项", "药物相互作用", "药理毒理", "药代动力学", "执行标准", "说明书", "OTC", "注册商标")
        val lines = text.split('\n').map { it.trim() }
        val out = ArrayList<ParsedCandidate>()
        val seen = HashSet<String>()

        for (idx in lines.indices) {
            val rawLine = lines[idx]
            var line = rawLine
            drugBoxNameLabelRegex.find(line)?.let { nm ->
                val extracted = nm.groupValues[1]
                val specM = drugBoxSpecLabelRegex.find(line)
                line = if (specM != null) "$extracted ${specM.groupValues[1]}" else extracted
            }
            if (line.length !in 4..160 || skipWords.any { line.contains(it) } || boxNoiseWords.any { line.startsWith(it) }) continue
            val m = drugLineRegex.find(line) ?: continue
            var drugName = m.groupValues[1].trim()
                .replace(Regex("^[\\[【(（][甲乙丙\\d]+[\\]】)）]\\s*"), "")
                .replace(Regex("^\\d+(?:\\.\\d+)?\\s*%\\s*"), "")
                .replace(Regex("^(?:【?药品名称】?|【?通用名称】?|通用名|商品名)[:：]?\\s*"), "")
                .replace(Regex("[®™©]"), "")
                .trim(' ', '（', '(', '【', '[', '®', '™')
            if (drugName.length !in 2..36 || noiseTokens.any { drugName.contains(it) } || boxNoiseWords.any { drugName.contains(it) }) continue

            val rawSpec = m.groups[2]?.value?.trim().orEmpty()
            val spec = packCountSuffixRegex.replace(rawSpec, "")
            val inlineRest = m.groups[3]?.value?.trim().orEmpty()

            val usageParts = ArrayList<String>()
            if (rxInlineUsageHintRegex.containsMatchIn(inlineRest)) usageParts.add(inlineRest)
            if (idx + 1 < lines.size) {
                val lookAheadEnd = (if (isDrugBox) idx + 5 else idx + 2).coerceAtMost(lines.size - 1)
                for (nextIdx in (idx + 1)..lookAheadEnd) {
                    val next = lines[nextIdx]
                    if (next.isEmpty()) continue
                    val um = usageLabelRegex.find(next)
                    if (um != null) {
                        var usageLine = um.groupValues[1]
                        if (isDrugBox && nextIdx + 1 < lines.size && !usageLine.endsWith("。") && usageLine.length < 18) {
                            val cont = lines[nextIdx + 1]
                            if (cont.isNotEmpty() && Regex("^(?:口服|外用|成人|儿童|一次|一日|每日|每次|温开水)").containsMatchIn(cont)) {
                                usageLine += cont
                            }
                        }
                        usageParts.add(usageLine)
                        break
                    }
                    if (Regex("^(?:每次|每日|一天|一次|一日|口服|外用)").containsMatchIn(next)) {
                        usageParts.add(next)
                        break
                    }
                    if (isDrugBox && (boxNoiseWords.any { next.startsWith(it) } || next.startsWith("【"))) continue
                    break
                }
            }

            val isNumbered = Regex("^\\d{1,2}\\s*[\\.、）\\)](?!\\d)").containsMatchIn(line)
            if (usageParts.isEmpty() && !isNumbered && !(isDrugBox && spec.isNotEmpty())) continue

            var usage = usageParts.joinToString(" ").replace(Regex("【|】"), "")
            var dosage = eachDoseRegex.find(usage)?.groupValues?.get(1)
            if (dosage == null) dosage = onceDoseRegex.find(usage)?.groupValues?.get(1)
            if (dosage == null) {
                sigLeadingDoseRegex.find(usage)?.let { sigM ->
                    dosage = sigM.groupValues[1].replace(" ", "")
                    usage = usage.substring(sigM.range.last + 1)
                }
            }
            if (dosage == null && spec.isNotEmpty() && !spec.contains("×") && !spec.contains("x") && !spec.contains("*") &&
                (usage.isNotEmpty() || isDrugBox)
            ) {
                dosage = spec
            }
            var frequency = usage
                .replace(Regex("(?:每次|一次)\\s*[^\\s，,；;。]+"), "")
                .replace(Regex("^\\s*(?:Sig\\.?|S\\.?)[:：]?\\s*", RegexOption.IGNORE_CASE), "")
                .trim(' ', '，', ',', '；', ';', '。')
            if (frequency.isNotEmpty()) {
                frequency = normalizeRxFrequency(frequency)
                for ((cn, zh) in listOf(
                    "一日1次" to "每日1次", "一日2次" to "每日2次", "一日3次" to "每日3次", "一日4次" to "每日4次",
                    "一天1次" to "每日1次", "一天2次" to "每日2次", "一天3次" to "每日3次"
                )) {
                    frequency = frequency.replace(cn, zh)
                }
                frequency = frequency.replace(Regex("\\s{2,}"), " ")
            }
            val duration = durationRegex.find(usage)?.groupValues?.get(1)
            val key = "$drugName|${dosage ?: ""}|$frequency"
            if (!seen.add(key)) continue
            val snip = (listOf(rawLine) + usageParts).joinToString(" ")
            out.add(
                ParsedCandidate(
                    kind = CandidateKind.MEDICATION, provider = "swift_rules",
                    name = drugName, dosage = dosage, frequency = frequency.ifEmpty { null },
                    durationText = duration, snippet = snip.take(160)
                )
            )
        }
        return out
    }

    private fun buildNumericObservation(line: String, docKind: DocumentKind?, hasHistoryColumn: Boolean): Pair<ParsedCandidate, String>? {
        var code = ""
        var cname = ""
        var ineq = ""
        var valStr = ""
        var rest = ""
        var preValueFlag: String? = null

        val m = labHeadRegex.find(line)
        val em = if (m == null) enLabHeadRegex.find(line) else null
        if (m != null) {
            val c1 = m.groupValues[1]
            val c2 = m.groupValues[4]
            val n1 = m.groupValues[2]
            val n2 = m.groupValues[3]
            cname = (n1.ifEmpty { n2.ifEmpty { c1.ifEmpty { c2 } } }).trim()
            if (c2 in flagOnlyTokens) {
                if (c2 in highFlags) preValueFlag = "↑" else if (c2 in lowFlags) preValueFlag = "↓"
            } else {
                code = c1.ifEmpty { c2 }
            }
            trailingNameFlagRegex.find(cname)?.let { fm ->
                val f = fm.groupValues[1]
                if (preValueFlag == null) {
                    if (f in highFlags) preValueFlag = "↑" else if (f in lowFlags) preValueFlag = "↓"
                }
                cname = trailingNameFlagRegex.replace(cname, "")
            }
            ineq = m.groupValues[5]
            valStr = m.groupValues[6]
            rest = m.groupValues[7]
        } else if (em != null) {
            code = em.groupValues[1]
            cname = code
            ineq = em.groupValues[2]
            valStr = em.groupValues[3]
            rest = em.groupValues[4]
        } else {
            return null
        }

        val rp = parseRest(rest, hasHistoryColumn, preValueFlag)
        val seed = matchIndicatorSeed(code.ifEmpty { null }, cname, rp.unit)
        val lowerName = cname.lowercase()
        if (seed == null && (lowerName in vitalNames || noiseTokens.any { cname.contains(it) } || drugSuffixes.any { cname.endsWith(it) })) {
            return null
        }
        val valueNum = valStr.replace(",", ".").toDoubleOrNull() ?: return null
        val hasRef = rp.low != null || rp.high != null
        val unitlessTailClean = rest.trim().let { it.isEmpty() || it.startsWith("参考") || it.startsWith("参比") }
        val unitlessCatalogSeed = seed != null && seed.units.isEmpty() && unitlessTailClean
        if (rp.unit == null && !hasRef && !unitlessCatalogSeed) return null
        if (docKind != DocumentKind.LAB_REPORT && !hasRef && seed == null) return null

        val canonicalName = seed?.canonical ?: cname
        if (canonicalName in listOf("身高", "体重", "腰围") &&
            (docKind == DocumentKind.PRESCRIPTION || docKind == DocumentKind.INVOICE || docKind == DocumentKind.GUIDANCE)
        ) {
            return null
        }
        var unit = rp.unit?.let { normalizeUnit(it, canonicalName) }
        if (unit.isNullOrEmpty() && seed != null && seed.units.size == 1) unit = seed.units.first()

        var flag = rp.flag
        if (hasRef) {
            if (rp.high != null && valueNum > rp.high) flag = "↑"
            else if (rp.low != null && valueNum < rp.low) flag = "↓"
            else if (flag in listOf("+", "1", "I", "l", "|", "!")) flag = null
        }
        val rawLabel = listOf(code, cname).filter { it.isNotEmpty() }.joinToString(" ")
        return ParsedCandidate(
            kind = CandidateKind.OBSERVATION, provider = "swift_rules",
            name = canonicalName, rawName = rawLabel,
            valueNumeric = valueNum, valueText = if (ineq.isEmpty()) null else "$ineq$valStr",
            unit = unit, referenceLow = rp.low, referenceHigh = rp.high, referenceText = rp.refText,
            loinc = seed?.loinc, flag = flag, snippet = line.take(120)
        ) to rp.next
    }

    private fun buildQualitativeObservation(m: MatchResult, line: String, docKind: DocumentKind?): ParsedCandidate? {
        val rawName = m.groupValues[1].trim()
        val lowerName = rawName.lowercase()
        if (lowerName in vitalNames || noiseTokens.any { rawName.contains(it) }) return null
        val valText = m.groupValues[2].trim()
        val refText = m.groups[3]?.value?.trim()
        val hasHan = rawName.any { it.code in 0x4E00..0x9FFF }
        val seed = matchIndicatorSeed(if (hasHan) null else rawName, rawName)
        if (seed == null) {
            if (rawName in nonLabAnatomyNames) return null
            if ((valText == "正常" || valText == "异常") && docKind != DocumentKind.LAB_REPORT) return null
        }
        if (!hasHan && seed == null) {
            val upper = rawName.uppercase()
            val pathogenPrefixes = listOf("HPV", "HIV", "HBV", "HCV", "TPPA", "TRUST", "RPR", "TP", "TCT", "HSV", "EBV", "CMV", "MP", "CP", "NG", "UU", "MH", "TB", "T-SPOT", "COVID", "SARS")
            val chineseQualValues = setOf("阴性", "阴性(-)", "阳性", "阳性(+)", "弱阳性", "可疑阳性", "未检出", "检出")
            val matchesPathogen = pathogenPrefixes.any { prefix ->
                upper == prefix || upper.startsWith("$prefix-") || upper.startsWith("${prefix}_") ||
                    (upper.startsWith(prefix) && upper.drop(prefix.length).isNotEmpty() && upper.drop(prefix.length).all { it.isDigit() })
            }
            if (valText !in chineseQualValues || !matchesPathogen) return null
        }
        return ParsedCandidate(
            kind = CandidateKind.OBSERVATION, provider = "swift_rules",
            name = seed?.canonical ?: rawName, rawName = rawName,
            valueNumeric = null, valueText = valText, unit = null,
            referenceLow = null, referenceHigh = null, referenceText = refText,
            loinc = seed?.loinc, flag = null, snippet = m.value
        )
    }

    fun extractReportSummary(text: String): String? {
        val stopPrefixes = listOf(
            "超声提示", "彩超提示", "超声印象", "影像印象", "影像诊断", "检查提示", "检查结论", "检查诊断",
            "诊断意见", "诊断结论", "诊断", "内镜诊断", "镜下诊断", "病理诊断", "总检结论", "体检结论",
            "健康建议", "医学建议", "建议", "医师", "医生", "报告医师", "审核", "报告日期", "检查日期", "打印"
        )
        val lines = text.split('\n')
        for (idx in lines.indices) {
            val line = lines[idx].trim()
            val m = findingsStartRegex.find(line) ?: continue
            val label = line.take(4).trim('：', ':', ' ')
            val parts = ArrayList<String>()
            parts.add(m.groupValues[1].trim())
            for (nextIdx in (idx + 1) until minOf(idx + 4, lines.size)) {
                val next = lines[nextIdx].trim()
                if (next.isEmpty() || stopPrefixes.any { next.startsWith(it) }) break
                if (parts.joinToString("").length >= 200) break
                parts.add(next)
            }
            val body = parts.joinToString(" ")
            if (body.length >= 6) return "$label：${body.take(220)}"
        }
        return null
    }

    fun parse(text: String): List<ParsedCandidate> {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return emptyList()
        val out = ArrayList<ParsedCandidate>()

        val (detected, normalizedFull) = detectDocType(trimmed)
        val effectiveDocKind = detected?.first
        if (detected != null) {
            out.add(ParsedCandidate(kind = CandidateKind.DOCUMENT_TYPE, provider = "swift_rules", documentType = detected.first.raw, snippet = detected.second))
        }
        extractDocDate(trimmed)?.let { (iso, snip) ->
            out.add(ParsedCandidate(kind = CandidateKind.DATE, provider = "swift_rules", dateString = iso, snippet = snip))
        }
        hospitalRegex.find(trimmed)?.let { m ->
            out.add(ParsedCandidate(kind = CandidateKind.HOSPITAL, provider = "swift_rules", hospital = m.value, snippet = m.value))
        }

        val seenLineKeys = HashSet<String>()
        for (bpm in bpRegex.findAll(trimmed)) {
            val sbp = bpm.groupValues[1].toIntOrNull() ?: continue
            val dbp = bpm.groupValues[2].toIntOrNull() ?: continue
            if (sbp !in 60..260 || dbp !in 30..160 || sbp <= dbp) continue
            for ((cname, v, lo, hi, loinc) in listOf(
                BPRow("收缩压", sbp.toDouble(), 90.0, 140.0, "8480-6"),
                BPRow("舒张压", dbp.toDouble(), 60.0, 90.0, "8462-4")
            )) {
                if (!seenLineKeys.add("num|$cname|$v|mmHg")) continue
                val flag = if (v >= hi) "↑" else if (v < lo) "↓" else null
                out.add(ParsedCandidate(
                    kind = CandidateKind.OBSERVATION, provider = "swift_rules",
                    name = cname, rawName = cname, valueNumeric = v, unit = "mmHg",
                    referenceLow = lo, referenceHigh = hi, referenceText = "${lo.toInt()}-${hi.toInt()}",
                    loinc = loinc, flag = flag, snippet = bpm.value
                ))
            }
        }

        val hasHistoryCol = historyColumnRegex.containsMatchIn(trimmed)
        val rawLines = mergeOrphanLabelLines(trimmed.split('\n'))
        for (line in rawLines) {
            if (line.length < 4 || line.length > 320) continue
            var segment = line
            while (segment.isNotEmpty()) {
                val current = segment.trim()
                if (current.isEmpty()) break
                val parsed = buildNumericObservation(current, effectiveDocKind, hasHistoryCol) ?: break
                val cand = parsed.first
                val key = "num|${cand.name ?: ""}|${cand.valueNumeric ?: -999999.0}|${cand.unit ?: ""}"
                if (seenLineKeys.add(key)) {
                    out.add(cand)
                } else {
                    val existingIdx = out.indexOfFirst {
                        it.kind == CandidateKind.OBSERVATION && it.name == cand.name &&
                            it.valueNumeric == cand.valueNumeric && (it.unit ?: "") == (cand.unit ?: "")
                    }
                    if (existingIdx >= 0) {
                        val existing = out[existingIdx]
                        val richer = (cand.referenceLow != null || cand.referenceHigh != null) &&
                            existing.referenceLow == null && existing.referenceHigh == null
                        if (richer) out[existingIdx] = cand
                    }
                }
                segment = parsed.second
            }
            for (qm in qualLineRegex.findAll(line)) {
                val cand = buildQualitativeObservation(qm, line, effectiveDocKind) ?: continue
                if (seenLineKeys.add("qual|${cand.name ?: ""}|${cand.valueText ?: ""}")) out.add(cand)
            }
            val gqm = gluedQualLineRegex.find(line)
            if (gqm != null) {
                val rawName = gqm.groupValues[1]
                val valText = gqm.groupValues[2]
                val seed = matchIndicatorSeed(null, rawName)
                if (seed != null && seed.units.isEmpty() && rawName !in nonLabAnatomyNames) {
                    if (seenLineKeys.add("qual|${seed.canonical}|$valText")) {
                        out.add(ParsedCandidate(
                            kind = CandidateKind.OBSERVATION, provider = "swift_rules",
                            name = seed.canonical, rawName = rawName,
                            valueNumeric = null, valueText = valText, unit = null,
                            referenceLow = null, referenceHigh = null, referenceText = null,
                            loinc = seed.loinc, flag = null, snippet = line.take(120)
                        ))
                    }
                }
            }
        }

        extractExpense(trimmed, effectiveDocKind)?.let { out.add(it) }
        out.addAll(extractMedications(trimmed, effectiveDocKind))

        val seenConds = HashSet<String>()
        for (m in diagnosisRegex.findAll(trimmed)) {
            val body = m.groupValues[1]
            var cleaned = body.replace(Regex("(?m)(?:^|(?<=[\\s；;，,、]))\\d+\\s*[\\.、](?!\\d)"), ";")
            if (!cleaned.contains(";") && !cleaned.contains("；") &&
                Regex("^\\d+\\s*\\p{IsHan}").containsMatchIn(cleaned) &&
                Regex("\\s+\\d+\\s*\\p{IsHan}").containsMatchIn(cleaned)
            ) {
                cleaned = cleaned.replace(Regex("(?:^|(?<=\\s))\\d+\\s*(?=\\p{IsHan})"), ";")
            }
            for (part in cleaned.split(';', '；', ',', '，', '、', '。', '\n')) {
                val name = part.trim()
                if (name.length in 2..28 && noiseTokens.none { name.contains(it) } && seenConds.add(name)) {
                    out.add(ParsedCandidate(kind = CandidateKind.CONDITION_LINK, provider = "swift_rules", name = name, snippet = body.take(120)))
                }
            }
        }

        if (detected == null) {
            val nonVitalObs = out.filter { it.kind == CandidateKind.OBSERVATION && (it.name ?: "") !in nonLabVitalNames }
            val obsWithRef = nonVitalObs.count { it.referenceLow != null || it.referenceHigh != null }
            detectBodyFallbackDocType(normalizedFull ?: trimmed, nonVitalObs.size, obsWithRef)?.let { (kind, snip) ->
                out.add(0, ParsedCandidate(kind = CandidateKind.DOCUMENT_TYPE, provider = "swift_rules_body", documentType = kind.raw, snippet = snip))
            }
        }
        return out
    }

    private data class BPRow(val name: String, val value: Double, val low: Double, val high: Double, val loinc: String)
}

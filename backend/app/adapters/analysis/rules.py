"""RuleBasedMedicalAnalysisAdapter:M0 必备兜底,不依赖任何外部服务。

只使用确定性规则(正则/关键词)从 OCR 文本中提取候选;
所有输出都是候选,必须经人工确认。重复分析不得覆盖已确认数据
(由业务层保证:候选写入 analysis_runs.output_json,确认后另存正式记录)。
"""
from __future__ import annotations

import re
import uuid
from datetime import datetime, timedelta
from decimal import Decimal, InvalidOperation

from ...shared_rules import load_shared_indicators, load_shared_rules
from .base import (
    AnalysisResult,
    Candidate,
    DocumentReference,
    SourceSpan,
    is_noise_lab_name,
    normalize_ocr_unit,
)

PROVIDER_VERSION = "rules-0.5.0"

_SHARED = load_shared_rules()
_DOC_TYPE_RULES: list[tuple[str, str]] = [
    (item["pattern"], item["type"]) for item in _SHARED["doc_type_rules"]
]
_HEADER_SHORT_RULES: list[tuple[re.Pattern[str], str]] = [
    (re.compile(item["pattern"]), item["type"]) for item in _SHARED.get("header_short_rules", [])
]
_INDICATOR_SEEDS = load_shared_indicators()

_DATE_CORE = r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"
_COMPACT_DATE_CORE = r"(20\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])(?!\d)"
_DATE_RE = re.compile(_DATE_CORE)
_LABELED_DATE_RE = re.compile(
    r"(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|"
    r"开票日期|收费日期|结算日期|缴费日期|出院日期|入院日期|检查日期|体检日期|开具日期|"
    r"处方日期|挂号日期|报告时间|标本接收时间|接收时间|(?<![出生])日期)[:：]?\s*"
    r"(?:" + _DATE_CORE + r"|" + _COMPACT_DATE_CORE + r")"
)
_PRINT_DATE_RE = re.compile(r"(?:打印日期|打印时间)[:：]?\s*(?:" + _DATE_CORE + r"|" + _COMPACT_DATE_CORE + r")")
_BIRTH_DATE_RE = re.compile(r"(?:出生日期|出生年月|生日)[:：]?\s*(?:" + _DATE_CORE + r"|" + _COMPACT_DATE_CORE + r")")

_HOSPITAL_RE = re.compile(
    r"([一-龥A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][一-龥A-Za-z0-9]{1,8}[)）])?)"
)

# 复杂指标名允许含中文、希腊字母(αβγ)、括号/斜杠/短横以及合法内嵌数字(糖类抗原125/19-9、25-羟维生素D、β2-微球蛋白、维生素B12、细胞角蛋白19片段、餐后2小时血糖),
# 但禁止吞掉紧跟在中文后的裸检测值(如 平均红细胞血红蛋白浓度295)
_NAME_CORE = r"(?:糖类抗原\d{2,3}(?:-\d)?|(?:25|β2|α|γ|C|D)[\-一-龥A-Za-z()（）]{1,18}|[一-龥αβγ](?:[一-龥A-Za-zαβγ/\-()（）]|\d{1,2}(?=[一-龥])|(?<=[A-Za-zβα\-])\d{1,2}){0,20})"
_LAB_HEAD_RE = re.compile(
    r"^(?:\d{1,3}\s+)?"
    r"(?:"
    r"(?P<code>[A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+\*?\s*(?P<name1>" + _NAME_CORE + r")"
    r"|\*?\s*(?P<name2>" + _NAME_CORE + r")"
    r")"
    r"(?:\s+(?P<code2>[A-Za-z][A-Za-z0-9\-#%/()]{0,11}))?\s*[:：]?\s*"
    r"(?P<ineq>[<>≤≥])?\s*(?P<val>[-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])"
    r"(?P<rest>.*)$"
)
# 纯英文缩写行兜底(如 WBC 6.5 10^9/L (3.5-9.5) 或 LDL-C 3.8 mmol/L <3.4)
_EN_LAB_HEAD_RE = re.compile(
    r"^(?:\d{1,3}\s+)?(?P<code>[A-Za-zαβγ][A-Za-z0-9\-#%/()]{0,13})\s+"
    r"(?P<ineq>[<>≤≥])?\s*(?P<val>[-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])"
    r"(?P<rest>.*)$"
)
# 双边参考区间(如 4.00~9.20 / 3.5-9.5) 与 单边参考区间(如 <3.4 / <=5.0 / ≥1.04 / >60)
_REF_IN_REST_RE = re.compile(r"(?P<low>[-+]?\d+(?:[.,]\d+)?\.?)\s*[\-~～—–]\s*(?P<high>[-+]?\d+(?:[.,]\d+)?)")
_SCI_HYPHEN_UNIT_RE = re.compile(r"(10)[\-~～—](9|12)(?=\s*/\s*[Ll])", re.IGNORECASE)
_SCI_GLUED_UNIT_RE = re.compile(r"(?<![\d.])([x×*]?\s*10)(9|12)(?=\s*/\s*[Ll])", re.IGNORECASE)
_SCI_SPACED_UNIT_RE = re.compile(r"([x×*]?\s*10)\s+(9|12)\s*(?=\s*/\s*[Ll])", re.IGNORECASE)
_SCI_SLASH_SPACE_RE = re.compile(r"(10[\^°*]?(?:9|12))\s+/\s*([Ll])(?=\s|$|[\d.,\-~～—–])", re.IGNORECASE)
_DOUBLE_HYPHEN_RANGE_RE = re.compile(r"(\d)\s*-\s*-(?=\s*\d)")
_LEADING_PREV_VALUE_RE = re.compile(r"^[-+]?\d+(?:[.,]\d+)?\s+(?=[A-Za-zμµ%(]|10[\^°*]?(?:9|12))")
_HISTORY_COLUMN_RE = re.compile(r"上次结果|历史结果|前次结果|上次值|既往结果|上次检测|对比结果")
_LEADING_TAIL_TOKEN_RE = re.compile(r"^\s*(\S+)(?:\s+|$)")
_TRAILING_NAME_FLAG_RE = re.compile(r"\s+([HLhl↑↓])$")
_NON_LAB_ANATOMY_NAMES = {
    "阴毛", "精神状态", "精神", "神志", "意识", "发育", "营养", "体位", "步态", "面容",
    "皮肤", "黏膜", "巩膜", "口唇", "咽部", "扁桃体", "淋巴结", "浅表淋巴结", "颈部", "颈静脉", "气管",
    "胸部", "胸廓", "肺部", "双肺", "肺", "呼吸音", "心界", "心率", "心律", "心音", "心脏", "心包",
    "腹部", "腹壁", "肝", "肝脏", "胆囊", "胆总管", "脾", "脾脏", "胰腺", "胰", "肾", "双肾", "左肾", "右肾",
    "输尿管", "膀胱", "子宫", "宫体", "宫颈", "内膜", "子宫内膜", "附件", "双侧附件", "卵巢", "左卵巢", "右卵巢",
    "前列腺", "睾丸", "附睾", "阴囊", "外阴", "阴道", "乳房", "双侧乳腺", "乳腺", "甲状腺", "甲状旁腺",
    "脊柱", "四肢", "关节", "肌力", "肌张力", "生理反射", "病理反射", "反射", "瞳孔", "眼球", "视力", "听力",
    "外耳道", "鼓膜", "鼻腔", "鼻窦", "口腔", "牙齿", "牙龈", "舌", "颈部血管", "血管杂音", "肠鸣音", "移动性浊音",
    "胃", "食管", "十二指肠", "结肠", "直肠", "阑尾", "头颅", "脑", "脑实质", "脑室", "中线结构", "骨", "骨质",
    "胸腔", "腹腔", "盆腔", "胸水", "腹水", "心电", "窦性心律",
}
_ONE_SIDED_REF_RE = re.compile(r"(?P<op><=|>=|<|>|≤|≥)\s*(?P<bound>[-+]?\d+(?:[.,]\d+)?)")
_UNIT_TOKEN_RE = re.compile(r"^[a-zA-Zμµ/%\.\^°*×²⁹0-9\]\[“\"()]+$")
_FLAG_ONLY_TOKENS = {"↑", "↓", "↑↑", "↓↓", "+", "-", "*", "H", "L", "h", "l", "1", "I", "|", "!", "高", "低", "偏高", "偏低"}
_HIGH_FLAGS = {"↑", "↑↑", "H", "h", "+", "高", "偏高"}
_LOW_FLAGS = {"↓", "↓↓", "L", "l", "-", "低", "偏低"}
# 明确允许的单字母单位(凝血时间 s)
_SINGLE_CHAR_UNITS = {"s", "%"}

# 血压专用正则(如 血压: 138/86 mmHg 或 BP 138/86mmHg)
_BP_RE = re.compile(r"(?:血压|BP)\s*[:：]?\s*(\d{2,3})\s*/\s*(\d{2,3})\s*(?:mmHg)?", re.I)

# 定性/文本检验结果行(尿常规、乙肝五项、病原体、便常规等；第一分支排除把「检出/未检出/阴性」误当中文名，第三分支支持 HPV/HBsAg 等纯英文缩写)
_QUAL_OBS_RE = re.compile(
    r"(?P<name>[A-Za-z][A-Za-z0-9\-]{1,10}\s+(?!(?:未检出|检出|阴性|阳性|弱阳性|可疑阳性|正常|异常|微量|少许)(?:\s|$|[（(]))[一-龥]{2,14}"
    r"|[一-龥][一-龥A-Za-z0-9\-()（）]{1,16}(?:\s*[A-Za-z][A-Za-z0-9\-]{1,8})?"
    r"|[A-Za-z][A-Za-z0-9\-]{1,15})\s*[:：]?\s+"
    r"(?P<val>阴性(?:\(\-\))?|阳性(?:\(\+\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\-]{1,4}|\(\-\)|\(\+\)|\+\-|[1-4]\+)"
    r"(?=\s|$)"
    r"(?:\s+(?P<ref>阴性(?:\(\-\))?|正常|未检出|\(-\)))?"
)
_PATHOGEN_PREFIXES = ("HPV", "HIV", "HBV", "HCV", "TPPA", "TRUST", "RPR", "TP", "TCT", "HSV", "EBV", "CMV", "MP", "CP", "NG", "UU", "MH", "TB", "T-SPOT", "COVID", "SARS")
_CHINESE_QUAL_VALUES = {"阴性", "阴性(-)", "阳性", "阳性(+)", "弱阳性", "可疑阳性", "未检出", "检出"}
_POSITIVE_SYMBOL_RE = re.compile(r"^(?:\([+＋]{1,4}\)|（[+＋]{1,4}）|[+＋]{1,4}|[1-4][+＋]|[+＋][-－]|±)$")
_NORMAL_TEXT_PHRASES = ("未见明显异常", "未见异常", "无明显异常", "无异常", "正常", "阴性", "未检出", "未见阳性")


def _matches_pathogen_abbrev(raw_name: str) -> bool:
    upper = raw_name.upper()
    for prefix in _PATHOGEN_PREFIXES:
        if upper == prefix or upper.startswith(prefix + "-") or upper.startswith(prefix + "_"):
            return True
        rest = upper[len(prefix):]
        if upper.startswith(prefix) and rest and rest.isdigit():
            return True
    return False


def is_abnormal_text(raw: str | None) -> bool:
    """与 iOS ObservationAbnormality.isAbnormalText 完全同口径的定性异常判定。"""
    if not raw or not raw.strip():
        return False
    for clause_raw in re.split(r"[，,；;。\n]", raw.strip()):
        clause = clause_raw.strip()
        if not clause:
            continue
        for phrase in _NORMAL_TEXT_PHRASES:
            clause = clause.replace(phrase, "")
        clause = clause.strip()
        if not clause:
            continue
        if any(k in clause for k in ("阳性", "异常", "检出", "偏高", "偏低", "增高", "降低")):
            return True
        if _POSITIVE_SYMBOL_RE.match(clause):
            return True
    return False


def observation_flag(
    value_numeric: float | None,
    value_text: str | None,
    reference_low: float | None = None,
    reference_high: float | None = None,
    explicit_flag: str | None = None,
) -> str | None:
    if explicit_flag in ("↑", "↓"):
        return explicit_flag
    if value_numeric is not None:
        if reference_high is not None and value_numeric > reference_high:
            return "↑"
        if reference_low is not None and value_numeric < reference_low:
            return "↓"
        return None
    return "!" if is_abnormal_text(value_text) else None

# 诊断 / 影像印象 / 超声提示 / 体检结论
_DIAGNOSIS_RE = re.compile(
    r"(?:初步诊断|临床诊断|出院诊断|主要诊断|门急诊诊断|超声提示|彩超提示|超声印象|影像印象|影像诊断|检查提示|检查结论|检查诊断|诊断意见|诊断结论|内镜诊断|镜下诊断|病理诊断|总检结论|体检结论|体检综述|主要阳性发现|阳性体征|异常结果汇总|印象|诊断)[:：]\s*([^\n]+)"
)

# 复查/随访待办提取(如 "3个月后复查甲状腺彩超" / "1周后复诊" / "2026-12-20复查血常规")
_RELATIVE_TODO_RE = re.compile(
    r"(?:建议|请于|需于|嘱)?\s*(?P<num>\d{1,2}|[一二两三四五六七八九十半])\s*"
    r"(?P<unit>天|日|周|星期|个月|月|年)\s*(?:后|内|左右)?\s*"
    r"(?P<action>(?:复查|复诊|随访|回院|门诊随诊|再来院|拆线|换药)[^。；;\n]{0,24})"
)
_DATED_TODO_RE = re.compile(
    r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?\s*"
    r"(?:左右|前后)?\s*(?P<action>(?:门诊|回院|来院)?(?:复查|复诊|随访|拆线|换药|取报告)[^。；;\n]{0,24})"
)

_CN_NUM = {"一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10}

_TOTAL_PRIMARY_RE = re.compile(_SHARED["expense_patterns"].get("total_primary") or _SHARED["expense_patterns"]["total"])
_TOTAL_RE = re.compile(_SHARED["expense_patterns"]["total"])
_SELF_PAY_RE = re.compile(_SHARED["expense_patterns"]["self_pay"])
_INSURANCE_RE = re.compile(_SHARED["expense_patterns"]["insurance"])
_OTHER_INSURANCE_RE = re.compile(
    _SHARED["expense_patterns"].get("other_insurance")
    or r"(?:其他支付|大病保险支付|大病统筹支付|大病保险|公务员医疗补助|公务员补助|医疗救助支付|医疗救助|补充医疗保险|退休互助|其他保险支付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"
)
_ACCOUNT_PAY_RE = re.compile(
    _SHARED["expense_patterns"].get("account_pay")
    or r"(?:个人账户支付|个人医保账户支付|医保个人账户支付|个账支付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"
)
_CASH_PAY_RE = re.compile(
    _SHARED["expense_patterns"].get("cash_pay")
    or r"(?:个人现金支付|本次现金支付|现金支付|现金自付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"
)
_SELF_FEE_RE = re.compile(
    _SHARED["expense_patterns"].get("self_fee")
    or r"(?:个人自费|全自费|自费金额)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"
)
_SELF_ZIFU_RE = re.compile(
    r"(?:个人自付|自付一|自付二|分类自负|个人自理|自付)[:：]?\s*[¥￥]?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*元?"
)
_NOISE_NAMES = set(_SHARED["noise_lab_tokens"])
_VITAL_NAMES = set(_SHARED["vital_names"])
_DRUG_SUFFIXES = tuple(_SHARED.get("drug_form_suffixes", []))
_GUIDANCE_TITLE_RE = re.compile(
    r"导引单|导诊单|申请单|预约单|预约通知|挂号单|报到单|指引单|候诊凭条|取号凭条|分诊单|入院通知单|住院通知单|检查通知单"
)
_HEADER_METADATA_LABEL_RE = re.compile(
    r"姓名|性别|年龄|科室|病区|床号|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|患者编号|标本|样本|"
    r"送检|申请单号|处方号|费别|电话|手机|身份证|条码|编号|流水号|申请医生|送检医生|审核|检验者|检查者|"
    r"打印时间|打印日期|开票日期|就诊日期|检验日期|检查日期|报告日期|采样时间|接收时间|临床诊断|医嘱执行"
)
_HEADER_METADATA_PREFIX_RE = re.compile(
    r"^(?:姓名|患者|病人|性别|年龄|门诊号|住院号|病历号|病案号|就诊号|检查号|检验号|标本号|样本号|条码号|"
    r"申请单号|申请医生|送检医生|处方号|费别|临床诊断|医嘱执行|打印时间|打印日期|开票日期|就诊日期|"
    r"检验日期|检查日期|报告日期|采样时间|接收时间|预约时间|检查时间|检查地点|报到时间)\s*[:：]"
)
_HEADER_DOC_TYPE_FIELD_PREFIX_RE = re.compile(r"^(?:单据类型|报告类型|文件类型)\s*[:：]")
_HEADER_TITLE_SUFFIX_RE = re.compile(
    r"(?:报告单|检验报告|检查报告|检测报告|收费票据|电子票据|医疗收据|处方笺|处方单|门诊病历|急诊病历|"
    r"出院小结|出院记录|入院记录|病案首页|导引单|导诊单|申请单|预约单|预约通知单|通知单|发票|收费凭条|"
    r"缴费凭条|诊断证明书?|体检报告|费用清单|结算单)$"
)
_WHITESPACE_RUN_RE = re.compile(r"\s+")
_TITLE_OCR_FIXES: tuple[tuple[str, str], ...] = (
    ("捡验", "检验"), ("拣验", "检验"), ("捡查", "检查"), ("检査", "检查"),
    ("门珍", "门诊"), ("急珍", "急诊"), ("处万", "处方"), ("处力", "处方"),
    ("票椐", "票据"), ("报告単", "报告单"), ("诊斷", "诊断"), ("珍断", "诊断"),
    ("彩起", "彩超"), ("申請", "申请"), ("預約", "预约"), ("導引", "导引"),
    ("單", "单"), ("書", "书"), ("證", "证"), ("費", "费"), ("據", "据"),
    ("檢", "检"), ("醫", "医"), ("藥", "药"), ("結", "结"),
)
_BODY_PATHOLOGY_STRONG_RE = re.compile(r"病理号|病理诊断|免疫组化|送检组织|TCT\s*诊断|液基细胞")
_BODY_PATHOLOGY_WEAK_RE = re.compile(r"镜下所见|大体所见")
_BODY_DISCHARGE_ADVICE_RE = re.compile(r"出院医嘱")
_BODY_DISCHARGE_COURSE_RE = re.compile(r"入院情况|诊疗经过")
_BODY_OUTPATIENT_SUMMARY_RE = re.compile(r"总检结论|体检综述|科室小结")
_BODY_CHIEF_COMPLAINT_RE = re.compile(r"主诉\s*[:：]")
_BODY_PRESENT_ILLNESS_RE = re.compile(r"现病史\s*[:：]")
_BODY_IMAGING_STRONG_RE = re.compile(
    r"超声所见|超声提示|彩超提示|超声诊断|影像所见|影像诊断|内镜所见|内镜诊断|镜下诊断|放射学表现|放射学诊断"
)
_BODY_IMAGING_WEAK_RE = re.compile(r"检查所见|检查提示|CDFI|TI-RADS|BI-RADS")
_BODY_INVOICE_TOKENS = (
    "金额合计", "医保统筹", "个人自付", "个人现金", "票据代码", "票据号码",
    "校验码", "价税合计", "合计金额", "收款单位", "开票人",
)
_BODY_PRESCRIPTION_HINT_RE = re.compile(r"(?<![A-Za-z])(?:Rp|Sig)\.?[:：]?|用法用量\s*[:：]|每日[一二三四1234]\d*次")
_BODY_LAB_HEADER_RE = re.compile(r"参考范围|参考区间|参考值")
_NON_LAB_VITAL_NAMES = frozenset({"收缩压", "舒张压", "血压", "身高", "体重", "腰围", "体质指数", "脉搏", "心率", "体温", "呼吸"})


def _strip_parens_code(name: str) -> tuple[str, str | None]:
    """从 '总胆固醇(TC)' / '低密度脂蛋白（LDL-C）' 拆分中文名与括号内缩写。"""
    m = re.search(r"[（(]\s*([A-Za-z][A-Za-z0-9\-#%/]{0,11})\s*[)）]", name)
    if not m:
        return name.strip(), None
    inner = m.group(1).strip()
    outer = (name[: m.start()] + name[m.end() :]).strip()
    return outer or name.strip(), inner


def match_indicator_seed(code: str | None, name: str | None, unit: str | None = None) -> dict | None:
    """智能匹配标准指标:
    1) 当中文名存在且能精确命中某指标标准名/别名时优先(区分 PCT 血小板比积 vs 降钙素原、TG 甘油三酯 vs 甲状腺球蛋白);
    2) 中文名未精确命中时再按英文缩写匹配(如 RDW-CV/RDW-SD、EO%/EO#),存在同名缩写(PCT/TG)时用单位消歧;
    3) 最后用去括号与分词兜底。
    """
    def _matches_by_key(key: str) -> list[dict]:
        k = key.strip().lower()
        if not k:
            return []
        hits: list[dict] = []
        for seed in _INDICATOR_SEEDS:
            names = [n.lower() for n in [seed["canonical"], *seed["aliases"]]]
            if k in names:
                hits.append(seed)
        return hits

    def _pick_with_unit(hits: list[dict]) -> dict | None:
        if not hits:
            return None
        if len(hits) == 1:
            return hits[0]
        if unit:
            u_norm = (normalize_ocr_unit(unit) or unit).strip().lower()
            for seed in hits:
                if any(su.lower() == u_norm for su in (seed.get("units") or [])):
                    return seed
        return hits[0]

    # 1. 先检查非纯英文的中文全名/去括号名(避免 PCT/TG 等多义缩写覆盖明确中文名)
    if name:
        outer, paren_code = _strip_parens_code(name)
        for candidate_name in (name.strip(), outer):
            if candidate_name and re.search(r"[一-龥]", candidate_name):
                picked = _pick_with_unit(_matches_by_key(candidate_name))
                if picked:
                    return picked
        if paren_code and not code:
            code = paren_code

    # 2. 按英文缩写匹配(区分 RDW-CV/RDW-SD、EO%/EO#),多义缩写用单位消歧
    if code:
        picked = _pick_with_unit(_matches_by_key(code))
        if picked:
            return picked

    # 2.5 中文与英文缩写无空格连写拆分(如 肌酐Cr / 血红蛋白Hb / 白细胞WBC)
    if name and re.search(r"[一-龥]", name):
        glued = re.match(r"^([一-龥αβγ][一-龥αβγ/\-]{0,15})([A-Za-z][A-Za-z0-9#%\-]{0,7})$", name.strip())
        if glued:
            prefix, suffix = glued.group(1), glued.group(2)
            picked = _pick_with_unit(_matches_by_key(suffix))
            if picked and (not unit or any(su.lower() == (normalize_ocr_unit(unit) or unit).lower() for su in (picked.get("units") or [])) or len(_matches_by_key(suffix)) == 1):
                return picked
            picked = _pick_with_unit(_matches_by_key(prefix))
            if picked:
                return picked

    # 3. 兜底:完整名与分词匹配
    if name:
        full_hits = _matches_by_key(name)
        if full_hits:
            return _pick_with_unit(full_hits)
        for tok in re.split(r"[\s()（）]+", name):
            if tok.strip():
                picked = _pick_with_unit(_matches_by_key(tok))
                if picked:
                    return picked
    return None


def _clean_yuan(raw: str) -> str:
    return raw.replace(",", "").strip()


def _yuan_decimal(raw: str | None) -> Decimal | None:
    if not raw:
        return None
    try:
        return Decimal(_clean_yuan(raw))
    except InvalidOperation:
        return None


def _normalize_title_ocr(text: str) -> str:
    out = text
    for src, dst in _TITLE_OCR_FIXES:
        if src in out:
            out = out.replace(src, dst)
    return out


def _compact_header(line: str) -> str:
    return _WHITESPACE_RUN_RE.sub("", line)


def _is_patient_metadata_line(normalized: str, compact: str) -> bool:
    if len(compact) <= 32 and _HEADER_TITLE_SUFFIX_RE.search(compact):
        return False
    if len(_HEADER_METADATA_LABEL_RE.findall(normalized)) >= 2:
        return True
    if _HEADER_METADATA_PREFIX_RE.search(normalized):
        return True
    if _HEADER_DOC_TYPE_FIELD_PREFIX_RE.search(normalized):
        return False
    return ":" in normalized or "：" in normalized


def _detect_doc_type(text: str) -> tuple[str, str] | None:
    """第一层(顶部非患者栏标题纠错/短标题) + 第二层(全文严格单据标题),排除正文弱提及误判。"""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    header_variants: list[str] = []
    compact_short_lines: list[str] = []
    for raw in lines[:8]:
        norm = _normalize_title_ocr(raw)
        compact = _compact_header(norm)
        if _is_patient_metadata_line(norm, compact):
            continue
        header_variants.append(norm)
        if compact and len(compact) <= 36 and compact != norm:
            header_variants.append(compact)
        if compact and len(compact) <= 20:
            compact_short_lines.append(compact)

    header_scope = "\n".join(header_variants)
    if header_scope:
        gm = _GUIDANCE_TITLE_RE.search(header_scope)
        if gm:
            return "guidance", gm.group(0)
        for pattern, doc_type in _DOC_TYPE_RULES:
            m = re.search(pattern, header_scope)
            if m:
                return doc_type, m.group(0)
        for compact in compact_short_lines:
            for regex, doc_type in _HEADER_SHORT_RULES:
                m = regex.search(compact)
                if m:
                    return doc_type, m.group(0)

    normalized_full = _normalize_title_ocr(text)
    gm = _GUIDANCE_TITLE_RE.search(normalized_full)
    if gm:
        return "guidance", gm.group(0)
    for pattern, doc_type in _DOC_TYPE_RULES:
        m = re.search(pattern, normalized_full)
        if m:
            return doc_type, m.group(0)
    return None


def _detect_text_body_hint_kind(text: str) -> str | None:
    norm = _normalize_title_ocr(text)
    if _BODY_PATHOLOGY_STRONG_RE.search(norm):
        return "pathology_report"
    if sum(1 for tok in _BODY_INVOICE_TOKENS if tok in norm) >= 2:
        return "invoice"
    if _BODY_PRESCRIPTION_HINT_RE.search(norm):
        return "prescription"
    if _BODY_LAB_HEADER_RE.search(norm):
        return "lab_report"
    return None


def _detect_body_fallback_doc_type(
    text: str, observation_count: int, observations_with_ref: int, medication_count: int = 0
) -> tuple[str, str] | None:
    """第三层：无标题截图按正文结构化字段与已提取指标/药品兜底分类。"""
    norm = _normalize_title_ocr(text)
    m = _BODY_PATHOLOGY_STRONG_RE.search(norm)
    if m:
        return "pathology_report", m.group(0)
    weak_path = _BODY_PATHOLOGY_WEAK_RE.findall(norm)
    if len(weak_path) >= 2:
        return "pathology_report", weak_path[0]

    has_admit_dx = "入院诊断" in norm
    has_discharge_dx = "出院诊断" in norm
    advice = _BODY_DISCHARGE_ADVICE_RE.search(norm)
    if (has_admit_dx and has_discharge_dx) or advice:
        return "discharge_summary", advice.group(0) if advice else "出院诊断"
    if has_admit_dx and _BODY_DISCHARGE_COURSE_RE.search(norm):
        return "discharge_summary", "入院诊断"

    summary = _BODY_OUTPATIENT_SUMMARY_RE.search(norm)
    if summary:
        return "outpatient_record", summary.group(0)
    chief = _BODY_CHIEF_COMPLAINT_RE.search(norm)
    if chief and _BODY_PRESENT_ILLNESS_RE.search(norm):
        return "outpatient_record", chief.group(0)

    invoice_hits = [tok for tok in _BODY_INVOICE_TOKENS if tok in norm]
    if len(invoice_hits) >= 2:
        return "invoice", invoice_hits[0]

    imaging = _BODY_IMAGING_STRONG_RE.search(norm)
    if imaging:
        return "imaging_report", imaging.group(0)
    weak_img = _BODY_IMAGING_WEAK_RE.search(norm)
    if weak_img:
        return "imaging_report", weak_img.group(0)

    rx_hint = _BODY_PRESCRIPTION_HINT_RE.search(norm)
    if medication_count >= 1 and rx_hint:
        return "prescription", rx_hint.group(0)

    lab_header = _BODY_LAB_HEADER_RE.search(norm)
    if observation_count >= 1 and lab_header:
        return "lab_report", lab_header.group(0)
    if observations_with_ref >= 2 or observation_count >= 3:
        return "lab_report", "检验指标"
    return None


def _parse_date_match(m: re.Match[str]) -> str | None:
    groups = [g for g in m.groups() if g is not None]
    if len(groups) < 3:
        return None
    try:
        dt = datetime(int(groups[0]), int(groups[1]), int(groups[2]))
        return dt.date().isoformat()
    except ValueError:
        return None


def _extract_doc_date(text: str) -> tuple[str, str] | None:
    """优先提取带语义标签的就诊/报告/开票日期;再看打印日期;兜底时跳过出生日期。"""
    for m in _LABELED_DATE_RE.finditer(text):
        iso = _parse_date_match(m)
        if iso:
            return iso, m.group(0)

    for m in _PRINT_DATE_RE.finditer(text):
        iso = _parse_date_match(m)
        if iso:
            return iso, m.group(0)

    birth_spans = [bm.span() for bm in _BIRTH_DATE_RE.finditer(text)]
    for m in _DATE_RE.finditer(text):
        if any(bs <= m.start() and m.end() <= be for bs, be in birth_spans):
            continue
        iso = _parse_date_match(m)
        if iso:
            return iso, m.group(0)
    return None


def _is_valid_unit_token(tok: str) -> bool:
    if not tok or tok in _FLAG_ONLY_TOKENS:
        return False
    if tok in _SINGLE_CHAR_UNITS:
        return True
    if not _UNIT_TOKEN_RE.match(tok):
        return False
    if re.match(r"^/\d", tok):
        return False
    return bool(re.search(r"[a-zA-Zμµ%]", tok))


def _extract_unit_and_flag_from_between(between: str, explicit_flag: str | None) -> tuple[str | None, str | None]:
    """拆分数值与参考区间之间的片段:同时兼容 '10^12/L ↑'、'H mmol/L'、'偏高' 等混排。"""
    tokens = [t.strip("()（）•·,，") for t in between.split() if t.strip("()（）•·,，")]
    unit: str | None = None
    flag = explicit_flag
    for tok in tokens:
        if tok in _FLAG_ONLY_TOKENS:
            if tok in _HIGH_FLAGS:
                flag = flag or "↑"
            elif tok in _LOW_FLAGS:
                flag = flag or "↓"
            continue
        if unit is None and _is_valid_unit_token(tok):
            unit = tok
    return unit, flag


def _is_trailing_unit_candidate(tok: str) -> bool:
    """后置单位白名单校验：指标英文缩写（PCT/RBC 等）或全大写仪器参数代号（DIFF 等）不得被当成单位。"""
    if not _is_valid_unit_token(tok):
        return False
    if match_indicator_seed(tok, None) is not None:
        return False
    if len(tok) >= 3 and tok.isalpha() and tok.isupper():
        return False
    return True


def _consume_trailing_unit_and_flag(
    next_text: str, unit: str | None, flag: str | None
) -> tuple[str | None, str | None, str]:
    """兼容「350 320--360 g/L」「4.0-10.0 ↑」等参考区间右侧带单位或报警标记的版式。"""
    remaining = next_text
    for _ in range(2):
        tm = _LEADING_TAIL_TOKEN_RE.match(remaining)
        if not tm:
            break
        tok = tm.group(1)
        if tok in _FLAG_ONLY_TOKENS:
            if flag is None:
                if tok in _HIGH_FLAGS:
                    flag = "↑"
                elif tok in _LOW_FLAGS:
                    flag = "↓"
            remaining = remaining[tm.end() :]
        elif unit is None and _is_trailing_unit_candidate(tok):
            unit = tok
            remaining = remaining[tm.end() :]
        else:
            break
    return unit, flag, remaining


def _parse_rest_for_unit_and_ref(
    rest: str,
    *,
    has_history_column: bool = False,
    initial_flag: str | None = None,
) -> tuple[str | None, float | None, float | None, str | None, str | None, str]:
    """解析数值右侧文本,返回 (unit_raw, ref_low, ref_high, ref_text, explicit_flag, remaining_text)。"""
    s = rest.strip()
    explicit_flag = initial_flag
    if s and s[0] in ("↑", "↓"):
        explicit_flag = s[0]
        s = s[1:].lstrip()

    # 科学计数单位与双横线区间规范化：10-9/L / 109/L / 10 9 /L → 10^9/L；3.5--9.5 → 3.5– 9.5
    s = _SCI_SPACED_UNIT_RE.sub(r"\1^\2", s)
    s = _SCI_HYPHEN_UNIT_RE.sub(r"\1^\2", s)
    s = _SCI_GLUED_UNIT_RE.sub(r"\1^\2", s)
    s = _SCI_SLASH_SPACE_RE.sub(r"\1/\2", s)
    s = _DOUBLE_HYPHEN_RANGE_RE.sub(r"\1– ", s)

    if has_history_column:
        pm = _LEADING_PREV_VALUE_RE.match(s)
        if pm:
            s = s[pm.end() :]

    rm = _REF_IN_REST_RE.search(s)
    om = _ONE_SIDED_REF_RE.search(s)
    # 优先选更靠左的参考范围(双边优先于同位置单边)
    if rm and (not om or rm.start() <= om.start()):
        between = s[: rm.start()].strip(" •·\t")
        low_raw = rm.group("low").replace(",", ".").rstrip(".")
        high_raw = rm.group("high").replace(",", ".")
        ref_low = float(low_raw)
        ref_high = float(high_raw)
        ref_text = f"{low_raw}-{high_raw}"
        if ref_low > ref_high:
            # 下限前的 ↑/↓ 箭头常被 OCR 误识为前导 1（120.0~40.0 → 20.0~40.0、14.09~5.74 → 4.09~5.74）
            if low_raw.startswith("1") and len(low_raw) > 1 and 0 < float(low_raw[1:]) < ref_high:
                ref_low = float(low_raw[1:])
            else:
                ref_low, ref_high = ref_high, ref_low
        unit, explicit_flag = _extract_unit_and_flag_from_between(between, explicit_flag)
        unit, explicit_flag, remaining = _consume_trailing_unit_and_flag(s[rm.end() :], unit, explicit_flag)
        return unit, ref_low, ref_high, ref_text, explicit_flag, remaining

    if om:
        between = s[: om.start()].strip(" •·\t")
        op = om.group("op")
        bound_str = om.group("bound").replace(",", ".")
        bound = float(bound_str)
        unit, explicit_flag = _extract_unit_and_flag_from_between(between, explicit_flag)
        unit, explicit_flag, remaining = _consume_trailing_unit_and_flag(s[om.end() :], unit, explicit_flag)
        if op in ("<", "<=", "≤"):
            return unit, None, bound, f"{op}{bound_str}", explicit_flag, remaining
        return unit, bound, None, f"{op}{bound_str}", explicit_flag, remaining

    # 无参考区间:尝试提取单位与异常标志
    unit, explicit_flag = _extract_unit_and_flag_from_between(" ".join(s.split()[:3]), explicit_flag)
    return unit, None, None, None, explicit_flag, ""


def _pick_best_amount(pattern: re.Pattern[str], text: str, *, prefer_last: bool = False) -> tuple[str, str] | None:
    """从全部匹配中挑出最可信金额:优先非零金额,需要总计时取最后一个(常在单据底部合计栏)。"""
    matches = list(pattern.finditer(text))
    if not matches:
        return None
    non_zero = [m for m in matches if (_yuan_decimal(m.group(1)) or Decimal(0)) > 0]
    pool = non_zero or matches
    chosen = pool[-1] if prefer_last else pool[0]
    return _clean_yuan(chosen.group(1)), chosen.group(0)


def _decimal_str(d: Decimal) -> str:
    return str(d.quantize(Decimal("0.01")))


def _extract_expense(text: str) -> tuple[dict, str] | None:
    """按全国财政医疗票据两大平衡关系提取并交叉补全：
    金额合计 = 统筹 + 其他支付 + 个人账户 + 现金；个人承担（自付 + 自费） = 个人账户 + 现金。
    """
    total_pick = _pick_best_amount(_TOTAL_PRIMARY_RE, text, prefer_last=True) or _pick_best_amount(
        _TOTAL_RE, text, prefer_last=True
    )
    ins_pick = _pick_best_amount(_INSURANCE_RE, text, prefer_last=True)
    other_raw = _pick_best_amount(_OTHER_INSURANCE_RE, text, prefer_last=True)
    other_pick = other_raw if (other_raw and (not ins_pick or other_raw[1] != ins_pick[1])) else None
    zifu_pick = _pick_best_amount(_SELF_ZIFU_RE, text, prefer_last=True)
    fee_pick = _pick_best_amount(_SELF_FEE_RE, text, prefer_last=True)
    self_pick = _pick_best_amount(_SELF_PAY_RE, text, prefer_last=True)
    account_pick = _pick_best_amount(_ACCOUNT_PAY_RE, text, prefer_last=True)
    cash_pick = _pick_best_amount(_CASH_PAY_RE, text, prefer_last=True)

    ins_str = ins_pick[0] if ins_pick else None
    d_ins_base = _yuan_decimal(ins_pick[0]) if ins_pick else None
    d_ins_other = _yuan_decimal(other_pick[0]) if other_pick else None
    if d_ins_base is not None and d_ins_other is not None:
        ins_str = _decimal_str(d_ins_base + d_ins_other)
    elif ins_str is None and other_pick:
        ins_str = other_pick[0]

    self_str: str | None = None
    d_zifu = _yuan_decimal(zifu_pick[0]) if zifu_pick else None
    d_fee = _yuan_decimal(fee_pick[0]) if fee_pick else None
    d_acc = _yuan_decimal(account_pick[0]) if account_pick else None
    d_cash = _yuan_decimal(cash_pick[0]) if cash_pick else None
    if d_zifu is not None and d_fee is not None:
        self_str = _decimal_str(d_zifu + d_fee)
    elif self_pick:
        self_str = self_pick[0]
    elif d_acc is not None and d_cash is not None:
        self_str = _decimal_str(d_acc + d_cash)
    elif account_pick:
        self_str = account_pick[0]
    elif cash_pick:
        self_str = cash_pick[0]

    total_str = total_pick[0] if total_pick else None
    if total_str is None:
        d_self = _yuan_decimal(self_str)
        d_ins = _yuan_decimal(ins_str)
        if d_self is not None and d_ins is not None:
            total_str = _decimal_str(d_self + d_ins)
        elif d_self is not None and d_self > 0:
            total_str = self_str
        elif d_ins is not None and d_ins > 0:
            total_str = ins_str
        else:
            return None

    d_total = _yuan_decimal(total_str)
    d_ins_val = _yuan_decimal(ins_str)
    if self_str is None and d_total is not None and d_ins_val is not None and d_total >= d_ins_val:
        self_str = _decimal_str(d_total - d_ins_val)
    if ins_str is None and d_total is not None:
        d_self_final = _yuan_decimal(self_str)
        if d_self_final is not None and d_total > d_self_final:
            ins_str = _decimal_str(d_total - d_self_final)

    value: dict = {"amount_yuan": total_str}
    if self_str is not None:
        value["self_pay_yuan"] = self_str
    if ins_str is not None:
        value["insurance_paid_yuan"] = ins_str
    snippets = [
        p[1]
        for p in (total_pick, ins_pick, other_pick, zifu_pick or self_pick, fee_pick, account_pick, cash_pick)
        if p is not None
    ]
    return value, "; ".join(snippets)


def _extract_action_items(text: str, base_date_iso: str | None) -> list[tuple[dict, str]]:
    """提取医嘱/出院小结/检查报告中的复查/随访待办,结合单据日期推算截止日。"""
    base_dt = None
    if base_date_iso:
        try:
            base_dt = datetime.fromisoformat(base_date_iso)
        except ValueError:
            base_dt = None

    items: list[tuple[dict, str]] = []
    seen_titles: set[str] = set()
    disclaimer_words = ("如有疑问", "有疑问", "有异议", "对本标本", "本标本负责", "仅对本次", "结果仅对", "免责")

    for m in _RELATIVE_TODO_RE.finditer(text):
        prefix_ctx = text[max(0, m.start() - 24) : m.start()]
        if any(w in prefix_ctx for w in disclaimer_words):
            continue
        raw_num = m.group("num")
        unit = m.group("unit")
        action = m.group("action").strip(" ，,、:：")
        if not action or len(action) < 2:
            continue
        title = f"{raw_num}{unit}后{action}" if not action.startswith(raw_num) else action
        if title in seen_titles:
            continue
        seen_titles.add(title)

        due_iso = None
        if base_dt is not None:
            days = 0
            if raw_num == "半":
                days = 15 if "月" in unit else (180 if unit == "年" else 3)
            else:
                n = int(raw_num) if raw_num.isdigit() else _CN_NUM.get(raw_num, 0)
                if n > 0:
                    if unit in ("天", "日"):
                        days = n
                    elif unit in ("周", "星期"):
                        days = n * 7
                    elif unit in ("个月", "月"):
                        days = n * 30
                    elif unit == "年":
                        days = n * 365
            if days > 0:
                due_iso = (base_dt + timedelta(days=days)).date().isoformat()
        action_type = "exam" if "复查" in action else "followup"
        items.append(
            ({"title": title[:60], "action_type": action_type, "due_date": due_iso}, m.group(0).strip())
        )

    for m in _DATED_TODO_RE.finditer(text):
        iso = _parse_date_match(m)
        action = m.group("action").strip(" ，,、:：")
        if not iso or not action or action in seen_titles:
            continue
        seen_titles.add(action)
        action_type = "exam" if "复查" in action else ("document" if "取报告" in action else "followup")
        items.append(({"title": action[:60], "action_type": action_type, "due_date": iso}, m.group(0).strip()))

    return items


_ORPHAN_VALUE_LINE_RE = re.compile(r"^([-+]?\d+(?:[.,]\d+)?)\s*(?:([a-zA-Zμµ%/][a-zA-Zμµ/%\.\^°*×²⁹0-9\]\[“\"()]*)|[<>≤≥])")


def _merge_orphan_label_lines(raw_lines: list[str]) -> list[str]:
    """安全合并被表格行高错位拆开的「孤儿项目名行 + 下一行数值单位行」:
    仅当项目名命中标准指标词典,且下一行以数值开头、单位与该指标常用单位兼容时才合并,防止跨指标错配。
    """
    out: list[str] = []
    i = 0
    while i < len(raw_lines):
        current = raw_lines[i].strip()
        if (
            2 <= len(current) <= 26
            and not re.search(r"\d", current)
            and not current.endswith((":", "："))
            and not is_noise_lab_name(current)
            and i + 1 < len(raw_lines)
        ):
            seed = match_indicator_seed(None, current)
            nxt = raw_lines[i + 1].strip()
            vm = _ORPHAN_VALUE_LINE_RE.match(nxt) if seed else None
            if seed and vm:
                unit_token = vm.group(2) or ""
                normalized = (normalize_ocr_unit(unit_token, seed["canonical"]) or "").lower() if unit_token else ""
                units = [u.lower() for u in (seed.get("units") or [])]
                if not unit_token or not units or normalized in units:
                    out.append(f"{current} {nxt}")
                    i += 2
                    continue
        out.append(current)
        i += 1
    return out


class RuleBasedMedicalAnalysisAdapter:
    provider_name = "rule"

    def healthcheck(self) -> bool:
        return True

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult:
        run_id = str(uuid.uuid4())
        text = document.ocr_text or ""
        if not text.strip():
            return AnalysisResult(
                run_id=run_id,
                provider=self.provider_name,
                provider_version=PROVIDER_VERSION,
                status="failed",
                error_code="no_ocr_text",
                warnings=["没有可用 OCR 文本,跳过规则分析;可手工整理或稍后重试。"],
            )

        candidates: list[Candidate] = []
        detected_type = _detect_doc_type(text)
        current_doc_type = detected_type[0] if detected_type else None
        effective_doc_type = current_doc_type or (
            _detect_text_body_hint_kind(text) if detected_type is None else None
        )
        if detected_type is not None:
            doc_type, snippet = detected_type
            candidates.append(
                Candidate(
                    kind="document_type",
                    value={"document_type": doc_type},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=snippet),
                )
            )

        detected_date = _extract_doc_date(text)
        doc_date_iso = detected_date[0] if detected_date else None
        if detected_date is not None:
            iso_date, snippet = detected_date
            candidates.append(
                Candidate(
                    kind="date",
                    value={"date": iso_date},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=snippet),
                )
            )

        m = _HOSPITAL_RE.search(text)
        if m:
            candidates.append(
                Candidate(
                    kind="hospital",
                    value={"hospital": m.group(1)},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=m.group(0)),
                )
            )

        seen_obs_keys: set[str] = set()

        # 血压专用提取(如 血压 138/86 mmHg → 收缩压 138 + 舒张压 86)
        for bpm in _BP_RE.finditer(text):
            sbp, dbp = int(bpm.group(1)), int(bpm.group(2))
            if not (60 <= sbp <= 260 and 30 <= dbp <= 160 and sbp > dbp):
                continue
            for cname, val, lo, hi, loinc in (
                ("收缩压", float(sbp), 90.0, 140.0, "8480-6"),
                ("舒张压", float(dbp), 60.0, 90.0, "8462-4"),
            ):
                key = f"num|{cname}|{val}|mmHg"
                if key in seen_obs_keys:
                    continue
                seen_obs_keys.add(key)
                flag = "↑" if val >= hi else ("↓" if val < lo else None)
                candidates.append(
                    Candidate(
                        kind="observation",
                        value={
                            "name": cname,
                            "canonical_name": cname,
                            "raw_name": cname,
                            "value_numeric": val,
                            "unit": "mmHg",
                            "reference_low": lo,
                            "reference_high": hi,
                            "reference_text": f"{int(lo)}-{int(hi)}",
                            "loinc": loinc,
                            **({"flag": flag} if flag else {}),
                        },
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        confidence=0.65,
                        source=SourceSpan(snippet=bpm.group(0)),
                    )
                )

        has_history_col = _HISTORY_COLUMN_RE.search(text) is not None
        for line in _merge_orphan_label_lines(text.splitlines()):
            if len(line) < 4 or len(line) > 320:
                continue

            # 循环切分同一行:支持左右双栏化验单在同一物理行拼出多个「项目+结果+参考值」
            segment = line
            while segment:
                segment = segment.lstrip()
                head = _LAB_HEAD_RE.match(segment) or _EN_LAB_HEAD_RE.match(segment)
                if not head:
                    break
                code1 = (head.groupdict().get("code") or "").strip()
                code2 = (head.groupdict().get("code2") or "").strip()
                pre_flag = None
                if code2 in _FLAG_ONLY_TOKENS:
                    if code2 in _HIGH_FLAGS:
                        pre_flag = "↑"
                    elif code2 in _LOW_FLAGS:
                        pre_flag = "↓"
                    code = code1
                else:
                    code = code1 or code2
                cname = (head.groupdict().get("name1") or head.groupdict().get("name2") or code).strip()
                tf = _TRAILING_NAME_FLAG_RE.search(cname)
                if tf:
                    f = tf.group(1)
                    if f in _HIGH_FLAGS:
                        pre_flag = pre_flag or "↑"
                    elif f in _LOW_FLAGS:
                        pre_flag = pre_flag or "↓"
                    cname = _TRAILING_NAME_FLAG_RE.sub("", cname)
                if code1 and cname != code1:
                    raw_label = f"{code1} {cname}".strip()
                elif code2 and code2 not in _FLAG_ONLY_TOKENS:
                    raw_label = f"{cname} {code2}".strip()
                else:
                    raw_label = cname
                lower_name = cname.lower()
                rest = head.group("rest") or ""
                unit_raw, ref_low, ref_high, ref_text, flag, remaining = _parse_rest_for_unit_and_ref(
                    rest, has_history_column=has_history_col, initial_flag=pre_flag
                )
                segment = remaining

                seed = match_indicator_seed(code or None, cname, unit=unit_raw)
                if seed is None and (
                    cname in _NOISE_NAMES
                    or lower_name in _VITAL_NAMES
                    or is_noise_lab_name(cname)
                    or cname.endswith(_DRUG_SUFFIXES)
                ):
                    continue

                val_num = float(head.group("val").replace(",", "."))
                ineq = head.group("ineq") or ""
                has_ref = ref_low is not None or ref_high is not None

                if not (unit_raw or has_ref):
                    continue
                if effective_doc_type != "lab_report" and not has_ref and seed is None:
                    continue

                canonical_name = seed["canonical"] if seed else cname
                if canonical_name in ("身高", "体重", "腰围") and effective_doc_type in ("prescription", "invoice", "guidance"):
                    continue
                unit = normalize_ocr_unit(unit_raw, canonical_name)
                if not unit and seed and len(seed.get("units") or []) == 1:
                    unit = seed["units"][0]
                if has_ref:
                    if ref_high is not None and val_num > ref_high:
                        flag = "↑"
                    elif ref_low is not None and val_num < ref_low:
                        flag = "↓"
                    elif flag in ("+", "1", "I", "l", "|", "!"):
                        flag = None
                dedup_key = f"num|{canonical_name}|{val_num}|{unit or ''}"
                if dedup_key in seen_obs_keys:
                    continue
                seen_obs_keys.add(dedup_key)
                value: dict = {
                    "name": raw_label,
                    "canonical_name": canonical_name,
                    "raw_name": raw_label,
                    "value_numeric": val_num,
                    "unit": unit,
                    "reference_low": ref_low,
                    "reference_high": ref_high,
                    "reference_text": ref_text,
                }
                if ineq:
                    value["value_text"] = f"{ineq}{head.group('val')}"
                if flag:
                    value["flag"] = flag
                if seed and seed.get("loinc"):
                    value["loinc"] = seed["loinc"]
                candidates.append(
                    Candidate(
                        kind="observation",
                        value=value,
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        confidence=0.5,
                        source=SourceSpan(snippet=head.group(0)[:120]),
                    )
                )

            # 定性检验结果(如 尿蛋白 阴性 / 乙肝表面抗原 阳性(+))
            for qm in _QUAL_OBS_RE.finditer(line):
                name = qm.group("name").strip()
                val = qm.group("val").strip()
                ref = (qm.group("ref") or "").strip() or None
                if name in _NOISE_NAMES or name.lower() in _VITAL_NAMES or is_noise_lab_name(name):
                    continue
                has_han = re.search(r"[一-龥]", name) is not None
                seed = match_indicator_seed(None if has_han else name, name)
                if seed is None:
                    if name in _NON_LAB_ANATOMY_NAMES:
                        continue
                    if val in ("正常", "异常") and effective_doc_type != "lab_report":
                        continue
                if not has_han and seed is None:
                    if val not in _CHINESE_QUAL_VALUES or not _matches_pathogen_abbrev(name):
                        continue
                canonical_q = seed["canonical"] if seed else name
                dedup_key = f"qual|{canonical_q}|{val}"
                if dedup_key in seen_obs_keys:
                    continue
                seen_obs_keys.add(dedup_key)
                candidates.append(
                    Candidate(
                        kind="observation",
                        value={
                            "name": canonical_q,
                            "raw_name": name,
                            "value_numeric": None,
                            "value_text": val,
                            "unit": None,
                            "reference_low": None,
                            "reference_high": None,
                            "reference_text": ref,
                            **({"loinc": seed["loinc"]} if seed and seed.get("loinc") else {}),
                        },
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        confidence=0.45,
                        source=SourceSpan(snippet=qm.group(0)),
                    )
                )

        extracted_exp = _extract_expense(text)
        if extracted_exp is not None:
            expense_value, snippet = extracted_exp
            candidates.append(
                Candidate(
                    kind="expense",
                    value=expense_value,
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.6,
                    source=SourceSpan(snippet=snippet),
                )
            )

        # 诊断 / 超声提示 / 影像印象 / 体检结论
        seen_conds: set[str] = set()
        for dm in _DIAGNOSIS_RE.finditer(text):
            body = dm.group(1)
            # 仅剥离行首或空白/分号后的列表序号（如「1. 高血压」），避免把「甲状腺结节1.2cm」误拆成两段
            cleaned = re.sub(r"(?m)(?:^|(?<=[\s；;，,、]))\d+\s*[\.、](?!\d)", ";", body)
            if ";" not in cleaned and "；" not in cleaned and re.search(r"^\d+\s*[一-龥]", cleaned) and re.search(r"\s+\d+\s*[一-龥]", cleaned):
                cleaned = re.sub(r"(?:^|(?<=\s))\d+\s*(?=[一-龥])", ";", cleaned)
            for part in re.split(r"[;；,，、。]", cleaned):
                name = part.strip()
                if 2 <= len(name) <= 28 and name not in seen_conds and not is_noise_lab_name(name):
                    seen_conds.add(name)
                    candidates.append(
                        Candidate(
                            kind="condition_link",
                            value={"name": name},
                            provider=self.provider_name,
                            provider_version=PROVIDER_VERSION,
                            confidence=0.5,
                            source=SourceSpan(snippet=body[:120]),
                        )
                    )

        # 复查 / 随访待办
        for todo_val, snippet in _extract_action_items(text, doc_date_iso):
            candidates.append(
                Candidate(
                    kind="action_item",
                    value=todo_val,
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.55,
                    source=SourceSpan(snippet=snippet[:120]),
                )
            )

        if detected_type is None:
            non_vital_obs = [
                c.value for c in candidates
                if c.kind == "observation"
                and (c.value.get("canonical_name") or c.value.get("name") or "") not in _NON_LAB_VITAL_NAMES
            ]
            obs_with_ref = sum(
                1 for v in non_vital_obs
                if v.get("reference_low") is not None or v.get("reference_high") is not None
            )
            med_count = sum(1 for c in candidates if c.kind == "medication")
            fallback = _detect_body_fallback_doc_type(
                text, observation_count=len(non_vital_obs), observations_with_ref=obs_with_ref, medication_count=med_count
            )
            if fallback is not None:
                doc_type, snippet = fallback
                candidates.insert(
                    0,
                    Candidate(
                        kind="document_type",
                        value={"document_type": doc_type},
                        provider="rule_body",
                        provider_version=PROVIDER_VERSION,
                        source=SourceSpan(snippet=snippet),
                    ),
                )

        return AnalysisResult(
            run_id=run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="success",
            candidates=candidates,
        )

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        return AnalysisResult(
            run_id=analysis_run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="failed",
            error_code="use_analysis_runs_table",
        )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.get_analysis_result(analysis_run_id)

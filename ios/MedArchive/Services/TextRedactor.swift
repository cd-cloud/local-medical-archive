import Foundation

/// Best-effort redaction; the user must review the editable preview before sharing.
enum TextRedactor {
    private static func replaceRegex(_ pattern: String, in text: String, template: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return rx.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// 脱敏规则:隐藏患者姓名、18位身份证号、手机号、>=7位的病历号/条码号/票据号;
    /// 保留日期、医院、科室、指标名、数值、单位、参考区间与费用金额。
    static func deidentify(_ text: String) -> String {
        var s = text
        // 1. 身份证(18位)：使用数字边界而非 \b，兼容中文或英文字母紧邻（如 身份证号1101... / ID1101...）
        s = replaceRegex(#"(?i)(?<!\d)\d{17}[\dX](?!\d)"#, in: s, template: "[证件号已隐藏]")
        // 2. 手机号：数字边界，兼容 手机138... / TEL138... 等紧邻写法
        s = replaceRegex(#"(?<!\d)1[3-9]\d{9}(?!\d)"#, in: s, template: "[电话已隐藏]")
        // Conservatively mask labeled name/address fields, including English and long names.
        // Use horizontal whitespace [ \t] only so empty label lines ("姓名：\n空腹血糖") never consume the next line,
        // and [ \t]*$ tolerates trailing spaces before a line break.
        s = replaceRegex(
            #"(?im)((?:患者姓名|病人姓名|姓名|患者|patient(?: name)?|name|住址|地址|address)[ \t]*[:：][ \t]*)[^\r\n]+?(?=[ \t]+(?:患者姓名|病人姓名|姓名|患者|性别|年龄|门诊|住院|电话|身份证|报告|科室|医院|gender|age|sex|id|date)[ \t]*[:：/]|[ \t]*$)"#,
            in: s, template: "$1[请核对已隐藏内容]"
        )
        // 无冒号「姓名 张三 性别 女 …」只隐藏姓名本身，后续性别/日期/科室等临床信息保留；
        // (?m) 保证多行 OCR 中 $ 匹配行尾而非整篇末尾，(?i) 兼容英文标签大小写，{2,12} 兼容少数民族长姓名
        s = replaceRegex(
            #"(?im)((?:患者姓名|病人姓名|姓名|patient(?: name)?|name)[ \t]+)(?:[\p{Han}·]{2,12}|[A-Za-z][A-Za-z .]{1,39}?)(?=[ \t]*(?:性别|年龄|门诊|住院|电话|身份证|报告|科室|医院|出生|住址|患者|标本|gender|age|sex|id|date)[ \t]*[:：]?|[ \t]*$)"#,
            in: s, template: "$1[姓名已隐藏]"
        )
        s = replaceRegex(#"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, in: s, template: "[邮箱已隐藏]")
        // 4. >=7位的长数字编号(病历号/门诊号/条码号/发票号码等),但保留8位有效日期(如 20230320)
        s = replaceRegex(
            #"(?<![\d])(?!(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?![\d]))\d{7,}"#,
            in: s,
            template: "[编号已隐藏]"
        )
        return s
    }

}

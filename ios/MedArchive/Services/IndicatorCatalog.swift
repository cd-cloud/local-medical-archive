import Foundation

struct IndicatorSeed: Codable, Sendable {
    let category: String
    let canonical: String
    let aliases: [String]
    let units: [String]
    let loinc: String?
}

enum IndicatorCatalog {
    /// 优先从与桌面端共享的 indicators.json 加载,确保双端指标词典单一数据源;
    /// 若运行在无主 Bundle 资源的纯单元测试上下文,则回退内置副本。
    static let defaults: [IndicatorSeed] = loadFromBundle() ?? fallbackDefaults

    private static func loadFromBundle() -> [IndicatorSeed]? {
        let bundles = [Bundle.main] + Bundle.allBundles
        for bundle in bundles {
            if let url = bundle.url(forResource: "indicators", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let parsed = try? JSONDecoder().decode([IndicatorSeed].self, from: data),
               !parsed.isEmpty {
                return parsed
            }
        }
        return nil
    }

    private static let fallbackDefaults: [IndicatorSeed] = [
        .init(category: "血常规", canonical: "白细胞计数", aliases: ["WBC", "白细胞", "白细胞数"], units: ["10^9/L"], loinc: "6690-2"),
        .init(category: "血常规", canonical: "红细胞计数", aliases: ["RBC", "红细胞", "红细胞数"], units: ["10^12/L"], loinc: "789-8"),
        .init(category: "血常规", canonical: "血红蛋白", aliases: ["Hb", "HGB", "血色素", "血红蛋白测定"], units: ["g/L"], loinc: "718-7"),
        .init(category: "血常规", canonical: "血小板计数", aliases: ["PLT", "血小板", "血小板数"], units: ["10^9/L"], loinc: "777-3"),
        .init(category: "血常规", canonical: "中性粒细胞百分比", aliases: ["NEUT%", "NEUT", "中性粒细胞比率", "中性粒细胞比值"], units: ["%"], loinc: "770-8"),
        .init(category: "血常规", canonical: "淋巴细胞百分比", aliases: ["LYMPH%", "LYM%", "LYMPH%Y", "淋巴细胞比率", "淋巴细胞比值"], units: ["%"], loinc: "736-9"),
        .init(category: "血常规", canonical: "单核细胞百分比", aliases: ["MONO%", "MON%", "单核细胞比率", "单核细胞比值"], units: ["%"], loinc: "5905-5"),
        .init(category: "血常规", canonical: "嗜酸性粒细胞百分比", aliases: ["EO%", "EOS%", "嗜酸性粒细胞比率", "嗜酸性粒细胞比值"], units: ["%"], loinc: "713-8"),
        .init(category: "血常规", canonical: "嗜碱性粒细胞百分比", aliases: ["BASO%", "BA%", "嗜碱性粒细胞比率", "嗜碱性粒细胞比值"], units: ["%"], loinc: "706-2"),
        .init(category: "血常规", canonical: "中性粒细胞计数", aliases: ["NEUT#", "中性粒细胞数", "中性粒细胞绝对值"], units: ["10^9/L"], loinc: "751-8"),
        .init(category: "血常规", canonical: "淋巴细胞计数", aliases: ["LYMPH#", "LYM#", "淋巴细胞数", "淋巴细胞绝对值"], units: ["10^9/L"], loinc: "731-0"),
        .init(category: "血常规", canonical: "单核细胞计数", aliases: ["MO#", "MONO#", "MON#", "单核细胞数", "单核细胞绝对值"], units: ["10^9/L"], loinc: "742-7"),
        .init(category: "血常规", canonical: "嗜酸性粒细胞计数", aliases: ["EO#", "EOS#", "嗜酸性粒细胞数", "嗜酸性粒细胞绝对值"], units: ["10^9/L"], loinc: "711-2"),
        .init(category: "血常规", canonical: "嗜碱性粒细胞计数", aliases: ["BASO#", "BA#", "嗜碱性粒细胞数", "嗜碱性粒细胞绝对值"], units: ["10^9/L"], loinc: "704-7"),
        .init(category: "血常规", canonical: "红细胞压积", aliases: ["HCT", "红细胞比容", "红细胞比积"], units: ["%"], loinc: "4544-3"),
        .init(category: "血常规", canonical: "平均红细胞体积", aliases: ["MCV"], units: ["fL"], loinc: "787-2"),
        .init(category: "血常规", canonical: "平均红细胞血红蛋白量", aliases: ["MCH"], units: ["pg"], loinc: "785-6"),
        .init(category: "血常规", canonical: "平均红细胞血红蛋白浓度", aliases: ["MCHC"], units: ["g/L"], loinc: "786-4"),
        .init(category: "血常规", canonical: "红细胞体积分布宽度CV", aliases: ["RDW-CV", "RDW"], units: ["%"], loinc: "788-0"),
        .init(category: "血常规", canonical: "红细胞体积分布宽度SD", aliases: ["RDW-SD"], units: ["fL"], loinc: "21000-5"),
        .init(category: "血常规", canonical: "平均血小板体积", aliases: ["MPV"], units: ["fL"], loinc: "32623-1"),
        .init(category: "血常规", canonical: "血小板体积分布宽度", aliases: ["PDW"], units: ["fL"], loinc: "32207-3"),
        .init(category: "血常规", canonical: "血小板比积", aliases: ["PCT", "血小板压积"], units: ["%"], loinc: nil),
        .init(category: "血常规", canonical: "血小板大细胞率", aliases: ["P-LCR", "PLCR"], units: ["%"], loinc: nil),
        .init(category: "炎症指标", canonical: "C反应蛋白", aliases: ["CRP", "反应蛋白", "超敏C反应蛋白", "hs-CRP"], units: ["mg/L"], loinc: "1988-5"),
        .init(category: "肝功能", canonical: "丙氨酸氨基转移酶", aliases: ["ALT", "谷丙转氨酶"], units: ["U/L"], loinc: "1742-6"),
        .init(category: "肝功能", canonical: "天门冬氨酸氨基转移酶", aliases: ["AST", "谷草转氨酶"], units: ["U/L"], loinc: "1920-8"),
        .init(category: "肝功能", canonical: "总胆红素", aliases: ["TBIL", "胆红素"], units: ["umol/L"], loinc: "1975-2"),
        .init(category: "肝功能", canonical: "白蛋白", aliases: ["ALB"], units: ["g/L"], loinc: "1751-7"),
        .init(category: "肾功能", canonical: "肌酐", aliases: ["Cr", "CREA", "血肌酐"], units: ["umol/L"], loinc: "14682-9"),
        .init(category: "肾功能", canonical: "尿素氮", aliases: ["BUN", "尿素"], units: ["mmol/L"], loinc: "22664-7"),
        .init(category: "肾功能", canonical: "尿酸", aliases: ["UA"], units: ["umol/L"], loinc: "14933-6"),
        .init(category: "肾功能", canonical: "估算肾小球滤过率", aliases: ["eGFR", "肾小球滤过率"], units: ["mL/min/1.73m^2"], loinc: "33914-3"),
        .init(category: "电解质", canonical: "钾", aliases: ["K", "血钾"], units: ["mmol/L"], loinc: "2823-3"),
        .init(category: "电解质", canonical: "钠", aliases: ["Na", "血钠"], units: ["mmol/L"], loinc: "2951-2"),
        .init(category: "电解质", canonical: "氯", aliases: ["Cl", "血氯"], units: ["mmol/L"], loinc: "2075-0"),
        .init(category: "电解质", canonical: "钙", aliases: ["Ca", "血钙"], units: ["mmol/L"], loinc: "17861-6"),
        .init(category: "血糖", canonical: "空腹血糖", aliases: ["GLU", "血糖", "FPG"], units: ["mmol/L"], loinc: "14749-6"),
        .init(category: "血糖", canonical: "糖化血红蛋白", aliases: ["HbA1c"], units: ["%"], loinc: "4548-4"),
        .init(category: "血脂", canonical: "总胆固醇", aliases: ["TC", "CHOL"], units: ["mmol/L"], loinc: "14647-2"),
        .init(category: "血脂", canonical: "甘油三酯", aliases: ["TG"], units: ["mmol/L"], loinc: "14927-8"),
        .init(category: "血脂", canonical: "低密度脂蛋白胆固醇", aliases: ["LDL-C", "低密度脂蛋白"], units: ["mmol/L"], loinc: "22748-8"),
        .init(category: "血脂", canonical: "高密度脂蛋白胆固醇", aliases: ["HDL-C", "高密度脂蛋白"], units: ["mmol/L"], loinc: "14646-4"),
        .init(category: "甲状腺功能", canonical: "促甲状腺激素", aliases: ["TSH"], units: ["mIU/L", "mU/L", "uIU/mL"], loinc: "3016-3"),
        .init(category: "甲状腺功能", canonical: "游离甲状腺素", aliases: ["FT4"], units: ["pmol/L"], loinc: "3024-7"),
        .init(category: "甲状腺功能", canonical: "游离三碘甲状腺原氨酸", aliases: ["FT3"], units: ["pmol/L"], loinc: "3053-6"),
    ]
}

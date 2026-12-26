import Foundation

enum EncounterQuickPhrases {
    static let generalCare = ["需复诊", "正常", "有异常", "吃药"]
    static let examResult = ["正常", "有异常", "需复诊", "偏高", "偏低", "未见异常"]
    static let checkupType = ["入职体检", "常规体检", "妇科体检", "父母体检", "孕前体检"]
    static let checkupResult = ["正常", "有异常", "需复诊"]

    private static let deptExtras: [(keys: [String], phrases: [String])] = [
        (["内分泌", "糖尿"], ["血糖偏高", "血糖稳定", "调降糖药"]),
        (["心内", "心血管"], ["血压偏高", "血压稳定", "调降压药"]),
        (["消化", "胃肠"], ["胃部不适", "腹痛缓解", "复查胃镜"]),
        (["呼吸", "胸内"], ["咳嗽", "咳痰", "胸闷缓解"]),
        (["骨科", "关节", "脊柱"], ["疼痛缓解", "骨伤复查", "理疗"]),
        (["妇产", "妇科", "产科"], ["产检正常", "妇科复查", "B超复查"]),
        (["儿科"], ["发热", "咳嗽好转", "儿科复诊"]),
        (["皮肤"], ["皮疹", "瘙痒", "外用药膏"]),
        (["眼科"], ["视力复查", "干眼", "滴眼药水"]),
        (["口腔"], ["拔牙复查", "牙龈发炎", "口腔复查"]),
    ]

    static func carePhrases(kind: EncounterKind, department: String) -> [String] {
        var list = generalCare
        let dept = department.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dept.isEmpty, let match = deptExtras.first(where: { row in row.keys.contains { dept.localizedCaseInsensitiveContains($0) } }) {
            list.append(contentsOf: match.phrases)
        } else {
            switch kind {
            case .emergency: list.append("急诊留观")
            case .inpatient: list.append("出院带药")
            default: break
            }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    private static let separators = CharacterSet(charactersIn: "、，,;；/\n")

    static func hasPhrase(_ phrase: String, in text: String) -> Bool {
        text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .contains(phrase)
    }

    /// 多事实并列短语的开关式填入（顿号分隔；再点同一短语移除该短语，保留其他内容）
    static func togglePhrase(_ phrase: String, in text: String, separator: String = "、") -> String {
        var parts = text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.contains(phrase) {
            parts.removeAll { $0 == phrase }
        } else {
            parts.append(phrase)
        }
        return parts.joined(separator: separator)
    }

    /// 互斥状态（结果结论、体检类型）单选切换：点别的替换，再点同一个清空
    static func singleSelectPhrase(_ phrase: String, in text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines) == phrase ? "" : phrase
    }
}

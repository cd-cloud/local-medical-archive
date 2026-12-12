import Foundation

/// 检验结果异常判定统一口径：
/// 数值超出参考区间（↑/↓），或文字结果提示异常（!）；
/// 判定文字结果时先排除「未见明显异常 / 无异常 / 正常 / 阴性 / 未检出」，避免把正常描述误标红。
enum ObservationAbnormality {
    /// 尿常规/便常规等定性加号结果：+、++、(+)、（++）、1+～4+、+-（弱阳/微量）、± 均需提示关注；- / (-) 为阴性正常
    private static let positiveSymbolRegex = try? NSRegularExpression(
        pattern: #"^(?:\([+＋]{1,4}\)|（[+＋]{1,4}）|[+＋]{1,4}|[1-4][+＋]|[+＋][-－]|±)$"#
    )

    static func isAbnormalText(_ raw: String?) -> Bool {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        // 按分句判定：先剔除明确正常的短语，再检查剩余部分是否仍有阳性/异常/检出/偏高等提示；
        // 既排除「未见明显异常 / 无异常 / 正常 / 阴性 / 未检出」，又不会因前半句正常而漏掉后半句「但局部阳性」。
        let normalPhrases = ["未见明显异常", "未见异常", "无明显异常", "无异常", "正常", "阴性", "未检出", "未见阳性"]
        let clauses = t.components(separatedBy: CharacterSet(charactersIn: "，,；;。\n"))
        for clauseRaw in clauses {
            var clause = clauseRaw.trimmingCharacters(in: .whitespaces)
            if clause.isEmpty { continue }
            for phrase in normalPhrases {
                clause = clause.replacingOccurrences(of: phrase, with: "")
            }
            clause = clause.trimmingCharacters(in: .whitespaces)
            if clause.isEmpty { continue }
            if clause.contains("阳性") || clause.contains("异常") || clause.contains("检出")
                || clause.contains("偏高") || clause.contains("偏低")
                || clause.contains("增高") || clause.contains("降低") {
                return true
            }
            if let rx = positiveSymbolRegex,
               rx.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)) != nil {
                return true
            }
        }
        return false
    }

    static func flag(
        valueNumeric: Double?, valueText: String?,
        referenceLow: Double?, referenceHigh: Double?,
        explicitFlag: String? = nil
    ) -> String? {
        if explicitFlag == "↑" || explicitFlag == "↓" { return explicitFlag }
        if let v = valueNumeric {
            if let high = referenceHigh, v > high { return "↑" }
            if let low = referenceLow, v < low { return "↓" }
            return nil
        }
        return isAbnormalText(valueText) ? "!" : nil
    }

    static func isAbnormal(
        valueNumeric: Double?, valueText: String?,
        referenceLow: Double?, referenceHigh: Double?,
        explicitFlag: String? = nil
    ) -> Bool {
        flag(valueNumeric: valueNumeric, valueText: valueText,
             referenceLow: referenceLow, referenceHigh: referenceHigh, explicitFlag: explicitFlag) != nil
    }

    static func isAbnormal(_ cand: ParsedCandidate) -> Bool {
        guard cand.kind == .observation else { return false }
        return isAbnormal(
            valueNumeric: cand.valueNumeric, valueText: cand.valueText,
            referenceLow: cand.referenceLow, referenceHigh: cand.referenceHigh,
            explicitFlag: cand.flag
        )
    }

    static func isAbnormal(_ obs: ObservationRecord) -> Bool {
        isAbnormal(
            valueNumeric: obs.valueNumeric, valueText: obs.valueText,
            referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
        )
    }
}

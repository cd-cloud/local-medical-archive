import Foundation

struct DocumentTitleSuggestion: Equatable, Sendable {
    let title: String?
    let kind: DocumentKind?
}

enum DocumentTitleIndex {
    struct IndexEntry: Sendable {
        let title: String
        let kind: DocumentKind
        let strong: [String]
        let normal: [String]
    }

    static let entries: [IndexEntry] = [
        IndexEntry(title: "报销结算单", kind: .reimbursement,
                   strong: ["理赔通知书", "保险理赔", "理赔单", "医保结算单", "医保费用结算", "异地就医结算", "医保报销"],
                   normal: ["统筹支付", "医保统筹", "报销比例", "参保人"]),
        IndexEntry(title: "费用清单", kind: .invoice,
                   strong: ["费用清单", "费用明细单", "收费明细清单", "住院费用明细", "门诊费用清单"],
                   normal: ["费用明细", "单价", "数量", "自费金额", "规格"]),
        IndexEntry(title: "缴费发票", kind: .invoice,
                   strong: ["电子发票", "收费票据", "医疗票据", "财政票据", "票据号码", "票据代码", "发票号码", "发票代码", "增值税", "医疗门诊收费票据"],
                   normal: ["缴费凭条", "收费凭条", "门诊收费", "住院收费", "自助缴费", "缴费单", "预交金", "合计金额", "个人自付", "价税合计", "支付凭证"]),
        IndexEntry(title: "病理报告", kind: .pathologyReport,
                   strong: ["病理诊断", "病理报告", "病理检查", "免疫组化", "液基细胞", "活检病理"],
                   normal: ["镜下所见", "病理诊断意见", "组织"]),
        IndexEntry(title: "出院记录", kind: .dischargeSummary,
                   strong: ["出院记录", "出院小结", "出院证明", "住院病案首页", "病案首页"],
                   normal: ["出院诊断", "出院医嘱", "入院情况", "出院情况", "住院经过"]),
        IndexEntry(title: "诊断证明", kind: .dischargeSummary,
                   strong: ["疾病诊断证明", "诊断证明书", "诊断证明"],
                   normal: ["建议休息", "特此证明"]),
        IndexEntry(title: "急诊病历", kind: .emergencyRecord,
                   strong: ["急诊病历", "急诊留观记录", "急诊抢救记录", "急诊记录"],
                   normal: ["就诊时间", "急诊处理"]),
        IndexEntry(title: "门诊病历", kind: .outpatientRecord,
                   strong: ["门诊病历", "门诊诊疗记录", "门诊就诊记录"],
                   normal: ["主诉", "现病史", "既往史", "体格检查"]),
        IndexEntry(title: "开药处方", kind: .prescription,
                   strong: ["处方笺", "处方单", "门诊处方", "急诊处方", "中药处方", "长期医嘱单", "临时医嘱单"],
                   normal: ["医嘱单", "用法用量", "口服", "每日一次", "一日", "次/", "Rp", "药品规格", "医师签名"]),
        IndexEntry(title: "导诊/申请单", kind: .guidance,
                   strong: ["导引单", "导诊单", "分诊单", "检查申请单", "检验申请单"],
                   normal: ["申请单", "预约单", "候诊凭条", "取号凭条", "检查地点", "报到时间"]),
        IndexEntry(title: "CT检查", kind: .imagingReport,
                   strong: ["CT检查", "CT平扫", "CT报告", "CT诊断", "CT增强"],
                   normal: ["CT", "层厚", "平扫", "密度影"]),
        IndexEntry(title: "核磁检查", kind: .imagingReport,
                   strong: ["核磁共振", "磁共振检查", "MRI报告", "MR检查"],
                   normal: ["磁共振", "信号影", "T1WI", "T2WI"]),
        IndexEntry(title: "超声检查", kind: .imagingReport,
                   strong: ["彩超报告", "超声诊断", "超声检查", "B超报告"],
                   normal: ["彩超", "B超", "超声提示", "回声", "结节"]),
        IndexEntry(title: "X光检查", kind: .imagingReport,
                   strong: ["DR报告", "X线检查", "X线诊断", "X光检查"],
                   normal: ["胸片", "数字化摄影", "X线"]),
        IndexEntry(title: "胃镜检查", kind: .imagingReport,
                   strong: ["胃镜报告", "胃镜检查", "电子胃镜"],
                   normal: ["食管黏膜", "胃黏膜", "十二指肠", "贲门"]),
        IndexEntry(title: "肠镜检查", kind: .imagingReport,
                   strong: ["肠镜报告", "肠镜检查", "电子肠镜", "结肠镜"],
                   normal: ["肠道准备", "结肠黏膜", "回盲部"]),
        IndexEntry(title: "心电图", kind: .imagingReport,
                   strong: ["心电图报告", "心电图"],
                   normal: ["窦性心律", "心率", "ST段", "PR间期"]),
        IndexEntry(title: "血常规化验", kind: .labReport,
                   strong: ["血常规", "血细胞分析"],
                   normal: ["白细胞计数", "红细胞计数", "血小板计数", "血红蛋白", "淋巴细胞"]),
        IndexEntry(title: "尿常规化验", kind: .labReport,
                   strong: ["尿常规"],
                   normal: ["尿蛋白", "尿隐血", "尿比重", "尿白细胞", "尿胆原"]),
        IndexEntry(title: "化验单", kind: .labReport,
                   strong: ["检验报告单", "检验报告", "化验单", "化验报告", "检验结果"],
                   normal: ["参考范围", "参考值", "标本类型", "检验项目", "血清", "采样时间", "检测结果"]),
    ]

    private static let suffixKindRules: [(words: [String], kind: DocumentKind)] = [
        (["收费票据", "发票", "费用清单", "费用明细", "结算单", "缴费凭条", "收费凭条", "缴费单"], .invoice),
        (["病理"], .pathologyReport),
        (["出院记录", "出院小结", "出院证明", "入院记录", "诊断证明"], .dischargeSummary),
        (["急诊病历"], .emergencyRecord),
        (["门诊病历", "体检报告"], .outpatientRecord),
        (["处方"], .prescription),
        (["医嘱"], .prescription),
        (["导引", "导诊", "申请单", "预约单"], .guidance),
        (["CT", "核磁", "磁共振", "MRI", "彩超", "超声", "B超", "DR", "X线", "X光", "影像", "胃镜", "肠镜", "内镜", "心电图", "检查报告"], .imagingReport),
        (["检验", "化验", "检测报告"], .labReport),
    ]

    private static let printedTitleSuffixes: [String] = [
        "医疗门诊收费票据", "门诊收费票据", "医疗收费票据", "电子发票", "增值税普通发票", "收费票据", "普通发票",
        "费用清单", "费用明细单", "结算单", "缴费凭条", "收费凭条", "缴费单",
        "健康体检报告", "体检报告",
        "病理诊断报告", "病理报告", "影像诊断报告", "超声诊断报告", "检查报告单", "检查报告",
        "检验报告单", "检验报告", "化验报告单", "化验单", "化验报告", "检测报告单",
        "门诊处方笺", "急诊处方笺", "处方笺", "处方单", "门诊处方", "急诊处方", "中药处方", "医嘱单", "处方",
        "门诊病历", "急诊病历", "出院记录", "出院小结", "出院证明", "入院记录", "诊断证明书", "诊断证明",
        "胃镜报告", "肠镜报告", "CT报告", "DR报告", "心电图报告", "报告单",
        "导引单", "导诊单", "申请单", "预约单",
    ]

    static func suggest(ocrText: String, fallbackKind: DocumentKind? = nil) -> DocumentTitleSuggestion {
        let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return DocumentTitleSuggestion(title: nil, kind: fallbackKind) }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let extracted = extractPrintedTitle(lines: lines, fullText: text) {
            return extracted
        }

        let prefixLines = Set(lines.prefix(8).map { $0.replacingOccurrences(of: " ", with: "") })
        let strongInvoiceSignals = ["票据号码", "票据代码", "电子发票", "收费票据", "发票号码", "发票代码", "价税合计"]
        let hasStrongInvoice = strongInvoiceSignals.contains { text.contains($0) }

        var bestScore = 0
        var bestTitle: String?
        var bestKind: DocumentKind?

        for entry in entries {
            var score = 0
            for kw in entry.strong where text.contains(kw) {
                score += 5
                if prefixLines.contains(where: { $0.contains(kw) }) { score += 3 }
            }
            var normalHits = 0
            for kw in entry.normal where text.contains(kw) {
                normalHits += 1
                score += 2
            }
            if normalHits >= 3 { score += 2 }
            if entry.kind == .prescription && hasStrongInvoice {
                score = Int(Double(score) * 0.25)
            }
            if entry.kind == .invoice && hasStrongInvoice {
                score += 12
            }
            if score > bestScore {
                bestScore = score
                bestTitle = entry.title
                bestKind = entry.kind
            }
        }

        guard bestScore >= 7, let title = bestTitle else {
            return DocumentTitleSuggestion(title: nil, kind: fallbackKind)
        }
        return DocumentTitleSuggestion(title: title, kind: bestKind ?? fallbackKind)
    }

    private static func extractPrintedTitle(lines: [String], fullText: String) -> DocumentTitleSuggestion? {
        let metadataKeywords = ["姓名", "性别", "年龄", "科室", "门诊号", "住院号", "病历号", "就诊号", "身份证", "日期", "条码", "编号", "流水", "医生", "医师", "电话", "手机", "费别", "床号", "病区", "标本", "申请"]

        for raw in lines.prefix(10) {
            var compact = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
            compact = compact.replacingOccurrences(of: "报告単", with: "报告单")
            if compact.count < 2 || compact.count > 30 { continue }
            let pureOrg = compact.hasSuffix("医院") || compact.hasSuffix("卫生院") || compact.hasSuffix("保健院") || compact.hasSuffix("体检中心") || compact.hasSuffix("门诊部")
            if pureOrg && compact.count <= 20 { continue }
            if metadataKeywords.contains(where: { compact.contains($0) }) && (compact.contains("：") || compact.contains(":")) { continue }

            for suffix in printedTitleSuffixes {
                guard let r = compact.range(of: suffix, options: .backwards) else { continue }
                let afterSuffix = compact[r.upperBound...]
                // 后缀之后允许极短括号/编号或无内容，防把正文长句误判为标题行
                if afterSuffix.count > 8 { continue }
                var prefixPart = String(compact[..<r.lowerBound])
                if prefixPart.count > 14 { continue }

                let orgRegex = try? NSRegularExpression(pattern: "^.{0,20}?(?:医院|卫生院|保健院|医疗中心|体检中心|门诊部)")
                if let orgRegex {
                    let range = NSRange(prefixPart.startIndex..., in: prefixPart)
                    if let m = orgRegex.firstMatch(in: prefixPart, range: range), let sr = Range(m.range, in: prefixPart) {
                        let rest = String(prefixPart[sr.upperBound...])
                        if rest.count <= 8 { prefixPart = rest }
                        else { prefixPart = "" }
                    }
                }
                prefixPart = prefixPart.trimmingCharacters(in: CharacterSet(charactersIn: "：:-—（("))
                let title = prefixPart + suffix
                guard title.count >= 2, title.count <= 20 else { continue }

                let kind = kindForPrintedTitle(title, suffix: suffix, fallback: kindForText(fullText))
                return DocumentTitleSuggestion(title: title, kind: kind)
            }
        }
        return nil
    }

    private static func kindForPrintedTitle(_ title: String, suffix: String, fallback: DocumentKind?) -> DocumentKind? {
        for rule in suffixKindRules {
            if rule.words.contains(where: { title.contains($0) }) {
                return rule.kind
            }
        }
        return fallback
    }

    private static func kindForText(_ text: String) -> DocumentKind? {
        var bestKind: DocumentKind?
        var bestScore = 0
        for entry in entries {
            var s = 0
            for kw in entry.strong where text.contains(kw) { s += 5 }
            for kw in entry.normal where text.contains(kw) { s += 2 }
            if s > bestScore { bestScore = s; bestKind = entry.kind }
        }
        return bestScore >= 7 ? bestKind : nil
    }

    /// 索引库可能产生的自动文件名集合（用于判断当前标题是否为自动标题、能否随更准 OCR 更新）
    static var knownAutoTitles: Set<String> {
        Set(entries.map(\.title))
    }

    static func isAutoTitleFormat(_ title: String, hospital: String? = nil) -> Bool {
        let genericPrefixes = ["扫描单据", "相册照片", "分享照片", "分享病历", "补拍单据", "微信截图"]
        if genericPrefixes.contains(where: { title.hasPrefix($0) }) { return true }
        if title.range(of: #"^20\d{2}-\d{2}-\d{2}\s*·"#, options: .regularExpression) != nil { return true }
        if DocumentKind.allCases.contains(where: { title.hasPrefix($0.label + " ·") || title.hasPrefix($0.label + "·") || title == $0.label }) {
            return true
        }
        if knownAutoTitles.contains(title) { return true }
        if title == "医院单据" { return true }
        if let hospital, !hospital.isEmpty, title == hospital { return true }
        if title.range(of: #"^20\d{2}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { return true }
        return false
    }
}

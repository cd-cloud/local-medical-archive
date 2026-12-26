import Foundation

/// 文件展示标题统一规则（卡片 / 阅读器 / 待整理共用）：去重日期前缀、过滤相机默认名与「分享病历」等无辨识度名称。
enum DocumentDisplayNaming {
    private nonisolated static let datePrefixRegexes: [NSRegularExpression] = [
        #"^20\d{2}[-/.年]\d{1,2}[-/.月]\d{1,2}日?\s*[-—–·:：_ ]+\s*"#,
        #"^20\d{2}[-/.]\d{1,2}\s*[-—–·:：_ ]+\s*"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private nonisolated static let genericNameRegexes: [NSRegularExpression] = [
        #"^(IMG|Image|PXL|DSC|Screenshot|屏幕截图|截屏)[_\- ]?\d+.*$"#,
        #"^(微信图片|mmexport)[_\- ]?\d+.*$"#,
        #"^(分享病历|分享照片|相册照片|扫描单据|原件)([-—_ ]?\d+)?$"#,
        #"^[\d\s\-_.]+$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    nonisolated static func stripDatePrefix(_ title: String) -> String {
        let result = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullRange = NSRange(result.startIndex..., in: result)
        for regex in datePrefixRegexes {
            let m = regex.firstMatch(in: result, range: fullRange)
            if let m, let swiftRange = Range(m.range, in: result) {
                let rest = String(result[swiftRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { return rest }
            }
        }
        return result
    }

    nonisolated static func isGenericFileName(_ base: String) -> Bool {
        let t = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if UUID(uuidString: t) != nil { return true }
        let range = NSRange(t.startIndex..., in: t)
        for regex in genericNameRegexes where regex.firstMatch(in: t, range: range) != nil {
            return true
        }
        return false
    }

    nonisolated static func displayTitle(rawTitle: String, kindLabel: String?, hospital: String? = nil) -> String {
        let stripped = stripDatePrefix(rawTitle)
        if !isGenericFileName(stripped) { return stripped }
        if let kindLabel, !kindLabel.isEmpty, kindLabel != "其他" { return kindLabel }
        if let h = hospital?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty, h != "未知医院" {
            return h
        }
        return "医院单据"
    }

    static func title(for doc: MedicalDocument) -> String {
        let hospital = (doc.hospital?.isEmpty == false ? doc.hospital : doc.encounter?.hospital)
        return displayTitle(rawTitle: doc.title, kindLabel: doc.kind?.label, hospital: hospital)
    }
}

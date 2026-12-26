import Foundation

enum CandidateKind: String, Codable, Sendable {
    case documentType = "document_type"
    case date
    case hospital
    case observation
    case expense
    case conditionLink = "condition_link"
    case medication
}

/// 无损保留 JSON 结构的中间表示，供跨端备份在单条候选级别识别未知类型并区分字段损坏。
enum RawJSON: Decodable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RawJSON])
    case object([String: RawJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let b = try? container.decode(Bool.self) { self = .bool(b) }
        else if let n = try? container.decode(Double.self) { self = .number(n) }
        else if let s = try? container.decode(String.self) { self = .string(s) }
        else if let a = try? container.decode([RawJSON].self) { self = .array(a) }
        else { self = .object(try container.decode([String: RawJSON].self)) }
    }

    var objectValue: [String: RawJSON]? {
        if case .object(let dict) = self { return dict }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    func jsonData() throws -> Data {
        func unwrap(_ value: RawJSON) -> Any {
            switch value {
            case .null: NSNull()
            case .bool(let b): b
            case .number(let n): n
            case .string(let s): s
            case .array(let a): a.map(unwrap)
            case .object(let o): o.mapValues(unwrap)
            }
        }
        return try JSONSerialization.data(withJSONObject: unwrap(self))
    }
}

struct CandidateListSnapshot: Sendable, Equatable {
    let items: [ParsedCandidate]
    let confirmedIndices: [Int]
    let rejectedIndices: [Int]
    let droppedUnsupportedEntries: Bool
}

enum CandidateSnapshotError: Error, Equatable, LocalizedError {
    case corruptedRoot
    case corruptedEntry(index: Int, kind: String)

    var errorDescription: String? {
        switch self {
        case .corruptedRoot: "候选列表结构损坏"
        case .corruptedEntry(let index, let kind): "第 \(index + 1) 条候选(\(kind))字段损坏"
        }
    }
}

/// 单据候选共用解码器：未知/已下线类型(如桌面端 action_item)安全跳过并精确重映射核对下标；
/// 已知类型的字段损坏明确报错，绝不静默丢弃已确认数据。
enum CandidateSnapshotDecoder {
    static func decode(
        rawItems: [RawJSON], confirmedIndices: [Int], rejectedIndices: [Int]
    ) throws -> CandidateListSnapshot {
        var valid: [ParsedCandidate] = []
        var indexMap: [Int: Int] = [:]
        var dropped = false
        for (oldIdx, item) in rawItems.enumerated() {
            guard let dict = item.objectValue, let rawKind = dict["kind"]?.stringValue else {
                throw CandidateSnapshotError.corruptedEntry(index: oldIdx, kind: "unknown")
            }
            guard CandidateKind(rawValue: rawKind) != nil else {
                dropped = true
                continue
            }
            do {
                let cand = try JSONDecoder().decode(ParsedCandidate.self, from: item.jsonData())
                indexMap[oldIdx] = valid.count
                valid.append(cand)
            } catch {
                throw CandidateSnapshotError.corruptedEntry(index: oldIdx, kind: rawKind)
            }
        }
        return CandidateListSnapshot(
            items: valid,
            confirmedIndices: confirmedIndices.compactMap { indexMap[$0] }.sorted(),
            rejectedIndices: rejectedIndices.compactMap { indexMap[$0] }.sorted(),
            droppedUnsupportedEntries: dropped
        )
    }

    static func decode(
        data: Data, confirmedIndices: [Int], rejectedIndices: [Int]
    ) throws -> CandidateListSnapshot {
        if let direct = try? JSONDecoder().decode([ParsedCandidate].self, from: data) {
            return CandidateListSnapshot(
                items: direct,
                confirmedIndices: confirmedIndices.filter { direct.indices.contains($0) }.sorted(),
                rejectedIndices: rejectedIndices.filter { direct.indices.contains($0) }.sorted(),
                droppedUnsupportedEntries: false
            )
        }
        do {
            let rawItems = try JSONDecoder().decode([RawJSON].self, from: data)
            return try decode(rawItems: rawItems, confirmedIndices: confirmedIndices, rejectedIndices: rejectedIndices)
        } catch let error as CandidateSnapshotError {
            throw error
        } catch {
            throw CandidateSnapshotError.corruptedRoot
        }
    }
}

struct ParsedCandidate: Codable, Sendable, Identifiable, Equatable {
    var id = UUID()
    var kind: CandidateKind
    var provider: String

    var documentType: String?
    var dateString: String?
    var hospital: String?

    var name: String?
    var rawName: String?
    var valueNumeric: Double?
    var valueText: String?
    var unit: String?
    var referenceLow: Double?
    var referenceHigh: Double?
    var referenceText: String?
    var loinc: String?
    var flag: String?

    var amountYuan: String?
    var selfPayYuan: String?
    var insurancePaidYuan: String?

    var dosage: String?
    var frequency: String?
    var durationText: String?

    var snippet: String?

    init(id: UUID = UUID(), kind: CandidateKind, provider: String, documentType: String? = nil,
         dateString: String? = nil, hospital: String? = nil, name: String? = nil, rawName: String? = nil,
         valueNumeric: Double? = nil, valueText: String? = nil, unit: String? = nil,
         referenceLow: Double? = nil, referenceHigh: Double? = nil, referenceText: String? = nil,
         loinc: String? = nil, flag: String? = nil, amountYuan: String? = nil,
         selfPayYuan: String? = nil, insurancePaidYuan: String? = nil,
         dosage: String? = nil, frequency: String? = nil, durationText: String? = nil,
         snippet: String? = nil) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.documentType = documentType
        self.dateString = dateString
        self.hospital = hospital
        self.name = name
        self.rawName = rawName
        self.valueNumeric = valueNumeric
        self.valueText = valueText
        self.unit = unit
        self.referenceLow = referenceLow
        self.referenceHigh = referenceHigh
        self.referenceText = referenceText
        self.loinc = loinc
        self.flag = flag
        self.amountYuan = amountYuan
        self.selfPayYuan = selfPayYuan
        self.insurancePaidYuan = insurancePaidYuan
        self.dosage = dosage
        self.frequency = frequency
        self.durationText = durationText
        self.snippet = snippet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(CandidateKind.self, forKey: .kind)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "desktop"
        documentType = try c.decodeIfPresent(String.self, forKey: .documentType)
        dateString = try c.decodeIfPresent(String.self, forKey: .dateString)
        hospital = try c.decodeIfPresent(String.self, forKey: .hospital)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        rawName = try c.decodeIfPresent(String.self, forKey: .rawName)
        valueNumeric = try c.decodeIfPresent(Double.self, forKey: .valueNumeric)
        valueText = try c.decodeIfPresent(String.self, forKey: .valueText)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        referenceLow = try c.decodeIfPresent(Double.self, forKey: .referenceLow)
        referenceHigh = try c.decodeIfPresent(Double.self, forKey: .referenceHigh)
        referenceText = try c.decodeIfPresent(String.self, forKey: .referenceText)
        loinc = try c.decodeIfPresent(String.self, forKey: .loinc)
        flag = try c.decodeIfPresent(String.self, forKey: .flag)
        amountYuan = try c.decodeIfPresent(String.self, forKey: .amountYuan)
        selfPayYuan = try c.decodeIfPresent(String.self, forKey: .selfPayYuan)
        insurancePaidYuan = try c.decodeIfPresent(String.self, forKey: .insurancePaidYuan)
        dosage = try c.decodeIfPresent(String.self, forKey: .dosage)
        frequency = try c.decodeIfPresent(String.self, forKey: .frequency)
        durationText = try c.decodeIfPresent(String.self, forKey: .durationText)
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet)
    }

    var displaySummary: String {
        switch kind {
        case .documentType:
            return DocumentKind(rawValue: documentType ?? "")?.label ?? (documentType ?? "未分类")
        case .date:
            return dateString ?? ""
        case .hospital:
            return hospital ?? ""
        case .observation:
            let val = valueText ?? (valueNumeric.map { $0.cleanNumberString } ?? "")
            let unitText = unit.map { " \($0)" } ?? ""
            var ref = ""
            if let low = referenceLow, let high = referenceHigh {
                ref = " (参考 \(low.cleanNumberString)–\(high.cleanNumberString))"
            } else if let high = referenceHigh {
                ref = " (参考 <\(high.cleanNumberString))"
            } else if let low = referenceLow {
                ref = " (参考 >\(low.cleanNumberString))"
            } else if let referenceText {
                ref = " (参考 \(referenceText))"
            }
            let flagText = flag.map { " \($0)" } ?? ""
            return "\(name ?? "指标") \(val)\(unitText)\(flagText)\(ref)"
        case .expense:
            var s = "总费用 ¥\(amountYuan ?? "?")"
            if let selfPayYuan { s += " · 自付 ¥\(selfPayYuan)" }
            if let insurancePaidYuan { s += " · 医保 ¥\(insurancePaidYuan)" }
            return s
        case .conditionLink:
            return name ?? ""
        case .medication:
            let details = [dosage, frequency, durationText].compactMap { s in
                guard let s, !s.isEmpty else { return nil }
                return s
            }.joined(separator: " · ")
            return details.isEmpty ? (name ?? "") : "\(name ?? "药品") · \(details)"
        }
    }

    /// 同一单据内识别重复指标（如连续截图重叠区）的语义键：同标准名 + 同结果 + 同单位即视为同一项，不因一侧参考范围被截断而重复统计
    var observationDedupKey: String? {
        guard kind == .observation else { return nil }
        let val = "\(valueNumeric.map(String.init(describing:)) ?? "")|\(valueText ?? "")"
        return "obs:\(name ?? "")|\(val)|\(unit ?? "")"
    }

    /// 用于重新识别后继承人工确认/忽略状态的稳定指纹(按语义内容而非数组下标)
    var fingerprint: String {
        switch kind {
        case .documentType: return "type:\(documentType ?? "")"
        case .date: return "date:\(dateString ?? "")"
        case .hospital: return "hospital:\(hospital ?? "")"
        case .observation:
            let val = "\(valueNumeric.map(String.init(describing:)) ?? "")|\(valueText ?? "")"
            return "obs:\(name ?? "")|\(val)|\(unit ?? "")|\(referenceLow.map(String.init(describing:)) ?? "")|\(referenceHigh.map(String.init(describing:)) ?? "")|\(referenceText ?? "")|\(flag ?? "")|\(loinc ?? "")"
        case .expense:
            return "exp:\(amountYuan ?? "")|\(selfPayYuan ?? "")|\(insurancePaidYuan ?? "")"
        case .conditionLink: return "cond:\(name ?? "")"
        case .medication: return "med:\(name ?? "")|\(dosage ?? "")|\(frequency ?? "")|\(durationText ?? "")"
        }
    }
}

extension Double {
    var cleanNumberString: String {
        if self.rounded() == self && abs(self) < 1e15 {
            return String(Int64(self))
        }
        return String(format: "%.6f", self)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }
}

enum MoneyParser {
    /// Per-entry limit: 1 billion yuan. Larger values must not wrap into plausible costs.
    static let maximumCents = 100_000_000_000
    /// 元 → 整数分,禁止二进制浮点累计
    static func toCents(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 仅允许标准千分位格式(如 12,480.50),拒绝非法小数逗号("48,6")
        let normalized: String
        if trimmed.contains(",") {
            guard trimmed.range(of: #"^\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?$"#, options: .regularExpression) != nil else {
                return nil
            }
            normalized = trimmed.replacingOccurrences(of: ",", with: "")
        } else {
            normalized = trimmed
        }
        // Decimal(string:) 会忽略尾部非法字符(如 "48,6" 截断为 48),必须先做整串格式校验
        guard normalized.range(of: #"^\d+(?:\.\d{1,4})?$"#, options: .regularExpression) != nil,
              let dec = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), dec >= 0 else {
            return nil
        }
        var scaled = dec * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        // Bound before converting: NSDecimalNumber.intValue silently wraps on overflow.
        guard !rounded.isNaN, rounded >= 0, rounded <= Decimal(maximumCents) else { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }

}

/// 线程本地格式器缓存：避免每行/每次搜索为上千条数据反复创建 DateFormatter / NumberFormatter（线程安全、无锁）
enum FormattersCache {
    static func date(key: String, configure: (DateFormatter) -> Void) -> DateFormatter {
        let fullKey = "lma_fmt_date_" + key
        let dict = Thread.current.threadDictionary
        let formatter: DateFormatter
        if let cached = dict[fullKey] as? DateFormatter {
            formatter = cached
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            dict[fullKey] = f
            formatter = f
        }
        configure(formatter)
        return formatter
    }

    static func yuanFormatter() -> NumberFormatter {
        let key = "lma_fmt_yuan_decimal"
        let dict = Thread.current.threadDictionary
        if let cached = dict[key] as? NumberFormatter { return cached }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        dict[key] = f
        return f
    }
}

extension MoneyParser {
    /// Decimal totals also cover historical values near Int.max without trapping on addition.
    static func sumCents(_ amounts: [Int?]) -> Decimal {
        amounts.reduce(Decimal.zero) { $0 + Decimal($1 ?? 0) }
    }

    static func formatYuan(_ cents: Decimal) -> String {
        let formatter = FormattersCache.yuanFormatter()
        return "¥" + (formatter.string(from: NSDecimalNumber(decimal: cents / 100)) ?? "—")
    }

    static func formatYuan(_ cents: Int?) -> String {
        guard let cents else { return "—" }
        return formatYuan(Decimal(cents))
    }
}

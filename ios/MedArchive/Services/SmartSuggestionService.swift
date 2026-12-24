import Foundation

enum SuggestionKind: String, Sendable {
    case hospital
    case department
    case condition
    case indicator
    case examItem

    var historyBadge: String { "历史" }
    var catalogBadge: String {
        switch self {
        case .hospital, .department, .condition, .examItem: "常用"
        case .indicator: "指标库"
        }
    }
}

struct SmartSuggestion: Identifiable, Equatable, Sendable {
    var id: String { "\(kind.rawValue):\(title)" }
    let title: String
    let kind: SuggestionKind
    let isFromHistory: Bool
    let count: Int
    let matchedAlias: String?
}

struct SuggestionHistoryStat: Equatable, Sendable {
    var count: Int = 0
    var lastUsed: Date = .distantPast
    /// 入库时预计算的拼音,避免每次输入英文/首字母时在主线程对全部历史重复执行 CFStringTransform
    var pinyinFull: String = ""
    var pinyinInitials: String = ""
}

/// 纯本地智能输入联想:结合本机 SwiftData 历史输入(频次+最近使用)与内置常用医疗词库,支持中文子串与拼音/首字母匹配。
struct SmartSuggestionService: Sendable {
    struct CatalogEntry: Codable, Sendable {
        let name: String
        let aliases: [String]
    }

    struct Catalog: Codable, Sendable {
        let hospitals: [CatalogEntry]
        let departments: [CatalogEntry]
        let conditions: [CatalogEntry]
    }

    private struct IndexedEntry: Sendable {
        let title: String
        let aliases: [String]
        let titlePinyin: (full: String, initials: String)
        let aliasPinyin: [(alias: String, full: String, initials: String)]
    }

    static let shared = SmartSuggestionService()

    /// iOS 本地常用检查项目词库（不动跨端共享 JSON）：覆盖内镜/验血/影像/超声/肺功能等常用叫法与别名
    static let examItemCatalog: [(name: String, aliases: [String])] = [
        ("胃镜", ["上消化道内镜", "胃镜检查", "无痛胃镜"]),
        ("肠镜", ["结肠镜", "大肠镜", "肠镜检查", "无痛肠镜"]),
        ("内镜", ["内镜检查", "内镜检査"]),
        ("胶囊内镜", ["胶囊胃镜", "胶囊肠镜"]),
        ("验血", ["抽血", "抽血化验", "血液检查", "抽血检查"]),
        ("血常规", ["血象"]),
        ("尿常规", ["尿检"]),
        ("大便常规", ["便常规"]),
        ("生化全套", ["生化全套检查"]),
        ("肝功能", ["肝功"]),
        ("肾功能", ["肾功"]),
        ("血脂", ["血脂四项", "血脂全套"]),
        ("血糖", ["空腹血糖", "测血糖"]),
        ("糖化血红蛋白", ["糖化", "HbA1c"]),
        ("甲状腺功能", ["甲功", "甲功五项", "甲功三项"]),
        ("肿瘤标志物", ["肿标", "肿瘤标志物筛查"]),
        ("幽门螺杆菌", ["碳13呼气", "碳14呼气", "呼气试验", "C13呼气", "C14呼气"]),
        ("腹部B超", ["腹部彩超", "肝胆胰脾B超", "肝胆B超"]),
        ("泌尿系B超", ["双肾B超", "肾脏B超"]),
        ("甲状腺B超", ["甲状腺彩超"]),
        ("乳腺B超", ["乳腺彩超"]),
        ("妇科B超", ["盆腔B超", "阴超"]),
        ("心脏彩超", ["心脏超声", "心超"]),
        ("颈动脉B超", ["颈动脉彩超"]),
        ("胸部CT", ["肺部CT", "肺CT", "胸部CT平扫"]),
        ("头颅CT", ["脑部CT", "头部CT"]),
        ("胸部X光", ["胸片", "胸透", "DR胸片"]),
        ("核磁共振", ["MRI", "磁共振", "核磁"]),
        ("心电图", ["十二导联心电图", "ECG"]),
        ("动态心电图", ["Holter", "24小时心电图"]),
        ("骨密度", ["骨密度检查"]),
        ("肺功能", ["肺功能检查"]),
        ("眼底检查", ["眼底照相"]),
        ("病理活检", ["病理检查", "活检"]),
        ("阴道镜", ["阴道镜检查"]),
        ("支气管镜", ["气管镜"]),
        ("喉镜", ["鼻咽镜", "电子喉镜"]),
        ("鼻内镜", ["鼻腔镜"]),
        ("口腔全景片", ["牙片", "口腔CT", "全景片"]),
    ]

    private let hospitalEntries: [IndexedEntry]
    private let departmentEntries: [IndexedEntry]
    private let conditionEntries: [IndexedEntry]
    private let indicatorEntries: [IndexedEntry]
    private let examItemEntries: [IndexedEntry]

    init(bundle: Bundle? = nil) {
        let catalog = Self.loadCatalog(bundle: bundle)
        hospitalEntries = Self.index(catalog?.hospitals ?? [])
        departmentEntries = Self.index(catalog?.departments ?? [])
        conditionEntries = Self.index(catalog?.conditions ?? [])
        examItemEntries = Self.index(Self.examItemCatalog.map { CatalogEntry(name: $0.name, aliases: $0.aliases) })
        indicatorEntries = IndicatorCatalog.defaults.map { seed in
            IndexedEntry(
                title: seed.canonical,
                aliases: seed.aliases,
                titlePinyin: Self.pinyinIndex(of: seed.canonical),
                aliasPinyin: seed.aliases.map { alias in
                    let py = Self.pinyinIndex(of: alias)
                    return (alias, py.full, py.initials)
                }
            )
        }
    }

    private static func loadCatalog(bundle: Bundle?) -> Catalog? {
        let bundles = bundle.map { [$0] } ?? ([Bundle.main] + Bundle.allBundles)
        for b in bundles {
            if let url = b.url(forResource: "medical_suggestions", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(Catalog.self, from: data) {
                return decoded
            }
        }
        return nil
    }

    private static func index(_ entries: [CatalogEntry]) -> [IndexedEntry] {
        entries.map { entry in
            IndexedEntry(
                title: entry.name,
                aliases: entry.aliases,
                titlePinyin: pinyinIndex(of: entry.name),
                aliasPinyin: entry.aliases.map { alias in
                    let py = pinyinIndex(of: alias)
                    return (alias, py.full, py.initials)
                }
            )
        }
    }

    /// 汉字转无声调拼音(全拼与首字母),英文/数字原样保留并转小写。
    /// 例如「北医三院」→ (beiyisanyuan, bysy);「2型糖尿病」→ (2tangniaobing, 2tnb)。
    nonisolated static func pinyinIndex(of text: String) -> (full: String, initials: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return ("", "") }
        let mutable = NSMutableString(string: trimmed)
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let syllables = (mutable as String)
            .lowercased()
            .replacingOccurrences(of: "'", with: " ")
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map(String.init)
        let full = syllables.joined()
        let initials = syllables.compactMap(\.first).map(String.init).joined()
        return (full, initials)
    }

    nonisolated static func splitDiagnoses(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: ";；、\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 40 }
    }

    /// 返回与查询词匹配的医院正式名称与简称（双向扩展，如「北医三院」↔「北京大学第三医院」），按单个查询词独立传入全局搜索
    func hospitalSearchTerms(matching query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let py = Self.pinyinIndex(of: q)
        var terms: [String] = []
        for entry in hospitalEntries where
            entry.title.localizedStandardContains(q)
            || entry.aliases.contains(where: { $0.localizedStandardContains(q) })
            || (!py.full.isEmpty && (entry.titlePinyin.full == py.full || entry.aliasPinyin.contains(where: { $0.full == py.full }))) {
            if !terms.contains(entry.title) { terms.append(entry.title) }
            for alias in entry.aliases where !terms.contains(alias) {
                terms.append(alias)
            }
        }
        return terms
    }

    /// 返回与查询词匹配的医院正式名称(如搜「北医三院」→「北京大学第三医院」),供全局搜索做同义词扩展。
    func canonicalHospitals(matching query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let py = Self.pinyinIndex(of: q)
        return hospitalEntries.filter { entry in
            entry.title.localizedStandardContains(q)
                || entry.aliases.contains(where: { $0.localizedStandardContains(q) })
                || (!py.full.isEmpty && (entry.titlePinyin.full == py.full || entry.aliasPinyin.contains(where: { $0.full == py.full })))
        }.map(\.title)
    }

    nonisolated static func isValidHistoryValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.count >= 2, trimmed.count <= 40,
              !["未知医院", "未知", "无", "其他", "暂无"].contains(trimmed) else { return nil }
        return trimmed
    }

    nonisolated static func record(_ value: String?, into stats: inout [String: SuggestionHistoryStat], at date: Date) {
        guard let value = isValidHistoryValue(value) else { return }
        var stat = stats[value] ?? SuggestionHistoryStat()
        if stat.pinyinFull.isEmpty {
            let py = pinyinIndex(of: value)
            stat.pinyinFull = py.full
            stat.pinyinInitials = py.initials
        }
        stat.count += 1
        if date > stat.lastUsed { stat.lastUsed = date }
        stats[value] = stat
    }

    func suggestions(
        for kind: SuggestionKind,
        query: String,
        history: [String: SuggestionHistoryStat],
        limit: Int = 5
    ) -> [SmartSuggestion] {
        let entries: [IndexedEntry]
        switch kind {
        case .hospital: entries = hospitalEntries
        case .department: entries = departmentEntries
        case .condition: entries = conditionEntries
        case .indicator: entries = indicatorEntries
        case .examItem: entries = examItemEntries
        }
        return Self.rank(query: query, entries: entries, history: history, kind: kind, limit: limit)
    }

    private static func rank(
        query: String,
        entries: [IndexedEntry],
        history: [String: SuggestionHistoryStat],
        kind: SuggestionKind,
        limit: Int
    ) -> [SmartSuggestion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if q.isEmpty {
            let recent = history
                .filter { isValidHistoryValue($0.key) != nil }
                .sorted {
                    if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                    if $0.value.lastUsed != $1.value.lastUsed { return $0.value.lastUsed > $1.value.lastUsed }
                    return $0.key < $1.key
                }
                .prefix(limit)
                .map { SmartSuggestion(title: $0.key, kind: kind, isFromHistory: true, count: $0.value.count, matchedAlias: nil) }
            if !recent.isEmpty { return Array(recent) }
            guard kind == .department || kind == .examItem else { return [] }
            return entries.prefix(limit).map {
                SmartSuggestion(title: $0.title, kind: kind, isFromHistory: false, count: 0, matchedAlias: nil)
            }
        }

        let isPureAscii = q.unicodeScalars.allSatisfy { $0.isASCII }
        var catalogByTitle: [String: IndexedEntry] = [:]
        for entry in entries where catalogByTitle[entry.title] == nil {
            catalogByTitle[entry.title] = entry
        }

        var candidates = Set(catalogByTitle.keys)
        for key in history.keys where isValidHistoryValue(key) != nil {
            candidates.insert(key)
        }

        var scored: [(suggestion: SmartSuggestion, score: Int, lastUsed: Date)] = []
        for title in candidates {
            let entry = catalogByTitle[title]
            let aliases = entry?.aliases ?? []
            let titleLower = title.lowercased()
            let stat = history[title]
            // R-04: 中文查询免算拼音;英文/首字母查询优先使用入库时预计算的历史拼音,不在击键时重复转换
            let titlePy: (full: String, initials: String) = {
                guard isPureAscii else { return ("", "") }
                if let entry { return entry.titlePinyin }
                if let stat, !stat.pinyinFull.isEmpty { return (stat.pinyinFull, stat.pinyinInitials) }
                return pinyinIndex(of: title)
            }()

            var bestScore = 0
            var matchedAlias: String?

            if titleLower == q {
                bestScore = 1000
            } else if titleLower.hasPrefix(q) {
                bestScore = 600
            } else if isPureAscii, titlePy.full == q {
                bestScore = 860
            } else if isPureAscii, titlePy.initials == q {
                bestScore = 840
            } else if isPureAscii, titlePy.full.hasPrefix(q) || titlePy.initials.hasPrefix(q) {
                bestScore = 540
            } else if titleLower.contains(q) {
                bestScore = 400
            } else if isPureAscii, titlePy.full.contains(q) {
                bestScore = 320
            }

            for (idx, alias) in aliases.enumerated() {
                let aliasLower = alias.lowercased()
                let aliasPy = entry.flatMap { $0.aliasPinyin.indices.contains(idx) ? $0.aliasPinyin[idx] : nil }
                var aliasScore = 0
                if aliasLower == q {
                    aliasScore = 960
                } else if aliasLower.hasPrefix(q) {
                    aliasScore = 620
                } else if isPureAscii, !q.isEmpty, let ap = aliasPy, ap.full == q {
                    aliasScore = 850
                } else if isPureAscii, !q.isEmpty, let ap = aliasPy, ap.initials == q {
                    aliasScore = 830
                } else if isPureAscii, !q.isEmpty, let ap = aliasPy, ap.full.hasPrefix(q) || ap.initials.hasPrefix(q) {
                    aliasScore = 530
                } else if aliasLower.contains(q) {
                    aliasScore = 390
                }
                if aliasScore > bestScore {
                    bestScore = aliasScore
                    matchedAlias = alias
                }
            }

            guard bestScore > 0 else { continue }
            if let stat {
                bestScore += min(120, stat.count * 15)
                if Date().timeIntervalSince(stat.lastUsed) < 30 * 86400 { bestScore += 20 }
            }
            scored.append((
                SmartSuggestion(
                    title: title, kind: kind,
                    isFromHistory: stat != nil, count: stat?.count ?? 0,
                    matchedAlias: matchedAlias
                ),
                bestScore,
                stat?.lastUsed ?? .distantPast
            ))
        }

        return scored
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.suggestion.title.count != $1.suggestion.title.count { return $0.suggestion.title.count < $1.suggestion.title.count }
                return $0.suggestion.title < $1.suggestion.title
            }
            .prefix(limit)
            .map(\.suggestion)
    }
}

extension SmartSuggestionService {
    static func hospitalHistory(
        encounters: [Encounter], documents: [MedicalDocument], observations: [ObservationRecord]
    ) -> [String: SuggestionHistoryStat] {
        var stats: [String: SuggestionHistoryStat] = [:]
        for enc in encounters {
            record(enc.hospital, into: &stats, at: enc.encounterDate ?? enc.createdAt)
        }
        for doc in documents {
            record(doc.hospital, into: &stats, at: doc.documentDate ?? doc.createdAt)
        }
        for obs in observations where obs.isConfirmed {
            record(obs.hospitalOrLab, into: &stats, at: obs.observedAt)
        }
        return stats
    }

    static func departmentHistory(encounters: [Encounter]) -> [String: SuggestionHistoryStat] {
        var stats: [String: SuggestionHistoryStat] = [:]
        for enc in encounters {
            record(enc.department, into: &stats, at: enc.encounterDate ?? enc.createdAt)
        }
        return stats
    }

    static func conditionHistory(
        encounters: [Encounter], conditions: [ConditionTag]
    ) -> [String: SuggestionHistoryStat] {
        var stats: [String: SuggestionHistoryStat] = [:]
        for enc in encounters {
            let date = enc.encounterDate ?? enc.createdAt
            for diag in splitDiagnoses(enc.diagnosisText) {
                record(diag, into: &stats, at: date)
            }
        }
        for tag in conditions where tag.isActive {
            record(tag.name, into: &stats, at: .distantPast)
        }
        return stats
    }

    static func indicatorHistory(observations: [ObservationRecord]) -> [String: SuggestionHistoryStat] {
        var stats: [String: SuggestionHistoryStat] = [:]
        for obs in observations where obs.isConfirmed {
            if let name = obs.indicator?.canonicalName {
                record(name, into: &stats, at: obs.observedAt)
            }
        }
        return stats
    }
}

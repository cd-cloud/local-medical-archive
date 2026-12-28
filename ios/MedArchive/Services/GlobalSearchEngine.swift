import Foundation

/// 可在后台线程安全匹配的值类型搜索快照（不持有 SwiftData 模型，避免跨 actor 访问 ModelContext）
struct GlobalSearchSnapshot: Sendable {
    struct EncounterItem: Sendable {
        let id: UUID
        let hospital: String?
        let department: String?
        let diagnosisText: String?
        let summaryText: String?
        var conditionNames: String = ""
        var encounterDate: String? = nil
        var collectionName: String? = nil
        var examItemsText: String? = nil
    }
    struct MemberItem: Sendable {
        let id: UUID
        let displayName: String
        let notes: String?
        let birthYear: Int?
    }
    struct DocumentItem: Sendable {
        let id: UUID
        let title: String
        let hospital: String?
        let ocrText: String?
        var documentDate: String? = nil
        var createdAt: String = ""
        var kindRaw: String? = nil
        var kindLabel: String = ""
        var encounterDate: String? = nil
        var encounterHospital: String? = nil
        var originalFileName: String? = nil
        var encounterDepartment: String? = nil
        var collectionName: String? = nil
    }
    struct ObservationItem: Sendable {
        let id: UUID
        let indicatorName: String
        let aliasText: String
        let valueText: String?
        let hospitalOrLab: String?
        var observedAt: String? = nil
        var documentID: UUID? = nil
    }
    struct MedicationItem: Sendable {
        let id: UUID
        let drugName: String
        let dosage: String?
        let frequency: String?
        let notes: String?
    }
    struct ExpenseItem: Sendable {
        let id: UUID
        let notes: String?
        let statusLabel: String
        let formattedTotal: String
        let encounterHospital: String?
    }

    var encounters: [EncounterItem] = []
    var documents: [DocumentItem] = []
    var observations: [ObservationItem] = []
    var medications: [MedicationItem] = []
    var expenses: [ExpenseItem] = []
    var members: [MemberItem] = []
}

struct GlobalSearchResult: Sendable, Equatable {
    var encounterIDs: [UUID] = []
    var documentIDs: [UUID] = []
    var observationIDs: [UUID] = []
    var medicationIDs: [UUID] = []
    var expenseIDs: [UUID] = []
    var memberIDs: [UUID] = []
    var documentSnippets: [UUID: String] = [:]
    /// 当月份/日期线索仅命中「保存时间」而未命中报告/就诊日期时，向用户说明（如「9月保存 · 3月检查」）
    var documentDateNotes: [UUID: String] = [:]
    /// 文本月份线索命中来源说明（如「按 3 月就诊找到」「按 5 月保存找到」）
    var documentReasonNotes: [UUID: String] = [:]
    /// 跨月上下文（如「3 月就诊 · 报告 4 月 18 日」），避免把晚出报告误当成另一份检查
    var documentCrossDateNotes: [UUID: String] = [:]

    var isEmpty: Bool {
        encounterIDs.isEmpty && documentIDs.isEmpty && observationIDs.isEmpty
            && medicationIDs.isEmpty && expenseIDs.isEmpty && memberIDs.isEmpty
    }
}

enum GlobalSearchEngine {
    /// 轻量文件筛选：不记准确文件名时，按年月、医院、类型单独或组合缩小范围
    struct DocumentFilter: Sendable, Hashable {
        var yearMonth: String? = nil   // "2026-03"
        var hospital: String? = nil
        var kindRaw: String? = nil
        var recentDays: Int? = nil
        var referenceDate: Date = Date()

        var isEmpty: Bool {
            (yearMonth ?? "").isEmpty && (hospital ?? "").isEmpty && (kindRaw ?? "").isEmpty && recentDays == nil
        }
    }

    /// 常见医疗关联词：让用户搜「血糖」也能找到写着「糖化血红蛋白 / 葡萄糖 / 糖尿病」的记录
    private static let medicalTermGroups: [[String]] = [
        ["血糖", "糖化血红蛋白", "葡萄糖", "hba1c", "糖耐量", "糖尿病"],
        ["血压", "收缩压", "舒张压"],
        ["血脂", "总胆固醇", "甘油三酯", "低密度脂蛋白", "高密度脂蛋白"],
        ["转氨酶", "丙氨酸氨基转移酶", "天门冬氨酸氨基转移酶", "肝功能"],
        ["肌酐", "尿素氮", "肾功能"],
        ["甲状腺", "甲功", "tsh", "ft3", "ft4"],
        ["血常规", "血液常规", "全血细胞", "血细胞分析", "cbc"],
        ["尿常规", "尿液分析", "尿分析", "尿十项", "尿十一项"],
        ["发票", "收费票据", "电子票据", "费用清单", "缴费凭条"],
    ]

    nonisolated static func expandedTerms(for query: String) -> [String] {
        let q = query.lowercased()
        var terms = [query]
        for group in medicalTermGroups where group.contains(where: { q == $0.lowercased() }) {
            for term in group where !terms.contains(term) { terms.append(term) }
        }
        if terms.count == 1 {
            for suffix in ["报告单", "报告", "化验单", "检验单", "化验", "检查"] where q.hasSuffix(suffix) {
                let core = String(query.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                guard !core.isEmpty, core.count < query.count else { continue }
                let coreLower = core.lowercased()
                let matchedGroups = medicalTermGroups.filter { group in group.contains(where: { coreLower == $0.lowercased() }) }
                if !matchedGroups.isEmpty {
                    terms.append(core)
                    for group in matchedGroups {
                        for term in group where !terms.contains(term) { terms.append(term) }
                    }
                    break
                }
            }
        }
        return terms
    }

    /// 将用户输入拆成独立线索：「市一医院 血常规」「市一医院，血常规」「3月、血糖」按词分别匹配不同字段（词间 AND、同义词间 OR）
    private static let knownDepartmentPrefixes: [String] = [
        "心血管内科", "神经内科", "神经外科", "消化内科", "呼吸内科", "内分泌科", "泌尿外科",
        "耳鼻喉科", "口腔科", "皮肤科", "急诊科", "妇产科", "心内科", "呼吸科", "消化科",
        "肾内科", "血液科", "肿瘤科", "中医科", "骨科", "眼科", "儿科", "妇科", "产科",
        "全科", "老年科", "康复科", "感染科", "风湿科",
    ].sorted { $0.count > $1.count }

    /// 医院+项目连写后缀白名单补充：medicalTermGroups 之外的明确检查项目与常见单据词（统一小写存储）
    private static let extraExamItemTerms: Set<String> = Set([
        "胃镜", "肠镜", "内镜", "胶囊内镜", "无痛胃镜", "无痛肠镜", "验血", "抽血", "血象",
        "肝功", "肾功", "甲功", "甲功五项", "甲功三项", "糖化", "便常规", "大便常规", "生化全套",
        "CT", "胸部CT", "头颅CT", "肺部CT", "核磁", "核磁共振", "磁共振", "MRI",
        "B超", "彩超", "腹部B超", "泌尿系B超", "甲状腺B超", "乳腺B超", "妇科B超", "心脏彩超",
        "心电图", "动态心电图", "胸片", "胸透", "X光", "DR", "DR胸片", "肺功能", "骨密度",
        "病理", "病理检查", "病理活检", "活检", "呼气试验", "碳13", "碳14", "C13", "C14",
        "眼底检查", "阴道镜", "支气管镜", "喉镜", "鼻内镜", "牙片", "口腔全景片",
        "门诊病历", "住院病历", "病历", "处方", "出院小结", "入院记录", "体检报告", "化验单", "检验单",
    ].map { $0.lowercased() })

    private nonisolated static func rawTokenParts(_ rawQuery: String) -> [String] {
        rawQuery
            .replacingOccurrences(of: "　", with: " ")
            .replacingOccurrences(of: "，", with: " ")
            .replacingOccurrences(of: "、", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "；", with: " ")
            .replacingOccurrences(of: ";", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    nonisolated static func tokenize(_ rawQuery: String, knownHospitals: [String] = []) -> [String] {
        rawTokenParts(rawQuery).flatMap { splitCompoundToken($0, depth: 0, knownHospitals: knownHospitals) }
    }

    private nonisolated static func isExamItemSuffix(_ suffix: String) -> Bool {
        let s = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, datePrefixes(for: s) == nil else { return false }
        if expandedTerms(for: s).count > 1 { return true }
        return extraExamItemTerms.contains(s.lowercased())
    }

    private nonisolated static func knownHospitalNames(in snapshot: GlobalSearchSnapshot) -> [String] {
        let candidates = snapshot.encounters.compactMap(\.hospital)
            + snapshot.documents.compactMap(\.hospital)
            + snapshot.documents.compactMap(\.encounterHospital)
        let invalid: Set<String> = ["未知", "未知医院", "其他", "暂无", "无"]
        var seen = Set<String>()
        var names: [String] = []
        for raw in candidates {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= 2, !invalid.contains(name), !seen.contains(name) else { continue }
            seen.insert(name)
            names.append(name)
        }
        return names
    }

    /// 仅在「已知医院全名前缀（或「…医院」等机构名前缀）+ 明确检查项目后缀」同时满足时切一刀，完整医院名与科室后缀不拆
    private nonisolated static func splitHospitalPrefixToken(_ token: String, knownHospitals: [String]) -> [String]? {
        var candidates: [String] = []
        for hosp in knownHospitals where hosp.count >= 2 && token.count > hosp.count && token.hasPrefix(hosp) {
            if !candidates.contains(hosp) { candidates.append(hosp) }
        }
        for m in token.matches(of: #/(?:医院|卫生院|保健院|诊所)/#) {
            let head = String(token[..<m.range.upperBound])
            if head.count >= 3, !candidates.contains(head) { candidates.append(head) }
        }
        candidates.sort { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        for hosp in candidates {
            let suffix = String(token.dropFirst(hosp.count)).trimmingCharacters(in: .punctuationCharacters)
            guard isExamItemSuffix(suffix) else { continue }
            return [hosp, suffix]
        }
        return nil
    }

    /// 支持「4月份血常规」「4月血常规」「血常规4月」「内分泌科血常规」「已知医院+项目」连写拆分；纯科室、纯日期、完整日期保持原样
    nonisolated static func splitCompoundToken(_ token: String, depth: Int, knownHospitals: [String] = []) -> [String] {
        guard depth < 3, token.count > 2 else { return [token] }
        // 完整日期本身绝不拆分（防「4月18日」拆成「4月」+「18日」、「2026-04-18」拆成「2026-04」+「18」）
        if datePrefixes(for: token) != nil { return [token] }
        // 月头内「份」优先于空日后缀，保证「4月份」作为完整日期线索切出而不遗留「份…」碎片
        if let m = token.firstMatch(of: #/^((?:20\d{2}年\d{1,2}月(?:份|(?:\d{1,2}[日号])?))|(?:20\d{2}[-/.]\d{1,2}(?:[-/.]\d{1,2})?)|(?:\d{1,2}月(?:份|(?:\d{1,2}[日号])?)))(.+)$/#) {
            let head = String(m.1)
            let rest = String(m.2).trimmingCharacters(in: .punctuationCharacters)
            if !rest.isEmpty, datePrefixes(for: head) != nil, datePrefixes(for: rest) == nil {
                return [head] + splitCompoundToken(rest, depth: depth + 1, knownHospitals: knownHospitals)
            }
        }
        for dept in knownDepartmentPrefixes where token.hasPrefix(dept) && token.count > dept.count {
            let rest = String(token.dropFirst(dept.count)).trimmingCharacters(in: .punctuationCharacters)
            if !rest.isEmpty {
                return [dept] + splitCompoundToken(rest, depth: depth + 1, knownHospitals: knownHospitals)
            }
        }
        if token.count > 3, let m = token.wholeMatch(of: #/^(.+?)((?:20\d{2}年)?(?:1[0-2]|0?[1-9])月(?:份|(?:(?:3[01]|[12]\d|0?[1-9])[日号])?))$/#) {
            let head = String(m.1)
            let tail = String(m.2)
            if !head.isEmpty, datePrefixes(for: tail) != nil, datePrefixes(for: head) == nil {
                return splitCompoundToken(head, depth: depth + 1, knownHospitals: knownHospitals) + [tail]
            }
        }
        if let hospitalSplit = splitHospitalPrefixToken(token, knownHospitals: knownHospitals) {
            return hospitalSplit
        }
        return [token]
    }

    private nonisolated static func spacedMonthNumber(_ isoPrefix: String) -> Int? {
        guard isoPrefix.count >= 2, let m = Int(isoPrefix.suffix(2)), (1...12).contains(m) else { return nil }
        return m
    }

    private nonisolated static func monthDayText(_ iso: String?) -> String? {
        guard let iso, iso.count >= 10 else { return nil }
        let s = iso.prefix(10)
        guard let mon = Int(s.dropFirst(5).prefix(2)), (1...12).contains(mon),
              let day = Int(s.dropFirst(8).prefix(2)), (1...31).contains(day) else { return nil }
        return "\(mon) 月 \(day) 日"
    }

    private nonisolated static func monthSourceReason(
        for doc: GlobalSearchSnapshot.DocumentItem,
        clues: [(year: String?, yearMonth: String?, fullDate: String?, month: String?)]
    ) -> (reason: String, cross: String?)? {
        for clue in clues {
            let monText: String? = clue.yearMonth.flatMap { spacedMonthNumber(String($0.suffix(2))) }.map { "\($0) 月" }
                ?? clue.month.flatMap { m -> String? in
                    if m.contains("-") { return dateClueLabel(clue) }
                    guard let mon = Int(m.prefix(2)), (1...12).contains(mon) else { return nil }
                    return "\(mon) 月"
                }
            guard let monText else { continue }
            let reason: String?
            if matchesDateToken(doc.documentDate, clue: clue) {
                reason = "按 \(monText)报告找到"
            } else if matchesDateToken(doc.encounterDate, clue: clue) {
                reason = "按 \(monText)就诊找到"
            } else if matchesDateToken(doc.createdAt, clue: clue) {
                reason = "按 \(monText)保存找到"
            } else {
                reason = nil
            }
            guard let reason else { continue }

            var cross: String? = nil
            if let docDate = doc.documentDate, let repMD = monthDayText(docDate) {
                if let encDate = doc.encounterDate, encDate.count >= 7, docDate.count >= 7,
                   encDate.prefix(7) != docDate.prefix(7),
                   let encMon = Int(encDate.dropFirst(5).prefix(2)), (1...12).contains(encMon) {
                    cross = "\(encMon) 月就诊 · 报告 \(repMD)"
                } else if reason.contains("保存"), doc.createdAt.count >= 7,
                          doc.createdAt.prefix(7) != docDate.prefix(7),
                          let createdMon = Int(doc.createdAt.dropFirst(5).prefix(2)), (1...12).contains(createdMon) {
                    cross = "\(createdMon) 月保存 · 报告 \(repMD)"
                }
            }
            return (reason, cross)
        }
        return nil
    }

    private nonisolated static func isValidDay(_ day: Int, month: Int) -> Bool {
        let maxDays = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month) else { return false }
        return (1...maxDays[month - 1]).contains(day)
    }

    /// 归一化常见中文/数字时间写法：2026-03、2026年3月、3月、3月18日、2026-03-18、2026/03/18、2026年3月18日；非法月/日返回 nil
    nonisolated static func datePrefixes(for token: String) -> (year: String?, yearMonth: String?, fullDate: String?, month: String?)? {
        let t = token.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
        if let m = t.wholeMatch(of: #/^(20\d{2})年?(?:-(\d{1,2})月?(?:-(\d{1,2})日?)?)?$/#) {
            let year = String(m.1)
            guard let monRaw = m.2 else { return (year, nil, nil, nil) }
            guard let monNum = Int(monRaw), (1...12).contains(monNum) else { return nil }
            let mon = String(format: "%02d", monNum)
            let ym = "\(year)-\(mon)"
            guard let dayRaw = m.3 else { return (year, ym, nil, mon) }
            guard let dayNum = Int(dayRaw), isValidDay(dayNum, month: monNum) else { return nil }
            let day = String(format: "%02d", dayNum)
            return (year, ym, "\(ym)-\(day)", mon)
        }
        if let m = t.wholeMatch(of: #/^(20\d{2})年(\d{1,2})月(?:份)?(?:(\d{1,2})[日号])?$/#) {
            let year = String(m.1)
            guard let monNum = Int(m.2), (1...12).contains(monNum) else { return nil }
            let mon = String(format: "%02d", monNum)
            let ym = "\(year)-\(mon)"
            guard let dayRaw = m.3 else { return (year, ym, nil, mon) }
            guard let dayNum = Int(dayRaw), isValidDay(dayNum, month: monNum) else { return nil }
            let day = String(format: "%02d", dayNum)
            return (year, ym, "\(ym)-\(day)", mon)
        }
        if let m = t.wholeMatch(of: #/^(\d{1,2})月(?:份)?(?:(\d{1,2})[日号])?$/#) {
            guard let monNum = Int(m.1), (1...12).contains(monNum) else { return nil }
            let mon = String(format: "%02d", monNum)
            if let dayRaw = m.2 {
                guard let dayNum = Int(dayRaw), isValidDay(dayNum, month: monNum) else { return nil }
                let day = String(format: "%02d", dayNum)
                return (nil, nil, nil, "\(mon)-\(day)")
            }
            return (nil, nil, nil, mon)
        }
        // 支持「4/18」「4-18」月日简写：只在原始 token 上匹配 [-/]，避免把化验小数「5.5」误判为 5 月 5 日
        if let m = token.wholeMatch(of: #/^(\d{1,2})[/-](\d{1,2})$/#),
           let monNum = Int(m.1), (1...12).contains(monNum),
           let dayNum = Int(m.2), isValidDay(dayNum, month: monNum) {
            let mon = String(format: "%02d", monNum)
            let day = String(format: "%02d", dayNum)
            return (nil, nil, nil, "\(mon)-\(day)")
        }
        return nil
    }

    private nonisolated static func matchesDateToken(_ dateStr: String?, clue: (year: String?, yearMonth: String?, fullDate: String?, month: String?)) -> Bool {
        guard let dateStr, dateStr.count >= 4 else { return false }
        let normalized = String(dateStr.prefix(10)).replacingOccurrences(of: "/", with: "-")
        if let full = clue.fullDate { return normalized == full }
        if let ym = clue.yearMonth { return normalized.hasPrefix(ym) }
        if let year = clue.year { return normalized.hasPrefix(year) }
        if let mon = clue.month {
            if normalized.count >= 10, normalized[normalized.index(normalized.startIndex, offsetBy: 4)] == "-" {
                let mmdd = String(normalized.dropFirst(5))
                return mmdd == mon || mmdd.hasPrefix("\(mon)-")
            }
        }
        return false
    }

    private nonisolated static func matchesFilter(_ doc: GlobalSearchSnapshot.DocumentItem, filter: DocumentFilter) -> Bool {
        if let kind = filter.kindRaw, !kind.isEmpty, doc.kindRaw != kind { return false }
        if let hosp = filter.hospital?.trimmingCharacters(in: .whitespaces), !hosp.isEmpty {
            let hit = (doc.hospital ?? "").localizedStandardContains(hosp)
                || (doc.encounterHospital ?? "").localizedStandardContains(hosp)
            if !hit { return false }
        }
        if let ym = filter.yearMonth, !ym.isEmpty {
            let clue = (year: String?.none, yearMonth: ym, fullDate: String?.none, month: String?.none)
            let hit = matchesDateToken(doc.documentDate, clue: clue)
                || matchesDateToken(doc.encounterDate, clue: clue)
                || matchesDateToken(doc.createdAt, clue: clue)
            if !hit { return false }
        }
        if let days = filter.recentDays {
            let rawDate = doc.createdAt.isEmpty ? (doc.documentDate ?? "") : doc.createdAt
            guard let d = parseFlexibleDate(rawDate) else { return false }
            let startOfToday = Calendar.current.startOfDay(for: filter.referenceDate)
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: startOfToday) ?? .distantPast
            if d < cutoff { return false }
        }
        return true
    }

    private nonisolated static func parseFlexibleDate(_ raw: String) -> Date? {
        guard raw.count >= 10 else { return nil }
        let dayPart = String(raw.prefix(10))
        let f = FormattersCache.date(key: "engine_iso_day") { f in
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd"
        }
        return f.date(from: dayPart)
    }

    private nonisolated static func dateClueLabel(_ clue: (year: String?, yearMonth: String?, fullDate: String?, month: String?)) -> String? {
        if let ym = clue.yearMonth, let mon = Int(ym.suffix(2)), (1...12).contains(mon) { return "\(mon)月" }
        if let mmdd = clue.month {
            if mmdd.contains("-") {
                let parts = mmdd.split(separator: "-")
                if parts.count == 2, let mon = Int(parts[0]), let day = Int(parts[1]), (1...12).contains(mon) {
                    return "\(mon)月\(day)日"
                }
            }
            if let mon = Int(mmdd.prefix(2)), (1...12).contains(mon) { return "\(mon)月" }
        }
        if let year = clue.year { return "\(year)年" }
        return nil
    }

    private nonisolated static func savedDateNote(
        for doc: GlobalSearchSnapshot.DocumentItem,
        clues: [(year: String?, yearMonth: String?, fullDate: String?, month: String?)]
    ) -> String? {
        for clue in clues {
            let matchesReport = matchesDateToken(doc.documentDate, clue: clue) || matchesDateToken(doc.encounterDate, clue: clue)
            if !matchesReport, matchesDateToken(doc.createdAt, clue: clue), let savedLabel = dateClueLabel(clue) {
                let reportLabel: String?
                if let rd = doc.documentDate, rd.count >= 7, let mon = Int(rd.dropFirst(5).prefix(2)), (1...12).contains(mon) {
                    reportLabel = "\(mon)月检查"
                } else {
                    reportLabel = nil
                }
                return reportLabel.map { "\(savedLabel)保存 · \($0)" } ?? "\(savedLabel)保存"
            }
        }
        return nil
    }

    private nonisolated static func uniqueIDs(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }

    nonisolated static func search(
        _ snapshot: GlobalSearchSnapshot,
        query rawQuery: String,
        hospitalSynonymsByToken: [[String]] = [],
        filter: DocumentFilter = DocumentFilter()
    ) -> GlobalSearchResult {
        let rawParts = rawTokenParts(rawQuery)
        let knownHospitals = knownHospitalNames(in: snapshot)
        let basePieces = rawParts.map { splitCompoundToken($0, depth: 0) }
        let tokenPieces = rawParts.map { splitCompoundToken($0, depth: 0, knownHospitals: knownHospitals) }
        let tokens = tokenPieces.flatMap { $0 }
        let filterClues = filter.yearMonth.map {
            [(year: String?.none, yearMonth: $0, fullDate: String?.none, month: String?.none)]
        } ?? []
        if tokens.isEmpty {
            var result = GlobalSearchResult()
            if !filter.isEmpty {
                var seenDocIDs = Set<UUID>()
                let filtered = snapshot.documents.filter { matchesFilter($0, filter: filter) }
                    .sorted { ($0.documentDate ?? $0.createdAt) > ($1.documentDate ?? $1.createdAt) }
                for doc in filtered where seenDocIDs.insert(doc.id).inserted {
                    result.documentIDs.append(doc.id)
                    if let note = savedDateNote(for: doc, clues: filterClues) {
                        result.documentDateNotes[doc.id] = note
                    }
                }
            }
            return result
        }

        // 医院连写拆出的新分词不复用外部按未拆 token 算出的医院别名，避免索引错位污染 AND 约束
        let canAlignSynonyms = hospitalSynonymsByToken.count == basePieces.reduce(0) { $0 + $1.count }
        var builtHospitalSynonyms: [[String]] = []
        builtHospitalSynonyms.reserveCapacity(tokens.count)
        var baseCursor = 0
        for (basePiece, piece) in zip(basePieces, tokenPieces) {
            if basePiece == piece, canAlignSynonyms {
                builtHospitalSynonyms.append(contentsOf: hospitalSynonymsByToken[baseCursor..<(baseCursor + basePiece.count)])
            } else {
                builtHospitalSynonyms.append(contentsOf: repeatElement([], count: piece.count))
            }
            baseCursor += basePiece.count
        }
        let alignedHospitalSynonyms = builtHospitalSynonyms

        let dateClues = tokens.compactMap { datePrefixes(for: $0) } + filterClues
        let expandedByToken: [[String]] = tokens.map { token in
            datePrefixes(for: token) == nil ? expandedTerms(for: token) : [token]
        }

        func tokenMatches(_ idx: Int, dates: [String?], fields: [String?], hospitalFields: [String?] = []) -> Bool {
            let token = tokens[idx]
            if let clue = datePrefixes(for: token) {
                return dates.contains { matchesDateToken($0, clue: clue) }
                    || fields.contains { ($0 ?? "").localizedStandardContains(token) }
            }
            let terms = expandedByToken[idx]
            let tokenHospitalSynonyms = idx < alignedHospitalSynonyms.count ? alignedHospitalSynonyms[idx] : []
            for field in fields {
                guard let field, !field.isEmpty else { continue }
                if terms.contains(where: { field.localizedStandardContains($0) }) { return true }
            }
            for hosp in hospitalFields {
                guard let hosp, !hosp.isEmpty else { continue }
                if terms.contains(where: { hosp.localizedStandardContains($0) })
                    || tokenHospitalSynonyms.contains(where: { hosp.localizedStandardContains($0) }) {
                    return true
                }
            }
            return false
        }

        func allTokensMatch(dates: [String?], fields: [String?], hospitalFields: [String?] = []) -> Bool {
            tokens.indices.allSatisfy { tokenMatches($0, dates: dates, fields: fields, hospitalFields: hospitalFields) }
        }

        var result = GlobalSearchResult()
        result.encounterIDs = snapshot.encounters.filter {
            allTokensMatch(
                dates: [$0.encounterDate],
                fields: [$0.department, $0.diagnosisText, $0.summaryText, $0.conditionNames, $0.collectionName, $0.examItemsText],
                hospitalFields: [$0.hospital]
            )
        }.map(\.id)

        if tokens.count == 1 {
            // 仅在单词查询时附带匹配成员过敏史/血型等备注，避免多词文件检索混入无关入口
            result.memberIDs = snapshot.members.filter {
                allTokensMatch(dates: [], fields: [$0.displayName, $0.notes, $0.birthYear.map(String.init)])
            }.map(\.id)
        }

        let queryDateClues = tokens.compactMap { datePrefixes(for: $0) }
        for doc in snapshot.documents where matchesFilter(doc, filter: filter) {
            let hit = allTokensMatch(
                dates: [doc.documentDate, doc.encounterDate, doc.createdAt],
                fields: [doc.title, doc.kindLabel, doc.ocrText, doc.originalFileName, doc.encounterDepartment, doc.collectionName],
                hospitalFields: [doc.hospital, doc.encounterHospital]
            )
            if hit {
                result.documentIDs.append(doc.id)
                if let note = savedDateNote(for: doc, clues: dateClues) {
                    result.documentDateNotes[doc.id] = note
                }
                if let rc = monthSourceReason(for: doc, clues: queryDateClues) {
                    result.documentReasonNotes[doc.id] = rc.reason
                    if let cross = rc.cross { result.documentCrossDateNotes[doc.id] = cross }
                }
                if let ocr = doc.ocrText, !ocr.isEmpty {
                    for (idx, token) in tokens.enumerated() where datePrefixes(for: token) == nil {
                        if let matchedTerm = expandedByToken[idx].first(where: { ocr.localizedStandardContains($0) }),
                           let snip = snippet(for: ocr, matching: matchedTerm) {
                            result.documentSnippets[doc.id] = snip
                            break
                        }
                    }
                }
            }
        }

        result.observationIDs = snapshot.observations.filter {
            allTokensMatch(
                dates: [$0.observedAt],
                fields: [$0.indicatorName, $0.aliasText, $0.valueText],
                hospitalFields: [$0.hospitalOrLab]
            )
        }.map(\.id)

        if !dateClues.isEmpty, result.documentIDs.count > 1 {
            // 混合召回时优先展示报告/就诊日期本身命中的文件，仅保存时间命中的排在后面并附带说明
            result.documentIDs = result.documentIDs.enumerated().sorted { lhs, rhs in
                let lSaveOnly = result.documentDateNotes[lhs.element] != nil
                let rSaveOnly = result.documentDateNotes[rhs.element] != nil
                return lSaveOnly == rSaveOnly ? lhs.offset < rhs.offset : !lSaveOnly
            }.map(\.element)
        }

        result.medicationIDs = snapshot.medications.filter {
            allTokensMatch(dates: [], fields: [$0.drugName, $0.dosage, $0.frequency, $0.notes])
        }.map(\.id)

        result.expenseIDs = snapshot.expenses.filter {
            allTokensMatch(
                dates: [],
                fields: [$0.notes, $0.statusLabel, $0.formattedTotal],
                hospitalFields: [$0.encounterHospital]
            )
        }.map(\.id)

        result.encounterIDs = uniqueIDs(result.encounterIDs)
        result.documentIDs = uniqueIDs(result.documentIDs)
        result.observationIDs = uniqueIDs(result.observationIDs)
        result.medicationIDs = uniqueIDs(result.medicationIDs)
        result.expenseIDs = uniqueIDs(result.expenseIDs)
        result.memberIDs = uniqueIDs(result.memberIDs)

        // 指标命中时把其来源单据一并召回（去重、过当前筛选并排在直接命中文件之后），方便直接打开原报告
        let docByID = Dictionary(snapshot.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let obsByID = Dictionary(snapshot.observations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var knownDocIDs = Set(result.documentIDs)
        for obsID in result.observationIDs {
            guard let srcID = obsByID[obsID]?.documentID, !knownDocIDs.contains(srcID),
                  let srcDoc = docByID[srcID], matchesFilter(srcDoc, filter: filter) else { continue }
            knownDocIDs.insert(srcID)
            result.documentIDs.append(srcID)
            if result.documentReasonNotes[srcID] == nil,
               let obs = obsByID[obsID], !obs.indicatorName.isEmpty {
                result.documentReasonNotes[srcID] = "含已确认指标：\(obs.indicatorName)"
            }
        }
        return result
    }

    /// 按完整行截取命中行：避免跨行硬切把上一条指标的数值截断后拼到当前指标前；超长单行才在命中处附近省略
    nonisolated static func snippet(for text: String?, matching q: String) -> String? {
        guard let text, !text.isEmpty, !q.isEmpty,
              let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let lineStart = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        let rawLine = String(text[lineStart..<lineEnd])
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        if line.count <= 110 { return line }
        let matchInLine = rawLine.range(of: q, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound ?? rawLine.startIndex
        let offsetInRaw = rawLine.distance(from: rawLine.startIndex, to: matchInLine)
        let startOffset = max(0, offsetInRaw - 24)
        let start = rawLine.index(rawLine.startIndex, offsetBy: startOffset, limitedBy: rawLine.endIndex) ?? rawLine.startIndex
        let end = rawLine.index(start, offsetBy: 110, limitedBy: rawLine.endIndex) ?? rawLine.endIndex
        let prefix = start > rawLine.startIndex ? "…" : ""
        let suffix = end < rawLine.endIndex ? "…" : ""
        return "\(prefix)\(rawLine[start..<end].trimmingCharacters(in: .whitespaces))\(suffix)"
    }
}

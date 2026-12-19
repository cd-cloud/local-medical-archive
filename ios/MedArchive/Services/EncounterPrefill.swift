import Foundation

struct EncounterPrefillInput: Equatable, Sendable {
    let documentDateISO: String?
    let hospitalField: String?
    let kindRaw: String?
    let ocrText: String?
    let candidateDatesISO: [String]
    let candidateHospitals: [String]
    let candidateKindRaws: [String]
}

/// 新建就诊表单的预填结果：只包含有把握的信息，任一字段不确定即为 nil（绝不拿今天或随机项兜底）
struct EncounterPrefill: Equatable, Sendable {
    var date: Date?
    var hospital: String?
    var kind: EncounterKind?

    var hasConfidentDate: Bool { date != nil }

    @MainActor
    static func from(docs: [MedicalDocument], referenceDate: Date = Date()) -> EncounterPrefill {
        let inputs = docs.filter { !$0.isDeleted }.map { doc -> EncounterPrefillInput in
            let snap = ArchiveRepository.decodeSnapshot(of: doc)
            var dates: [String] = []
            var hospitals: [String] = []
            var kinds: [String] = []
            for (idx, cand) in snap.items.enumerated() where !snap.rejectedIndices.contains(idx) {
                switch cand.kind {
                case .date:
                    if let ds = cand.dateString { dates.append(ds) }
                case .hospital:
                    if let h = cand.hospital { hospitals.append(h) }
                case .documentType:
                    if let dt = cand.documentType { kinds.append(dt) }
                default:
                    break
                }
            }
            return EncounterPrefillInput(
                documentDateISO: doc.documentDate?.medicalDateString,
                hospitalField: doc.hospital,
                kindRaw: doc.kindRaw,
                ocrText: doc.ocrText,
                candidateDatesISO: dates,
                candidateHospitals: hospitals,
                candidateKindRaws: kinds
            )
        }
        return make(from: inputs, referenceDate: referenceDate)
    }

    static func make(from inputs: [EncounterPrefillInput], referenceDate: Date) -> EncounterPrefill {
        let date = confidentDate(from: inputs, referenceDate: referenceDate)
        let hospital = confidentHospital(from: inputs)
        let kind = confidentKind(from: inputs)
        return EncounterPrefill(date: date, hospital: hospital, kind: kind)
    }

    // MARK: - 日期：优先已确认字段，否则取本张内唯一未忽略候选；跨单据一致且在合理日期范围内才采用

    private static func confidentDate(from inputs: [EncounterPrefillInput], referenceDate: Date) -> Date? {
        var perDocDates: [String] = []
        for input in inputs {
            let candidates: [String]
            if let confirmed = normalizedISO(input.documentDateISO) {
                candidates = [confirmed]
            } else {
                let unique = Array(Set(input.candidateDatesISO.compactMap { normalizedISO($0) })).sorted()
                candidates = unique.count == 1 ? unique : []
            }
            if let value = candidates.first, isPlausibleDate(value, referenceDate: referenceDate) {
                perDocDates.append(value)
            }
        }
        guard !perDocDates.isEmpty, Set(perDocDates).count == 1 else { return nil }
        return CachedDateFormatters.parseISODate(perDocDates[0])
    }

    private static func normalizedISO(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? trimmed : nil
    }

    private static func isPlausibleDate(_ iso: String, referenceDate: Date) -> Bool {
        guard let date = CachedDateFormatters.parseISODate(iso) else { return false }
        let year = Calendar.current.component(.year, from: date)
        guard year >= 1990 else { return false }
        return date.timeIntervalSince(referenceDate) <= 2 * 86_400
    }

    // MARK: - 医院：已确认字段信任非占位值；未确认 OCR 候选须像真实机构名；跨单据一致才采用

    private static func confidentHospital(from inputs: [EncounterPrefillInput]) -> String? {
        var perDocNames: [String] = []
        for input in inputs {
            if let field = input.hospitalField.map(cleanHospitalName), isNonPlaceholderHospital(field, minLength: 2) {
                perDocNames.append(field)
                continue
            }
            let plausible = input.candidateHospitals
                .map(cleanHospitalName)
                .filter { isPlausibleOCRHospitalName($0) }
            let distinct = Set(plausible.map { normalizeHospitalKey($0) })
            if distinct.count == 1, let first = plausible.first {
                perDocNames.append(first)
            }
        }
        guard !perDocNames.isEmpty else { return nil }
        let keys = Set(perDocNames.map { normalizeHospitalKey($0) })
        guard keys.count == 1 else { return nil }
        return perDocNames[0]
    }

    private static func cleanHospitalName(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeHospitalKey(_ name: String) -> String {
        name.replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")").lowercased()
    }

    private static func isNonPlaceholderHospital(_ name: String, minLength: Int) -> Bool {
        guard name.count >= minLength, name.count <= 32 else { return false }
        let generic: Set<String> = ["医院", "未知医院", "未填写医院", "医院名称", "医疗机构", "机构名称", "不详", "未知", "无", "其他", "其它", "none", "null"]
        return !generic.contains(name.lowercased())
    }

    private static func isPlausibleOCRHospitalName(_ name: String) -> Bool {
        guard isNonPlaceholderHospital(name, minLength: 3) else { return false }
        let suffixPattern = #"医院|卫生院|诊所|门诊部|体检|健康管理中心|保健院|医学检验|检验中心|检验实验室|检测中心|卫生服务中心|医疗中心|医学中心|Hospital|Clinic|Laboratory|美年|爱康|慈铭|瑞慈|美兆"#
        return name.range(of: suffixPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - 类型：仅在有明确单据类型或体检机构线索时给出建议；同次门诊含化验单归医院门诊，纯检验/影像报告归检查检验

    private static func confidentKind(from inputs: [EncounterPrefillInput]) -> EncounterKind? {
        var hints: [EncounterKind] = []
        for input in inputs {
            let hospitalText = [input.hospitalField] + input.candidateHospitals
            let ocrHead = String((input.ocrText ?? "").prefix(300))
            let looksCheckup = hospitalText.contains(where: { h in
                let s = h ?? ""
                return s.contains("体检") || s.range(of: "美年|爱康|慈铭|瑞慈|美兆", options: .regularExpression) != nil
            }) || ocrHead.range(of: "体检报告|健康体检|健康检查报告|总检结论", options: .regularExpression) != nil
            if looksCheckup {
                hints.append(.checkup)
                continue
            }
            let rawKind: String?
            if let k = input.kindRaw, !k.isEmpty {
                rawKind = k
            } else {
                let unique = Set(input.candidateKindRaws)
                rawKind = unique.count == 1 ? unique.first : nil
            }
            switch rawKind {
            case "lab_report", "imaging_report", "pathology_report":
                hints.append(.exam)
            case "discharge_summary":
                hints.append(.inpatient)
            case "emergency_record":
                hints.append(.emergency)
            case "outpatient_record", "prescription":
                hints.append(.outpatient)
            default:
                break
            }
        }
        guard !hints.isEmpty else { return nil }
        if Set(hints).count == 1 { return hints[0] }
        if hints.allSatisfy({ $0 == .checkup || $0 == .exam }) { return .checkup }
        let visitHints = hints.filter { $0 != .exam && $0 != .checkup }
        if !visitHints.isEmpty {
            if Set(visitHints).count == 1 { return visitHints[0] }
            if visitHints.contains(.outpatient) { return .outpatient }
        }
        return nil
    }
}

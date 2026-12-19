import Foundation

enum EncounterKind: String, Codable, CaseIterable, Identifiable {
    case outpatient, emergency, inpatient, exam, checkup, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .outpatient: "门诊"
        case .emergency: "急诊"
        case .inpatient: "住院"
        case .exam: "检查检验"
        case .checkup: "体检"
        case .other: "其他"
        }
    }
}

/// 单据在看病详情页中的归组分类，便于一眼看清「检验检查 / 病历与处方 / 费用票据」
enum DocumentCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case labAndExam = "lab_and_exam"
    case recordAndPrescription = "record_and_prescription"
    case billing = "billing"
    case other = "other"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .labAndExam: "检验检查"
        case .recordAndPrescription: "病历与处方"
        case .billing: "费用票据"
        case .other: "其他单据"
        }
    }

    var sortOrder: Int {
        switch self {
        case .labAndExam: 0
        case .recordAndPrescription: 1
        case .billing: 2
        case .other: 3
        }
    }
}

enum DocumentKind: String, Codable, CaseIterable, Identifiable {
    case outpatientRecord = "outpatient_record"
    case emergencyRecord = "emergency_record"
    case dischargeSummary = "discharge_summary"
    case prescription = "prescription"
    case labReport = "lab_report"
    case imagingReport = "imaging_report"
    case pathologyReport = "pathology_report"
    case invoice = "invoice"
    case reimbursement = "reimbursement"
    case guidance = "guidance"
    case other = "other"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .outpatientRecord: "门诊病历"
        case .emergencyRecord: "急诊病历"
        case .dischargeSummary: "住院/出院资料"
        case .prescription: "医嘱/处方"
        case .labReport: "检验报告"
        case .imagingReport: "检查/影像报告"
        case .pathologyReport: "病理报告"
        case .invoice: "发票/费用清单"
        case .reimbursement: "报销材料"
        case .guidance: "导引/申请单"
        case .other: "其他"
        }
    }

    var category: DocumentCategory {
        switch self {
        case .labReport, .imagingReport, .pathologyReport: .labAndExam
        case .outpatientRecord, .emergencyRecord, .dischargeSummary, .prescription, .guidance: .recordAndPrescription
        case .invoice, .reimbursement: .billing
        case .other: .other
        }
    }

    var iconName: String {
        switch self {
        case .outpatientRecord, .emergencyRecord, .dischargeSummary: "doc.text"
        case .prescription: "pills"
        case .labReport: "waveform.path.ecg"
        case .imagingReport: "photo.on.rectangle"
        case .pathologyReport: "doc.text.magnifyingglass"
        case .invoice: "yensign.circle"
        case .reimbursement: "creditcard"
        case .guidance: "list.bullet.rectangle"
        case .other: "doc"
        }
    }
}

/// 单据类型菜单的场景化精简规则：顶层只放当前就诊类型最常用的 4–6 项（含「发票/费用清单」「其他」），
/// 其余收进「更多单据类型」子菜单；当前已选类型若不在常用列表则自动提升到顶层，保证选中态始终可见。
/// 仅收敛菜单展示，不修改 DocumentKind 原始枚举值与跨端备份格式。
enum DocumentKindMenuOptions {
    static func primaryKinds(encounterKind: EncounterKind?, current: DocumentKind? = nil) -> [DocumentKind] {
        var base: [DocumentKind]
        switch encounterKind {
        case .exam:
            base = [.labReport, .imagingReport, .pathologyReport, .invoice]
        case .checkup:
            base = [.labReport, .imagingReport, .invoice]
        case .emergency:
            base = [.emergencyRecord, .prescription, .labReport, .imagingReport, .invoice]
        case .inpatient:
            base = [.dischargeSummary, .prescription, .labReport, .imagingReport, .invoice]
        case .outpatient, .other, nil:
            base = [.outpatientRecord, .prescription, .labReport, .imagingReport, .invoice]
        }
        if let current, current != .other, !base.contains(current) {
            base.append(current)
        }
        base.append(.other)
        return base
    }

    static func moreKinds(encounterKind: EncounterKind?, current: DocumentKind? = nil) -> [DocumentKind] {
        let primary = Set(primaryKinds(encounterKind: encounterKind, current: current))
        return DocumentKind.allCases.filter { !primary.contains($0) }
    }
}

enum ReimbursementStatus: String, Codable, CaseIterable, Identifiable {
    case notSubmitted = "not_submitted"
    case processing
    case reimbursed
    case partial
    case notRequired = "not_required"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .notSubmitted: "待报销"
        case .processing: "报销中"
        case .reimbursed: "已报销"
        case .partial: "部分报销"
        case .notRequired: "无需报销"
        }
    }
}

extension String {
    /// 展示层统一将中英文分号分隔的多项诊断整理为「 · 」间隔，不改动原始存储内容
    var medicalDiagnosisDisplay: String {
        guard contains(";") || contains("；") else { return self }
        return components(separatedBy: CharacterSet(charactersIn: ";；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

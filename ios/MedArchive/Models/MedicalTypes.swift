import Foundation

enum EncounterKind: String, Codable, CaseIterable, Identifiable {
    case outpatient, emergency, inpatient, checkup, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .outpatient: "门诊"
        case .emergency: "急诊"
        case .inpatient: "住院"
        case .checkup: "体检"
        case .other: "其他"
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
        case .notSubmitted: "未提交"
        case .processing: "处理中"
        case .reimbursed: "已报销"
        case .partial: "部分报销"
        case .notRequired: "无需报销"
        }
    }
}

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case followup, exam, document, reimbursement, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .followup: "复诊"
        case .exam: "检查/检验"
        case .document: "资料补办"
        case .reimbursement: "报销"
        case .other: "其他"
        }
    }
}

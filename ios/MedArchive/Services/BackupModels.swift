import Foundation

/// lma-portable-v1:与电脑端共享的可移植备份 JSON 结构(版本化、与具体 ORM 存储解耦)
struct PortableBackup: Codable, Sendable {
    static let currentFormat = "lma-portable-v1"

    var format: String = Self.currentFormat
    var createdAt: String
    var source: String
    var members: [MemberDTO]
    var encounters: [EncounterDTO]
    var documents: [DocumentDTO]
    var conditions: [ConditionDTO]
    var indicators: [IndicatorDTO]
    var observations: [ObservationDTO]
    var actionItems: [ActionItemDTO]
    var expenses: [ExpenseDTO]

    struct MemberDTO: Codable, Sendable {
        var id: String
        var displayName: String
        var birthYear: Int?
        var notes: String?
        var createdAt: String
    }

    struct EncounterDTO: Codable, Sendable {
        var id: String
        var memberId: String
        var encounterDate: String?
        var hospital: String?
        var department: String?
        var encounterType: String
        var diagnosisText: String?
        var summaryText: String?
        var sourceType: String
        var createdAt: String
    }

    struct DocumentDTO: Codable, Sendable {
        var id: String
        var memberId: String?
        var encounterId: String?
        var title: String
        var documentType: String?
        var documentDate: String?
        var hospital: String?
        var archiveFile: String
        var originalFilename: String
        var mimeType: String
        var sha256: String
        var ocrText: String?
        var ocrEngine: String
        var isReady: Bool
        var candidates: [ParsedCandidate]? = nil
        var confirmedIndices: [Int]
        var rejectedIndices: [Int]
        var createdAt: String
    }

    struct ConditionDTO: Codable, Sendable {
        var id: String
        var name: String
        var aliases: [String]
        var isActive: Bool
        var encounterIds: [String]
        var documentIds: [String]
    }

    struct IndicatorDTO: Codable, Sendable {
        var id: String
        var categoryName: String
        var canonicalName: String
        var aliases: [String]
        var commonUnits: [String]
        var loinc: String?
        var isActive: Bool
    }

    struct ObservationDTO: Codable, Sendable {
        var id: String
        var memberId: String
        var encounterId: String?
        var indicatorId: String
        var documentId: String?
        var observedAt: String
        var valueNumeric: Double?
        var valueText: String?
        var unit: String?
        var referenceLow: Double?
        var referenceHigh: Double?
        var referenceText: String?
        var hospitalOrLab: String?
        var sourceSnippet: String?
        var sourceType: String
        var isConfirmed: Bool
    }

    struct ActionItemDTO: Codable, Sendable {
        var id: String
        var memberId: String
        var encounterId: String?
        var documentId: String?
        var actionType: String
        var title: String
        var instructionsText: String?
        var dueAt: String?
        var status: String
        var sourceSnippet: String?
        var sourceType: String
    }

    struct ExpenseDTO: Codable, Sendable {
        var id: String
        var encounterId: String?
        var documentId: String?
        var expenseDate: String?
        var totalAmountCents: Int?
        var selfPayAmountCents: Int?
        var insurancePaidAmountCents: Int?
        var reimbursedAmountCents: Int?
        var reimbursementStatus: String
        var notes: String?
        var sourceType: String
        var isConfirmed: Bool
    }
}

struct BackupManifest: Codable, Sendable {
    var format: String
    var createdAt: String
    var appVersion: String
    var encrypted: Bool
    var kdf: String? = nil
    var saltHex: String? = nil
    var documentsCount: Int
}

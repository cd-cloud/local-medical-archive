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
    var expenses: [ExpenseDTO]
    var medications: [MedicationDTO] = []

    private enum CodingKeys: String, CodingKey {
        case format, createdAt, source, members, encounters, documents, conditions, indicators, observations, expenses, medications
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? Self.currentFormat
        createdAt = try c.decode(String.self, forKey: .createdAt)
        source = try c.decode(String.self, forKey: .source)
        members = try c.decode([MemberDTO].self, forKey: .members)
        encounters = try c.decode([EncounterDTO].self, forKey: .encounters)
        documents = try c.decode([DocumentDTO].self, forKey: .documents)
        conditions = try c.decode([ConditionDTO].self, forKey: .conditions)
        indicators = try c.decode([IndicatorDTO].self, forKey: .indicators)
        observations = try c.decode([ObservationDTO].self, forKey: .observations)
        expenses = try c.decode([ExpenseDTO].self, forKey: .expenses)
        medications = try c.decodeIfPresent([MedicationDTO].self, forKey: .medications) ?? []
    }

    init(createdAt: String, source: String, members: [MemberDTO], encounters: [EncounterDTO],
         documents: [DocumentDTO], conditions: [ConditionDTO], indicators: [IndicatorDTO],
         observations: [ObservationDTO], expenses: [ExpenseDTO],
         medications: [MedicationDTO] = []) {
        self.createdAt = createdAt
        self.source = source
        self.members = members
        self.encounters = encounters
        self.documents = documents
        self.conditions = conditions
        self.indicators = indicators
        self.observations = observations
        self.expenses = expenses
        self.medications = medications
    }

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
        var collectionId: String? = nil
        var collectionName: String? = nil
        var collectionStatus: String? = nil
        var collectionNote: String? = nil
        var examItemsText: String? = nil
        var examPairs: [ExamItemPair]? = nil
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
        var droppedUnsupportedCandidates: Bool = false

        private enum CodingKeys: String, CodingKey {
            case id, memberId, encounterId, title, documentType, documentDate, hospital
            case archiveFile, originalFilename, mimeType, sha256, ocrText, ocrEngine, isReady
            case candidates, confirmedIndices, rejectedIndices, createdAt
        }

        init(id: String, memberId: String?, encounterId: String?, title: String,
             documentType: String?, documentDate: String?, hospital: String?,
             archiveFile: String, originalFilename: String, mimeType: String, sha256: String,
             ocrText: String?, ocrEngine: String, isReady: Bool,
             candidates: [ParsedCandidate]? = nil, confirmedIndices: [Int], rejectedIndices: [Int],
             createdAt: String, droppedUnsupportedCandidates: Bool = false) {
            self.id = id
            self.memberId = memberId
            self.encounterId = encounterId
            self.title = title
            self.documentType = documentType
            self.documentDate = documentDate
            self.hospital = hospital
            self.archiveFile = archiveFile
            self.originalFilename = originalFilename
            self.mimeType = mimeType
            self.sha256 = sha256
            self.ocrText = ocrText
            self.ocrEngine = ocrEngine
            self.isReady = isReady
            self.candidates = candidates
            self.confirmedIndices = confirmedIndices
            self.rejectedIndices = rejectedIndices
            self.createdAt = createdAt
            self.droppedUnsupportedCandidates = droppedUnsupportedCandidates
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            memberId = try c.decodeIfPresent(String.self, forKey: .memberId)
            encounterId = try c.decodeIfPresent(String.self, forKey: .encounterId)
            title = try c.decode(String.self, forKey: .title)
            documentType = try c.decodeIfPresent(String.self, forKey: .documentType)
            documentDate = try c.decodeIfPresent(String.self, forKey: .documentDate)
            hospital = try c.decodeIfPresent(String.self, forKey: .hospital)
            archiveFile = try c.decode(String.self, forKey: .archiveFile)
            originalFilename = try c.decode(String.self, forKey: .originalFilename)
            mimeType = try c.decode(String.self, forKey: .mimeType)
            sha256 = try c.decode(String.self, forKey: .sha256)
            ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText)
            ocrEngine = try c.decodeIfPresent(String.self, forKey: .ocrEngine) ?? "none"
            isReady = try c.decodeIfPresent(Bool.self, forKey: .isReady) ?? false
            let rawConfirmed = try c.decodeIfPresent([Int].self, forKey: .confirmedIndices) ?? []
            let rawRejected = try c.decodeIfPresent([Int].self, forKey: .rejectedIndices) ?? []
            createdAt = try c.decode(String.self, forKey: .createdAt)
            if let rawItems = try c.decodeIfPresent([RawJSON].self, forKey: .candidates) {
                let snapshot = try CandidateSnapshotDecoder.decode(
                    rawItems: rawItems, confirmedIndices: rawConfirmed, rejectedIndices: rawRejected
                )
                candidates = snapshot.items
                confirmedIndices = snapshot.confirmedIndices
                rejectedIndices = snapshot.rejectedIndices
                droppedUnsupportedCandidates = snapshot.droppedUnsupportedEntries
            } else {
                candidates = nil
                confirmedIndices = rawConfirmed
                rejectedIndices = rawRejected
                droppedUnsupportedCandidates = false
            }
        }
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
        var memberId: String? = nil
    }

    struct MedicationDTO: Codable, Sendable {
        var id: String
        var memberId: String
        var encounterId: String?
        var documentId: String?
        var drugName: String
        var dosage: String?
        var frequency: String?
        var durationText: String?
        var startDate: String?
        var isActive: Bool
        var notes: String?
        var sourceSnippet: String?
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

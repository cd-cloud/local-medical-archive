import Foundation
import SwiftData

@Model
final class FamilyMember {
    @Attribute(.unique) var id: UUID
    var displayName: String
    var birthYear: Int?
    var notes: String?
    var isDemo: Bool = false
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \Encounter.member) var encounters: [Encounter] = []
    @Relationship(deleteRule: .nullify, inverse: \MedicalDocument.member) var documents: [MedicalDocument] = []
    @Relationship(deleteRule: .cascade, inverse: \ObservationRecord.member) var observations: [ObservationRecord] = []
    @Relationship(deleteRule: .cascade, inverse: \ActionItemRecord.member) var actionItems: [ActionItemRecord] = []
    @Relationship(deleteRule: .cascade, inverse: \MedicationRecord.member) var medications: [MedicationRecord] = []

    init(displayName: String, birthYear: Int? = nil, notes: String? = nil) {
        self.id = UUID()
        self.displayName = displayName
        self.birthYear = birthYear
        self.notes = notes
        self.createdAt = Date()
    }
}

@Model
final class Encounter {
    @Attribute(.unique) var id: UUID
    var member: FamilyMember?
    var encounterDate: Date?
    var hospital: String?
    var department: String?
    var kindRaw: String
    var diagnosisText: String?
    var summaryText: String?
    var sourceType: String
    var createdAt: Date

    @Relationship(deleteRule: .nullify, inverse: \MedicalDocument.encounter) var documents: [MedicalDocument] = []

    var kind: EncounterKind {
        get { EncounterKind(rawValue: kindRaw) ?? .outpatient }
        set { kindRaw = newValue.rawValue }
    }

    init(member: FamilyMember, encounterDate: Date? = nil, hospital: String? = nil,
         department: String? = nil, kind: EncounterKind = .outpatient,
         diagnosisText: String? = nil, summaryText: String? = nil) {
        self.id = UUID()
        self.member = member
        self.encounterDate = encounterDate
        self.hospital = hospital
        self.department = department
        self.kindRaw = kind.rawValue
        self.diagnosisText = diagnosisText
        self.summaryText = summaryText
        self.sourceType = "manual"
        self.createdAt = Date()
    }
}

@Model
final class MedicalDocument {
    @Attribute(.unique) var id: UUID
    var member: FamilyMember?
    var encounter: Encounter?
    var title: String
    var kindRaw: String?
    var documentDate: Date?
    var hospital: String?
    var storedFileName: String
    var originalFileName: String
    var mimeType: String
    @Attribute(.unique) var sha256: String
    var ocrText: String?
    var ocrEngine: String
    var isReady: Bool
    var recognitionError: String? = nil
    var candidatesData: Data?
    var confirmedIndices: [Int] = []
    var rejectedIndices: [Int] = []
    var createdAt: Date

    var kind: DocumentKind? {
        get { kindRaw.flatMap(DocumentKind.init(rawValue:)) }
        set { kindRaw = newValue?.rawValue }
    }

    init(member: FamilyMember?, title: String, storedFileName: String, originalFileName: String,
         mimeType: String, sha256: String, ocrEngine: String = "none") {
        self.id = UUID()
        self.member = member
        self.title = title
        self.storedFileName = storedFileName
        self.originalFileName = originalFileName
        self.mimeType = mimeType
        self.sha256 = sha256
        self.ocrEngine = ocrEngine
        self.isReady = false
        self.createdAt = Date()
    }
}

@Model
final class ConditionTag {
    @Attribute(.unique) var id: UUID
    var name: String
    var aliases: [String] = []
    var isActive: Bool = true
    var encounterIDs: [UUID] = []
    var documentIDs: [UUID] = []

    init(name: String, aliases: [String] = []) {
        self.id = UUID()
        self.name = name
        self.aliases = aliases
    }
}

@Model
final class IndicatorDefinition {
    @Attribute(.unique) var id: UUID
    var categoryName: String
    var canonicalName: String
    var aliases: [String] = []
    var commonUnits: [String] = []
    var loinc: String?
    var isActive: Bool = true

    init(categoryName: String, canonicalName: String, aliases: [String] = [],
         commonUnits: [String] = [], loinc: String? = nil) {
        self.id = UUID()
        self.categoryName = categoryName
        self.canonicalName = canonicalName
        self.aliases = aliases
        self.commonUnits = commonUnits
        self.loinc = loinc
    }
}

@Model
final class ObservationRecord {
    @Attribute(.unique) var id: UUID
    var member: FamilyMember?
    var encounter: Encounter?
    var indicator: IndicatorDefinition?
    var document: MedicalDocument?
    var observedAt: Date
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
    var createdAt: Date

    init(member: FamilyMember, indicator: IndicatorDefinition, observedAt: Date,
         valueNumeric: Double? = nil, valueText: String? = nil, unit: String? = nil,
         referenceLow: Double? = nil, referenceHigh: Double? = nil, referenceText: String? = nil,
         hospitalOrLab: String? = nil, document: MedicalDocument? = nil, encounter: Encounter? = nil,
         sourceSnippet: String? = nil, sourceType: String = "manual", isConfirmed: Bool = true) {
        self.id = UUID()
        self.member = member
        self.indicator = indicator
        self.observedAt = observedAt
        self.valueNumeric = valueNumeric
        self.valueText = valueText
        self.unit = unit
        self.referenceLow = referenceLow
        self.referenceHigh = referenceHigh
        self.referenceText = referenceText
        self.hospitalOrLab = hospitalOrLab
        self.document = document
        self.encounter = encounter
        self.sourceSnippet = sourceSnippet
        self.sourceType = sourceType
        self.isConfirmed = isConfirmed
        self.createdAt = Date()
    }
}

@Model
final class ActionItemRecord {
    @Attribute(.unique) var id: UUID
    var member: FamilyMember?
    var encounter: Encounter?
    var sourceDocument: MedicalDocument?
    var kindRaw: String
    var title: String
    var instructionsText: String?
    var dueDate: Date?
    var isDone: Bool
    var isCancelled: Bool
    var sourceSnippet: String?
    var sourceType: String
    var createdAt: Date

    var kind: ActionKind {
        get { ActionKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }

    var isOverdue: Bool {
        guard !isDone, !isCancelled, let dueDate else { return false }
        return Calendar.current.startOfDay(for: dueDate) < Calendar.current.startOfDay(for: Date())
    }

    init(member: FamilyMember, title: String, kind: ActionKind = .followup,
         dueDate: Date? = nil, encounter: Encounter? = nil, instructionsText: String? = nil,
         sourceDocument: MedicalDocument? = nil, sourceSnippet: String? = nil, sourceType: String = "manual") {
        self.id = UUID()
        self.member = member
        self.title = title
        self.kindRaw = kind.rawValue
        self.dueDate = dueDate
        self.encounter = encounter
        self.instructionsText = instructionsText
        self.sourceDocument = sourceDocument
        self.sourceSnippet = sourceSnippet
        self.sourceType = sourceType
        self.isDone = false
        self.isCancelled = false
        self.createdAt = Date()
    }
}

@Model
final class ExpenseRecord {
    @Attribute(.unique) var id: UUID
    var encounter: Encounter?
    var document: MedicalDocument?
    var expenseDate: Date?
    var totalCents: Int?
    var selfPayCents: Int?
    var insurancePaidCents: Int?
    var reimbursedCents: Int?
    var statusRaw: String
    var notes: String?
    var sourceType: String
    var isConfirmed: Bool
    var createdAt: Date

    var status: ReimbursementStatus {
        get { ReimbursementStatus(rawValue: statusRaw) ?? .notSubmitted }
        set { statusRaw = newValue.rawValue }
    }

    init(encounter: Encounter?, expenseDate: Date? = nil, totalCents: Int? = nil,
         selfPayCents: Int? = nil, insurancePaidCents: Int? = nil, reimbursedCents: Int? = nil,
         status: ReimbursementStatus = .notSubmitted, notes: String? = nil,
         document: MedicalDocument? = nil, sourceType: String = "manual", isConfirmed: Bool = true) {
        self.id = UUID()
        self.encounter = encounter
        self.expenseDate = expenseDate
        self.totalCents = totalCents
        self.selfPayCents = selfPayCents
        self.insurancePaidCents = insurancePaidCents
        self.reimbursedCents = reimbursedCents
        self.statusRaw = status.rawValue
        self.notes = notes
        self.document = document
        self.sourceType = sourceType
        self.isConfirmed = isConfirmed
        self.createdAt = Date()
    }
}

@Model
final class MedicationRecord {
    @Attribute(.unique) var id: UUID
    var member: FamilyMember?
    var encounter: Encounter?
    var document: MedicalDocument?
    var drugName: String
    var dosage: String?
    var frequency: String?
    var durationText: String?
    var startDate: Date?
    var isActive: Bool
    var notes: String?
    var sourceSnippet: String?
    var sourceType: String
    var isConfirmed: Bool
    var createdAt: Date

    init(member: FamilyMember, drugName: String, dosage: String? = nil, frequency: String? = nil,
         durationText: String? = nil, startDate: Date? = nil, isActive: Bool = true,
         notes: String? = nil, document: MedicalDocument? = nil, encounter: Encounter? = nil,
         sourceSnippet: String? = nil, sourceType: String = "manual", isConfirmed: Bool = true) {
        self.id = UUID()
        self.member = member
        self.drugName = drugName
        self.dosage = dosage
        self.frequency = frequency
        self.durationText = durationText
        self.startDate = startDate
        self.isActive = isActive
        self.notes = notes
        self.document = document
        self.encounter = encounter
        self.sourceSnippet = sourceSnippet
        self.sourceType = sourceType
        self.isConfirmed = isConfirmed
        self.createdAt = Date()
    }
}

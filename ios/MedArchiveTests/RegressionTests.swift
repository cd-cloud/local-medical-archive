import Foundation
import SwiftData
import Testing
@testable import MedArchive

@MainActor
struct RegressionTests {
    private func container() throws -> ModelContainer {
        let schema = Schema([FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self, MedicationRecord.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        container.mainContext.autosaveEnabled = false
        return container
    }

    @Test func observationRejectsNonFiniteAndInvalidReferenceRanges() throws {
        for raw in ["nan", "inf", "-inf", "1e309", "<inf"] {
            #expect(throws: ObservationInputError.self) {
                _ = try ObservationValueParser.validated(raw, low: "", high: "")
            }
        }
        for bounds in [("abc", ""), ("nan", ""), ("10", "1")] {
            #expect(throws: ObservationInputError.self) {
                _ = try ObservationValueParser.validated("7.2", low: bounds.0, high: bounds.1)
            }
        }
        let text = try ObservationValueParser.validated("阴性 🧪", low: "", high: "")
        #expect(text.numeric == nil && text.text == "阴性 🧪")
    }

    @Test func amountOverflowCannotBecomeAnotherValidAmount() {
        #expect(MoneyParser.toCents("999999999999999999.99") == nil)
        #expect(MoneyParser.toCents("1000000000.00") == MoneyParser.maximumCents)
        #expect(MoneyParser.toCents("1000000000.01") == nil)
        #expect(MoneyParser.formatYuan(MoneyParser.sumCents([Int.max, Int.max])) == "¥184467440737095516.14")
    }

    @Test func deceptivePublicHostRequiresRemoteConsent() {
        for host in ["10.attacker.example", "192.168.attacker.example", "172.16.attacker.example"] {
            #expect(!AISettingsStore.isLocalEndpoint("https://\(host)"))
            #expect(throws: AIConfigError.remoteNotAuthorized) {
                try AISettingsStore.validate(baseURL: "https://\(host)", model: "test", apiKey: "", allowRemote: false)
            }
        }
        #expect(AIEndpointPolicy.origin("https://a.example/v1") == AIEndpointPolicy.origin("https://a.example:443/v2"))
        #expect(AIEndpointPolicy.origin("https://a.example") != AIEndpointPolicy.origin("https://b.example"))
    }

    @Test func changedReferenceRequiresReviewAndUpdatesExistingObservation() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "虚构测试成员")
        context.insert(member)
        let doc = MedicalDocument(member: member, title: "测试报告", storedFileName: "missing.pdf",
                                  originalFileName: "test.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        context.insert(doc)
        var candidate = ParsedCandidate(kind: .observation, provider: "test", name: "空腹血糖",
                                        valueNumeric: 7.2, unit: "mmol/L", referenceHigh: 6.1)
        try repo.saveCandidates([candidate], on: doc)
        try repo.confirmCandidate(on: doc, at: 0)
        let first = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first)
        let originalID = first.id
        candidate.referenceHigh = 7.8
        try repo.saveCandidates([candidate], on: doc)
        #expect(doc.confirmedIndices.isEmpty)
        try repo.confirmCandidate(on: doc, at: 0)
        let records = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(records.count == 1 && records[0].id == originalID)
        #expect(records[0].referenceHigh == 7.8)
    }

    @Test func failedActionRollsBackAndDoesNotLeaveAnAutosavePending() throws {
        let container = try container()
        let context = container.mainContext
        let success = Persistence.perform(context) {
            context.insert(FamilyMember(displayName: "不可保存"))
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(!success)
        #expect(!context.hasChanges)
        #expect(try context.fetch(FetchDescriptor<FamilyMember>()).isEmpty)
        #expect(PersistenceErrors.shared.message != nil)
        PersistenceErrors.shared.message = nil
    }

    @Test func missingOriginalFailsRecognitionWithAnExplicitRetryState() throws {
        let container = try container()
        let context = container.mainContext
        let doc = MedicalDocument(member: nil, title: "缺失原件", storedFileName: "\(UUID()).pdf",
                                  originalFileName: "missing.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        context.insert(doc)
        try context.save()
        var finished = false
        DocumentIngestService.recognizeExisting(doc, context: context, onFinish: { finished = true })
        #expect(finished && !doc.isReady && doc.recognitionError != nil)
        #expect(doc.ocrEngine == "failed")
    }

    @Test func missingOriginalPreventsExportInsteadOfSilentlySkippingIt() async throws {
        let container = try container()
        let context = container.mainContext
        let doc = MedicalDocument(member: nil, title: "缺失原件", storedFileName: "\(UUID()).pdf",
                                  originalFileName: "missing.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        context.insert(doc)
        try context.save()
        await #expect(throws: BackupError.self) { _ = try await BackupService(context: context).exportBackup(password: "pw") }
    }

    @Test func sharingRetainsOriginalAndMetadataWhenStorageFails() throws {
        let container = try container()
        let context = container.mainContext
        context.insert(FamilyMember(displayName: "虚构测试"))
        try context.save()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString
        let metadata = directory.appendingPathComponent("\(id).json")
        let original = directory.appendingPathComponent("\(id).bin")
        try JSONEncoder().encode(SharedInboxItem(id: id, originalFileName: "test.pdf",
            mimeType: "application/pdf", createdAt: "2026-12-03T00:00:00Z")).write(to: metadata)
        try Data("original".utf8).write(to: original)
        let imported = SharedInboxService.drain(inboxDirectory: directory, into: context) { _, _, _, _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(imported.isEmpty && SharedInboxService.lastFailureCount == 1)
        #expect(FileManager.default.fileExists(atPath: metadata.path))
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }

    @Test func redactionCoversEnglishAndLongNamesWithoutClaimingCompleteness() {
        let safe = TextRedactor.deidentify("姓名：Alice Zhang\n姓名：阿依古丽·测试\n住址：虚构路88号\n空腹血糖 7.2 mmol/L")
        #expect(!safe.contains("Alice Zhang") && !safe.contains("阿依古丽") && !safe.contains("虚构路88号"))
        #expect(safe.contains("7.2 mmol/L"))
    }
}

import CoreText
import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct RegressionTests {
    private func container() throws -> ModelContainer {
        let schema = Schema([FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ExpenseRecord.self, MedicationRecord.self])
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
        let success = Persistence.update(context) {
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

    @Test func deleteDocumentRemovesUnarchivedRecordsAndDetachesArchivedOnes() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "虚构测试成员")
        let enc = Encounter(member: member, encounterDate: Date(), hospital: "测试医院")
        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖")
        context.insert(member)
        context.insert(enc)
        context.insert(ind)
        let doc = try repo.ingest(data: Data("doc-\(UUID())".utf8), originalFileName: "a.jpg", mimeType: "image/jpeg", member: member)

        let looseObs = ObservationRecord(member: member, indicator: ind, observedAt: Date(), valueNumeric: 5.5, document: doc)
        let looseExp = ExpenseRecord(encounter: nil, totalCents: 1000, document: doc)
        let looseMed = MedicationRecord(member: member, drugName: "二甲双胍", document: doc)
        let keptObs = ObservationRecord(member: member, indicator: ind, observedAt: Date(), valueNumeric: 6.1, document: doc, encounter: enc)
        let keptExp = ExpenseRecord(encounter: enc, totalCents: 2000, document: doc)
        let keptMed = MedicationRecord(member: member, drugName: "阿司匹林", document: doc, encounter: enc)
        let tag = ConditionTag(name: "糖尿病")
        tag.documentIDs = [doc.id]
        context.insert(looseObs)
        context.insert(keptObs)
        context.insert(looseExp)
        context.insert(keptExp)
        context.insert(looseMed)
        context.insert(keptMed)
        context.insert(tag)
        try context.save()

        try repo.deleteDocument(doc)

        #expect(try context.fetch(FetchDescriptor<ObservationRecord>()).map(\.id) == [keptObs.id])
        #expect(try context.fetch(FetchDescriptor<ExpenseRecord>()).map(\.id) == [keptExp.id])
        #expect(try context.fetch(FetchDescriptor<MedicationRecord>()).map(\.id) == [keptMed.id])
        #expect(keptObs.document == nil && keptExp.document == nil && keptMed.document == nil)
        #expect(keptObs.encounter?.id == enc.id && keptExp.encounter?.id == enc.id && keptMed.encounter?.id == enc.id)
        #expect(try context.fetch(FetchDescriptor<ConditionTag>()).first?.documentIDs.isEmpty == true)
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
    }

    @Test func observationComparatorValidationRejectsMalformedForms() {
        for (raw, expected) in [("<0.01", 0.01), ("<=0.05", 0.05), ("<= 0.05", 0.05), (">=100", 100.0), (">= 100", 100.0), ("≤0.5", 0.5)] {
            let parsed = ObservationValueParser.parse(raw)
            #expect(parsed.numeric == expected && parsed.text == raw, "应接受合法比较符: \(raw)")
        }
        #expect(ObservationValueParser.parse("阴性").text == "阴性")
        for bad in ["≤=5", "≥=5", "< = 5", "> = 5", "<<5", "<>", "<", "<=", "<inf", "=5", "5<10"] {
            let parsed = ObservationValueParser.parse(bad)
            #expect(parsed.numeric == nil && parsed.text == nil, "应拒绝畸形比较符: \(bad)")
        }
    }

    @Test func parserExtractsDoubleCharacterComparatorsAndSharedRulesCompile() throws {
        let text = """
        检验报告单
        降钙素原 PCT <=0.05 ng/mL <0.5
        C反应蛋白 CRP >=10.0 mg/L 0-8
        """
        let cands = MedicalTextParser().parse(text: text)
        let pct = try #require(cands.first { $0.kind == .observation && $0.name == "降钙素原" })
        #expect(pct.valueNumeric == 0.05 && pct.valueText == "<=0.05" && pct.unit == "ng/mL" && pct.referenceHigh == 0.5)
        let crp = try #require(cands.first { $0.kind == .observation && $0.name == "C反应蛋白" })
        #expect(crp.valueNumeric == 10.0 && crp.valueText == ">=10.0" && crp.unit == "mg/L" && crp.flag == "↑")

        if let url = Bundle.main.url(forResource: "rules", withExtension: "json")
            ?? Bundle(for: RegressionBundleToken.self).url(forResource: "rules", withExtension: "json") {
            let obj = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            for item in obj["doc_type_rules"] as? [[String: String]] ?? [] {
                #expect((try? NSRegularExpression(pattern: item["pattern"] ?? "")) != nil)
            }
            for item in obj["header_short_rules"] as? [[String: String]] ?? [] {
                #expect((try? NSRegularExpression(pattern: item["pattern"] ?? "")) != nil)
            }
            for item in obj["ocr_unit_fixes"] as? [[String: String]] ?? [] {
                #expect((try? NSRegularExpression(pattern: item["pattern"] ?? "")) != nil)
            }
        }
    }

    @Test func reconstructLinesHandlesBothClockwiseAndCounterclockwise90DegreeRotations() {
        // 逆时针 90°（页顶朝左）：首行 minX 小，行首 midY 小
        let ccw = [
            OCRTextBlock(text: "空腹血糖", minX: 0.20, midY: 0.20, height: 0.14, width: 0.02),
            OCRTextBlock(text: "5.42", minX: 0.20, midY: 0.50, height: 0.08, width: 0.02),
            OCRTextBlock(text: "mmol/L", minX: 0.20, midY: 0.72, height: 0.12, width: 0.02),
            OCRTextBlock(text: "血红蛋白", minX: 0.35, midY: 0.20, height: 0.14, width: 0.02),
            OCRTextBlock(text: "128", minX: 0.35, midY: 0.50, height: 0.07, width: 0.02),
        ]
        // 顺时针 90°（页顶朝右）：首行 minX 大，行首 midY 大
        let cw = [
            OCRTextBlock(text: "空腹血糖", minX: 0.80, midY: 0.80, height: 0.14, width: 0.02),
            OCRTextBlock(text: "5.42", minX: 0.80, midY: 0.50, height: 0.08, width: 0.02),
            OCRTextBlock(text: "mmol/L", minX: 0.80, midY: 0.28, height: 0.12, width: 0.02),
            OCRTextBlock(text: "血红蛋白", minX: 0.65, midY: 0.80, height: 0.14, width: 0.02),
            OCRTextBlock(text: "128", minX: 0.65, midY: 0.50, height: 0.07, width: 0.02),
        ]
        #expect(OCRService.appearsRotated90Degrees(ccw) && OCRService.appearsRotated90Degrees(cw))
        for blocks in [ccw, cw] {
            let lines = OCRService.reconstructLines(from: blocks).components(separatedBy: .newlines)
            #expect(lines == ["空腹血糖 5.42 mmol/L", "血红蛋白 128"])
        }
    }

    @Test func pdfRenderHonorsNonZeroCropBoxOriginAndRotation() async throws {
        // 构造 300x300 真实矢量 PDF：cropBox=(50,50,200,100)（PDF y-up 坐标）涂红，左下角涂绿
        let pdfData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300)).pdfData { ctx in
            ctx.beginPage()
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 50, y: 150, width: 200, height: 100))
            UIColor.green.setFill()
            ctx.fill(CGRect(x: 50, y: 230, width: 20, height: 20))
        }
        let pdf = try #require(PDFDocument(data: pdfData))
        let page = try #require(pdf.page(at: 0))
        page.setBounds(CGRect(x: 50, y: 50, width: 200, height: 100), for: .cropBox)

        let rendered = try #require(OCRService().render(page: page))
        #expect(rendered.width == 500 && rendered.height == 250)
        let topLeft = pixelRGBA(rendered, x: 5, y: 5)
        let bottomLeft = pixelRGBA(rendered, x: 25, y: 225)
        let center = pixelRGBA(rendered, x: 250, y: 125)
        #expect(topLeft.r > 200 && topLeft.g < 60 && topLeft.b < 60, "cropBox 左上角应为红色，实际 \(topLeft)")
        #expect(bottomLeft.g > 150 && bottomLeft.r < 80, "cropBox 左下角应为绿色，实际 \(bottomLeft)")
        #expect(center.r > 200 && center.g < 60 && center.b < 60, "cropBox 中心应为红色，实际 \(center)")

        // 真实场景：竖版 PDF 页面（300x600）+ /Rotate 90 存放横版化验单，渲染后应为 1500x750 横向正向文字
        let rotData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 600)).pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 600))
            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: 80, y: 520)
            ctx.cgContext.rotate(by: -.pi / 2)
            ("WBC 6.82 10^9/L" as NSString).draw(
                at: .zero,
                withAttributes: [.font: UIFont.systemFont(ofSize: 44), .foregroundColor: UIColor.black]
            )
            ctx.cgContext.restoreGState()
        }
        let rotDoc = try #require(PDFDocument(data: rotData))
        let rotPage = try #require(rotDoc.page(at: 0))
        rotPage.rotation = 90
        let rotated = try #require(OCRService().render(page: rotPage))
        #expect(rotated.width == 1500 && rotated.height == 750, "90° 旋转页应输出 1500x750，实际 \(rotated.width)x\(rotated.height)")
        let text = try await OCRService().recognize(data: try #require(UIImage(cgImage: rotated).pngData()), mimeType: "image/png").text
        #expect(text.contains("6.82"), "旋转页应识别出完整指标数值，实际: \(text)")
    }

    @Test func backupImportWithEmptySHA256DeduplicatesByActualDigest() async throws {
        let container = try container()
        let context = container.mainContext
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let payload = Data("empty-sha-doc-\(UUID())".utf8)
        let repo = ArchiveRepository(context: context)
        _ = try repo.ingest(data: payload, originalFileName: "lab.pdf", mimeType: "application/pdf", member: member)

        let digest = DocumentStore().sha256(of: payload)
        let dto = PortableBackup.DocumentDTO(
            id: UUID().uuidString, memberId: member.id.uuidString, encounterId: nil, title: "同内容单据",
            documentType: "lab_report", documentDate: nil, hospital: nil,
            archiveFile: "originals/\(digest).pdf", originalFilename: "copy.pdf", mimeType: "application/pdf",
            sha256: "", ocrText: nil, ocrEngine: "none", isReady: false,
            candidates: nil, confirmedIndices: [], rejectedIndices: [], createdAt: "2026-12-01T00:00:00Z"
        )
        let zip = try makeArchive(documents: [dto], files: ["originals/\(digest).pdf": payload])
        _ = try await BackupService(context: context).importBackup(archiveData: zip, password: "")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
    }

    @Test func backupImportRollbackRemovesNewlyWrittenOrphanFiles() async throws {
        let container = try container()
        let context = container.mainContext
        let memberA = FamilyMember(displayName: "成员A")
        let memberB = FamilyMember(displayName: "成员B")
        let encB = Encounter(member: memberB, encounterDate: Date(), hospital: "B的医院")
        context.insert(memberA)
        context.insert(memberB)
        context.insert(encB)
        try context.save()

        let payload = Data("rollback-doc-\(UUID())".utf8)
        let digest = DocumentStore().sha256(of: payload)
        let docDTO = PortableBackup.DocumentDTO(
            id: UUID().uuidString, memberId: memberA.id.uuidString, encounterId: nil, title: "待回滚单据",
            documentType: "lab_report", documentDate: nil, hospital: nil,
            archiveFile: "originals/\(digest).pdf", originalFilename: "new.pdf", mimeType: "application/pdf",
            sha256: digest, ocrText: nil, ocrEngine: "none", isReady: false,
            candidates: nil, confirmedIndices: [], rejectedIndices: [], createdAt: "2026-12-01T00:00:00Z"
        )
        // 用药关联到成员B的就诊，在单据写盘之后触发跨成员校验失败
        let medDTO = PortableBackup.MedicationDTO(
            id: UUID().uuidString, memberId: memberA.id.uuidString, encounterId: encB.id.uuidString, documentId: docDTO.id,
            drugName: "测试药", dosage: nil, frequency: nil, durationText: nil, startDate: nil,
            isActive: true, notes: nil, sourceSnippet: nil, sourceType: "manual", isConfirmed: true
        )
        let zip = try makeArchive(documents: [docDTO], medications: [medDTO], files: ["originals/\(digest).pdf": payload])
        await #expect(throws: BackupError.self) {
            _ = try await BackupService(context: context).importBackup(archiveData: zip, password: "")
        }
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(DocumentStore().data(for: "\(digest).pdf") == nil, "回滚后不应残留已落盘的孤儿原件")
    }

    @Test func legacyPrivacyWarningUsesCentralDirectoryWithoutFullExtraction() throws {
        let legacyZip = try ZipArchive.write(entries: [("data.enc", Data("encrypted".utf8))])
        #expect(BackupService.legacyPrivacyWarning(for: legacyZip) != nil)
        let plainZip = try ZipArchive.write(entries: [("data.json", Data("{}".utf8))])
        #expect(BackupService.legacyPrivacyWarning(for: plainZip) == nil)
        #expect(BackupService.legacyPrivacyWarning(for: Data("not a zip".utf8)) == nil)
    }

    @Test func swiftDataRelationshipPredicatesPushDownToStore() throws {
        let container = try container()
        let context = container.mainContext
        let m1 = FamilyMember(displayName: "成员一")
        let m2 = FamilyMember(displayName: "成员二")
        let e1 = Encounter(member: m1, encounterDate: Date())
        let e2 = Encounter(member: m2, encounterDate: Date())
        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖")
        context.insert(m1); context.insert(m2); context.insert(e1); context.insert(e2); context.insert(ind)
        let d1 = MedicalDocument(member: m1, title: "d1", storedFileName: "d1", originalFileName: "d1", mimeType: "image/jpeg", sha256: "p1")
        let d2 = MedicalDocument(member: m2, title: "d2", storedFileName: "d2", originalFileName: "d2", mimeType: "image/jpeg", sha256: "p2")
        context.insert(d1); context.insert(d2)
        context.insert(ObservationRecord(member: m1, indicator: ind, observedAt: Date(), valueNumeric: 5.0, encounter: e1, isConfirmed: true))
        context.insert(ObservationRecord(member: m2, indicator: ind, observedAt: Date(), valueNumeric: 6.0, encounter: e2, isConfirmed: false))
        context.insert(ExpenseRecord(encounter: e1, totalCents: 100, isConfirmed: true))
        context.insert(MedicationRecord(member: m1, drugName: "药A", encounter: e1, isConfirmed: true))
        try context.save()

        let mid1 = m1.id
        let eid1 = e1.id
        let byMember = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.member?.id == mid1 }))
        #expect(byMember.map(\.id) == [e1.id], "member?.id 谓词下推")

        let byEnc = try context.fetch(FetchDescriptor<ObservationRecord>(predicate: #Predicate { $0.encounter?.id == eid1 && $0.isConfirmed }))
        #expect(byEnc.count == 1 && byEnc[0].valueNumeric == 5.0, "encounter?.id + isConfirmed 谓词下推")

        let confirmedMeds = try context.fetch(FetchDescriptor<MedicationRecord>(predicate: #Predicate { $0.member?.id == mid1 && $0.isConfirmed }))
        #expect(confirmedMeds.count == 1, "member?.id + isConfirmed 谓词下推")

        let unfiled = try context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.encounter == nil }))
        #expect(unfiled.count == 2, "encounter == nil 谓词下推")

        // iOS ≤ 26 CoreData 不支持 encounter?.member?.id / document?.member?.id 双跳可选谓词（生成 TERNARY SQL 会抛 NSException），
        // 生产统一走单跳查询 + ArchiveSummary.memberExpenses 内存归属过滤
        let allExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let memberExp = ArchiveSummary.memberExpenses(allExpenses, memberID: mid1, memberEncounterIDs: [eid1])
        #expect(memberExp.count == 1, "单跳查询 + 内存成员归属过滤")
    }

    @Test func globalSearchEngineMatchesAcrossEntityTypesWithSnippets() {
        let encID = UUID(), docID = UUID(), obsID = UUID(), medID = UUID(), expID = UUID()
        let snapshot = GlobalSearchSnapshot(
            encounters: [.init(id: encID, hospital: "北京大学第三医院", department: "内分泌科", diagnosisText: "2型糖尿病", summaryText: nil)],
            documents: [.init(id: docID, title: "化验单", hospital: "北医三院", ocrText: "姓名:演示\n糖化血红蛋白 7.8 %\n参考范围 4.0-6.0")],
            observations: [.init(id: obsID, indicatorName: "糖化血红蛋白", aliasText: "HbA1c", valueText: nil, hospitalOrLab: nil)],
            medications: [.init(id: medID, drugName: "盐酸二甲双胍缓释片", dosage: "0.5g", frequency: "每日2次", notes: nil)],
            expenses: [.init(id: expID, notes: "门诊抽血", statusLabel: "未报销", formattedTotal: "¥486.50", encounterHospital: nil)]
        )
        #expect(GlobalSearchEngine.search(snapshot, query: "   ").isEmpty)
        let r1 = GlobalSearchEngine.search(snapshot, query: "北医三院", hospitalSynonymsByToken: [["北京大学第三医院"]])
        #expect(r1.encounterIDs == [encID] && r1.documentIDs == [docID])
        let r2 = GlobalSearchEngine.search(snapshot, query: "糖化血红蛋白")
        #expect(r2.documentIDs == [docID] && r2.observationIDs == [obsID])
        #expect(r2.documentSnippets[docID]?.contains("7.8") == true)
        #expect(GlobalSearchEngine.search(snapshot, query: "HbA1c").observationIDs == [obsID])
        #expect(GlobalSearchEngine.search(snapshot, query: "二甲双胍").medicationIDs == [medID])
        #expect(GlobalSearchEngine.search(snapshot, query: "486.50").expenseIDs == [expID])
        #expect(GlobalSearchEngine.search(snapshot, query: "不存在的关键词").isEmpty)
    }

    @Test func globalSearchEngineSupportsMultiTokenDateHospitalTypeCombinations() throws {
        let d1 = UUID(), d2 = UUID(), d3 = UUID()
        var snapshot = GlobalSearchSnapshot()
        snapshot.documents = [
            .init(id: d1, title: "2026-03-18 · 检验报告", hospital: "市一医院",
                  ocrText: "血常规\n白细胞计数 6.5 10^9/L",
                  documentDate: "2026-03-18", createdAt: "2026-03-18 10:00",
                  kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: d2, title: "2026-03-18 · 检验报告", hospital: "市一医院",
                  ocrText: "葡萄糖 5.6 mmol/L",
                  documentDate: "2026-03-18", createdAt: "2026-03-19 09:00",
                  kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: d3, title: "2026-09-12 · 发票", hospital: "市一医院",
                  ocrText: nil,
                  documentDate: "2026-09-12", createdAt: "2026-09-12 15:00",
                  kindRaw: "invoice", kindLabel: "发票/费用清单"),
        ]
        func docHits(_ q: String, filter: GlobalSearchEngine.DocumentFilter = .init()) -> Set<UUID> {
            Set(GlobalSearchEngine.search(snapshot, query: q, filter: filter).documentIDs)
        }
        #expect(docHits("市一医院") == [d1, d2, d3])
        #expect(docHits("血常规") == [d1])
        #expect(docHits("血糖") == [d2])
        #expect(docHits("市一医院 血常规") == [d1], "医院 + 项目组合词必须同时命中不同字段")
        #expect(docHits("3月 血常规") == [d1], "月份 + 项目组合必须命中 3 月血常规")
        #expect(docHits("3月 血糖") == [d2], "月份 + 关联词组合必须命中 3 月葡萄糖报告")
        #expect(docHits("2026-03") == [d1, d2])
        #expect(docHits("9月 发票") == [d3], "无正文发票也应可按月份 + 类型找到")
        #expect(docHits("发票") == [d3])
        #expect(docHits("", filter: .init(kindRaw: "invoice")) == [d3], "无关键词按类型筛选")
        #expect(docHits("", filter: .init(yearMonth: "2026-03")) == [d1, d2], "无关键词按年月浏览")
        #expect(docHits("", filter: .init(hospital: "市一医院")) == [d1, d2, d3])

        let d4 = UUID()
        snapshot.documents.append(
            .init(id: d4, title: "2026-03-20 · 检验报告", hospital: "市一医院",
                  ocrText: "尿液分析\n白细胞 +\n红细胞 -",
                  documentDate: "2026-03-20", createdAt: "2026-03-20 10:00",
                  kindRaw: "lab_report", kindLabel: "检验报告")
        )
        #expect(docHits("血常规") == [d1], "搜血常规不应误命中含白细胞/红细胞的尿液分析")
        #expect(docHits("尿常规") == [d4], "搜尿常规应命中写着尿液分析的报告")
        #expect(docHits("白细胞") == [d1, d4], "搜单项指标只命中真正包含该指标的报告")

        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = .current
        dayFmt.dateFormat = "yyyy-MM-dd"
        let refDay = try #require(dayFmt.date(from: "2026-12-14"))
        #expect(docHits("", filter: .init(recentDays: 30, referenceDate: refDay)).isEmpty)
        snapshot.documents[2].createdAt = "2026-12-10 09:00"
        #expect(docHits("", filter: .init(recentDays: 30, referenceDate: refDay)) == [d3], "近30天保存应按保存时间而非报告日期判断")
    }

    @Test func batchReviewConflictDefaultsToSeparateSaveAndMissingDateNeverFallsBackToToday() throws {
        let c = try container()
        let ctx = c.mainContext
        let store = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-batch-\(UUID().uuidString)", isDirectory: true))
        let repo = ArchiveRepository(context: ctx, store: store)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let d1 = try repo.ingest(data: Data("hosp-a-\(UUID().uuidString)".utf8), originalFileName: "a.jpg", mimeType: "image/jpeg", member: member)
        d1.isReady = true
        d1.documentDate = ArchiveRepository.parseISODate("2026-11-01")
        d1.hospital = "甲医院"
        try repo.saveCandidates([ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-01")], on: d1)
        #expect(repo.confirmAll(on: d1).isEmpty)

        let d2 = try repo.ingest(data: Data("hosp-b-\(UUID().uuidString)".utf8), originalFileName: "b.jpg", mimeType: "image/jpeg", member: member)
        d2.isReady = true
        d2.documentDate = nil
        d2.hospital = "乙医院"
        try repo.saveCandidates([ParsedCandidate(kind: .documentType, provider: "rules", documentType: "invoice")], on: d2)
        #expect(repo.confirmAll(on: d2).isEmpty)
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        vm.currentIndex = 1
        let summary = repo.summarizeBatch([d1, d2])
        #expect(summary.hasConflict)
        #expect(vm.effectiveArchiveChoice(summary: summary) == .leaveInInbox, "跨院/跨日批次必须默认分开保存")
        vm.finishBatchArchive(unfiled: [d1, d2], deletedLastDoc: false, context: ctx, onToast: { _ in }, onDismiss: {})
        #expect(d1.encounter == nil && d2.encounter == nil, "默认分开保存不得静默合并进同一次看病")

        // 用户显式选择合并时才归入同一次看病
        vm.archiveChoice = .newEncounter
        vm.userExplicitlyChoseArchiveTarget = true
        #expect(vm.effectiveArchiveChoice(summary: summary) == .newEncounter)

        // 无报告日期时新建看病保留未定日期，绝不以今天兜底
        let singleVM = DocumentReviewViewModel(session: ReviewSession(docs: [d2], isBatchImport: true))
        singleVM.finishBatchArchive(unfiled: [d2], deletedLastDoc: false, context: ctx, onToast: { _ in }, onDismiss: {})
        let enc = try #require(d2.encounter)
        #expect(enc.encounterDate == nil && d2.documentDate == nil, "报告日期缺失时不应填入今天")

        // 多张单据日期与医院均缺失时同样默认分开保存，由用户显式确认是否同一次就诊
        let d3 = try repo.ingest(data: Data("nodate-a-\(UUID().uuidString)".utf8), originalFileName: "na.jpg", mimeType: "image/jpeg", member: member)
        let d4 = try repo.ingest(data: Data("nodate-b-\(UUID().uuidString)".utf8), originalFileName: "nb.jpg", mimeType: "image/jpeg", member: member)
        d3.isReady = true; d4.isReady = true
        try ctx.save()
        let unknownVM = DocumentReviewViewModel(session: ReviewSession(docs: [d3, d4], isBatchImport: true))
        unknownVM.currentIndex = 1
        let unknownSummary = repo.summarizeBatch([d3, d4])
        #expect(unknownVM.lacksVisitClues(summary: unknownSummary))
        #expect(unknownVM.effectiveArchiveChoice(summary: unknownSummary) == .leaveInInbox, "日期与医院均缺失的多张单据不得默认合并")
        unknownVM.userExplicitlyChoseArchiveTarget = true
        #expect(unknownVM.effectiveArchiveChoice(summary: unknownSummary) == .newEncounter)

        // 混合批次：一份有完整日期医院、一份无文字无线索，不得把未知单据默认挂入已知就诊
        let d5 = try repo.ingest(data: Data("known-\(UUID().uuidString)".utf8), originalFileName: "known.jpg", mimeType: "image/jpeg", member: member)
        d5.isReady = true
        d5.documentDate = ArchiveRepository.parseISODate("2026-12-01")
        d5.hospital = "某医院"
        let d6 = try repo.ingest(data: Data("blank-\(UUID().uuidString)".utf8), originalFileName: "blank.jpg", mimeType: "image/jpeg", member: member)
        d6.isReady = true
        try ctx.save()
        let mixedVM = DocumentReviewViewModel(session: ReviewSession(docs: [d5, d6], isBatchImport: true))
        mixedVM.currentIndex = 1
        let mixedSummary = repo.summarizeBatch([d5, d6])
        #expect(!mixedSummary.hasConflict)
        #expect(mixedVM.lacksVisitClues(summary: mixedSummary))
        #expect(mixedVM.effectiveArchiveChoice(summary: mixedSummary) == .leaveInInbox, "混合有线索与无文字单据的批次应默认分开保存")
    }

    @Test func globalSearchEngineUsesHospitalSynonymsForObservationsAndExpenses() {
        let obsID = UUID(), expID = UUID()
        let snapshot = GlobalSearchSnapshot(
            observations: [.init(id: obsID, indicatorName: "肌酐", aliasText: "", valueText: nil, hospitalOrLab: "北京大学第三医院")],
            expenses: [.init(id: expID, notes: nil, statusLabel: "未报销", formattedTotal: "¥50.00", encounterHospital: "北京大学第三医院")]
        )
        let r = GlobalSearchEngine.search(snapshot, query: "北医三院", hospitalSynonymsByToken: [["北京大学第三医院"]])
        #expect(r.observationIDs == [obsID] && r.expenseIDs == [expID])
    }

    @Test func nilMemberSentinelAndSplitExpenseQueriesNeverLeakOrphanRows() throws {
        let container = try container()
        let context = container.mainContext
        let m1 = FamilyMember(displayName: "成员一")
        let m2 = FamilyMember(displayName: "成员二")
        let e1 = Encounter(member: m1, encounterDate: Date())
        let e2 = Encounter(member: m2, encounterDate: Date())
        context.insert(m1); context.insert(m2); context.insert(e1); context.insert(e2)
        let d1 = MedicalDocument(member: m1, title: "发票", storedFileName: "inv1", originalFileName: "inv1", mimeType: "image/jpeg", sha256: "inv1")
        context.insert(d1)
        let encExp = ExpenseRecord(encounter: e1, totalCents: 100)
        let docExp = ExpenseRecord(encounter: nil, totalCents: 200, document: d1)
        let orphanExp = ExpenseRecord(encounter: nil, totalCents: 300)
        let otherExp = ExpenseRecord(encounter: e2, totalCents: 400)
        context.insert(encExp); context.insert(docExp); context.insert(orphanExp); context.insert(otherExp)
        try context.save()

        // iOS ≤ 26 禁用双跳可选谓词（encounter?.member?.id），使用单跳查询 + ArchiveSummary.memberExpenses
        let allExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let sentinel = UUID?.none.orUnmatchable
        #expect(ArchiveSummary.memberExpenses(allExpenses, memberID: nil, memberEncounterIDs: [e1.id]).isEmpty, "无成员时不得命中孤儿记录")
        #expect(ArchiveSummary.memberExpenses(allExpenses, memberID: sentinel, memberEncounterIDs: []).isEmpty, "哨兵 UUID 不得命中任何记录")

        let mid = m1.id
        let merged = ArchiveSummary.memberExpenses(allExpenses, memberID: mid, memberEncounterIDs: [e1.id])
        #expect(Set(merged.map(\.id)) == Set([encExp.id, docExp.id]), "应只合并出当前成员的就诊费用与单据费用，不混入孤儿或他人费用")
    }

    @Test func redactorHandlesTrailingSpacesAndEmptyLabelLines() {
        let trailing = TextRedactor.deidentify("姓名 张三 \n白细胞 5.6")
        #expect(!trailing.contains("张三") && trailing.contains("白细胞 5.6"))

        let emptyLabel = TextRedactor.deidentify("姓名：\n空腹血糖 7.8")
        #expect(emptyLabel.contains("空腹血糖 7.8"), "空姓名标签不得吞掉下一行指标: \(emptyLabel)")

        let colonTrailing = TextRedactor.deidentify("姓名：李四 \n报告日期：2026-12-01")
        #expect(!colonTrailing.contains("李四") && colonTrailing.contains("报告日期：2026-12-01"))

        let english = TextRedactor.deidentify("Name: Alice Smith \nWBC 6.8")
        #expect(!english.contains("Alice Smith") && english.contains("WBC 6.8"))

        let fullWidthSpace = TextRedactor.deidentify("姓名：张三　性别：女")
        #expect(!fullWidthSpace.contains("张三") && fullWidthSpace.contains("性别：女"))

        let crlf = TextRedactor.deidentify("姓名 张三 \r\n白细胞 5.6")
        #expect(!crlf.contains("张三") && crlf.contains("白细胞 5.6"))
    }

    @Test func cancelledOCRTaskAlwaysResumesWithoutHanging() async throws {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 2200)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 2200))
            for row in 0..<30 {
                ("白细胞计数 WBC \(row + 1).82 10^9/L 参考范围 3.5-9.5" as NSString).draw(
                    at: CGPoint(x: 40, y: 40 + row * 68),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.black]
                )
            }
        }
        let png = try #require(img.pngData())
        let gate = OCRResumeGate()
        let finishedInTime = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            // 与生产 DocumentIngestService 一致用 Task.detached 在全局执行器跑 OCR，避免并行 MainActor 测试队列拥塞被误判为 OCR 取消挂起
            let task = Task.detached {
                _ = try? await OCRService().recognize(data: png, mimeType: "image/png")
                gate.resumeOnce { cont.resume(returning: true) }
            }
            task.cancel()
            Task.detached {
                try? await Task.sleep(for: .seconds(20))
                gate.resumeOnce { cont.resume(returning: false) }
            }
        }
        #expect(finishedInTime, "OCR 任务取消后 20 秒内未完成，疑似 continuation 挂起")
    }

    @Test func scannedMultiPageImagesMergeIntoSingleSearchablePDF() async throws {
        let lines = ["空腹血糖 5.42 mmol/L", "糖化血红蛋白 6.1 %", "肌酐 70.5 umol/L"]
        let pages: [Data] = try lines.map { line in
            let img = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 400)).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
                (line as NSString).draw(
                    at: CGPoint(x: 40, y: 160),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 40), .foregroundColor: UIColor.black]
                )
            }
            return try #require(img.jpegData(compressionQuality: 0.9))
        }
        let single = try #require(ScannedPDFAssembler.combineDocuments([(pages[0], "image/jpeg")]))
        let singlePDF = try #require(PDFDocument(data: single))
        #expect(singlePDF.pageCount == 1)
        let pdfData = try #require(ScannedPDFAssembler.combineDocuments(
            pages.map { ($0, "image/jpeg") } + [(single, "application/pdf")]
        ))
        let pdf = try #require(PDFDocument(data: pdfData))
        #expect(pdf.pageCount == 4, "3 张图片与 1 份单页 PDF 应按序合并为 4 页 PDF")

        let (text, engine) = try await OCRService().recognize(data: pdfData, mimeType: "application/pdf")
        #expect(engine == "apple_vision")
        for expected in ["5.42", "6.1", "70.5"] {
            #expect(text.contains(expected), "合并后的多页 PDF 应能逐页识别出 \(expected)，实际: \(text)")
        }
    }

    @Test func mergeDocumentCombinesOriginalsCandidatesAndRecords() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)

        func makePNG(_ label: String) throws -> Data {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
                (label as NSString).draw(at: CGPoint(x: 20, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
            return try #require(img.pngData())
        }

        let doc1 = try repo.ingest(data: makePNG("page-1"), originalFileName: "扫描单据-1.png", mimeType: "image/png", member: member)
        let doc2 = try repo.ingest(data: makePNG("page-2"), originalFileName: "扫描单据-2.png", mimeType: "image/png", member: member)
        let store = DocumentStore()
        let oldStored1 = doc1.storedFileName
        let oldStored2 = doc2.storedFileName
        doc1.isReady = true
        doc2.isReady = true
        doc1.ocrText = "空腹血糖 5.42 mmol/L"
        doc2.ocrText = "肌酐 70.5 umol/L"
        doc1.kind = .labReport
        doc2.kind = .prescription

        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.42, unit: "mmol/L")
        ], on: doc1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-05"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70.5, unit: "umol/L")
        ], on: doc2)
        // 第 1 张已核对确认，第 2 张尚未确认
        #expect(repo.confirmAll(on: doc1).isEmpty)
        #expect(try context.fetch(FetchDescriptor<ObservationRecord>()).count == 1)

        try repo.mergeDocument(doc2, into: doc1)

        #expect(doc1.mimeType == "application/pdf")
        #expect(doc1.kind == .labReport, "合并后保留第一张的单据类型")
        #expect(doc1.ocrText?.contains("5.42") == true && doc1.ocrText?.contains("70.5") == true)
        let mergedPDF = try #require(store.data(for: doc1.storedFileName).flatMap(PDFDocument.init(data:)))
        #expect(mergedPDF.pageCount == 2)
        #expect(store.data(for: oldStored1) == nil && store.data(for: oldStored2) == nil, "合并后旧单页原件应清理")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1, "被合并的第 2 张单据应删除")

        let mergedCands = repo.candidates(of: doc1)
        #expect(mergedCands.count == 3, "两页相同的日期候选应按指纹去重，只保留 1 行")
        #expect(doc1.confirmedIndices.count == 2, "第 1 张已确认的日期与指标应继承确认状态")

        // 合并后统一确认一次：第 2 张的指标入库，且不会重复生成第 1 张已确认的指标
        #expect(repo.confirmAll(on: doc1).isEmpty)
        let observations = try context.fetch(FetchDescriptor<ObservationRecord>())
        #expect(observations.count == 2)
        #expect(observations.allSatisfy { $0.document?.id == doc1.id })

        // 再并入第 3 张（两张均未确认，且第 3 张带有已确认的费用与用药）：验证连续合并与派生记录迁移
        let doc3 = try repo.ingest(data: makePNG("page-3"), originalFileName: "扫描单据-3.png", mimeType: "image/png", member: member)
        doc3.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "45.00"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ], on: doc3)
        #expect(repo.confirmAll(on: doc3).isEmpty)
        try repo.mergeDocument(doc3, into: doc1)

        #expect(doc1.confirmedIndices.count == 5, "第 3 张已确认的费用与用药候选应一并继承")
        let expenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let meds = try context.fetch(FetchDescriptor<MedicationRecord>())
        #expect(expenses.count == 1 && expenses[0].document?.id == doc1.id)
        #expect(meds.count == 1 && meds[0].document?.id == doc1.id)
        let finalPDF = try #require(store.data(for: doc1.storedFileName).flatMap(PDFDocument.init(data:)))
        #expect(finalPDF.pageCount == 3, "连续合并两次后应为 3 页 PDF")
    }

    @Test func standaloneMedicationWithoutEncounterAppearsInActiveMedicationQuery() throws {
        let container = try container()
        let context = container.mainContext
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        context.insert(MedicationRecord(member: member, drugName: "维生素D滴剂", dosage: "400IU", frequency: "每日1次", encounter: nil))
        context.insert(MedicationRecord(member: member, drugName: "已停用的药", isActive: false, encounter: nil))
        try context.save()

        let mid = member.id
        let active = try context.fetch(FetchDescriptor<MedicationRecord>(predicate: #Predicate {
            $0.isConfirmed && $0.isActive && $0.member?.id == mid
        }))
        #expect(active.count == 1 && active[0].drugName == "维生素D滴剂" && active[0].encounter == nil)
    }

    @Test func observationAbnormalityExcludesNormalNegationsAcrossAllCallers() {
        for normalText in ["未见明显异常", "无异常", "未见异常", "正常", "阴性", "未检出", "双肾未见明显异常"] {
            #expect(!ObservationAbnormality.isAbnormalText(normalText), "正常描述不应判为异常: \(normalText)")
            let cand = ParsedCandidate(kind: .observation, provider: "rules", name: "超声提示", valueText: normalText)
            #expect(!ObservationAbnormality.isAbnormal(cand))
        }
        for abnormalText in ["阳性", "尿蛋白异常", "偏高", "未见明显异常，但局部阳性"] {
            #expect(ObservationAbnormality.isAbnormalText(abnormalText), "异常描述应被识别: \(abnormalText)")
        }
        #expect(ObservationAbnormality.flag(valueNumeric: 8.7, valueText: nil, referenceLow: 3.9, referenceHigh: 6.1) == "↑")
        #expect(ObservationAbnormality.flag(valueNumeric: 2.1, valueText: nil, referenceLow: 3.9, referenceHigh: 6.1) == "↓")
        #expect(ObservationAbnormality.flag(valueNumeric: 5.0, valueText: nil, referenceLow: 3.9, referenceHigh: 6.1) == nil)
        #expect(ObservationAbnormality.flag(valueNumeric: nil, valueText: "未见明显异常", referenceLow: nil, referenceHigh: nil) == nil)
    }

    @Test func shareTempFileStoreCleansUpDirectoryIndependentlyOfSheetItem() throws {
        let payload = Data("plain-medical-copy-\(UUID())".utf8)
        let written = try ShareTempFileStore.write(data: payload, fileName: "2026-12-01-化验单.pdf")
        #expect(FileManager.default.fileExists(atPath: written.fileURL.path))
        #expect(try Data(contentsOf: written.fileURL) == payload)

        // 模拟 SwiftUI .sheet(item:onDismiss:) 先将 item 置 nil 再回调 onDismiss 的顺序：
        // 清理必须依据独立保存的 directory 执行，而不是依赖已清空的 item
        var sheetItem: URL? = written.fileURL
        sheetItem = nil
        #expect(sheetItem == nil)
        ShareTempFileStore.remove(directory: written.directory)
        #expect(!FileManager.default.fileExists(atPath: written.directory.path))
    }

    @Test func organizeWithCustomDateSyncsConfirmedRecordsAndDocument() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "测试成员")
        context.insert(member)
        let doc = MedicalDocument(member: member, title: "化验单", storedFileName: "a.pdf",
                                  originalFileName: "a.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        doc.isReady = true
        doc.createdAt = try #require(ArchiveRepository.parseISODate("2026-12-09"))
        context.insert(doc)

        let candidates = [
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.5, unit: "mmol/L"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "120.50"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ]
        try repo.saveCandidates(candidates, on: doc)
        #expect(repo.confirmAll(on: doc).isEmpty)

        let obsBefore = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first)
        let expBefore = try #require(context.fetch(FetchDescriptor<ExpenseRecord>()).first)
        let medBefore = try #require(context.fetch(FetchDescriptor<MedicationRecord>()).first)
        #expect(obsBefore.observedAt.medicalDateString == "2026-12-09", "确认时单据无日期，先回退到导入日期")
        #expect(expBefore.expenseDate == nil && medBefore.startDate == nil)

        // 用户在「修改日期 / 医院后归档」表单中补上真实检查日期与医院
        let enc = try repo.organize(documents: [doc], member: member, draft: OrganizeDraft(
            date: ArchiveRepository.parseISODate("2026-11-20"), hospital: "北医三院"
        ))
        #expect(doc.documentDate?.medicalDateString == "2026-11-20")
        #expect(doc.hospital == "北医三院")
        #expect(obsBefore.encounter?.id == enc.id)
        #expect(obsBefore.observedAt.medicalDateString == "2026-11-20")
        #expect(obsBefore.hospitalOrLab == "北医三院")
        #expect(expBefore.expenseDate?.medicalDateString == "2026-11-20")
        #expect(medBefore.startDate?.medicalDateString == "2026-11-20")
    }

    @Test func organizeCorrectsMisreadOCRDateButPreservesOwnDateWhenMergingIntoExisting() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "测试成员")
        context.insert(member)

        // 场景 1：OCR 把 12-08 误读成 11-08，用户确认候选后在归档表单改正日期
        let docA = MedicalDocument(member: member, title: "报告A", storedFileName: "a.jpg",
                                   originalFileName: "a.jpg", mimeType: "image/jpeg", sha256: UUID().uuidString)
        docA.isReady = true
        context.insert(docA)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-08"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "血红蛋白", valueNumeric: 135, unit: "g/L")
        ], on: docA)
        #expect(repo.confirmAll(on: docA).isEmpty)
        let obsA = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first)
        #expect(obsA.observedAt.medicalDateString == "2026-11-08")

        let enc = try repo.organize(documents: [docA], member: member, draft: OrganizeDraft(
            date: ArchiveRepository.parseISODate("2026-12-08"), hospital: "协和医院"
        ))
        #expect(docA.documentDate?.medicalDateString == "2026-12-08")
        #expect(obsA.observedAt.medicalDateString == "2026-12-08")
        #expect(obsA.hospitalOrLab == "协和医院")

        // 场景 2：把一张自己有独立日期的单据并入已有看病，保留单据与指标原日期
        let docB = MedicalDocument(member: member, title: "报告B", storedFileName: "b.jpg",
                                   originalFileName: "b.jpg", mimeType: "image/jpeg", sha256: UUID().uuidString)
        docB.isReady = true
        context.insert(docB)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-10-01"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "血小板", valueNumeric: 210, unit: "10^9/L")
        ], on: docB)
        #expect(repo.confirmAll(on: docB).isEmpty)
        let obsB = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first { $0.id != obsA.id })
        _ = try repo.organize(documents: [docB], member: member, draft: OrganizeDraft(encounterID: enc.id))
        #expect(docB.documentDate?.medicalDateString == "2026-10-01")
        #expect(obsB.observedAt.medicalDateString == "2026-10-01")
    }

    @Test func propagateEncounterMetadataUpdatesInheritedDatesOnly() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "测试成员")
        context.insert(member)
        let oldDate = try #require(ArchiveRepository.parseISODate("2026-12-01"))
        let independentDate = try #require(ArchiveRepository.parseISODate("2026-11-15"))
        let enc = Encounter(member: member, encounterDate: oldDate, hospital: "北医三院")
        context.insert(enc)

        let indicator = IndicatorDefinition(categoryName: "血液", canonicalName: "白细胞")
        context.insert(indicator)
        let docFollow = MedicalDocument(member: member, title: "同天化验", storedFileName: "f.pdf",
                                        originalFileName: "f.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        docFollow.encounter = enc
        docFollow.documentDate = oldDate
        docFollow.hospital = "北医三院"
        context.insert(docFollow)
        let docIndep = MedicalDocument(member: member, title: "早前化验", storedFileName: "i.pdf",
                                       originalFileName: "i.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        docIndep.encounter = enc
        docIndep.documentDate = independentDate
        context.insert(docIndep)

        let obsFollow = ObservationRecord(member: member, indicator: indicator, observedAt: oldDate,
                                          valueNumeric: 6.0, hospitalOrLab: "北医三院", document: docFollow, encounter: enc)
        let obsIndep = ObservationRecord(member: member, indicator: indicator, observedAt: independentDate,
                                         valueNumeric: 5.5, document: docIndep, encounter: enc)
        let obsManual = ObservationRecord(member: member, indicator: indicator, observedAt: oldDate,
                                          valueNumeric: 5.8, hospitalOrLab: "北医三院", encounter: enc)
        context.insert(obsFollow)
        context.insert(obsIndep)
        context.insert(obsManual)
        try context.save()

        enc.encounterDate = ArchiveRepository.parseISODate("2026-12-05")
        enc.hospital = "协和医院"
        try repo.propagateEncounterMetadata(enc, previousDate: oldDate, previousHospital: "北医三院")

        #expect(docFollow.documentDate?.medicalDateString == "2026-12-05")
        #expect(docFollow.hospital == "协和医院")
        #expect(obsFollow.observedAt.medicalDateString == "2026-12-05")
        #expect(obsFollow.hospitalOrLab == "协和医院")
        #expect(obsManual.observedAt.medicalDateString == "2026-12-05")
        #expect(obsManual.hospitalOrLab == "协和医院")
        #expect(docIndep.documentDate?.medicalDateString == "2026-11-15")
        #expect(obsIndep.observedAt.medicalDateString == "2026-11-15")
    }

    @Test func loadDemoReturnsDemoMemberIdempotentlyWithRealisticExpense() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(
            context: context,
            store: DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-demo-\(UUID().uuidString)", isDirectory: true))
        )
        let user = FamilyMember(displayName: "本人")
        context.insert(user)
        try context.save()

        let demo = try repo.loadDemoIfNeeded()
        #expect(demo.isDemo && demo.id != user.id)
        let again = try repo.loadDemoIfNeeded()
        #expect(again.id == demo.id)
        #expect(try context.fetch(FetchDescriptor<FamilyMember>()).count == 2)

        let exp = try #require(context.fetch(FetchDescriptor<ExpenseRecord>()).first)
        #expect((exp.selfPayCents ?? 0) + (exp.insurancePaidCents ?? 0) == exp.totalCents)
        #expect((exp.reimbursedCents ?? 0) <= (exp.selfPayCents ?? 0), "二次报销不应超过个人自付金额")
    }

    @Test func manualEncounterExtrasValidateAndAttachWithoutBlankOrDuplicateRows() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let enc = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "社区医院")
        context.insert(enc)

        let bad = ManualEncounterExtras(totalYuan: "abc")
        #expect(bad.validationError() != nil)
        #expect(bad.validate().totalError != nil)
        #expect(throws: RepositoryError.self) { try repo.attachManualExtras(bad, to: enc, member: member) }

        let missingName = ManualEncounterExtras(medications: [QuickMedicationInput(name: "", usage: "每日1次")])
        #expect(missingName.validationError() != nil)
        #expect(missingName.validate().medicationErrors[0] != nil)

        let extras = ManualEncounterExtras(
            totalYuan: "86.50", selfPayYuan: "20.00",
            medications: [
                QuickMedicationInput(name: "", usage: ""),
                QuickMedicationInput(name: " 阿莫西林胶囊 ", usage: "每日2次 每次1粒"),
                QuickMedicationInput(name: "阿莫西林胶囊", usage: "每日2次 每次1粒")
            ]
        )
        #expect(extras.validationError() == nil)
        let result = try Persistence.transaction(context) {
            try repo.attachManualExtras(extras, to: enc, member: member)
        }
        #expect(result.expenseAdded && result.medicationsAdded == 1)

        let exp = try #require(context.fetch(FetchDescriptor<ExpenseRecord>()).first)
        #expect(exp.encounter?.id == enc.id)
        #expect(exp.totalCents == 8650 && exp.selfPayCents == 2000)
        #expect(exp.expenseDate?.medicalDateString == "2026-12-10")

        let meds = try context.fetch(FetchDescriptor<MedicationRecord>())
        #expect(meds.count == 1)
        #expect(meds[0].drugName == "阿莫西林胶囊" && meds[0].frequency == "每日2次 每次1粒")
        #expect(meds[0].encounter?.id == enc.id && meds[0].member?.id == member.id)

        // 再次提交同名同用法用药不重复生成；空白 extras 不产生任何新记录
        _ = try repo.attachManualExtras(extras, to: enc, member: member)
        let emptyResult = try repo.attachManualExtras(ManualEncounterExtras(), to: enc, member: member)
        #expect(!emptyResult.expenseAdded && emptyResult.medicationsAdded == 0)
        #expect(try context.fetch(FetchDescriptor<MedicationRecord>()).count == 1)
    }

    @Test func documentKindsMapToClearCategoriesAndIcons() {
        #expect(DocumentKind.labReport.category == .labAndExam)
        #expect(DocumentKind.imagingReport.category == .labAndExam)
        #expect(DocumentKind.pathologyReport.category == .labAndExam)
        #expect(DocumentKind.prescription.category == .recordAndPrescription)
        #expect(DocumentKind.outpatientRecord.category == .recordAndPrescription)
        #expect(DocumentKind.invoice.category == .billing)
        #expect(DocumentKind.reimbursement.category == .billing)
        #expect(DocumentKind.other.category == .other)
        #expect(DocumentCategory.labAndExam.sortOrder < DocumentCategory.recordAndPrescription.sortOrder)
        #expect(DocumentCategory.recordAndPrescription.sortOrder < DocumentCategory.billing.sortOrder)
        for kind in DocumentKind.allCases {
            #expect(!kind.iconName.isEmpty && !kind.label.isEmpty)
        }
    }

    @Test func updateDocumentMetadataFixesSingleDocumentAndInheritedRecords() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let doc = MedicalDocument(member: member, title: "化验单", storedFileName: "m.pdf",
                                  originalFileName: "m.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        doc.isReady = true
        context.insert(doc)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-08"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "误读医院"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.8, unit: "mmol/L"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "50.00")
        ], on: doc)
        #expect(repo.confirmAll(on: doc).isEmpty)
        let obs = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first)
        let exp = try #require(context.fetch(FetchDescriptor<ExpenseRecord>()).first)
        #expect(obs.observedAt.medicalDateString == "2026-11-08" && obs.hospitalOrLab == "误读医院")

        let corrected = try #require(ArchiveRepository.parseISODate("2026-12-08"))
        try repo.updateDocumentMetadata(doc, date: corrected, hospital: "协和医院", kind: .labReport)

        #expect(doc.documentDate?.medicalDateString == "2026-12-08")
        #expect(doc.hospital == "协和医院")
        #expect(obs.observedAt.medicalDateString == "2026-12-08" && obs.hospitalOrLab == "协和医院")
        #expect(exp.expenseDate?.medicalDateString == "2026-12-08")
        let cands = repo.candidates(of: doc)
        #expect(cands.contains { $0.kind == .date && $0.dateString == "2026-12-08" })
        #expect(cands.contains { $0.kind == .hospital && $0.hospital == "协和医院" })
    }

    @Test func mergeIndicatorAndAliasesUnifyCurvesWithoutResurrectingSeeds() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        context.insert(member)

        let canonical = try repo.findOrCreateIndicator(name: "糖化血红蛋白")
        let hospitalVariant = try repo.findOrCreateIndicator(name: "某院糖化血红蛋白测定")
        #expect(canonical.id != hospitalVariant.id, "特殊医院叫法未命中词典时会新建指标")

        let d1 = try #require(ArchiveRepository.parseISODate("2025-06-01"))
        let d2 = try #require(ArchiveRepository.parseISODate("2026-06-01"))
        context.insert(ObservationRecord(member: member, indicator: canonical, observedAt: d1, valueNumeric: 6.2, unit: "%"))
        context.insert(ObservationRecord(member: member, indicator: hospitalVariant, observedAt: d2, valueNumeric: 6.8, unit: "%"))
        try context.save()

        let moved = try repo.mergeIndicator(hospitalVariant, into: canonical)
        #expect(moved == 1)
        #expect(canonical.aliases.contains("某院糖化血红蛋白测定"))
        // 今后再识别到该医院叫法，直接归入同一指标
        let resolved = try repo.findOrCreateIndicator(name: "某院糖化血红蛋白测定")
        #expect(resolved.id == canonical.id)

        // 给「空腹血糖」添加别名并合并自建指标；已合并进别名的种子指标不会在下次启动时复活
        let customGlu = try repo.findOrCreateIndicator(name: "血糖(某体检中心)")
        let glu = try repo.findOrCreateIndicator(name: "空腹血糖")
        let mergedByAlias = try repo.addIndicatorAlias("血糖(某体检中心)", to: glu)
        #expect(mergedByAlias == 0)
        #expect(try repo.findOrCreateIndicator(name: "血糖(某体检中心)").id == glu.id)

        let myGlu = IndicatorDefinition(categoryName: "自定义", canonicalName: "我的血糖")
        context.insert(myGlu)
        try repo.mergeIndicator(glu, into: myGlu)
        try repo.ensureSeedIndicators()
        let all = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        #expect(!all.contains { $0.canonicalName == "空腹血糖" }, "已被合并为别名的种子指标不应复活")
        #expect(try repo.findOrCreateIndicator(name: "空腹血糖").id == myGlu.id)
        _ = customGlu
    }

    @Test func checkupComparisonHighlightsAbnormalChangesAndTextConclusions() throws {
        let gluID = UUID(), wbcID = UUID(), altID = UUID(), thyroidID = UUID(), onlyPrevID = UUID()
        let d2025 = try #require(ArchiveRepository.parseISODate("2025-05-10"))
        let d2026 = try #require(ArchiveRepository.parseISODate("2026-05-12"))
        func item(_ id: UUID, _ name: String, num: Double? = nil, text: String? = nil, unit: String? = nil,
                  low: Double? = nil, high: Double? = nil, date: Date) -> CheckupSideSnapshot.Item {
            .init(indicatorID: id, indicatorName: name, valueNumeric: num, valueText: text, unit: unit,
                  referenceLow: low, referenceHigh: high, observedAt: date)
        }

        let prev = CheckupSideSnapshot(
            encounterID: UUID(), date: d2025, hospital: "体检中心",
            diagnosisText: nil, summaryText: "甲状腺结节 3mm，建议年度随访。",
            items: [
                item(gluID, "空腹血糖", num: 5.4, unit: "mmol/L", low: 3.9, high: 6.1, date: d2025),
                item(wbcID, "白细胞计数", num: 5.5, unit: "10^9/L", low: 3.5, high: 9.5, date: d2025),
                item(altID, "丙氨酸氨基转移酶", num: 55, unit: "U/L", low: 0, high: 40, date: d2025),
                item(thyroidID, "甲状腺超声", text: "右叶结节 3mm", date: d2025),
                item(onlyPrevID, "幽门螺杆菌", text: "阴性", date: d2025)
            ]
        )
        let curr = CheckupSideSnapshot(
            encounterID: UUID(), date: d2026, hospital: "体检中心",
            diagnosisText: nil, summaryText: "甲状腺结节 5mm，建议半年复查。",
            items: [
                item(gluID, "空腹血糖", num: 7.2, unit: "mmol/L", low: 3.9, high: 6.1, date: d2026),
                item(wbcID, "白细胞计数", num: 5.6, unit: "10^9/L", low: 3.5, high: 9.5, date: d2026),
                item(altID, "丙氨酸氨基转移酶", num: 25, unit: "U/L", low: 0, high: 40, date: d2026),
                item(thyroidID, "甲状腺超声", text: "右叶结节 5mm", date: d2026)
            ]
        )

        let result = CheckupComparisonEngine.compare(previous: prev, current: curr)
        #expect(result.stable.count == 1 && result.stable[0].name == "白细胞计数")
        #expect(result.onlyPrevious.count == 1 && result.onlyPrevious[0].name == "幽门螺杆菌")
        #expect(result.highlighted.count == 3)
        #expect(result.highlighted.first?.name == "空腹血糖", "新出现异常的指标应排在最前")
        #expect(result.highlighted.contains { $0.name == "甲状腺超声" && $0.deltaDescription == "结论有变化" })
        #expect(result.highlighted.contains { $0.name == "丙氨酸氨基转移酶" && $0.changeKind == .resolvedAbnormal })
        #expect(result.previousSummary?.contains("3mm") == true && result.currentSummary?.contains("5mm") == true)
    }

    @Test func checkupComparisonHandlesUnitMismatchSafely() throws {
        let crID = UUID()
        let d1 = try #require(ArchiveRepository.parseISODate("2025-05-10"))
        let d2 = try #require(ArchiveRepository.parseISODate("2026-05-12"))
        // 场景 A：去年 umol/L 带参考范围，今年 mg/dL 未识别出参考范围 -> 不能跨单位断言「新出现异常」
        let p = CheckupSideSnapshot.Item(indicatorID: crID, indicatorName: "肌酐", valueNumeric: 70, valueText: nil,
                                         unit: "umol/L", referenceLow: 41, referenceHigh: 81, observedAt: d1)
        let cNoRef = CheckupSideSnapshot.Item(indicatorID: crID, indicatorName: "肌酐", valueNumeric: 0.98, valueText: nil,
                                              unit: "mg/dL", referenceLow: nil, referenceHigh: nil, observedAt: d2)
        let rowA = CheckupComparisonRow(id: crID, name: "肌酐", previous: p, current: cNoRef, changeKind: .changed)
        #expect(rowA.hasUnitMismatch && !rowA.canCompareAcrossUnits && rowA.deltaDescription == nil)

        let prev = CheckupSideSnapshot(encounterID: UUID(), date: d1, hospital: nil, diagnosisText: nil, summaryText: nil, items: [p])
        let currNoRef = CheckupSideSnapshot(encounterID: UUID(), date: d2, hospital: nil, diagnosisText: nil, summaryText: nil, items: [cNoRef])
        let resA = CheckupComparisonEngine.compare(previous: prev, current: currNoRef)
        #expect(resA.highlighted.first?.changeKind == .changed, "缺参考范围的跨单位结果不应误标为新出现异常")

        // 场景 B：双方都写明单位且各自带参考范围，今年 1.4 mg/dL 超出 0.5-1.1 -> 可以判定新出现异常
        let cWithRef = CheckupSideSnapshot.Item(indicatorID: crID, indicatorName: "肌酐", valueNumeric: 1.4, valueText: nil,
                                                unit: "mg/dL", referenceLow: 0.5, referenceHigh: 1.1, observedAt: d2)
        let rowB = CheckupComparisonRow(id: crID, name: "肌酐", previous: p, current: cWithRef, changeKind: .stable)
        #expect(rowB.hasUnitMismatch && rowB.canCompareAcrossUnits && rowB.deltaDescription == nil)
        let currWithRef = CheckupSideSnapshot(encounterID: UUID(), date: d2, hospital: nil, diagnosisText: nil, summaryText: nil, items: [cWithRef])
        let resB = CheckupComparisonEngine.compare(previous: prev, current: currWithRef)
        #expect(resB.highlighted.first?.changeKind == .newlyAbnormal, "双方都带各自参考范围时可判定新出现异常")
    }

    @Test func exportedBackupTempFileCanBeCleanedAfterSheetItemCleared() async throws {
        let container = try container()
        let context = container.mainContext
        context.insert(FamilyMember(displayName: "备份测试"))
        try context.save()
        let url = try await BackupService(context: context).exportBackup(password: "unit-test-pass")
        #expect(FileManager.default.fileExists(atPath: url.path))

        // 模拟 SwiftUI 先将 sheet item 置 nil，再依据独立跟踪的临时路径清理
        var sheetItem: URL? = url
        var trackedTempFile: URL? = url
        sheetItem = nil
        #expect(sheetItem == nil)
        if let tracked = trackedTempFile {
            trackedTempFile = nil
            try FileManager.default.removeItem(at: tracked)
        }
        #expect(trackedTempFile == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path), "临时备份包应在分享面板关闭后被删除")

        // I-06: 取消分享、分享失败均保留旧时间戳；仅系统确认完成时更新时间戳
        let oldTimestamp: Double = 1_700_000_000
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: oldTimestamp, completed: false, error: nil, now: fixedNow) == oldTimestamp)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: oldTimestamp, completed: false, error: BackupError.wrongPassword, now: fixedNow) == oldTimestamp)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: oldTimestamp, completed: true, error: BackupError.wrongPassword, now: fixedNow) == oldTimestamp)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: 0, completed: false, error: nil, now: fixedNow) == 0)
        #expect(BackupExportShareTracker.updatedTimestamp(previous: oldTimestamp, completed: true, error: nil, now: fixedNow) == fixedNow.timeIntervalSince1970)
    }

    @Test func globalSearchExpandsCommonMedicalSynonyms() {
        let encID = UUID()
        let obsID = UUID()
        var snapshot = GlobalSearchSnapshot()
        snapshot.encounters = [.init(id: encID, hospital: "某医院", department: "内分泌科",
                                     diagnosisText: "2型糖尿病", summaryText: "3个月后复查糖化血红蛋白")]
        snapshot.observations = [.init(id: obsID, indicatorName: "糖化血红蛋白", aliasText: "HbA1c",
                                       valueText: nil, hospitalOrLab: "某医院")]
        let hit = GlobalSearchEngine.search(snapshot, query: "血糖")
        #expect(hit.encounterIDs == [encID], "搜「血糖」应能带出写着糖化血红蛋白/糖尿病的看病记录")
        #expect(hit.observationIDs == [obsID])

        let miss = GlobalSearchEngine.search(snapshot, query: "骨科")
        #expect(miss.isEmpty)
    }

    @Test func reassignEncounterAndDocumentMoveDerivedRecordsAcrossMembers() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        context.insert(mom)
        context.insert(dad)
        let enc = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "某医院")
        context.insert(enc)
        let doc = MedicalDocument(member: mom, title: "化验单", storedFileName: "r.pdf",
                                  originalFileName: "r.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        doc.encounter = enc
        doc.isReady = true
        context.insert(doc)
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.1, unit: "mmol/L"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "80.00"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ], on: doc)
        #expect(repo.confirmAll(on: doc).isEmpty)
        let obs = try #require(context.fetch(FetchDescriptor<ObservationRecord>()).first)
        let exp = try #require(context.fetch(FetchDescriptor<ExpenseRecord>()).first)
        let med = try #require(context.fetch(FetchDescriptor<MedicationRecord>()).first)
        obs.encounter = enc
        exp.encounter = enc
        med.encounter = enc
        try context.save()

        // 整次看病转到爸爸名下
        try repo.reassignEncounter(enc, to: dad)
        #expect(enc.member?.id == dad.id && doc.member?.id == dad.id)
        #expect(obs.member?.id == dad.id && med.member?.id == dad.id)

        // 再把单张单据转回妈妈名下：单据移入妈妈的待整理，关联记录一并转移并解除原看病关联
        try repo.reassignDocument(doc, to: mom)
        #expect(doc.member?.id == mom.id && doc.encounter == nil)
        #expect(obs.member?.id == mom.id && obs.encounter == nil)
        #expect(med.member?.id == mom.id && med.encounter == nil)
        #expect(exp.encounter == nil)
    }

    @Test func imageRotationSwapsDimensionsAndNewExpenseDefaultsToNotRequired() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        }
        let rotated = try #require(img.rotatedClockwise90())
        #expect(rotated.size.width == 200 && rotated.size.height == 400)

        let expense = ExpenseRecord(encounter: nil, totalCents: 5000)
        #expect(expense.status == .notRequired && expense.status.label == "无需报销")
    }

    @Test func sharedInboxPreservesMultiPageShareOrder() throws {
        let container = try container()
        let context = container.mainContext
        context.insert(FamilyMember(displayName: "本人"))
        try context.save()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 随机 UUID 文件名乱序落盘，但 seq 依次是 2、0、1
        let items = [
            (seq: 2, name: "报告第3页.png"),
            (seq: 0, name: "报告第1页.png"),
            (seq: 1, name: "报告第2页.png")
        ]
        for entry in items {
            let id = UUID().uuidString
            let meta = SharedInboxItem(id: id, originalFileName: entry.name, mimeType: "image/png",
                                       createdAt: "2026-12-11T10:00:00Z", seq: entry.seq)
            try JSONEncoder().encode(meta).write(to: dir.appendingPathComponent("\(id).json"))
            try Data("page-\(entry.seq)-\(UUID().uuidString)".utf8).write(to: dir.appendingPathComponent("\(id).bin"))
        }

        let docs = SharedInboxService.drain(inboxDirectory: dir, into: context)
        #expect(docs.map(\.title) == ["报告第1页", "报告第2页", "报告第3页"], "多页分享必须按选择顺序导入，不能按随机 UUID 文件名乱序")
    }

    @Test func mergeDocumentKeepsSingleDateCandidateWhenPagesHaveDifferentDates() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        func png(_ seed: String) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
                (seed as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }.pngData()!
        }
        let d1 = try repo.ingest(data: png("p1"), originalFileName: "p1.png", mimeType: "image/png", member: member)
        let d2 = try repo.ingest(data: png("p2"), originalFileName: "p2.png", mimeType: "image/png", member: member)
        d1.isReady = true
        d2.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "某医院"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.4)
        ], on: d1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-02"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "某医院检验科"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 70)
        ], on: d2)

        try repo.mergeDocument(d2, into: d1)
        let merged = repo.candidates(of: d1)
        #expect(merged.filter { $0.kind == .date }.count == 1, "合并后不应出现两行日期候选")
        #expect(merged.filter { $0.kind == .hospital }.count == 1, "合并后不应出现两行医院候选")
        #expect(merged.first { $0.kind == .date }?.dateString == "2026-12-01")
        #expect(merged.filter { $0.kind == .observation }.count == 2)
    }

    @Test func globalSearchIndexesConditionTagsAndMemberAllergyNotes() {
        let encID = UUID()
        let memberID = UUID()
        var snapshot = GlobalSearchSnapshot()
        var enc = GlobalSearchSnapshot.EncounterItem(id: encID, hospital: "社区医院", department: nil,
                                                     diagnosisText: nil, summaryText: "规律服药中")
        enc.conditionNames = "高血压 冠心病"
        snapshot.encounters = [enc]
        snapshot.members = [.init(id: memberID, displayName: "爸爸", notes: "青霉素过敏，A型血", birthYear: 1960)]

        #expect(GlobalSearchEngine.search(snapshot, query: "高血压").encounterIDs == [encID])
        let allergyHit = GlobalSearchEngine.search(snapshot, query: "青霉素")
        #expect(allergyHit.memberIDs == [memberID])
    }

    @Test func encryptedPDFIsDetectedAndUnlocksWithCorrectPassword() async throws {
        let plainPDF = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).pdfData { ctx in
            ctx.beginPage()
            ("检验报告单\n空腹血糖 5.6 mmol/L" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
        // 用 CoreGraphics 生成带用户密码的加密 PDF
        let encryptedData = NSMutableData()
        let userPass = "123456" as CFString
        let ownerPass = "owner-secret" as CFString
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let info: [CFString: Any] = [kCGPDFContextUserPassword: userPass, kCGPDFContextOwnerPassword: ownerPass]
        let consumer = CGDataConsumer(data: encryptedData as CFMutableData)!
        let pdfCtx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)!
        pdfCtx.beginPDFPage(nil)
        let page = try #require(PDFDocument(data: plainPDF)?.page(at: 0))
        page.draw(with: .mediaBox, to: pdfCtx)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        let encrypted = encryptedData as Data

        #expect(OCRService.isLockedPDF(data: encrypted), "加密 PDF 必须被识别为锁定状态")
        await #expect(throws: OCRServiceError.self) {
            _ = try await OCRService().recognize(data: encrypted, mimeType: "application/pdf")
        }
        #expect(OCRService.unlockPDF(data: encrypted, password: "wrong") == nil)
        let unlocked = try #require(OCRService.unlockPDF(data: encrypted, password: "123456"))
        #expect(!OCRService.isLockedPDF(data: unlocked))
    }

    @Test func columnScrambledNativeLabPDFTriggersVisionFallback() {
        let scrambled = """
        某医院检验报告单
        项目
        空腹血糖
        糖化血红蛋白
        肌酐
        尿酸
        结果
        5.4
        6.1
        68.0
        320
        单位
        mmol/L
        %
        umol/L
        umol/L
        参考范围
        3.9-6.1
        4.0-6.0
        41-81
        150-420
        """
        #expect(OCRService.shouldFallbackToVisionForNativePDF(scrambled), "按列错位的化验单原生文字必须回退到 Vision 坐标识别")

        let aligned = """
        某医院检验报告单
        空腹血糖 5.4 mmol/L 3.9-6.1
        糖化血红蛋白 6.1 % 4.0-6.0
        肌酐 68.0 umol/L 41-81
        尿酸 320 umol/L 150-420
        """
        #expect(!OCRService.shouldFallbackToVisionForNativePDF(aligned), "行列对齐的电子 PDF 应保留快速原生文字通道")
    }

    @Test func backupRestoreWithSameHashDocUnderAnotherMemberDoesNotCorruptOrThrow() async throws {
        let src = try container()
        let srcCtx = src.mainContext
        let srcStore = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-cross-\(UUID().uuidString)", isDirectory: true))
        let srcRepo = ArchiveRepository(context: srcCtx, store: srcStore)
        let mom = FamilyMember(displayName: "妈妈")
        srcCtx.insert(mom)
        let momEnc = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "某医院", department: "内分泌科")
        srcCtx.insert(momEnc)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 100)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        }.pngData()!
        let momDoc = try srcRepo.ingest(data: png, originalFileName: "shared.png", mimeType: "image/png", member: mom)
        momDoc.encounter = momEnc
        momDoc.isReady = true
        try srcRepo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.2, unit: "mmol/L"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍")
        ], on: momDoc)
        #expect(srcRepo.confirmAll(on: momDoc).isEmpty)
        for o in try srcCtx.fetch(FetchDescriptor<ObservationRecord>()) { o.encounter = momEnc }
        for m in try srcCtx.fetch(FetchDescriptor<MedicationRecord>()) { m.encounter = momEnc }
        try srcCtx.save()
        let archiveURL = try await BackupService(context: srcCtx, store: srcStore).exportBackup(password: "pw-test")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let archiveData = try Data(contentsOf: archiveURL)

        // 目标手机：爸爸名下已提前导入同一张单据
        let dst = try container()
        let dstCtx = dst.mainContext
        let dstStore = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-cross-\(UUID().uuidString)", isDirectory: true))
        let dad = FamilyMember(displayName: "爸爸")
        dstCtx.insert(dad)
        let dadEnc = Encounter(member: dad, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "某医院", department: "内分泌科")
        dstCtx.insert(dadEnc)
        let dadDoc = try ArchiveRepository(context: dstCtx, store: dstStore).ingest(data: png, originalFileName: "shared.png", mimeType: "image/png", member: dad)
        dadDoc.encounter = dadEnc
        try dstCtx.save()

        await #expect(throws: BackupError.self) {
            _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-test")
        }
        #expect(dadDoc.member?.id == dad.id && dadDoc.encounter?.id == dadEnc.id, "爸爸已有的单据不得被错挂到妈妈名下")
        #expect(try dstCtx.fetch(FetchDescriptor<FamilyMember>()).count == 1, "写入前中止不得残留半导入成员")
        #expect(try dstCtx.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(try dstCtx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty, "绝不留下原件链接为空的孤儿指标")
    }

    @Test func backupRestorePreservesSamePackageDistinctObservationIDsWithoutDocumentLinks() async throws {
        let src = try container()
        let srcCtx = src.mainContext
        let repo = ArchiveRepository(context: srcCtx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        srcCtx.insert(member)
        let ind = try #require(srcCtx.fetch(FetchDescriptor<IndicatorDefinition>()).first(where: { $0.canonicalName == "空腹血糖" }))
        let t = try #require(ArchiveRepository.parseISODate("2026-12-01"))
        srcCtx.insert(ObservationRecord(member: member, indicator: ind, observedAt: t, valueNumeric: 5.8, unit: "mmol/L", referenceHigh: 5.0, hospitalOrLab: "甲医院"))
        srcCtx.insert(ObservationRecord(member: member, indicator: ind, observedAt: t, valueNumeric: 5.8, unit: "mmol/L", referenceHigh: 7.0, hospitalOrLab: "乙医院"))
        try srcCtx.save()

        let store = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-obs-\(UUID().uuidString)", isDirectory: true))
        let url = try await BackupService(context: srcCtx, store: store).exportBackup(password: "pw-obs")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)

        let dst = try container()
        let imported = try await BackupService(context: dst.mainContext, store: store).importBackup(archiveData: data, password: "pw-obs")
        #expect(imported == 2)
        let rows = try dst.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        #expect(rows.count == 2)
        #expect(Set(rows.compactMap(\.hospitalOrLab)) == ["甲医院", "乙医院"])
        #expect(Set(rows.compactMap(\.referenceHigh)) == [5.0, 7.0])
        let again = try await BackupService(context: dst.mainContext, store: store).importBackup(archiveData: data, password: "pw-obs")
        #expect(again == 0)
        #expect(try dst.mainContext.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
    }

    @Test func failedBackgroundActionDoesNotRollbackUnsavedForegroundEdits() {
        do {
            let container = try container()
            let context = container.mainContext
            let foregroundDraft = FamilyMember(displayName: "前台正在编辑")
            context.insert(foregroundDraft)
            #expect(context.hasChanges)

            let ok = Persistence.update(context) {
                context.insert(FamilyMember(displayName: "后台失败插入"))
                throw RepositoryError.invalidInput("模拟保存失败")
            }
            #expect(!ok)
            let liveInserted = context.insertedModelsArray.compactMap { $0 as? FamilyMember }.filter { !$0.isDeleted }
            let pendingNames = liveInserted.map(\.displayName)
            #expect(pendingNames.contains("前台正在编辑"), "后台任务失败不得回滚前台未保存的编辑")
            #expect(!pendingNames.contains("后台失败插入"), "失败操作自身插入的对象应被撤销")
            let fetched = (try? context.fetch(FetchDescriptor<FamilyMember>())) ?? []
            #expect(fetched.contains { $0.displayName == "前台正在编辑" })
            #expect(!fetched.contains { $0.displayName == "后台失败插入" })
        } catch {
            Issue.record("container init failed: \(error)")
        }
    }

    @Test func backupRestorePreservesSeparateSameDaySameHospitalEncounters() async throws {
        let src = try container()
        let srcCtx = src.mainContext
        let member = FamilyMember(displayName: "本人")
        srcCtx.insert(member)
        let day = ArchiveRepository.parseISODate("2026-12-05")
        let morning = Encounter(member: member, encounterDate: day, hospital: "某三甲医院", department: "内分泌科",
                                kind: .outpatient, diagnosisText: "上午抽血复查")
        let afternoon = Encounter(member: member, encounterDate: day, hospital: "某三甲医院", department: "内分泌科",
                                  kind: .outpatient, diagnosisText: "下午复诊调药")
        srcCtx.insert(morning)
        srcCtx.insert(afternoon)
        try srcCtx.save()

        let archiveURL = try await BackupService(context: srcCtx).exportBackup(password: "pw-enc")
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let archiveData = try Data(contentsOf: archiveURL)

        // 1. 全新手机恢复：同天同医院同科室的两次独立看病必须各自保留
        let fresh = try container()
        _ = try await BackupService(context: fresh.mainContext).importBackup(archiveData: archiveData, password: "pw-enc")
        let freshEncs = try fresh.mainContext.fetch(FetchDescriptor<Encounter>())
        #expect(freshEncs.count == 2, "备份包内同天同医院同科室的独立看病不得被合并")
        #expect(Set(freshEncs.compactMap(\.diagnosisText)) == ["上午抽血复查", "下午复诊调药"])

        // 2. 本地已有一条同天同院同科室但无任何共享原件关联的空壳看病：保持独立，绝不凭日期医院科室盲合
        let partial = try container()
        let partialCtx = partial.mainContext
        let localMember = FamilyMember(displayName: "本人")
        partialCtx.insert(localMember)
        let shell = Encounter(member: localMember, encounterDate: day, hospital: "某三甲医院", department: "内分泌科", diagnosisText: "本地独立记录")
        partialCtx.insert(shell)
        try partialCtx.save()
        _ = try await BackupService(context: partialCtx).importBackup(archiveData: archiveData, password: "pw-enc")
        let partialEncs = try partialCtx.fetch(FetchDescriptor<Encounter>())
        #expect(partialEncs.count == 3, "缺乏共享原件关联时，同日同院同科看病不得自动合并")
        #expect(Set(partialEncs.compactMap(\.diagnosisText)) == ["本地独立记录", "上午抽血复查", "下午复诊调药"])

        // 3. 若本地看病已挂有同 SHA-256 原件，则具备可靠来源关联，1:1 安全配对不生成重复看病
        let linked = try container()
        let linkedCtx = linked.mainContext
        let linkedRepo = ArchiveRepository(context: linkedCtx)
        let linkedMember = FamilyMember(displayName: "本人")
        linkedCtx.insert(linkedMember)
        let linkedEnc = Encounter(member: linkedMember, encounterDate: day, hospital: "某三甲医院", department: "内分泌科")
        linkedCtx.insert(linkedEnc)
        let sharedBytes = Data("shared-encounter-doc-\(UUID().uuidString)".utf8)
        let localDoc = try linkedRepo.ingest(data: sharedBytes, originalFileName: "same.pdf", mimeType: "application/pdf", member: linkedMember)
        localDoc.encounter = linkedEnc
        let remoteStored = try DocumentStore().save(data: sharedBytes, originalFileName: "same.pdf")
        let remoteDoc = MedicalDocument(
            member: member, title: "same.pdf", storedFileName: remoteStored.storedFileName,
            originalFileName: "same.pdf", mimeType: "application/pdf", sha256: remoteStored.sha256
        )
        remoteDoc.encounter = morning
        srcCtx.insert(remoteDoc)
        try srcCtx.save()
        try linkedCtx.save()
        let linkedURL = try await BackupService(context: srcCtx).exportBackup(password: "pw-enc")
        defer { try? FileManager.default.removeItem(at: linkedURL) }
        _ = try await BackupService(context: linkedCtx).importBackup(archiveData: Data(contentsOf: linkedURL), password: "pw-enc")
        let linkedEncs = try linkedCtx.fetch(FetchDescriptor<Encounter>())
        #expect(linkedEncs.count == 2, "有同哈希原件关联的一对看病安全配对，另一条独立看病仍独立保留")
        #expect(linkedEnc.diagnosisText == "上午抽血复查")
    }

    @Test func encryptedRotatedPDFWithOwnerPasswordPreservesGeometryRotationAndTextLayer() throws {
        func cfRect(_ r: CGRect) -> CFData {
            var rect = r
            return withUnsafeBytes(of: &rect) { Data($0) } as CFData
        }
        let media = CGRect(x: 0, y: 0, width: 400, height: 300)
        let crop = CGRect(x: 10, y: 20, width: 380, height: 260)
        let plainData = NSMutableData()
        var mediaVar = media
        let plainCtx = CGContext(consumer: CGDataConsumer(data: plainData as CFMutableData)!, mediaBox: &mediaVar, nil)!
        plainCtx.beginPDFPage([
            kCGPDFContextMediaBox: cfRect(media),
            kCGPDFContextCropBox: cfRect(crop),
            "Rotate" as CFString: 90
        ] as CFDictionary)
        plainCtx.textMatrix = .identity
        let attr = NSAttributedString(string: "Glucose 5.6 mmol/L", attributes: [.font: UIFont.systemFont(ofSize: 16)])
        let line = CTLineCreateWithAttributedString(attr)
        plainCtx.textPosition = CGPoint(x: 30, y: 150)
        CTLineDraw(line, plainCtx)
        plainCtx.endPDFPage()
        plainCtx.closePDF()

        // 同时设置用户密码与所有者密码，强制走 CGPDFDocument 重写分支（dataRepresentation 仍锁定）
        let encData = NSMutableData()
        var encMedia = media
        let encInfo: [CFString: Any] = [
            kCGPDFContextUserPassword: "123456" as CFString,
            kCGPDFContextOwnerPassword: "owner-secret" as CFString
        ]
        let encCtx = CGContext(consumer: CGDataConsumer(data: encData as CFMutableData)!, mediaBox: &encMedia, encInfo as CFDictionary)!
        let srcCG = try #require(CGPDFDocument(CGDataProvider(data: plainData as CFData)!))
        encCtx.beginPDFPage([
            kCGPDFContextMediaBox: cfRect(media),
            kCGPDFContextCropBox: cfRect(crop),
            "Rotate" as CFString: 90
        ] as CFDictionary)
        encCtx.drawPDFPage(try #require(srcCG.page(at: 1)))
        encCtx.endPDFPage()
        encCtx.closePDF()
        let encrypted = encData as Data

        let lockedPDF = try #require(PDFDocument(data: encrypted))
        #expect(lockedPDF.isLocked)

        let unlocked = try #require(OCRService.unlockPDF(data: encrypted, password: "123456"))
        let unlockedPDF = try #require(PDFDocument(data: unlocked))
        #expect(!unlockedPDF.isLocked)
        let page = try #require(unlockedPDF.page(at: 0))
        #expect(page.bounds(for: .mediaBox) == media, "解锁后不得丢失原页面 MediaBox 尺寸")
        #expect(page.bounds(for: .cropBox) == crop, "解锁后不得丢失非零原点的 CropBox 偏移")
        #expect(page.rotation == 90, "解锁后旋转角应保持一次 90°，不得二次旋转")
        #expect((unlockedPDF.string ?? "").contains("5.6 mmol/L"), "解锁重写必须保留电子 PDF 原生文字层")
    }

    @Test func nativeLabPDFFallbackOnlyWhenMisalignedAndPrefersHigherYield() {
        let singleAligned = "某医院检验报告单\n空腹血糖 5.4 mmol/L 3.9-6.1"
        let twoAligned = "某医院检验报告单\n空腹血糖 5.4 mmol/L 3.9-6.1\n糖化血红蛋白 6.1 % 4.0-6.0"
        #expect(!OCRService.shouldFallbackToVisionForNativePDF(singleAligned), "单项清晰电子化验单不应被强制回退 Vision")
        #expect(!OCRService.shouldFallbackToVisionForNativePDF(twoAligned), "双项清晰电子化验单不应被强制回退 Vision")

        let scrambledTwo = """
        某医院检验报告单
        项目
        空腹血糖
        糖化血红蛋白
        结果
        5.4
        6.1
        单位
        mmol/L
        %
        参考范围
        3.9-6.1
        4.0-6.0
        """
        #expect(OCRService.shouldFallbackToVisionForNativePDF(scrambledTwo), "按列错位导致漏行的化验单仍需回退 Vision")

        #expect(!OCRService.shouldPreferVisionText("某医院检验报告单", overNative: twoAligned), "Vision 只读出表头时不得覆盖原生正确指标")
        #expect(!OCRService.shouldPreferVisionText(singleAligned, overNative: twoAligned), "Vision 指标更少时应保留原生结果")
        #expect(OCRService.shouldPreferVisionText(twoAligned, overNative: singleAligned), "Vision 解析出更多指标时才替换")
        #expect(OCRService.shouldPreferVisionText(singleAligned, overNative: ""), "原生无文字时采用 Vision 结果")
        #expect(!OCRService.shouldPreferVisionText("", overNative: singleAligned), "Vision 为空时不得清空原生文字")
    }

    @Test func memoryFallbackBlocksCaptureAndMemberCreation() {
        let state = AppState()
        state.isInMemoryFallback = true
        #expect(!state.guardWritableArchive())
        state.toastMessage = nil
        state.showCaptureSheet = true
        #expect(!state.showCaptureSheet, "内存降级模式下必须拒绝打开录入面板")
        #expect(state.toastMessage != nil)
        state.showAddMember = true
        #expect(!state.showAddMember, "内存降级模式下必须拒绝新建家庭成员")

        state.isInMemoryFallback = false
        state.showCaptureSheet = true
        #expect(state.showCaptureSheet)
    }

    @Test func persistenceUpdateRollsBackMutationsAndInsertsOnFailure() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "原始姓名")
        ctx.insert(member)
        try ctx.save()

        let editOK = Persistence.update(ctx) {
            member.displayName = "改坏的姓名"
            throw RepositoryError.invalidInput("模拟写入失败")
        }
        #expect(!editOK)
        #expect(!ctx.hasChanges, "失败的 update 必须回滚干净，不残留未保存修改")
        // iOS ≤ 26 SwiftData 的 rollback() 撤回存储层但未保存的旧内存引用不会自动刷新，统一以重新查询验证持久层已撤回
        let afterEdit = try ctx.fetch(FetchDescriptor<FamilyMember>())
        #expect(afterEdit.map(\.displayName) == ["原始姓名"], "update 内的属性修改失败必须真正撤回")

        let insertOK = Persistence.update(ctx) {
            ctx.insert(FamilyMember(displayName: "未保存的新成员"))
            throw RepositoryError.invalidInput("模拟写入失败")
        }
        #expect(!insertOK)
        #expect(!ctx.hasChanges)
        let all = try ctx.fetch(FetchDescriptor<FamilyMember>())
        #expect(all.map(\.displayName) == ["原始姓名"])
    }

    @Test func backupRestorePreservesSameDaySameValueRecordsFromDistinctDocuments() async throws {
        let src = try container()
        let srcCtx = src.mainContext
        let store = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-sameday-\(UUID().uuidString)", isDirectory: true))
        let repo = ArchiveRepository(context: srcCtx, store: store)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        srcCtx.insert(member)
        let day = ArchiveRepository.parseISODate("2026-12-05")
        let enc = Encounter(member: member, encounterDate: day, hospital: "某医院", department: "内分泌科")
        srcCtx.insert(enc)

        let png1 = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image { _ in
            UIColor.white.setFill(); UIColor.red.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }.pngData()!
        let png2 = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image { _ in
            UIColor.white.setFill(); UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }.pngData()!
        for (idx, png) in [png1, png2].enumerated() {
            let doc = try repo.ingest(data: png, originalFileName: "report\(idx + 1).png", mimeType: "image/png", member: member)
            doc.encounter = enc
            doc.documentDate = day
            doc.hospital = "某医院"
            doc.isReady = true
            try repo.saveCandidates([
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.6, unit: "mmol/L"),
                ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "100.00", selfPayYuan: "30.00", insurancePaidYuan: "70.00"),
                ParsedCandidate(kind: .medication, provider: "rules", name: "二甲双胍", dosage: "0.5g", frequency: "每日2次")
            ], on: doc)
            #expect(repo.confirmAll(on: doc).isEmpty)
        }
        #expect(try srcCtx.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
        #expect(try srcCtx.fetch(FetchDescriptor<ExpenseRecord>()).count == 2)
        #expect(try srcCtx.fetch(FetchDescriptor<MedicationRecord>()).count == 2)

        let url = try await BackupService(context: srcCtx, store: store).exportBackup(password: "pw-same-val")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)

        let dst = try container()
        let dstCtx = dst.mainContext
        let dstStore = DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-sameday-\(UUID().uuidString)", isDirectory: true))
        let added = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: data, password: "pw-same-val")
        #expect(added == 6, "同日不同单据的同值指标、同额费用与同药医嘱必须全部恢复")
        #expect(try dstCtx.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
        #expect(try dstCtx.fetch(FetchDescriptor<ExpenseRecord>()).count == 2)
        #expect(try dstCtx.fetch(FetchDescriptor<MedicationRecord>()).count == 2)

        // 重复导入仍须幂等
        let again = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: data, password: "pw-same-val")
        #expect(again == 0)
        #expect(try dstCtx.fetch(FetchDescriptor<ObservationRecord>()).count == 2)
        #expect(try dstCtx.fetch(FetchDescriptor<ExpenseRecord>()).count == 2)
        #expect(try dstCtx.fetch(FetchDescriptor<MedicationRecord>()).count == 2)
    }

    @Test func manualDateAtEndOfCandidatesAppliesBeforeRecordsAndLateConfirmSyncs() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40)).image { _ in
            UIColor.gray.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 60, height: 40))
        }.pngData()!
        let doc = try repo.ingest(data: png, originalFileName: "scan.png", mimeType: "image/png", member: member)
        doc.isReady = true
        // 模拟「手动补一条日期/医院」追加到指标、费用、用药之后
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.8, unit: "mmol/L"),
            ParsedCandidate(kind: .expense, provider: "rules", amountYuan: "25.50"),
            ParsedCandidate(kind: .medication, provider: "rules", name: "阿莫西林"),
            ParsedCandidate(kind: .date, provider: "manual_add", dateString: "2026-11-01"),
            ParsedCandidate(kind: .hospital, provider: "manual_add", hospital: "协和医院")
        ], on: doc)
        #expect(repo.confirmAll(on: doc).isEmpty)
        let obs = try #require(try ctx.fetch(FetchDescriptor<ObservationRecord>()).first)
        let exp = try #require(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).first)
        let med = try #require(try ctx.fetch(FetchDescriptor<MedicationRecord>()).first)
        #expect(obs.observedAt.medicalDateString == "2026-11-01", "末尾补录的日期也必须在建指标前生效")
        #expect(obs.hospitalOrLab == "协和医院")
        #expect(exp.expenseDate?.medicalDateString == "2026-11-01")
        #expect(med.startDate?.medicalDateString == "2026-11-01")

        // 模拟先单独确认指标（无日期，兜底为拍照时间），再单独确认日期与医院
        let doc2 = try repo.ingest(data: png + Data([0x00]), originalFileName: "scan2.png", mimeType: "image/png", member: member)
        doc2.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "糖化血红蛋白", valueNumeric: 6.2, unit: "%")
        ], on: doc2)
        try repo.confirmCandidate(on: doc2, at: 0)
        let obs2 = try #require(try ctx.fetch(FetchDescriptor<ObservationRecord>()).first { $0.document?.id == doc2.id })
        #expect(obs2.observedAt.medicalDateString == doc2.createdAt.medicalDateString)
        var list = repo.candidates(of: doc2)
        list.append(ParsedCandidate(kind: .date, provider: "manual_add", dateString: "2026-10-15"))
        list.append(ParsedCandidate(kind: .hospital, provider: "manual_add", hospital: "华西医院"))
        try repo.saveCandidateDrafts(list, on: doc2)
        try repo.confirmCandidate(on: doc2, at: 1)
        try repo.confirmCandidate(on: doc2, at: 2)
        #expect(obs2.observedAt.medicalDateString == "2026-10-15", "后确认单据日期必须回写此前按创建时间兜底的指标")
        #expect(obs2.hospitalOrLab == "华西医院", "后确认单据医院必须回写此前为空的指标机构")
    }

    @Test func qualitativePlusSymbolsAndDetectedKeywordAreFlaggedAbnormal() throws {
        for abnormal in ["+", "++", "+++", "(+)", "（++）", "1+", "3+", "+-", "±", "检出", "弱阳性", "阳性"] {
            #expect(ObservationAbnormality.isAbnormalText(abnormal), "\(abnormal) 应判定为异常")
        }
        for normal in ["-", "(-)", "（-）", "阴性", "阴性(-)", "未检出", "未见明显异常", "无异常", "正常", "未见阳性"] {
            #expect(!ObservationAbnormality.isAbnormalText(normal), "\(normal) 不应误判为异常")
        }
        let parsed = MedicalTextParser().parse(text: """
        某医院检验报告单
        尿蛋白 ++ 阴性
        尿潜血 (-) 阴性
        HPV 检出 未检出
        """)
        let byName = Dictionary(uniqueKeysWithValues: parsed.filter { $0.kind == .observation }.map { ($0.name ?? "", $0) })
        #expect(ObservationAbnormality.isAbnormal(try #require(byName["尿蛋白"])), "尿蛋白 ++ 必须标为异常")
        #expect(!ObservationAbnormality.isAbnormal(try #require(byName["尿潜血"])), "尿潜血 (-) 必须为正常")
        #expect(ObservationAbnormality.isAbnormal(try #require(byName["HPV"])), "HPV 检出必须标为异常")
    }

    @Test func lockScreenProtectionDefersOCRWithoutFalseFailure() {
        #expect(DocumentIngestService.shouldDeferForProtectedData(payloadOverride: nil, isProtectedDataAvailable: false))
        #expect(!DocumentIngestService.shouldDeferForProtectedData(payloadOverride: Data([0x01]), isProtectedDataAvailable: false))
        #expect(!DocumentIngestService.shouldDeferForProtectedData(payloadOverride: nil, isProtectedDataAvailable: true))
        #expect(BackupError.protectedDataUnavailable.localizedDescription.contains("解锁"))
    }

    @Test func mergeDocumentRejectsCrossMemberCrossEncounterAndLockedPDF() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 60, height: 40))
        }.pngData()!
        let momDoc = try repo.ingest(data: png, originalFileName: "mom.png", mimeType: "image/png", member: mom)
        let dadDoc = try repo.ingest(data: png + Data([0x01]), originalFileName: "dad.png", mimeType: "image/png", member: dad)
        #expect(throws: RepositoryError.self) { try repo.mergeDocument(dadDoc, into: momDoc) }

        let enc1 = Encounter(member: mom, hospital: "A医院")
        let enc2 = Encounter(member: mom, hospital: "B医院")
        ctx.insert(enc1); ctx.insert(enc2)
        momDoc.encounter = enc1
        let momDoc2 = try repo.ingest(data: png + Data([0x02]), originalFileName: "mom2.png", mimeType: "image/png", member: mom)
        momDoc2.encounter = enc2
        #expect(throws: RepositoryError.self) { try repo.mergeDocument(momDoc2, into: momDoc) }

        let plainPDF = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).pdfData { ctx in
            ctx.beginPage()
            ("Test" as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
        }
        let encData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let pdfCtx = CGContext(
            consumer: CGDataConsumer(data: encData as CFMutableData)!, mediaBox: &box,
            [kCGPDFContextUserPassword: "123456" as CFString, kCGPDFContextOwnerPassword: "owner" as CFString] as CFDictionary
        )!
        pdfCtx.beginPDFPage(nil)
        PDFDocument(data: plainPDF)!.page(at: 0)!.draw(with: .mediaBox, to: pdfCtx)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        let lockedDoc = try repo.ingest(data: encData as Data, originalFileName: "locked.pdf", mimeType: "application/pdf", member: dad)
        dadDoc.encounter = nil
        #expect(throws: RepositoryError.self) { try repo.mergeDocument(lockedDoc, into: dadDoc) }
        #expect(throws: ScannedPDFAssembler.AssemblyError.encryptedPDF) {
            _ = try ScannedPDFAssembler.combineDocumentsThrowing([(encData as Data, "application/pdf")])
        }
    }

    private func makeArchive(
        documents: [PortableBackup.DocumentDTO],
        medications: [PortableBackup.MedicationDTO] = [],
        files: [String: Data]
    ) throws -> Data {
        let backup = PortableBackup(
            createdAt: "2026-12-01T00:00:00Z", source: "desktop", members: [], encounters: [],
            documents: documents, conditions: [], indicators: [], observations: [], expenses: [], medications: medications
        )
        let manifest = try JSONEncoder().encode(BackupManifest(
            format: "lma-portable-v1", createdAt: "2026-12-01T00:00:00Z", appVersion: "0.2.27",
            encrypted: false, kdf: nil, saltHex: nil, documentsCount: documents.count
        ))
        var entries: [(String, Data)] = [
            ("manifest.json", manifest), ("data.json", try JSONEncoder().encode(backup)),
        ]
        for (k, v) in files { entries.append((k, v)) }
        return try ZipArchive.write(entries: entries)
    }

    /// 按左上角原点像素坐标取色（CGImage.cropping 直接使用图像像素坐标，无 CTM 翻转歧义）
    private func pixelRGBA(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let data = crop.dataProvider?.data as Data?, data.count >= 4 else {
            return (0, 0, 0, 0)
        }
        return (data[0], data[1], data[2], data[3])
    }

    @Test func docTypeClassifierHandlesShortTitlesOCRTyposDrugBoxAndAIMergeProtection() {
        let parser = MedicalTextParser()
        let samples: [(String, DocumentKind, String)] = [
            ("北京大学医院\n姓名：张三 性别：男\n血常规\n白细胞计数 6.5 10^9/L 3.5-9.5\n", .labReport, "swift_rules"),
            ("某市人民医院\n胸部CT平扫\n检查所见：双肺纹理清晰。\n", .imagingReport, "swift_rules"),
            ("上海瑞金医院\n门珍病历\n主诉：咽痛2天。\n", .outpatientRecord, "swift_rules"),
            ("北京大学医院\n处万笺\n布洛芬缓释胶囊 0.3g × 1盒\n", .prescription, "swift_rules"),
            ("某医院\n姓名：李四 科室：皮肤科\n捡验报告单\n", .labReport, "swift_rules"),
            ("某市人民医院\n报告类型：门诊处方笺\n", .prescription, "swift_rules"),
            ("检查所见：右肺上叶见磨玻璃结节影。\n", .imagingReport, "swift_rules_body"),
            ("OTC\n【药品名称】布洛芬缓释胶囊\n【规格】0.3g\n国药准字H10900089\n【用法用量】口服，一次1粒，一日2次。\n", .prescription, "swift_rules"),
            ("检查项目：胸部CT平扫\n检查地点：门诊二层\n", .other, "none"),
            ("姓名：王五 性别：男\n血压 128/82 mmHg\n身高 172 cm\n体重 70 kg\n", .other, "none"),
        ]
        for (text, expectedKind, expectedProvider) in samples {
            let cands = parser.parse(text: text)
            let typeCand = cands.first { $0.kind == .documentType }
            if expectedProvider == "none" {
                #expect(typeCand == nil, "不应误分类: \(text)")
            } else {
                #expect(typeCand?.documentType == expectedKind.rawValue, "分类错误: \(text)")
                #expect(typeCand?.provider == expectedProvider, "来源层级错误: \(text)")
            }
            if typeCand != nil {
                #expect(cands.first?.kind == .documentType, "documentType 必须位于首候选")
            }
        }

        let guidanceRule = parser.parse(text: "某市人民医院 超声检查导引单\n检查项目：甲状腺彩超\n")
        let aiGuessImaging = [ParsedCandidate(kind: .documentType, provider: "ai:stub", documentType: "imaging_report")]
        let mergedStrong = AIService.mergeCandidates(rule: guidanceRule, ai: aiGuessImaging)
        #expect(mergedStrong.first { $0.kind == .documentType }?.documentType == "guidance")

        let manualInvoice = [ParsedCandidate(kind: .documentType, provider: "manual_add", documentType: "invoice")]
        let mergedManual = AIService.mergeCandidates(rule: manualInvoice, ai: aiGuessImaging)
        #expect(mergedManual.first { $0.kind == .documentType }?.documentType == "invoice")

        let userPicked = [ParsedCandidate(kind: .documentType, provider: "user_picked", documentType: "pathology_report")]
        let mergedPicked = AIService.mergeCandidates(rule: userPicked, ai: aiGuessImaging)
        #expect(mergedPicked.first { $0.kind == .documentType }?.documentType == "pathology_report")

        let untitledLab = parser.parse(text: "项目名称 结果 参考值\n白细胞计数 6.5 3.5-9.5\n")
        #expect(untitledLab.first { $0.kind == .documentType }?.provider == "swift_rules_body")
        let aiOutpatient = [ParsedCandidate(kind: .documentType, provider: "ai:stub", documentType: "outpatient_record")]
        let mergedWeak = AIService.mergeCandidates(rule: untitledLab, ai: aiOutpatient)
        #expect(mergedWeak.first { $0.kind == .documentType }?.documentType == "outpatient_record")

        let ruleInvoice = [ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "invoice")]
        let aiReimbursement = [ParsedCandidate(kind: .documentType, provider: "ai:stub", documentType: "reimbursement")]
        #expect(AIService.mergeCandidates(rule: ruleInvoice, ai: aiReimbursement).first { $0.kind == .documentType }?.documentType == "reimbursement")
        let userLockedInvoice = [ParsedCandidate(kind: .documentType, provider: "user_picked", documentType: "invoice")]
        #expect(AIService.mergeCandidates(rule: userLockedInvoice, ai: aiReimbursement).first { $0.kind == .documentType }?.documentType == "invoice")
        let placeholderOther = [ParsedCandidate(kind: .documentType, provider: "manual_add", documentType: "other")]
        #expect(AIService.mergeCandidates(rule: placeholderOther, ai: aiReimbursement).first { $0.kind == .documentType }?.documentType == "reimbursement")
    }

    @Test func updateDocumentMetadataMarksUserPickedOnlyWhenTypeActuallyChanges() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let doc = MedicalDocument(member: member, title: "报告", storedFileName: "r.jpg",
                                  originalFileName: "r.jpg", mimeType: "image/jpeg", sha256: UUID().uuidString)
        doc.isReady = true
        context.insert(doc)
        try repo.saveCandidates([
            ParsedCandidate(kind: .documentType, provider: "swift_rules_body", documentType: "lab_report"),
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
        ], on: doc)

        // 仅修改医院(类型原样传入)不应把弱兜底候选提升为 user_picked
        try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: "新医院", kind: .labReport)
        var cands = repo.candidates(of: doc)
        #expect(cands.first { $0.kind == .documentType }?.provider == "swift_rules_body")

        // 用户真正更改类型后才标记 user_picked
        try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: "新医院", kind: .imagingReport)
        cands = repo.candidates(of: doc)
        let typeCand = try #require(cands.first { $0.kind == .documentType })
        #expect(typeCand.documentType == "imaging_report" && typeCand.provider == "user_picked")
    }

    @Test func globalSearchDoesNotLetHospitalSynonymSatisfyOtherTokens() {
        let d1 = UUID(), d2 = UUID(), d3 = UUID()
        var snapshot = GlobalSearchSnapshot()
        snapshot.documents = [
            .init(id: d1, title: "2026-03-18 · 检验报告", hospital: "北京大学第三医院",
                  ocrText: "血常规\n白细胞计数 6.5 10^9/L",
                  documentDate: "2026-03-18", createdAt: "2026-09-20 10:00",
                  kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: d2, title: "2026-03-18 · 检验报告", hospital: "北京大学第三医院",
                  ocrText: "葡萄糖 5.6 mmol/L",
                  documentDate: "2026-03-18", createdAt: "2026-09-20 10:01",
                  kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: d3, title: "2026-09-12 · 发票", hospital: "北京大学第三医院",
                  ocrText: nil,
                  documentDate: "2026-09-12", createdAt: "2026-09-20 10:02",
                  kindRaw: "invoice", kindLabel: "发票/费用清单"),
        ]
        func replay(_ query: String) -> GlobalSearchResult {
            let tokens = GlobalSearchEngine.tokenize(query)
            let synonyms = tokens.map {
                GlobalSearchEngine.datePrefixes(for: $0) == nil
                    ? SmartSuggestionService.shared.hospitalSearchTerms(matching: $0)
                    : []
            }
            return GlobalSearchEngine.search(snapshot, query: query, hospitalSynonymsByToken: synonyms)
        }
        #expect(GlobalSearchEngine.tokenize("市一医院，血常规") == ["市一医院", "血常规"])
        #expect(GlobalSearchEngine.tokenize("市一医院、血常规") == ["市一医院", "血常规"])
        #expect(SmartSuggestionService.shared.hospitalSearchTerms(matching: "北医三院").contains("北京大学第三医院"))
        #expect(SmartSuggestionService.shared.hospitalSearchTerms(matching: "北京大学第三医院").contains("北医三院"))

        for query in ["北京大学第三医院 血常规", "北医三院 血常规", "3月 北医三院 血常规", "北医三院，血常规"] {
            let r = replay(query)
            #expect(r.documentIDs == [d1], "\(query) 应只命中血常规")
            #expect(!r.documentIDs.contains(d2) && !r.documentIDs.contains(d3), "\(query) 不得包含葡萄糖报告与发票")
            #expect(r.documentIDs.count == 1)
        }
        let nonexistent = replay("北医三院 不存在XYZ")
        #expect(nonexistent.documentIDs.isEmpty, "医院别名不得满足其他不存在的项目词")

        let bySavedMonth = replay("9月 血常规")
        #expect(bySavedMonth.documentIDs == [d1])
        #expect(bySavedMonth.documentDateNotes[d1] == "9月保存 · 3月检查")
        let byReportMonth = replay("3月 血常规")
        #expect(byReportMonth.documentIDs == [d1])
        #expect(byReportMonth.documentDateNotes[d1] == nil)

        // 同时存在「9月检查」与「3月检查但9月保存」时，报告日期命中的排前面
        let d4 = UUID()
        snapshot.documents.append(
            .init(id: d4, title: "2026-09-10 · 检验报告", hospital: "北京大学第三医院",
                  ocrText: "血常规\n白细胞计数 7.1 10^9/L",
                  documentDate: "2026-09-10", createdAt: "2026-10-02 09:00",
                  kindRaw: "lab_report", kindLabel: "检验报告")
        )
        let ranked = replay("9月 血常规")
        #expect(ranked.documentIDs == [d4, d1], "报告日期命中应优先于仅保存时间命中")
        #expect(ranked.documentDateNotes[d4] == nil && ranked.documentDateNotes[d1] == "9月保存 · 3月检查")
    }

    @Test func demoInboxDoesNotDrainIntoDemoMemberAndPreservesPendingFiles() throws {
        let c = try container()
        let ctx = c.mainContext
        let demo = try ArchiveRepository(context: ctx).loadDemoIfNeeded()
        UserDefaults.standard.set(demo.id.uuidString, forKey: "lma_selected_member_id")
        defer { UserDefaults.standard.removeObject(forKey: "lma_selected_member_id") }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-demo-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID().uuidString
        let metaURL = dir.appendingPathComponent("\(id).json")
        let binURL = dir.appendingPathComponent("\(id).bin")
        try JSONEncoder().encode(SharedInboxItem(id: id, originalFileName: "真实化验单.pdf", mimeType: "application/pdf", createdAt: "2026-12-14T00:00:00Z")).write(to: metaURL)
        try Data("real-user-pdf".utf8).write(to: binURL)

        let drainedWithoutRealMember = SharedInboxService.drain(inboxDirectory: dir, into: ctx)
        #expect(drainedWithoutRealMember.isEmpty, "没有正式成员时不得把真实文件导入演示档")
        #expect(demo.documents.count == 2, "演示档只能有 2 份内置样本")
        #expect(FileManager.default.fileExists(atPath: metaURL.path) && FileManager.default.fileExists(atPath: binURL.path), "未建档前暂存原件必须保留")

        let real = FamilyMember(displayName: "本人")
        ctx.insert(real)
        try ctx.save()
        UserDefaults.standard.set(real.id.uuidString, forKey: "lma_selected_member_id")
        let drained = SharedInboxService.drain(inboxDirectory: dir, into: ctx)
        #expect(drained.count == 1 && drained.first?.member?.id == real.id)
        #expect(!FileManager.default.fileExists(atPath: metaURL.path))
        try ArchiveRepository(context: ctx).deleteDocument(drained[0])
    }

    @Test func documentDisplayNamingAndOpenURLRoutingAreConsistentAndSafe() throws {
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "2026-12-01-内分泌科复查单", kindLabel: "检验报告") == "内分泌科复查单")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "2026-12-01 · 胸部CT", kindLabel: "检查/影像报告") == "胸部CT")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "IMG_4821", kindLabel: "检验报告") == "检验报告")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "分享病历", kindLabel: "发票/费用清单") == "发票/费用清单")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "微信图片_20261201001", kindLabel: nil, hospital: "某医院") == "某医院")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: UUID().uuidString, kindLabel: nil) == "医院单据")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "2026-12-01", kindLabel: "检验报告") == "检验报告")
        #expect(DocumentDisplayNaming.displayTitle(rawTitle: "报告-最终版", kindLabel: "检验报告") == "报告-最终版")

        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/档案.lma-backup")!) == .backup)
        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/report.pdf")!) == .document)
        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/photo.HEIC")!) == .document)
        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/photo.jpg")!) == .document)
        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/archive.zip")!) == .unsupported)
        #expect(OpenURLRouting.target(for: URL(string: "file:///tmp/notes.txt")!) == .unsupported)

        let docs = URL(fileURLWithPath: "/sandbox/Data/Application/ABC/Documents", isDirectory: true)
        #expect(OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Inbox/report.pdf"), documentsDirectory: docs))
        #expect(!OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Originals/report.pdf"), documentsDirectory: docs))
        #expect(!OpenURLRouting.isSandboxInboxCopy(URL(fileURLWithPath: "/external/iCloud/report.pdf"), documentsDirectory: docs))
        #expect(!OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Inbox/"), documentsDirectory: docs))
    }

    @Test func infoPlistSupportsOpenInDocumentsWithoutClaimingGenericZip() throws {
        let types = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        let allContentTypes = types.compactMap { $0["LSItemContentTypes"] as? [String] }.flatMap { $0 }
        #expect(allContentTypes.contains("com.cdcloud.localmedicalarchive.backup"))
        #expect(allContentTypes.contains("public.pdf"))
        #expect(allContentTypes.contains("public.jpeg"))
        #expect(allContentTypes.contains("public.png"))

        let exported = try #require(Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations") as? [[String: Any]])
        let backupDecl = try #require(exported.first { ($0["UTTypeIdentifier"] as? String) == "com.cdcloud.localmedicalarchive.backup" })
        let conforms = backupDecl["UTTypeConformsTo"] as? [String] ?? []
        #expect(!conforms.contains("public.zip-archive"), "备份 UTI 不应继承 zip 类型，否则普通 zip 文件会误关联到备份打开逻辑")
    }

    @Test func clearDemoDataWithoutRealMemberPromotesDemoMemberToPreserveRealDocs() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let demo = try repo.loadDemoIfNeeded()
        let legacyDoc = try repo.ingest(data: Data("legacy-no-real-\(UUID().uuidString)".utf8), originalFileName: "真实旧单据.pdf", mimeType: "application/pdf", member: demo)
        legacyDoc.ocrEngine = "vision"
        let ind = try #require(ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first)
        ctx.insert(ObservationRecord(member: demo, indicator: ind, observedAt: Date(), valueNumeric: 5.5, document: legacyDoc))
        try ctx.save()
        let storedName = legacyDoc.storedFileName
        let digest = legacyDoc.sha256
        defer { if repo.findDocumentBySHA256(digest) == nil { DocumentStore().delete(storedFileName: storedName) } }

        let result = try repo.clearDemoData()
        #expect(result.preservedDocumentIDs == [legacyDoc.id])
        let members = try ctx.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 1)
        #expect(members[0].isDemo == false && members[0].notes == nil && members[0].displayName == "妈妈", "无正式成员时应把演示成员转为正式成员保留真实数据")
        let docs = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        #expect(docs.count == 1 && docs[0].id == legacyDoc.id && docs[0].member?.id == members[0].id)
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 1)
        #expect(DocumentStore().data(for: storedName) != nil, "保留的真实原件不得被删除")
    }

    @Test func clearDemoDataPreservesNonSampleDocumentsAndMigratesThemToRealMember() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let demo = try repo.loadDemoIfNeeded()
        let realDoc = try repo.ingest(data: Data("legacy-real-\(UUID().uuidString)".utf8), originalFileName: "真实旧单据.pdf", mimeType: "application/pdf", member: demo)
        realDoc.ocrEngine = "vision"
        let ind = try #require(ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first)
        let realObs = ObservationRecord(member: demo, indicator: ind, observedAt: Date(), valueNumeric: 5.5, document: realDoc)
        ctx.insert(realObs)
        let realMember = FamilyMember(displayName: "妈妈")
        ctx.insert(realMember)
        try ctx.save()
        let storedName = realDoc.storedFileName
        let digest = realDoc.sha256
        defer { if repo.findDocumentBySHA256(digest) == nil { DocumentStore().delete(storedFileName: storedName) } }

        let result = try repo.clearDemoData(migratingPreservedTo: realMember)
        #expect(result.preservedDocumentIDs.contains(realDoc.id))
        let remainingDocs = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        #expect(remainingDocs.count == 1 && remainingDocs[0].id == realDoc.id)
        #expect(remainingDocs[0].member?.id == realMember.id)
        #expect(DocumentStore().data(for: storedName) != nil, "非样本真实原件不得被删除")
        let remainingObs = try ctx.fetch(FetchDescriptor<ObservationRecord>())
        #expect(remainingObs.count == 1 && remainingObs[0].member?.id == realMember.id)
        #expect(try ctx.fetch(FetchDescriptor<FamilyMember>()).map(\.id) == [realMember.id])
    }

    @Test func reassignDocumentRejectsDemoMemberTarget() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let demo = try repo.loadDemoIfNeeded()
        let real = FamilyMember(displayName: "爸爸")
        ctx.insert(real)
        let doc = MedicalDocument(member: real, title: "真实", storedFileName: "r.pdf", originalFileName: "r.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        ctx.insert(doc)
        try ctx.save()
        #expect(throws: RepositoryError.self) { try repo.reassignDocument(doc, to: demo) }
        #expect(doc.member?.id == real.id)
        for d in demo.documents { try? repo.deleteDocument(d) }
    }

    @Test func crossMemberTransferValidatesExpectedOwnerAndReportsImpact() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let dad = FamilyMember(displayName: "爸爸")
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(dad); ctx.insert(mom)
        let enc = Encounter(member: dad, encounterDate: Date(), hospital: "某医院")
        ctx.insert(enc)
        let doc = MedicalDocument(member: dad, title: "化验单", storedFileName: "d.pdf", originalFileName: "d.pdf", mimeType: "application/pdf", sha256: UUID().uuidString)
        doc.encounter = enc
        ctx.insert(doc)
        let ind = try #require(ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first)
        ctx.insert(ObservationRecord(member: dad, indicator: ind, observedAt: Date(), valueNumeric: 6.1, document: doc, encounter: enc))
        ctx.insert(MedicationRecord(member: dad, drugName: "二甲双胍", document: doc, encounter: enc))
        ctx.insert(ExpenseRecord(encounter: enc, totalCents: 1200, document: doc))
        try ctx.save()

        let impact = try repo.transferImpact(for: doc, to: mom)
        #expect(impact.fromMemberID == dad.id && impact.toMemberID == mom.id)
        #expect(impact.observationCount == 1 && impact.medicationCount == 1 && impact.expenseCount == 1)
        #expect(impact.wasLinkedToEncounter)

        // 原成员已变更时拒绝转移，且不得回退到当前成员
        #expect(throws: RepositoryError.self) {
            try repo.reassignDocument(doc, expectedFromMemberID: mom.id, to: mom)
        }
        #expect(doc.member?.id == dad.id && doc.encounter?.id == enc.id)

        try repo.reassignDocument(doc, expectedFromMemberID: dad.id, to: mom)
        #expect(doc.member?.id == mom.id && doc.encounter == nil && enc.member?.id == dad.id)
    }

    @Test func mixedImportOutcomeHeadlinesNeverDisguisePartialFailureOrCrossMemberDuplicates() {
        let momID = UUID(), dadID = UUID()
        // 3 张截图拼成的报告与其他家人已有文件重复，另有 1 份独立 PDF 新增
        let stitchedDupPlusPDF = ImportOutcomeSummary(
            savedDocumentIDs: [UUID()],
            stitchedSourceCount: 3,
            savedStitchedSourceCount: 0,
            duplicates: [.init(documentID: UUID(), fileName: "拼接长报告.jpg", ownerID: dadID, ownerName: "爸爸", targetMemberID: momID)]
        )
        #expect(stitchedDupPlusPDF.isPureSuccess == false)
        #expect(stitchedDupPlusPDF.headline(memberName: "妈妈") == "妈妈已保存 1 份，1 份已在爸爸档案")

        // 1 份新增、1 份失败
        let partial = ImportOutcomeSummary(
            savedDocumentIDs: [UUID()],
            failures: [.init(itemLabel: "第 2 张照片", reason: "读取失败")]
        )
        #expect(partial.isPureSuccess == false)
        #expect(partial.headline(memberName: "妈妈") == "妈妈已保存 1 份，另 1 份未保存")

        // 1 份同一成员重复、1 份其他成员重复，无新增
        let twoDups = ImportOutcomeSummary(
            duplicates: [
                .init(documentID: UUID(), fileName: "a.pdf", ownerID: momID, ownerName: "妈妈", targetMemberID: momID),
                .init(documentID: UUID(), fileName: "b.pdf", ownerID: dadID, ownerName: "爸爸", targetMemberID: momID),
            ]
        )
        #expect(twoDups.headline(memberName: "妈妈") == "1 份已在妈妈档案 · 1 份已在爸爸档案")

        // 整批 3 张截图成功拼 1 份且无异常：才是纯成功标题
        let pureStitch = ImportOutcomeSummary(savedDocumentIDs: [UUID()], stitchedSourceCount: 3, savedStitchedSourceCount: 3)
        #expect(pureStitch.isPureSuccess)
        #expect(pureStitch.headline(memberName: "妈妈") == "3 张截图已合成 1 份，已保存到妈妈")
    }

    @Test func importOutcomeHeadlineExplainsStitchAndReportsBothDuplicatesAndFailures() {
        var stitched = ImportOutcomeSummary(savedDocumentIDs: [UUID()], stitchedSourceCount: 3, savedStitchedSourceCount: 3)
        #expect(stitched.failures.isEmpty)
        #expect(stitched.headline(memberName: "妈妈") == "3 张截图已合成 1 份，已保存到妈妈")

        stitched.failures.append(.init(itemLabel: "第 4 张照片", reason: "照片读取失败"))
        #expect(stitched.failures.count == 1 && stitched.failures[0].itemLabel == "第 4 张照片")
        #expect(stitched.headline(memberName: "妈妈") == "妈妈已保存 1 份，另 1 份未保存")

        let mixed = ImportOutcomeSummary(
            duplicates: [.init(documentID: UUID(), fileName: "a.pdf", ownerID: UUID(), ownerName: "爸爸", targetMemberID: UUID())],
            failures: [.init(itemLabel: "b.pdf", reason: "无法读取")]
        )
        #expect(mixed.hasAnyActivity)
        #expect(mixed.headline(memberName: "妈妈") == "1 份已在爸爸档案 · 1 份未保存")
    }

    @Test func duplicateImportDistinguishesSameMemberFromCrossMemberWithoutAutoMoving() throws {
        let container = try container()
        let context = container.mainContext
        let dad = FamilyMember(displayName: "爸爸")
        let mom = FamilyMember(displayName: "妈妈")
        context.insert(dad); context.insert(mom)
        let payload = Data("cross-member-dup-\(UUID().uuidString)".utf8)
        let store = DocumentStore()
        let saved = try store.save(data: payload, originalFileName: "report.pdf")
        defer { store.delete(storedFileName: saved.storedFileName) }
        let dadDoc = MedicalDocument(member: dad, title: "report", storedFileName: saved.storedFileName,
                                     originalFileName: "report.pdf", mimeType: "application/pdf", sha256: saved.sha256)
        context.insert(dadDoc)
        try context.save()

        var sameMemberDup: MedicalDocument?
        DocumentIngestService.importAndRecognize(
            data: payload, name: "report.pdf", mime: "application/pdf", member: dad, context: context,
            onDuplicate: { sameMemberDup = $0 },
            onReady: { _ in }, onError: { _ in }
        )
        let sameInfo = try #require(sameMemberDup.map { DuplicateDocumentInfo(existing: $0, targetMemberID: dad.id) })
        #expect(sameInfo.isSameMember && sameInfo.ownerName == "爸爸")

        var crossMemberDup: MedicalDocument?
        DocumentIngestService.importAndRecognize(
            data: payload, name: "report.pdf", mime: "application/pdf", member: mom, context: context,
            onDuplicate: { crossMemberDup = $0 },
            onReady: { _ in }, onError: { _ in }
        )
        let crossInfo = try #require(crossMemberDup.map { DuplicateDocumentInfo(existing: $0, targetMemberID: mom.id) })
        #expect(!crossInfo.isSameMember && crossInfo.ownerName == "爸爸")
        #expect(dadDoc.member?.id == dad.id, "跨成员重复不得自动移动或关联他人原件")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
    }

    @Test func duplicateImportWithoutCallbackSurfacesFallbackMessage() throws {
        let container = try container()
        let context = container.mainContext
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let payload = Data("dup-ingest-\(UUID().uuidString)".utf8)
        let store = DocumentStore()
        let saved = try store.save(data: payload, originalFileName: "dup.pdf")
        defer { store.delete(storedFileName: saved.storedFileName) }
        let existing = MedicalDocument(member: member, title: "dup", storedFileName: saved.storedFileName,
                                       originalFileName: "dup.pdf", mimeType: "application/pdf", sha256: saved.sha256)
        context.insert(existing)
        try context.save()

        var errorMessage: String?
        DocumentIngestService.importAndRecognize(
            data: payload, name: "dup.pdf", mime: "application/pdf", member: member, context: context,
            onReady: { _ in Issue.record("重复导入不应触发识别回调") },
            onError: { errorMessage = $0 }
        )
        #expect(errorMessage == "相同内容的原件已存在，已跳过")
        #expect(try context.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
    }

    @Test func undatedBatchSummaryStaysNilAndDecodesLegacyCandidatesFaultTolerantly() throws {
        let container = try container()
        let context = container.mainContext
        let repo = ArchiveRepository(context: context)
        let member = FamilyMember(displayName: "本人")
        context.insert(member)
        let doc = MedicalDocument(member: member, title: "无日期单据", storedFileName: "nodate.jpg",
                                  originalFileName: "nodate.jpg", mimeType: "image/jpeg", sha256: UUID().uuidString)
        let legacyJSON = """
        [
          {"kind":"action_item","provider":"legacy","name":"3个月后复查"},
          {"kind":"condition_link","provider":"rules","name":"高血压"}
        ]
        """
        doc.candidatesData = Data(legacyJSON.utf8)
        doc.confirmedIndices = [1]
        context.insert(doc)
        try context.save()

        #expect((try? JSONDecoder().decode([ParsedCandidate].self, from: Data(legacyJSON.utf8))) == nil)
        let unmappedSummary = ArchiveRepository.summarizeBatch([doc]) { ArchiveRepository.decodeSnapshot(of: $0).items }
        #expect(unmappedSummary.diagnosis == nil, "跳过重映射下标会丢失已确认诊断")
        let summary = ArchiveRepository.summarizeBatchFromSnapshots([doc])
        #expect(summary.date == nil)
        #expect(summary.diagnosis == "高血压")

        let enc = try repo.organize(documents: [doc], member: member, draft: OrganizeDraft(date: summary.date, diagnosis: summary.diagnosis ?? ""))
        #expect(enc.encounterDate == nil)
    }

    // MARK: - 快捷添加文件到就诊：关系同步、原子回滚与撤销

    private func makeTempStore() -> (DocumentStore, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-attach-\(UUID().uuidString)", isDirectory: true)
        let store = DocumentStore(originalsDirectory: dir)
        return (store, { try? FileManager.default.removeItem(at: dir) })
    }

    @Test func quickAttachLinksOnlyRelationshipsAndPreservesDatesFieldsAndConfirmations() throws {
        let c = try container()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let visitDay = try #require(ArchiveRepository.parseISODate("2026-12-10"))
        let reportDay = try #require(ArchiveRepository.parseISODate("2026-12-18"))
        let target = Encounter(member: member, encounterDate: visitDay, hospital: "市第一医院", department: "内分泌科")
        let otherEnc = Encounter(member: member, encounterDate: visitDay, hospital: "市第一医院", department: "眼科")
        ctx.insert(target); ctx.insert(otherEnc)

        let doc1 = try repo.ingest(data: Data("attach-d1-\(UUID().uuidString)".utf8), originalFileName: "r1.jpg", mimeType: "image/jpeg", member: member)
        doc1.title = "人工改过的标题"
        doc1.documentDate = reportDay
        doc1.hospital = "市第一医院检验科"
        doc1.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 6.8, unit: "mmol/L"),
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "糖尿病"),
        ], on: doc1)
        // 只确认指标与诊断（下标 1、2），类型候选不确认，验证快捷添加不改动确认状态
        try repo.confirmCandidate(on: doc1, at: 1)
        try repo.confirmCandidate(on: doc1, at: 2)
        #expect(doc1.confirmedIndices == [1, 2] && doc1.kind == nil)
        try ctx.save()

        let doc2 = try repo.ingest(data: Data("attach-d2-\(UUID().uuidString)".utf8), originalFileName: "r2.jpg", mimeType: "image/jpeg", member: member)
        doc2.encounter = target
        let doc3 = try repo.ingest(data: Data("attach-d3-\(UUID().uuidString)".utf8), originalFileName: "r3.jpg", mimeType: "image/jpeg", member: member)
        doc3.isReady = false
        try ctx.save()

        let unconfirmedObs = ObservationRecord(member: member, indicator: try #require(ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first), observedAt: reportDay, valueNumeric: 9.9, unit: "mmol/L", document: doc3, encounter: nil, isConfirmed: false)
        ctx.insert(unconfirmedObs)
        let otherLinkedObs = ObservationRecord(member: member, indicator: unconfirmedObs.indicator!, observedAt: visitDay, valueNumeric: 5.1, unit: "mmol/L", document: doc1, encounter: otherEnc)
        ctx.insert(otherLinkedObs)
        try ctx.save()

        let receipt = try repo.attachDocuments(
            documentIDs: [doc1.id, doc2.id, doc3.id, doc1.id],
            memberID: member.id,
            toEncounterID: target.id
        )

        #expect(Set(receipt.addedDocumentIDs) == Set([doc1.id, doc3.id]))
        #expect(!receipt.addedDocumentIDs.contains(doc2.id), "已在本次就诊的文件不应计入新增")
        #expect(receipt.targetEncounterID == target.id && receipt.memberID == member.id)
        #expect(receipt.previousEncounterIDs.isEmpty)
        #expect(doc1.encounter?.id == target.id && doc3.encounter?.id == target.id && doc2.encounter?.id == target.id)
        #expect(doc1.documentDate?.medicalDateString == "2026-12-18", "快捷添加不得把就诊日期覆盖报告签发日")
        #expect(doc1.hospital == "市第一医院检验科")
        #expect(doc1.title == "人工改过的标题")
        #expect(doc1.confirmedIndices == [1, 2] && doc1.kind == nil, "不得改动确认状态与已确认字段")

        let doc1Obs = try repo.observations(forDocumentID: doc1.id)
        let confirmedObs = try #require(doc1Obs.first(where: { $0.valueNumeric == 6.8 }))
        #expect(confirmedObs.encounter?.id == target.id, "未归档的已确认派生指标应同步到本次就诊")
        #expect(confirmedObs.observedAt.medicalDateString == "2026-12-18", "同步就诊关系不得改动指标日期")
        #expect(otherLinkedObs.encounter?.id == otherEnc.id, "已属其他就诊的派生记录不得被抢占")
        #expect(unconfirmedObs.encounter == nil, "未确认候选对应的未归档记录保持原状")

        let tag = try #require(ctx.fetch(FetchDescriptor<ConditionTag>()).first { $0.name == "糖尿病" })
        #expect(tag.encounterIDs.contains(target.id), "已确认的疾病标签可关联到本次就诊")
        #expect(receipt.addedTagLinks.contains(AttachmentTagLink(tagID: tag.id, encounterID: target.id)))
        #expect(!tag.encounterIDs.contains(otherEnc.id))
    }

    @Test func quickAttachRollsBackWholeBatchOnCrossMemberMissingOtherEncounterOrInvalidTarget() throws {
        let c = try container()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        try repo.ensureSeedIndicators()
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        let demo = FamilyMember(displayName: "演示")
        demo.isDemo = true
        ctx.insert(mom); ctx.insert(dad); ctx.insert(demo)
        let target = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院")
        let other = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院", department: "眼科")
        let dadEnc = Encounter(member: dad, encounterDate: Date(), hospital: "二院")
        let demoEnc = Encounter(member: demo, encounterDate: Date(), hospital: "演示医院")
        ctx.insert(target); ctx.insert(other); ctx.insert(dadEnc); ctx.insert(demoEnc)

        func makeDoc(_ name: String, _ owner: FamilyMember) throws -> MedicalDocument {
            let d = try repo.ingest(data: Data("\(name)-\(UUID().uuidString)".utf8), originalFileName: "\(name).jpg", mimeType: "image/jpeg", member: owner)
            d.isReady = true
            try repo.saveCandidates([ParsedCandidate(kind: .conditionLink, provider: "rules", name: "高血压")], on: d)
            return d
        }
        let d1 = try makeDoc("d1", mom)
        let d2 = try makeDoc("d2", mom)
        let dadDoc = try makeDoc("daddoc", dad)
        let otherDoc = try makeDoc("otherdoc", mom)
        otherDoc.encounter = other
        let alreadyInTarget = try makeDoc("intarget", mom)
        alreadyInTarget.encounter = target
        _ = repo.confirmAll(on: d1)
        try ctx.save()

        // 跨成员：整批回滚，d2 也不能被部分写入
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id, dadDoc.id], memberID: mom.id, toEncounterID: target.id)
        }
        #expect(d2.encounter == nil && dadDoc.encounter == nil)

        // 文件 ID 缺失：整批回滚
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id, UUID()], memberID: mom.id, toEncounterID: target.id)
        }
        #expect(d2.encounter == nil)

        // 已属另一次就诊：禁止静默移动，整批回滚
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id, otherDoc.id], memberID: mom.id, toEncounterID: target.id)
        }
        #expect(d2.encounter == nil && otherDoc.encounter?.id == other.id)

        // 目标就诊不属于该成员
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id], memberID: mom.id, toEncounterID: dadEnc.id)
        }
        // 演示档案拒绝写入
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id], memberID: demo.id, toEncounterID: demoEnc.id)
        }
        // 目标就诊已删除
        let tempEnc = Encounter(member: mom, encounterDate: Date())
        ctx.insert(tempEnc)
        let tempID = tempEnc.id
        try ctx.save()
        try repo.deleteEncounter(tempEnc)
        #expect(throws: Error.self) {
            _ = try repo.attachDocuments(documentIDs: [d2.id], memberID: mom.id, toEncounterID: tempID)
        }
        #expect(d2.encounter == nil)

        // 全部请求都已在本次就诊：成功返回且新增为 0，可重复调用幂等
        let noop = try repo.attachDocuments(documentIDs: [alreadyInTarget.id], memberID: mom.id, toEncounterID: target.id)
        #expect(noop.addedDocumentIDs.isEmpty)
        #expect(d1.encounter == nil, "失败的批量事务不能留下 d1 的标签或派生关系残留")
        #expect(throws: Error.self) {
            _ = try repo.createEncounterAndAttach(
                documentIDs: [d2.id, dadDoc.id], memberID: mom.id,
                date: Date(), hospital: "不应保留的医院", department: nil
            )
        }
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).filter { $0.hospital == "不应保留的医院" }.isEmpty, "新建+关联同事务失败时新建就诊也不残留")
        #expect(d2.encounter == nil)
        let tags = try ctx.fetch(FetchDescriptor<ConditionTag>())
        #expect(tags.first(where: { $0.name == "高血压" })?.encounterIDs.contains(target.id) == false)
    }

    @Test func quickAttachUndoRevertsOnlyOwnedRelationsAndKeepsCreatedEncounterAndExistingTags() throws {
        let c = try container()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        try repo.ensureSeedIndicators()
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let target = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市一医院", department: "内分泌科")
        let otherEnc = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院", department: "眼科")
        ctx.insert(target); ctx.insert(otherEnc)

        let backingDoc = try repo.ingest(data: Data("backing-\(UUID().uuidString)".utf8), originalFileName: "b.jpg", mimeType: "image/jpeg", member: mom)
        backingDoc.encounter = target
        let d1 = try repo.ingest(data: Data("undo-d1-\(UUID().uuidString)".utf8), originalFileName: "u1.jpg", mimeType: "image/jpeg", member: mom)
        d1.documentDate = ArchiveRepository.parseISODate("2026-12-18")
        d1.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "肌酐", valueNumeric: 80, unit: "umol/L"),
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "慢性肾病"),
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "高血压"),
        ], on: d1)
        _ = repo.confirmAll(on: d1)
        // 高血压标签事先已由其他文件关联到 target；慢性肾病仅由 d1 支撑
        let tags = try ctx.fetch(FetchDescriptor<ConditionTag>())
        let htTag = try #require(tags.first { $0.name == "高血压" })
        let ckdTag = try #require(tags.first { $0.name == "慢性肾病" })
        htTag.documentIDs.append(backingDoc.id)
        htTag.encounterIDs = [target.id]
        try ctx.save()

        let receipt = try repo.attachDocuments(documentIDs: [d1.id], memberID: mom.id, toEncounterID: target.id)
        #expect(receipt.addedDocumentIDs == [d1.id])
        #expect(receipt.addedTagLinks.map(\.tagID) == [ckdTag.id], "原先已关联的标签不记入本次新增标签")

        // 提交后新确认的指标（派生记录）与手动改放到其他就诊的指标
        let extraCand = ParsedCandidate(kind: .observation, provider: "manual_add", name: "尿素氮", valueNumeric: 6.2, unit: "mmol/L")
        var allItems = ArchiveRepository.decodeSnapshot(of: d1).items
        allItems.append(extraCand)
        try repo.saveCandidateDrafts(allItems, on: d1)
        #expect(repo.confirmAll(on: d1).isEmpty)
        let movedObs = try #require(repo.observations(forDocumentID: d1.id).first { $0.valueNumeric == 6.2 })
        #expect(movedObs.encounter?.id == target.id, "核对确认后新产生的指标应继承单据当前就诊")
        movedObs.encounter = otherEnc
        // 加一条仍留在 target 的新派生费用，验证撤销会解除其就诊但保留数值
        let exp = ExpenseRecord(encounter: target, expenseDate: d1.documentDate, totalCents: 5050, document: d1)
        ctx.insert(exp)
        try ctx.save()

        // 成员已切换时不执行撤销
        #expect(throws: Error.self) {
            _ = try repo.undoQuickAttach(receipt, expectedSelectedMemberID: dad.id)
        }
        #expect(d1.encounter?.id == target.id)

        let result = try repo.undoQuickAttach(receipt, expectedSelectedMemberID: mom.id)
        #expect(result.detachedDocumentIDs == [d1.id] && result.skippedDocumentIDs.isEmpty)
        #expect(!result.keptCreatedEncounter)
        #expect(d1.encounter == nil, "撤销后原件回到待整理，绝不删除原件")
        let d1ID = d1.id
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == d1ID })).count == 1)
        let obsAfter = try repo.observations(forDocumentID: d1.id)
        #expect(try #require(obsAfter.first { $0.valueNumeric == 80 }).encounter == nil, "随本次就诊关联的既有指标同步解除就诊")
        #expect(exp.encounter == nil && exp.totalCents == 5050, "派生费用解除就诊但保留金额")
        #expect(movedObs.encounter?.id == otherEnc.id, "已改放到其他就诊的派生记录不被撤销覆盖")
        #expect(htTag.encounterIDs.contains(target.id), "有其他文件支撑的标签保留")
        #expect(!ckdTag.encounterIDs.contains(target.id), "仅由本次操作新增且无其他支撑的标签关联回退")

        // 重新添加后再改放到其他就诊：陈旧撤销不得把文件从新的就诊抢走
        let receipt2 = try repo.attachDocuments(documentIDs: [d1.id], memberID: mom.id, toEncounterID: target.id)
        d1.encounter = otherEnc
        try ctx.save()
        let staleResult = try repo.undoQuickAttach(receipt2, expectedSelectedMemberID: mom.id)
        #expect(staleResult.detachedDocumentIDs.isEmpty && staleResult.skippedDocumentIDs == [d1.id])
        #expect(d1.encounter?.id == otherEnc.id)

        // 新建就诊并添加：撤销保留新建就诊本身，仅移出文件
        d1.encounter = nil
        try ctx.save()
        let (newEnc, newReceipt) = try repo.createEncounterAndAttach(
            documentIDs: [d1.id], memberID: mom.id,
            date: ArchiveRepository.parseISODate("2026-12-16"), hospital: "市第一医院", department: "内分泌科"
        )
        #expect(newEnc.documents.contains(where: { $0.id == d1.id }))
        let undoNew = try repo.undoQuickAttach(newReceipt, expectedSelectedMemberID: mom.id)
        #expect(undoNew.keptCreatedEncounter)
        #expect(d1.encounter == nil)
        #expect(newEnc.documents.isEmpty && !newEnc.isDeleted, "撤销后新建的就诊保留")

        // 目标就诊已被删除：撤销不崩溃也不误改其他状态
        let receipt3 = try repo.attachDocuments(documentIDs: [d1.id], memberID: mom.id, toEncounterID: target.id)
        #expect(receipt3.addedDocumentIDs == [d1.id])
        try repo.deleteEncounter(target)
        let undoDeletedTarget = try repo.undoQuickAttach(receipt3, expectedSelectedMemberID: mom.id)
        #expect(undoDeletedTarget.detachedDocumentIDs.isEmpty)
        #expect(d1.encounter == nil)
    }

    @Test func ingestQuickAttachBindsIDsRevalidatesTargetAndNeverInheritsVisitDate() async throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx, store: DocumentStore(originalsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lma-ingest-\(UUID().uuidString)")))
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let visitDay = ArchiveRepository.parseISODate("2026-12-10")
        let enc = Encounter(member: member, encounterDate: visitDay, hospital: "市第一医院", department: "内分泌科")
        ctx.insert(enc)
        try ctx.save()

        func tinyPNG(_ tag: String) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 60, height: 30)).image { renderCtx in
                UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 60, height: 30))
                (tag as NSString).draw(at: CGPoint(x: 4, y: 6), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black])
            }.pngData()!
        }
        func waitOCRDone(_ docs: [MedicalDocument]) async {
            for _ in 0..<200 where !docs.allSatisfy({ $0.isReady || $0.recognitionError != nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }

        var ingested: [MedicalDocument] = []
        var notices: [String] = []
        DocumentIngestService.importAndRecognize(
            data: tinyPNG("quick1"), name: "quick1.png", mime: "image/png",
            member: member, encounter: enc, inheritEncounterMetadata: false, context: ctx,
            onIngested: { ingested.append($0) },
            onNotice: { notices.append($0) },
            onReady: { _ in },
            onError: { _ in }
        )
        #expect(ingested.count == 1)
        let doc1 = try #require(ingested.first)
        #expect(doc1.encounter?.id == enc.id)
        #expect(doc1.documentDate == nil && doc1.hospital == nil, "快捷添加不得把就诊日期/医院回填为报告日期")
        #expect(notices.isEmpty)

        // 默认参数保持旧调用方继承元数据行为
        var legacyDocs: [MedicalDocument] = []
        DocumentIngestService.importAndRecognize(
            data: tinyPNG("legacy1"), name: "legacy1.png", mime: "image/png",
            member: member, encounter: enc, context: ctx,
            onIngested: { legacyDocs.append($0) },
            onReady: { _ in }, onError: { _ in }
        )
        #expect(legacyDocs.first?.documentDate?.medicalDateString == "2026-12-10")
        await waitOCRDone(ingested + legacyDocs)

        // 发起时固定的目标就诊随后被删除：文件保存到该成员待整理并发出说明
        let doomedEnc = Encounter(member: member, encounterDate: visitDay, hospital: "旧就诊医院")
        ctx.insert(doomedEnc)
        try ctx.save()
        let doomedID = doomedEnc.id
        try repo.deleteEncounter(doomedEnc)
        ingested = []
        notices = []
        DocumentIngestService.importAndRecognize(
            data: tinyPNG("after-delete"), name: "after.png", mime: "image/png",
            member: member, encounter: nil, encounterID: doomedID, inheritEncounterMetadata: false, context: ctx,
            onIngested: { ingested.append($0) },
            onNotice: { notices.append($0) },
            onReady: { _ in }, onError: { _ in }
        )
        #expect(ingested.count == 1, "目标就诊被删但成员有效时仍应保存原件")
        #expect(ingested.first?.encounter == nil)
        #expect(notices.contains { $0.contains("待整理") })
        await waitOCRDone(ingested)

        // 成员已失效：停止写入并报错提示重选
        let memberID = member.id
        try repo.deleteMember(member)
        let beforeCount = try ctx.fetch(FetchDescriptor<MedicalDocument>()).count
        var failedMessages: [String] = []
        DocumentIngestService.importAndRecognize(
            data: tinyPNG("dead-member"), name: "dead2.png", mime: "image/png",
            member: member, memberID: memberID, context: ctx,
            onIngested: { _ in Issue.record("成员已删除时不应产生新单据") },
            onReady: { _ in }, onError: { failedMessages.append($0) }
        )
        #expect(failedMessages.count == 1)
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).count == beforeCount)
    }

    @Test func quickAttachDuplicateClassificationCoversFourTableStates() throws {
        let c = try container()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let target = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院", department: "内分泌科")
        let eye = Encounter(member: mom, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "市一医院", department: "眼科")
        ctx.insert(target); ctx.insert(eye)

        let inTarget = MedicalDocument(member: mom, title: "a", storedFileName: "a", originalFileName: "a", mimeType: "image/jpeg", sha256: UUID().uuidString)
        inTarget.encounter = target
        let unfiled = MedicalDocument(member: mom, title: "b", storedFileName: "b", originalFileName: "b", mimeType: "image/jpeg", sha256: UUID().uuidString)
        let inOther = MedicalDocument(member: mom, title: "c", storedFileName: "c", originalFileName: "c", mimeType: "image/jpeg", sha256: UUID().uuidString)
        inOther.encounter = eye
        let cross = MedicalDocument(member: dad, title: "d", storedFileName: "d", originalFileName: "d", mimeType: "image/jpeg", sha256: UUID().uuidString)
        let orphan = MedicalDocument(member: nil, title: "e", storedFileName: "e", originalFileName: "e", mimeType: "image/jpeg", sha256: UUID().uuidString)

        #expect(DocumentIngestService.classifyDuplicateForQuickAttach(inTarget, memberID: mom.id, encounterID: target.id) == .alreadyInTarget)
        #expect(DocumentIngestService.classifyDuplicateForQuickAttach(unfiled, memberID: mom.id, encounterID: target.id) == .sameMemberUnfiled)
        guard case .sameMemberOtherEncounter(let encID, let label) = DocumentIngestService.classifyDuplicateForQuickAttach(inOther, memberID: mom.id, encounterID: target.id) else {
            Issue.record("应识别为同成员已属另一次就诊")
            return
        }
        #expect(encID == eye.id && label.contains("眼科") && label.contains("2026-12-01"))
        #expect(DocumentIngestService.classifyDuplicateForQuickAttach(cross, memberID: mom.id, encounterID: target.id) == .otherMemberOrUnknown)
        #expect(DocumentIngestService.classifyDuplicateForQuickAttach(orphan, memberID: mom.id, encounterID: target.id) == .otherMemberOrUnknown)

        // I6「3 份中新增 1、重复、读取失败」混合批次：分桶各归各位，撤销集合只含真正新增的 1 份
        let newAdded = MedicalDocument(member: mom, title: "new", storedFileName: "n", originalFileName: "n", mimeType: "image/jpeg", sha256: UUID().uuidString)
        ctx.insert(newAdded); ctx.insert(inTarget); ctx.insert(unfiled); ctx.insert(inOther); ctx.insert(cross)
        let buckets = DocumentIngestService.bucketQuickAttachDuplicates(
            [newAdded, inTarget, unfiled, inOther, cross, unfiled], memberID: mom.id, encounterID: target.id
        )
        // newAdded 本身未归档但此处模拟已新增的不重复项：重复列表只应包含传入的重复原件
        let dupOnly = DocumentIngestService.bucketQuickAttachDuplicates(
            [inTarget, unfiled, inOther, cross, unfiled], memberID: mom.id, encounterID: target.id
        )
        #expect(!buckets.isEmpty)
        #expect(dupOnly.alreadyInTargetIDs == [inTarget.id])
        #expect(dupOnly.unfiledIDs == [unfiled.id], "重复输入同一原件 ID 只列一次")
        #expect(dupOnly.otherEncounterItems.map(\.encounterID) == [eye.id])
        #expect(dupOnly.otherMemberCount == 1)
        #expect(!dupOnly.alreadyInTargetIDs.contains(newAdded.id) && !dupOnly.unfiledIDs.contains(newAdded.id))
    }

    @Test func reviewCompletionAndLastDeleteNeverAutoArchiveUnfiledDocs() throws {
        let c = try container()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let alreadyVisit = Encounter(member: member, encounterDate: Date(), hospital: "市一医院", department: "眼科")
        ctx.insert(alreadyVisit)

        func makeDoc(_ tag: String) throws -> MedicalDocument {
            let d = try repo.ingest(data: Data("\(tag)-\(UUID().uuidString)".utf8), originalFileName: "\(tag).jpg", mimeType: "image/jpeg", member: member)
            d.isReady = true
            try repo.saveCandidates([
                ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 7.2, unit: "mmol/L"),
            ], on: d)
            return d
        }
        let d1 = try makeDoc("rev1")
        let d2 = try makeDoc("rev2")
        d2.encounter = alreadyVisit // 已先归档到就诊的文件
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        vm.loadCandidates(context: ctx)
        #expect(vm.primaryActionTitle(context: ctx) == "确认本张指标并继续")

        var dismissed = false
        vm.confirmAll(context: ctx, onAdvance: {
            vm.handleCurrentDocCompleted(context: ctx, onToast: { _ in }, onDismiss: { dismissed = true }, onSingleFinished: nil)
        })
        #expect(!dismissed && vm.currentIndex == 1)

        // d2 为最后一张未处理单据
        vm.loadCandidates(context: ctx)
        #expect(vm.primaryActionTitle(context: ctx) == "确认本张指标并完成")
        vm.confirmAll(context: ctx, onAdvance: {
            vm.handleCurrentDocCompleted(context: ctx, onToast: { _ in }, onDismiss: { dismissed = true }, onSingleFinished: nil)
        })
        #expect(dismissed, "最后一张核对完成后应正常结束，不卡在弹窗")
        #expect(d1.encounter == nil, "核对完成不得自动把未归档单据归入新就诊")
        #expect(d2.encounter?.id == alreadyVisit.id, "已归档文件保持原就诊")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1, "不得自动新建就诊")
        // 指标仅在确认后生效
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 2)

        // 删除最后一张未归档单据也不触发自动归档
        let d3 = try makeDoc("rev3")
        try ctx.save()
        let vm2 = DocumentReviewViewModel(session: ReviewSession(docs: [d3], isBatchImport: true))
        vm2.loadCandidates(context: ctx)
        var dismissed2 = false
        vm2.deleteCurrentDocument(context: ctx, onToast: { _ in }, onDismiss: { dismissed2 = true })
        #expect(dismissed2)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1)
        let d3ID = d3.id
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == d3ID })).isEmpty)

        // 显式归档只处理 unfiledSessionDocs（d1 未归档被归档，d2 留在原就诊）
        d1.isReady = true
        try ctx.save()
        let vm3 = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        var archiveDismissed = false
        vm3.finishBatchArchive(unfiled: vm3.unfiledSessionDocs, deletedLastDoc: false, context: ctx, onToast: { _ in }, onDismiss: { archiveDismissed = true })
        #expect(archiveDismissed)
        #expect(d1.encounter != nil && d1.encounter?.id != alreadyVisit.id)
        #expect(d2.encounter?.id == alreadyVisit.id)
    }

    @Test func explicitArchiveOnlyArchivesUnfiledDocsAfterUserAction() throws {
        let c = try container()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let target = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-12-10"), hospital: "市第一医院", department: "内分泌科")
        ctx.insert(target)

        func makeDoc(_ tag: String) throws -> MedicalDocument {
            let d = try repo.ingest(data: Data("\(tag)-\(UUID().uuidString)".utf8), originalFileName: "\(tag).jpg", mimeType: "image/jpeg", member: member)
            d.isReady = true
            d.documentDate = ArchiveRepository.parseISODate("2026-12-12")
            try repo.saveCandidates([
                ParsedCandidate(kind: .observation, provider: "rules", name: "糖化血红蛋白", valueNumeric: 7.4, unit: "%", referenceLow: 4, referenceHigh: 6),
            ], on: d)
            return d
        }
        let unfiled = try makeDoc("unfiled")
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [unfiled], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        vm.archiveChoice = .existingEncounter(target.id)
        var dismissed = false
        vm.archiveUnfiledExplicitly(context: ctx, onToast: { _ in }, onDismiss: { dismissed = true })
        #expect(dismissed)
        #expect(unfiled.encounter?.id == target.id, "显式归档后未归档文件进入所选就诊")
        #expect(try repo.observations(forDocumentID: unfiled.id).first?.encounter?.id == target.id, "显式归档先确认当前候选使指标挂到目标就诊")

        // 再试 leaveInInbox：即使存在未归档文件也只保留在档案，不建就诊
        let stayDoc = try makeDoc("stay")
        try ctx.save()
        let vm2 = DocumentReviewViewModel(session: ReviewSession(docs: [stayDoc], isBatchImport: true))
        vm2.archiveChoice = .leaveInInbox
        var dismissed2 = false
        vm2.archiveUnfiledExplicitly(context: ctx, onToast: { _ in }, onDismiss: { dismissed2 = true })
        #expect(dismissed2 && stayDoc.encounter == nil)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1)
    }

    @Test func savedConfirmationSelectionExcludesFiledAndDetectsKnownConflicts() throws {
        let c = try container()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院")
        ctx.insert(enc)

        func makeDoc(_ sha: String, _ owner: FamilyMember, date: String?, hospital: String?, filed: Bool = false) -> MedicalDocument {
            let d = MedicalDocument(member: owner, title: sha, storedFileName: "\(sha).jpg", originalFileName: "\(sha).jpg", mimeType: "image/jpeg", sha256: sha)
            d.documentDate = date.flatMap { ArchiveRepository.parseISODate($0) }
            d.hospital = hospital
            d.encounter = filed ? enc : nil
            ctx.insert(d)
            return d
        }
        let d1 = makeDoc("s1", mom, date: "2026-12-12", hospital: "市一医院")
        let d2 = makeDoc("s2", mom, date: "2026-12-12", hospital: "市一医院")
        let d3 = makeDoc("s3", mom, date: "2026-12-13", hospital: "市一医院")
        let d4 = makeDoc("s4", mom, date: "2026-12-12", hospital: "市一医院", filed: true)
        let d5 = makeDoc("s5", dad, date: "2026-12-12", hospital: "市一医院")
        try? ctx.save()

        let eligible = SavedFilesConfirmationSheet.eligibleUnfiledDocs(savedDocs: [d1, d2, d4, d5, d1], memberID: mom.id)
        #expect(eligible.map(\.id) == [d1.id, d2.id], "只保留本批同成员未归档且去重后的原件")
        #expect(!SavedFilesConfirmationSheet.hasKnownConflict(eligible))

        let conflict = SavedFilesConfirmationSheet.eligibleUnfiledDocs(savedDocs: [d1, d3], memberID: mom.id)
        #expect(SavedFilesConfirmationSheet.hasKnownConflict(conflict), "已知报告日期不同即判定冲突，默认不勾选")
    }

    @Test func receiptMergingDeduplicatesDocumentsAndTagLinks() {
        let base = Date()
        let docA = UUID(), docB = UUID(), tagID = UUID(), encID = UUID()
        let r1 = AttachmentReceipt(id: UUID(), memberID: UUID(), targetEncounterID: encID, addedDocumentIDs: [docA], previousEncounterIDs: [:], addedTagLinks: [AttachmentTagLink(tagID: tagID, encounterID: encID)], createdEncounterID: nil, createdAt: base)
        let r2 = AttachmentReceipt(id: UUID(), memberID: r1.memberID, targetEncounterID: encID, addedDocumentIDs: [docA, docB], previousEncounterIDs: [:], addedTagLinks: [AttachmentTagLink(tagID: tagID, encounterID: encID)], createdEncounterID: nil, createdAt: base)
        let merged = r1.merging(r2)
        #expect(merged.addedDocumentIDs == [docA, docB])
        #expect(merged.addedTagLinks.count == 1)
    }

    @Test func quickAttachIngestFourFilesSurvivesDiskReopenAndLateOCRNeverMovesFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-i1-\(UUID().uuidString)", isDirectory: true)
        let originalsDir = dir.appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("default.store")
        let store = DocumentStore(originalsDirectory: originalsDir)
        let memberID = UUID()
        let encounterID = UUID()

        let docIDs = try await runI1QuickAttachPhaseOne(
            storeURL: storeURL, store: store, memberID: memberID, encounterID: encounterID
        )

        // 重新打开同一磁盘库：4 份文件与原件都完整可读
        let schema = Schema(versionedSchema: MedArchiveSchemaV1.self)
        let reopened = try ModelContainer(for: schema, migrationPlan: MedArchiveMigrationPlan.self, configurations: [
            ModelConfiguration(schema: schema, url: storeURL)
        ])
        let ctx = reopened.mainContext
        ctx.autosaveEnabled = false
        let enc = try #require(try ctx.fetch(FetchDescriptor<Encounter>()).first)
        #expect(enc.id == encounterID && enc.documents.count == 4)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1)
        let ids = Set(docIDs)
        #expect(Set(enc.documents.map(\.id)) == ids)
        for doc in enc.documents {
            let data = DocumentStore(originalsDirectory: originalsDir).data(for: doc.storedFileName)
            #expect(data != nil && !data!.isEmpty, "重启后原件必须仍能打开")
        }
    }

    private func runI1QuickAttachPhaseOne(
        storeURL: URL, store: DocumentStore, memberID: UUID, encounterID: UUID
    ) async throws -> [UUID] {
        let schema = Schema(versionedSchema: MedArchiveSchemaV1.self)
        let container = try ModelContainer(for: schema, migrationPlan: MedArchiveMigrationPlan.self, configurations: [
            ModelConfiguration(schema: schema, url: storeURL)
        ])
        let context = container.mainContext
        context.autosaveEnabled = false
        let repo = ArchiveRepository(context: context, store: store)
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        member.id = memberID
        context.insert(member)
        let visitDay = ArchiveRepository.parseISODate("2026-12-10")
        let enc = Encounter(member: member, encounterDate: visitDay, hospital: "市第一医院", department: "内分泌科")
        enc.id = encounterID
        context.insert(enc)
        try context.save()

        func makeImageData(_ tag: String, _ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).image { _ in
                color.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 80, height: 40))
                (tag as NSString).draw(at: CGPoint(x: 4, y: 10), withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black])
            }.pngData()!
        }
        let pdfData: Data = {
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 200))
            return renderer.pdfData { pdfCtx in
                pdfCtx.beginPage()
                ("市第一医院 检验报告单 2026-12-12 空腹血糖 6.7 mmol/L" as NSString).draw(at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 13)])
            }
        }()

        let inputs: [(Data, String, String)] = [
            (makeImageData("scan1", .red), "补拍单据-1.jpg", "image/jpeg"),
            (makeImageData("scan2", .blue), "补拍单据-2.jpg", "image/jpeg"),
            (makeImageData("album1", .green), "相册照片-1.jpg", "image/jpeg"),
            (pdfData, "报告原件.pdf", "application/pdf"),
        ]
        var ingested: [MedicalDocument] = []
        for (data, name, mime) in inputs {
            let normalized = mime.hasPrefix("image/") ? (OCRService.normalizePhotoToJPEG(data) ?? data) : data
            DocumentIngestService.importAndRecognize(
                data: normalized, name: name, mime: mime,
                member: member, memberID: memberID, store: store, context: context,
                onIngested: { doc in
                    ingested.append(doc)
                },
                onReady: { _ in }, onError: { _ in }
            )
        }
        #expect(ingested.count == 4)
        let docIDs = ingested.map(\.id)

        // 识别尚未完成（后台运行中）就先完成归属关联
        let receipt = try repo.attachDocuments(documentIDs: docIDs, memberID: memberID, toEncounterID: encounterID)
        #expect(receipt.addedDocumentIDs.count == 4)
        #expect(enc.documents.count == 4)

        // 等待后台识别全部收尾，再验证识别完成不改变归属
        for _ in 0..<200 where !ingested.allSatisfy({ $0.isReady || $0.recognitionError != nil }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(200))
        for doc in ingested {
            #expect(doc.encounter?.id == encounterID, "识别完成不得改动已建立的就诊归属")
            #expect(doc.documentDate == nil, "快捷关联不得把就诊日期填成报告日期")
        }
        try context.save()
        return docIDs
    }

    // MARK: - Fresh-eyes 复查回归：分支判定、显式归档文案、撤销代次与派生范围、回调顺序

    @Test func quickAttachFeedbackDispositionNeverHitsDeadAlreadyInTargetBranch() {
        func input(added: Int = 0, unfiledDup: Int = 0, inTarget: Int = 0, otherEnc: Int = 0,
                   otherMember: Int = 0, failures: Int = 0, notices: Int = 0) -> QuickAttachDispositionInput {
            QuickAttachDispositionInput(
                addedCount: added, unfiledDuplicateCount: unfiledDup, alreadyInTargetCount: inTarget,
                otherEncounterCount: otherEnc, otherMemberCount: otherMember,
                failureCount: failures, noticeCount: notices
            )
        }
        #expect(quickAttachFeedbackDisposition(input(added: 1)) == .bannerAndHighlight)
        #expect(quickAttachFeedbackDisposition(input(inTarget: 1)) == .toastAndHighlightExisting)
        #expect(quickAttachFeedbackDisposition(input(inTarget: 3)) == .toastAndHighlightExisting)
        // 新增与「已在本次」混合时不能用纯新增横幅掩盖重复，进汇总页如实列数
        #expect(quickAttachFeedbackDisposition(input(added: 1, inTarget: 1)) == .summarySheet)
        #expect(quickAttachFeedbackDisposition(input(inTarget: 1, failures: 1)) == .summarySheet)
        #expect(quickAttachFeedbackDisposition(input(unfiledDup: 1)) == .summarySheet)
        #expect(quickAttachFeedbackDisposition(input(otherEnc: 1)) == .summarySheet)
        #expect(quickAttachFeedbackDisposition(input(otherMember: 1)) == .summarySheet)
        #expect(quickAttachFeedbackDisposition(input(notices: 1)) == .summarySheet)
    }

    @Test func explicitArchiveButtonTitleReflectsEffectiveDestination() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let target = Encounter(member: member, encounterDate: Date(), hospital: "市第一医院", department: "内分泌科")
        ctx.insert(target)

        let originalsDir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-test-docs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originalsDir) }
        let ingestRepo = ArchiveRepository(context: ctx, store: DocumentStore(originalsDirectory: originalsDir))
        func makeDoc(_ name: String, _ date: String, _ hospital: String) throws -> MedicalDocument {
            let d = try ingestRepo.ingest(data: Data("\(name)-\(UUID().uuidString)".utf8), originalFileName: "\(name).jpg", mimeType: "image/jpeg", member: member)
            d.documentDate = ArchiveRepository.parseISODate(date)
            d.hospital = hospital
            d.isReady = true
            return d
        }
        let d1 = try makeDoc("a", "2026-12-12", "市第一医院")
        let d2 = try makeDoc("b", "2026-11-05", "中医院")
        try ctx.save()

        let conflictVM = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        #expect(conflictVM.explicitArchiveButtonTitle(context: ctx) == nil, "冲突默认分开保存时不得显示承诺归档到就诊的按钮")

        conflictVM.userExplicitlyChoseArchiveTarget = true
        conflictVM.archiveChoice = .newEncounter
        #expect(conflictVM.explicitArchiveButtonTitle(context: ctx) == "新建就诊并归档（2）")
        conflictVM.archiveChoice = .existingEncounter(target.id)
        #expect(conflictVM.explicitArchiveButtonTitle(context: ctx) == "加到所选就诊（2）")
        conflictVM.archiveChoice = .leaveInInbox
        #expect(conflictVM.explicitArchiveButtonTitle(context: ctx) == nil, "用户主动选先分开保存时不得显示归档到就诊按钮")
    }

    @Test func undoPromptGenerationInvalidatesAfterNonReceiptChanges() {
        let state = AppState()
        let memberID = UUID()
        state.selectedMemberID = memberID
        let receipt = AttachmentReceipt(
            id: UUID(), memberID: memberID, targetEncounterID: UUID(),
            addedDocumentIDs: [UUID()], previousEncounterIDs: [:], addedTagLinks: [],
            createdEncounterID: nil, createdAt: Date()
        )
        AttachmentActions.presentUndoBanner(message: "已添加 1 份文件", receipt: receipt, state: state)
        let prompt = state.undoAttachmentPrompt!
        #expect(AttachmentActions.isUndoPromptCurrent(prompt, state: state))

        // 非回执来源的归档/移出：清横幅并递增代次，旧引用也不再被认可
        AttachmentActions.registerNonReceiptChange(state: state)
        #expect(state.undoAttachmentPrompt == nil)
        #expect(!AttachmentActions.isUndoPromptCurrent(prompt, state: state))

        // 即使旧横幅引用还在，代次不一致也必须判定为失效
        AttachmentActions.presentUndoBanner(message: "已添加 1 份文件", receipt: receipt, state: state)
        let prompt2 = state.undoAttachmentPrompt!
        state.attachmentGeneration &+= 1
        #expect(!AttachmentActions.isUndoPromptCurrent(prompt2, state: state))
    }

    @Test func undoQuickAttachOnlyDetachesOwnedOrPostAttachDerivedRecords() throws {
        let c = try container()
        let ctx = c.mainContext
        let originalsDir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-undo-scope-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originalsDir) }
        let repo = ArchiveRepository(context: ctx, store: DocumentStore(originalsDirectory: originalsDir))
        try repo.ensureSeedIndicators()
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let target = Encounter(member: member, encounterDate: Date(), hospital: "市第一医院")
        ctx.insert(target)
        let doc = try repo.ingest(data: Data("derived-scope-\(UUID().uuidString)".utf8), originalFileName: "d.jpg", mimeType: "image/jpeg", member: member)
        doc.isReady = true
        let indicator = try #require(try ctx.fetch(FetchDescriptor<IndicatorDefinition>()).first)

        let oldDate = Date(timeIntervalSinceNow: -3600)
        // 单据未归档前就单独挂在本次就诊下的指标/费用/用药
        let preObs = ObservationRecord(member: member, indicator: indicator, observedAt: oldDate, valueNumeric: 50, unit: "mmol/L", document: doc, encounter: target)
        preObs.createdAt = oldDate
        let preExp = ExpenseRecord(encounter: target, expenseDate: oldDate, totalCents: 1000, document: doc)
        preExp.createdAt = oldDate
        let preMed = MedicationRecord(member: member, drugName: "既往药", startDate: oldDate, document: doc, encounter: target)
        preMed.createdAt = oldDate
        // 随单据原本未挂就诊、本次 attach 同步过去的已确认指标
        let syncObs = ObservationRecord(member: member, indicator: indicator, observedAt: oldDate, valueNumeric: 60, unit: "mmol/L", document: doc, encounter: nil)
        syncObs.createdAt = oldDate
        ctx.insert(preObs); ctx.insert(preExp); ctx.insert(preMed); ctx.insert(syncObs)
        try ctx.save()

        let attachTime = Date()
        let receipt = try repo.attachDocuments(documentIDs: [doc.id], memberID: member.id, toEncounterID: target.id, now: attachTime)
        #expect(receipt.linkedObservationIDs.contains(syncObs.id))
        #expect(!receipt.linkedObservationIDs.contains(preObs.id))
        #expect(syncObs.encounter?.id == target.id)

        // 关联提交后由该文件新确认的指标（创建时间晚于回执时间）
        let postObs = ObservationRecord(member: member, indicator: indicator, observedAt: attachTime, valueNumeric: 70, unit: "mmol/L", document: doc, encounter: target)
        postObs.createdAt = attachTime.addingTimeInterval(10)
        ctx.insert(postObs)
        try ctx.save()

        let mergedCheck = receipt.merging(receipt)
        #expect(mergedCheck.linkedObservationIDs.count == receipt.linkedObservationIDs.count)

        let result = try repo.undoQuickAttach(receipt, expectedSelectedMemberID: member.id)
        #expect(result.detachedDocumentIDs == [doc.id])
        #expect(preObs.encounter?.id == target.id, "原本就挂在目标就诊下的既有指标不被本次撤销移出")
        #expect(preExp.encounter?.id == target.id && preMed.encounter?.id == target.id)
        #expect(syncObs.encounter == nil, "本次 attach 同步过去的指标随撤销解除就诊")
        #expect(postObs.encounter == nil, "提交后由这些文件新确认的指标同步解除就诊")
    }

    @Test func ingestFallbackNoticeArrivesAfterOnStartSoReasonIsNotOverwritten() async throws {
        let c = try container()
        let ctx = c.mainContext
        let originalsDir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-cb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originalsDir) }
        let store = DocumentStore(originalsDirectory: originalsDir)
        let repo = ArchiveRepository(context: ctx, store: store)
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let enc = Encounter(member: member, encounterDate: Date(), hospital: "市一医院")
        ctx.insert(enc)
        try ctx.save()
        let encID = enc.id
        try repo.deleteEncounter(enc)

        var events: [String] = []
        var simulatedToast = ""
        let png = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 30, height: 30))
        }.pngData()!

        DocumentIngestService.importAndRecognize(
            data: png, name: "cb.png", mime: "image/png",
            member: member, encounter: nil, encounterID: encID, store: store, context: ctx,
            onStart: {
                events.append("start")
                simulatedToast = "已加入本次就诊，正在本机识别…"
            },
            onIngested: { _ in events.append("ingested") },
            onNotice: { msg in
                events.append("notice")
                simulatedToast = msg
            },
            onReady: { _ in }, onError: { _ in }
        )
        #expect(events == ["ingested", "start", "notice"], "必须先 onStart 再 onNotice，否则兜底原因会被开始提示覆盖")
        #expect(simulatedToast.contains("待整理") && !simulatedToast.contains("已加入本次就诊"))

        let doc = try #require(try ctx.fetch(FetchDescriptor<MedicalDocument>()).first)
        for _ in 0..<200 where !(doc.isReady || doc.recognitionError != nil) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(150))
    }

    // MARK: - 新建就诊高把握预填与类型选择

    private func prefillInput(
        dateISO: String? = nil, hospital: String? = nil, kindRaw: String? = nil, ocr: String? = nil,
        candDates: [String] = [], candHospitals: [String] = [], candKinds: [String] = []
    ) -> EncounterPrefillInput {
        EncounterPrefillInput(
            documentDateISO: dateISO, hospitalField: hospital, kindRaw: kindRaw, ocrText: ocr,
            candidateDatesISO: candDates, candidateHospitals: candHospitals, candidateKindRaws: candKinds
        )
    }

    @Test func encounterPrefillFillsOnlyConfidentOCRValuesNeverGuesses() {
        let ref = ArchiveRepository.parseISODate("2026-12-19")!

        // 未确认但唯一且合法的 OCR 日期/医院候选可以预填；检验报告类型可判定为医院检查检验
        let ok = EncounterPrefill.make(from: [prefillInput(
            candDates: ["2026-12-12"], candHospitals: ["市第一医院"], candKinds: ["lab_report"]
        )], referenceDate: ref)
        #expect(ok.date?.medicalDateString == "2026-12-12")
        #expect(ok.hasConfidentDate)
        #expect(ok.hospital == "市第一医院")
        #expect(ok.kind == .exam)
        #expect(EncounterKind.exam.rawValue == "exam" && EncounterKind.exam.label == "检查检验")
        #expect(EncounterKind(rawValue: "exam") == .exam, "备份/重开 raw 值必须无损映射回 exam")

        // 两份单据日期一致、医院一致 -> 预填；医院不一致 -> 医院不填但日期仍可填
        let same = EncounterPrefill.make(from: [
            prefillInput(candDates: ["2026-12-12"], candHospitals: ["市第一医院"], candKinds: ["lab_report"]),
            prefillInput(candDates: ["2026-12-12"], candHospitals: ["市第一医院"], candKinds: ["imaging_report"]),
        ], referenceDate: ref)
        #expect(same.date != nil && same.hospital == "市第一医院" && same.kind == .exam)

        let diffHosp = EncounterPrefill.make(from: [
            prefillInput(candDates: ["2026-12-12"], candHospitals: ["市第一医院"]),
            prefillInput(candDates: ["2026-12-12"], candHospitals: ["中医院"]),
        ], referenceDate: ref)
        #expect(diffHosp.hospital == nil, "医院冲突不得任选一个乱填")
        #expect(diffHosp.date?.medicalDateString == "2026-12-12", "医院冲突不影响无冲突的日期预填")
        #expect(diffHosp.kind == nil)

        // 日期冲突或单张内多个不同日期候选 -> 不预填日期，绝不拿今天兜底
        let diffDates = EncounterPrefill.make(from: [
            prefillInput(candDates: ["2026-12-12"], candHospitals: ["市第一医院"]),
            prefillInput(candDates: ["2026-11-05"], candHospitals: ["市第一医院"]),
        ], referenceDate: ref)
        #expect(diffDates.date == nil && !diffDates.hasConfidentDate)
        #expect(diffDates.hospital == "市第一医院")

        let multiDatesOneDoc = EncounterPrefill.make(from: [
            prefillInput(candDates: ["2026-12-12", "2026-12-10"], candHospitals: ["市第一医院"])
        ], referenceDate: ref)
        #expect(multiDatesOneDoc.date == nil, "同一张单据多个不同日期候选属歧义，不预填")

        // 空批次完全无 OCR 信息 -> 三项全空，不默认今天、不乱猜类型
        let empty = EncounterPrefill.make(from: [prefillInput()], referenceDate: ref)
        #expect(empty.date == nil && empty.hospital == nil && empty.kind == nil)
    }

    @Test func encounterPrefillRejectsGarbageHospitalsAndImplausibleDatesAndReadsRejectedAsIgnored() throws {
        let ref = ArchiveRepository.parseISODate("2026-12-19")!

        for badHosp in ["医院", "未知医院", "不详", "结果", "12", "AB"] {
            let r = EncounterPrefill.make(from: [prefillInput(candHospitals: [badHosp])], referenceDate: ref)
            #expect(r.hospital == nil, "无机构后缀或过短的医院候选不得预填：\(badHosp)")
        }
        for badDate in ["1899-05-01", "2099-01-01", "2027-05-01", "not-a-date", "2026-13-40"] {
            let r = EncounterPrefill.make(from: [prefillInput(candDates: [badDate])], referenceDate: ref)
            #expect(r.date == nil, "超出合理范围的日期不得预填：\(badDate)")
        }
        // 已确认/人工填写的医院字段（即使无标准后缀）只要不是占位文案即可预填
        let manualField = EncounterPrefill.make(from: [prefillInput(hospital: "协和")], referenceDate: ref)
        #expect(manualField.hospital == "协和")

        // 类型高把握规则：体检机构优先 checkup；化验单+门诊处方混合归医院门诊；仅发票不猜类型
        let checkupByHospital = EncounterPrefill.make(from: [
            prefillInput(hospital: "美年大健康体检中心", candKinds: ["lab_report"])
        ], referenceDate: ref)
        #expect(checkupByHospital.kind == .checkup && checkupByHospital.hospital == "美年大健康体检中心")

        let checkupByOCR = EncounterPrefill.make(from: [
            prefillInput(ocr: "某某机构\n健康体检报告\n姓名：张三", candKinds: ["lab_report"])
        ], referenceDate: ref)
        #expect(checkupByOCR.kind == .checkup)

        let mixedVisitAndLab = EncounterPrefill.make(from: [
            prefillInput(candKinds: ["outpatient_record"]), prefillInput(candKinds: ["lab_report"]), prefillInput(candKinds: ["prescription"])
        ], referenceDate: ref)
        #expect(mixedVisitAndLab.kind == .outpatient, "门诊病历/处方与化验单同批时按医院门诊处理")

        #expect(EncounterPrefill.make(from: [prefillInput(candKinds: ["emergency_record"])], referenceDate: ref).kind == .emergency)
        #expect(EncounterPrefill.make(from: [prefillInput(candKinds: ["discharge_summary"])], referenceDate: ref).kind == .inpatient)
        #expect(EncounterPrefill.make(from: [prefillInput(candKinds: ["invoice"])], referenceDate: ref).kind == nil)

        // 真实模型集成：被忽略（rejected）的日期/医院候选绝不用于预填，未确认有效候选可用
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "t", storedFileName: "s", originalFileName: "s", mimeType: "image/jpeg", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        try ctx.save()
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-01"),
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-12"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "市第一医院"),
            ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report"),
        ], on: doc)
        doc.rejectedIndices = [0]
        try ctx.save()
        let pre = EncounterPrefill.from(docs: [doc], referenceDate: ref)
        #expect(pre.date?.medicalDateString == "2026-12-12")
        #expect(pre.hospital == "市第一医院" && pre.kind == .exam)
    }

    @Test func inboxDisplayLogicGroupsByAddedDayAndFormatsReadableTimes() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 20, minute: 30))!

        #expect(InboxDisplayLogic.addedTimeText(for: cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 20, minute: 3))!, now: now, calendar: cal) == "今天 20:03 添加")
        #expect(InboxDisplayLogic.addedTimeText(for: cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 19, minute: 30))!, now: now, calendar: cal) == "昨天 19:30 添加")
        #expect(InboxDisplayLogic.addedTimeText(for: cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 8, minute: 5))!, now: now, calendar: cal) == "12月15日 08:05 添加")
        #expect(InboxDisplayLogic.addedTimeText(for: cal.date(from: DateComponents(year: 2025, month: 12, day: 15, hour: 8, minute: 5))!, now: now, calendar: cal) == "2025年12月15日 08:05 添加")

        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        func makeDoc(_ tag: String, _ date: Date) -> MedicalDocument {
            let doc = MedicalDocument(member: member, title: tag, storedFileName: tag, originalFileName: tag, mimeType: "image/png", sha256: tag)
            doc.createdAt = date
            ctx.insert(doc)
            return doc
        }
        let dTodayEarly = makeDoc("t1", cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 0))!)
        let dYesterday = makeDoc("y1", cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 19, minute: 0))!)
        let dTodayLate = makeDoc("t2", cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 18, minute: 0))!)
        let dLastYear = makeDoc("old", cal.date(from: DateComponents(year: 2025, month: 12, day: 15, hour: 8, minute: 0))!)

        let groups = InboxDisplayLogic.groupByAddedDay([dYesterday, dTodayEarly, dLastYear, dTodayLate], calendar: cal)
        #expect(groups.count == 3)
        #expect(groups.map(\.docs.count) == [2, 1, 1])
        #expect(groups[0].docs.map(\.id) == [dTodayLate.id, dTodayEarly.id], "同一天内按添加时间倒序")
        #expect(groups.map { InboxDisplayLogic.dayGroupTitle(forDayStart: $0.dayStart, now: now, calendar: cal) } == ["今天添加", "昨天添加", "2025年12月15日添加"])
    }

    @Test func documentKindMenuOptionsPrioritizesContextAndNeverLosesKinds() {
        let all = Set(DocumentKind.allCases)
        let contexts: [EncounterKind?] = [nil, .outpatient, .emergency, .inpatient, .exam, .checkup, .other]
        for ctx in contexts {
            let primary = DocumentKindMenuOptions.primaryKinds(encounterKind: ctx)
            let more = DocumentKindMenuOptions.moreKinds(encounterKind: ctx)
            #expect(Set(primary).isDisjoint(with: Set(more)))
            #expect(Set(primary).union(more) == all, "精简菜单不得丢任何单据类型：\(String(describing: ctx))")
            #expect(primary.last == .other && primary.contains(.invoice), "「其他」与「发票/费用清单」常驻顶层常用项")
            #expect(primary.count <= 6, "所有场景顶层常用项最多 6 项，实际：\(primary.count)")
        }

        // 检查检验与体检比医院就医更精简
        #expect(DocumentKindMenuOptions.primaryKinds(encounterKind: .exam) == [.labReport, .imagingReport, .pathologyReport, .invoice, .other])
        #expect(DocumentKindMenuOptions.moreKinds(encounterKind: .exam).count == 6)
        #expect(DocumentKindMenuOptions.primaryKinds(encounterKind: .checkup) == [.labReport, .imagingReport, .invoice, .other])
        #expect(DocumentKindMenuOptions.moreKinds(encounterKind: .checkup).count == 7)
        #expect(!DocumentKindMenuOptions.primaryKinds(encounterKind: .exam).contains(.outpatientRecord))

        // 当前已选类型若原本在「更多」中，自动提升到顶层且带勾可见，同时「其他」仍排最后
        let promoted = DocumentKindMenuOptions.primaryKinds(encounterKind: .checkup, current: .pathologyReport)
        #expect(promoted.contains(.pathologyReport) && promoted.last == .other)
        #expect(!DocumentKindMenuOptions.moreKinds(encounterKind: .checkup, current: .pathologyReport).contains(.pathologyReport))
        #expect(Set(promoted).count + DocumentKindMenuOptions.moreKinds(encounterKind: .checkup, current: .pathologyReport).count == 11)
    }

    @Test func openEncounterDoesNotHijackBackOrCrossMemberStack() async throws {
        let key = "lma_selected_member_id"
        let savedDefault = UserDefaults.standard.string(forKey: key)
        defer {
            if let savedDefault { UserDefaults.standard.set(savedDefault, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        // 1. 跨成员跳转：应重置为新成员下的干净栈（返回回新成员首页，而非退回旧成员页面）
        let memberA = UUID(), memberB = UUID()
        let encB = UUID()
        let state = AppState()
        state.selectedMemberID = memberA
        state.recordsPath = [.inbox]
        AttachmentActions.openEncounter(encB, memberID: memberB, state: state, delay: 0)
        #expect(state.selectedMemberID == memberB)
        #expect(state.recordsPath == [.encounter(encB)], "跨成员跳转不得把目标叠在旧成员的导航栈后面，实际：\(state.recordsPath)")

        // 2. 同成员跳转：保留来源栈（如从待整理进入，返回仍回待整理）
        let sameMemberEnc = UUID()
        let sameState = AppState()
        sameState.selectedMemberID = memberA
        sameState.recordsPath = [.inbox]
        AttachmentActions.openEncounter(sameMemberEnc, memberID: memberA, state: sameState, delay: 0)
        #expect(sameState.recordsPath == [.inbox, .encounter(sameMemberEnc)])

        // 3. 首次 push 已落地后用户立即点返回：延迟兜底重推不得把用户强行推回详情页
        let state2 = AppState()
        state2.selectedMemberID = memberA
        state2.recordsPath = []
        let enc = UUID()
        AttachmentActions.openEncounter(enc, memberID: memberA, state: state2, delay: 0)
        #expect(state2.recordsPath == [.encounter(enc)])
        try? await Task.sleep(for: .seconds(0.15))
        state2.recordsPath = [] // 模拟用户在 0.6s 兜底检查前主动返回
        try? await Task.sleep(for: .seconds(0.7))
        #expect(state2.recordsPath.isEmpty, "用户主动返回后不得被 openEncounter 延迟兜底重新推回详情，实际：\(state2.recordsPath)")

        // 4. delay>0 延迟单次 push 到点执行一次，且用户后续导航不再被干预
        let state3 = AppState()
        state3.selectedMemberID = memberA
        state3.recordsPath = [.inbox]
        let enc3 = UUID()
        AttachmentActions.openEncounter(enc3, memberID: memberA, state: state3, delay: 0.2)
        #expect(state3.recordsPath == [.inbox], "delay>0 时不应立即 push")
        try? await Task.sleep(for: .seconds(0.4))
        #expect(state3.recordsPath == [.inbox, .encounter(enc3)])
        state3.recordsPath = [.inbox]
        try? await Task.sleep(for: .seconds(0.4))
        #expect(state3.recordsPath == [.inbox], "延迟 push 只执行一次，用户后续返回不被再次改动")
    }

    @Test func documentRenameCustomTitleSurvivesMetadataEditsAndRestoresDefault() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "2026-12-12 · 检验报告", storedFileName: "stored-xyz.png", originalFileName: "IMG_9988.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.kind = .labReport
        doc.documentDate = ArchiveRepository.parseISODate("2026-12-12")
        doc.hospital = "市一医院"
        doc.isReady = true
        ctx.insert(doc)
        try ctx.save()
        let repo = ArchiveRepository(context: ctx)

        try repo.renameDocument(doc, customTitle: "  查血传染四项  ")
        #expect(doc.title == "查血传染四项")
        #expect(DocumentDisplayNaming.title(for: doc) == "查血传染四项")
        var snap = GlobalSearchSnapshot()
        snap.documents = [GlobalSearchSnapshot.DocumentItem(id: doc.id, title: doc.title, hospital: doc.hospital, ocrText: nil)]
        #expect(GlobalSearchEngine.search(snap, query: "传染四项").documentIDs.contains(doc.id), "自定义重命名后的名称应能被全局搜索搜到")
        #expect(doc.originalFileName == "IMG_9988.png" && doc.storedFileName == "stored-xyz.png", "重命名绝不能改动原件文件名")

        try repo.updateDocumentMetadata(doc, date: ArchiveRepository.parseISODate("2026-12-15"), hospital: "中医院", kind: .imagingReport)
        #expect(doc.title == "查血传染四项", "自定义命名后修改日期/医院/类型不得被自动标题覆盖")

        try repo.renameDocument(doc, customTitle: "传染四项 · 空腹")
        try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: "协和医院", kind: .imagingReport)
        #expect(doc.title == "传染四项 · 空腹", "含间隔号的自定义名不应被误判为自动标题")

        #expect(throws: RepositoryError.self) {
            try repo.renameDocument(doc, customTitle: String(repeating: "甲", count: 61))
        }
        #expect(doc.title == "传染四项 · 空腹")

        try repo.renameDocument(doc, customTitle: "   ")
        #expect(doc.title.contains("检查/影像报告"))
        #expect(DocumentDisplayNaming.title(for: doc).hasPrefix("检查/影像报告"))
    }

    @Test func manualObservationCandidateBypassesOCRNoiseGuardButKeepsValidation() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "本人")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "手动补录单", storedFileName: "m1.png", originalFileName: "m1.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)

        // 用户手动补录/改写的定性描述不应被 OCR 防噪音规则拦截；OCR 原始噪音仍须拦截
        let manualCand = ParsedCandidate(kind: .observation, provider: "manual_add", name: "白细胞计数", valueText: "偏高")
        try repo.saveCandidates([manualCand], on: doc)
        let manualErrors = repo.confirmAll(on: doc)
        #expect(manualErrors.isEmpty, "手动补录的用户确认结果不应被 OCR 噪音规则拦截：\(manualErrors)")
        let obs = try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter { $0.document?.id == doc.id }
        #expect(obs.count == 1 && obs.first?.valueText == "偏高")

        let doc2 = MedicalDocument(member: member, title: "OCR噪音单", storedFileName: "m2.png", originalFileName: "m2.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc2.isReady = true
        ctx.insert(doc2)
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "B型钠尿肽", valueText: "额外 可以的"),
        ], on: doc2)
        let ocrErrors = repo.confirmAll(on: doc2)
        #expect(!ocrErrors.isEmpty, "未改动的 OCR 噪音文本仍应被拦截")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter { $0.document?.id == doc2.id }.isEmpty)
    }

    @Test func aiMergePreservesUserLockedFieldsAndAvoidsDuplicateEditedItems() throws {
        let rule = [
            ParsedCandidate(kind: .date, provider: "user_picked", dateString: "2026-11-01"),
            ParsedCandidate(kind: .hospital, provider: "manual_add", hospital: "用户指定医院"),
            ParsedCandidate(kind: .observation, provider: "user_picked", name: "白细胞计数", valueNumeric: 6.8, unit: "10^9/L"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "血红蛋白", valueNumeric: 120, unit: "g/L"),
        ]
        let ai = [
            ParsedCandidate(kind: .date, provider: "ai:stub", dateString: "2026-12-19"),
            ParsedCandidate(kind: .hospital, provider: "ai:stub", hospital: "AI猜测医院"),
            ParsedCandidate(kind: .observation, provider: "ai:stub", name: "白细胞计数", valueNumeric: 5.1, unit: "10^9/L"),
            ParsedCandidate(kind: .observation, provider: "ai:stub", name: "血小板计数", valueNumeric: 200, unit: "10^9/L"),
        ]
        let merged = AIService.mergeCandidates(rule: rule, ai: ai)
        let dates = merged.filter { $0.kind == .date }
        let hospitals = merged.filter { $0.kind == .hospital }
        #expect(dates.count == 1 && dates.first?.dateString == "2026-11-01", "用户改过的日期不得被 AI 覆盖")
        #expect(hospitals.count == 1 && hospitals.first?.hospital == "用户指定医院", "用户补写的医院不得被 AI 覆盖")
        let wbc = merged.filter { $0.kind == .observation && $0.name == "白细胞计数" }
        #expect(wbc.count == 1 && wbc.first?.valueNumeric == 6.8, "同一指标手改值与 AI 旧值不得重复并存")
        #expect(merged.contains { $0.kind == .observation && $0.name == "血红蛋白" })
        #expect(merged.contains { $0.kind == .observation && $0.name == "血小板计数" })

        // 未锁定的规则日期/医院仍按原契约优先采用 AI
        let weakRule = [
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-11-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "规则医院"),
        ]
        let weakMerged = AIService.mergeCandidates(rule: weakRule, ai: ai)
        #expect(weakMerged.first { $0.kind == .date }?.dateString == "2026-12-19")
        #expect(weakMerged.first { $0.kind == .hospital }?.hospital == "AI猜测医院")
        #expect(ObservationValueParser.isVisibleInIndicatorList(sourceType: "manual", numeric: nil, text: "偏高", indicatorName: "白细胞计数"))
        #expect(ObservationValueParser.isVisibleInIndicatorList(sourceType: "user_picked", numeric: nil, text: "偏高", indicatorName: "白细胞计数"))
        #expect(!ObservationValueParser.isVisibleInIndicatorList(sourceType: "swift_rules", numeric: nil, text: "偏高", indicatorName: "白细胞计数"))
        #expect(!ObservationValueParser.isVisibleInIndicatorList(sourceType: "swift_rules", numeric: nil, text: "额外 可以的", indicatorName: "B型钠尿肽"))
    }

    @Test func metadataClearFlagsSyncCandidatesWithoutBreakingKindOnlyUpdates() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "2026-12-01 · 检验报告", storedFileName: "c1.png", originalFileName: "c1.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "市一医院"),
        ], on: doc)

        // 只改类型（clear 默认 false）：即使主字段 date/hospital 尚未回填为 nil，也不误清未确认候选的日期/医院
        try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: doc.hospital, kind: .imagingReport)
        var cands = repo.candidates(of: doc)
        #expect(cands.first { $0.kind == .date }?.dateString == "2026-12-01")
        #expect(cands.first { $0.kind == .hospital }?.hospital == "市一医院")
        #expect(doc.kind == .imagingReport)

        // 明确清空日期与医院：主字段与候选快照一起清空，旧值不会残留
        try repo.updateDocumentMetadata(doc, date: nil, hospital: "", kind: nil, clearDate: true, clearHospital: true)
        cands = repo.candidates(of: doc)
        #expect(doc.documentDate == nil && doc.hospital == nil)
        #expect(cands.first { $0.kind == .date }?.dateString == nil)
        #expect(cands.first { $0.kind == .hospital }?.hospital == nil)

        // 只改类型且主字段日期与候选一致时：透传原值不标 user_picked，不锁死后续 AI 分类/识别
        let doc2 = MedicalDocument(member: member, title: "t2", storedFileName: "c2.png", originalFileName: "c2.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc2.isReady = true
        doc2.documentDate = ArchiveRepository.parseISODate("2026-12-01")
        doc2.hospital = "市一医院"
        ctx.insert(doc2)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "市一医院"),
        ], on: doc2)
        try repo.updateDocumentMetadata(doc2, date: doc2.documentDate, hospital: doc2.hospital, kind: .imagingReport)
        let passThroughCands = repo.candidates(of: doc2)
        #expect(passThroughCands.first { $0.kind == .date }?.provider == "swift_rules")
        #expect(passThroughCands.first { $0.kind == .hospital }?.provider == "swift_rules")

        // 用户真正修改日期/医院时：同步值并标 user_picked，防止后续 AI 重读覆盖用户修正
        try repo.updateDocumentMetadata(doc2, date: ArchiveRepository.parseISODate("2026-12-05"), hospital: "中医院", kind: nil)
        cands = repo.candidates(of: doc2)
        #expect(cands.first { $0.kind == .date }?.dateString == "2026-12-05")
        #expect(cands.first { $0.kind == .date }?.provider == "user_picked")
        #expect(cands.first { $0.kind == .hospital }?.hospital == "中医院")
        #expect(cands.first { $0.kind == .hospital }?.provider == "user_picked")
    }

    @Test func switchSelectedMemberClearsStacksButLocalFilterDoesNot() {
        let key = "lma_selected_member_id"
        let savedDefault = UserDefaults.standard.string(forKey: key)
        defer {
            if let savedDefault { UserDefaults.standard.set(savedDefault, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let state = AppState()
        let mA = UUID(), mB = UUID(), encA = UUID()
        state.selectedMemberID = mA
        state.recordsPath = [.inbox, .encounter(encA)]
        state.morePath = [.conditions]
        state.selectedIndicatorID = UUID()

        // 全局搜索等页内局部筛选直接改 selectedMemberID：不清当前导航栈
        state.selectedMemberID = mB
        #expect(state.recordsPath.count == 2)

        // 全局成员切换器调用 switchSelectedMember：清空跨成员栈与选中指标
        state.switchSelectedMember(to: mA)
        #expect(state.selectedMemberID == mA)
        #expect(state.recordsPath.isEmpty && state.morePath.isEmpty && state.selectedIndicatorID == nil)
    }

    @Test func metadataEditUnchangedFieldsNeverClearOrLockCandidatesAndNeverShiftIndices() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "t", storedFileName: "m1.png", originalFileName: "m1.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "市一医院"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "空腹血糖", valueNumeric: 5.6),
        ], on: doc)
        doc.confirmedIndices = [2]
        try ctx.save()

        // 模拟修改单据信息只改名称保存（初值回退候选日期/医院，用户未改日期/医院）：值保留、不误标 user_picked
        try repo.updateDocumentMetadata(doc, date: ArchiveRepository.parseISODate("2026-12-01"), hospital: "市一医院", kind: nil)
        var cands = repo.candidates(of: doc)
        #expect(cands.count == 3)
        #expect(cands.first { $0.kind == .date }?.dateString == "2026-12-01")
        #expect(cands.first { $0.kind == .date }?.provider == "swift_rules")
        #expect(cands.first { $0.kind == .hospital }?.hospital == "市一医院")
        #expect(cands.first { $0.kind == .hospital }?.provider == "swift_rules")
        #expect(doc.confirmedIndices == [2] && cands[2].kind == .observation)

        // nil 且 clear=false 视为未改动该项（主字段有值时也不被清掉）；补入类型候选只在尾部追加，绝不平移已确认下标
        doc.documentDate = ArchiveRepository.parseISODate("2026-12-01")
        try repo.updateDocumentMetadata(doc, date: nil, hospital: nil, kind: .imagingReport)
        cands = repo.candidates(of: doc)
        #expect(doc.documentDate?.medicalDateString == "2026-12-01")
        #expect(cands.first { $0.kind == .date }?.dateString == "2026-12-01")
        #expect(cands.last?.kind == .documentType && cands.count == 4)
        #expect(doc.confirmedIndices == [2] && cands[2].kind == .observation)
    }

    @Test func clearedMetadataHiddenBlocksAIRereadAndRestoresOnRefill() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "t", storedFileName: "m2.png", originalFileName: "m2.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        doc.documentDate = ArchiveRepository.parseISODate("2026-12-01")
        doc.hospital = "市一医院"
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "市一医院"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "空腹血糖", valueNumeric: 5.6),
        ], on: doc)
        doc.confirmedIndices = [2]

        try repo.updateDocumentMetadata(doc, date: nil, hospital: nil, kind: nil, clearDate: true, clearHospital: true)
        #expect(doc.documentDate == nil && doc.hospital == nil)
        #expect(repo.isReviewComplete(doc), "清空后的标记候选计入已处理，不得卡住核对完成状态")

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        #expect(vm.pendingIndices.isEmpty, "清空后不得留下空白「点击填写内容」待确认幽灵行")
        #expect(vm.visibleCandidateIndices == [2])
        #expect(vm.visibleRejectedIndices.isEmpty, "清空标记不得出现在「已忽略」列表产生空白删除线行")

        // AI 重读不得回填用户明确清空的日期/医院；持久化后隐藏标记状态仍稳定继承
        let ai = [
            ParsedCandidate(kind: .date, provider: "ai:stub", dateString: "2026-12-01"),
            ParsedCandidate(kind: .hospital, provider: "ai:stub", hospital: "市一医院"),
        ]
        let merged = AIService.mergeCandidates(rule: vm.candidates, ai: ai)
        #expect(merged.filter { $0.kind == .date }.count == 1 && merged.first { $0.kind == .date }?.provider == "user_cleared")
        #expect(merged.filter { $0.kind == .hospital }.count == 1 && merged.first { $0.kind == .hospital }?.provider == "user_cleared")
        try repo.saveCandidates(merged, on: doc)
        vm.loadCandidates(context: ctx)
        #expect(vm.pendingIndices.isEmpty && vm.visibleCandidateIndices.count == 1 && vm.visibleRejectedIndices.isEmpty)

        // 用户重新填入日期/医院后：候选恢复可见待确认、provider 标 user_picked、其它候选下标不变
        let newDay = ArchiveRepository.parseISODate("2026-12-20")!
        vm.updateInlineMetadata(date: newDay, hospital: "中医院", kind: nil, context: ctx)
        #expect(repo.candidates(of: doc).first { $0.kind == .date }?.dateString == "2026-12-20")
        #expect(vm.candidates.first { $0.kind == .date }?.dateString == "2026-12-20")
        #expect(vm.candidates.first { $0.kind == .date }?.provider == "user_picked")
        #expect(vm.visibleCandidateIndices.count == 3)
        #expect(vm.pendingIndices.count == 2, "重新填入的日期与医院恢复为可见待确认行（指标此前已确认）")
        #expect(vm.candidates[2].kind == .observation)
    }

    @Test func disappearDraftSaveOnlyWhenEditingAndNeverClobbersInlineUpdates() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "t", storedFileName: "m3.png", originalFileName: "m3.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01")
        ], on: doc)
        doc.rejectedIndices = [0]

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        let newDay = ArchiveRepository.parseISODate("2026-12-20")!
        vm.updateInlineMetadata(date: newDay, hospital: doc.hospital, kind: nil, context: ctx)
        vm.saveDraftsOnDisappear(context: ctx)
        #expect(repo.candidates(of: doc).first { $0.kind == .date }?.dateString == "2026-12-20",
                "离开页面不得拿旧内存草稿覆盖刚内联写入数据库的新日期")

        // 反向保证：正处于展开编辑态的行即使未手动点收起，关闭页面时草稿仍正常落库
        vm.addCandidate(of: .medication, context: ctx)
        #expect(vm.editingCandidateID != nil)
        vm.candidates[vm.candidates.count - 1].name = "二甲双胍"
        vm.saveDraftsOnDisappear(context: ctx)
        #expect(repo.candidates(of: doc).last?.name == "二甲双胍")
    }

    @Test func aiMergeExpenseKeepsDistinctAIItemsAndSuppressesOnlySupersededOldValue() {
        // 手补一笔 20 元（manual_add）+ AI 识别出 150 元：两笔都保留，绝不吞掉 AI 补充费用
        let manualRule = [ParsedCandidate(kind: .expense, provider: "manual_add", amountYuan: "20")]
        let ai150 = [ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "150")]
        let mergedA = AIService.mergeCandidates(rule: manualRule, ai: ai150)
        #expect(Set(mergedA.filter { $0.kind == .expense }.compactMap(\.amountYuan)) == Set(["20", "150"]) && mergedA.filter { $0.kind == .expense }.count == 2)

        // 用户把 OCR 的 150 改成 160：通过 supersededFingerprints 定向拦截 AI 旧值 150，同时保留 AI 新发现的另一笔 30
        let fp150 = ParsedCandidate(kind: .expense, provider: "swift_rules", amountYuan: "150").fingerprint
        let editedRule = [ParsedCandidate(kind: .expense, provider: "user_picked", amountYuan: "160")]
        let aiTwo = [
            ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "150"),
            ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "30"),
        ]
        let mergedB = AIService.mergeCandidates(rule: editedRule, ai: aiTwo, supersededFingerprints: [fp150])
        #expect(mergedB.filter { $0.kind == .expense }.compactMap(\.amountYuan).sorted() == ["160", "30"])

        // 多费用账单：手改 100→120，另一笔 50 未动，AI 返回 [100, 50, 新发现的 80] → 结果为 [120, 50, 80]，不复活 100 也不重复 50
        let fp100 = ParsedCandidate(kind: .expense, provider: "swift_rules", amountYuan: "100").fingerprint
        let multiRule = [
            ParsedCandidate(kind: .expense, provider: "user_picked", amountYuan: "120"),
            ParsedCandidate(kind: .expense, provider: "swift_rules", amountYuan: "50"),
        ]
        let multiAI = [
            ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "100"),
            ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "50"),
            ParsedCandidate(kind: .expense, provider: "ai:stub", amountYuan: "80"),
        ]
        let mergedC = AIService.mergeCandidates(rule: multiRule, ai: multiAI, supersededFingerprints: [fp100])
        #expect(mergedC.filter { $0.kind == .expense }.compactMap(\.amountYuan).sorted() == ["120", "50", "80"])
    }

    @Test func manualAddAfterMetadataClearReusesHiddenMarkerSlotAndSurvivesAIMerge() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "t", storedFileName: "m4.png", originalFileName: "m4.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        doc.documentDate = ArchiveRepository.parseISODate("2026-12-01")
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-01"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "空腹血糖", valueNumeric: 5.6),
        ], on: doc)
        doc.confirmedIndices = [1]
        try repo.updateDocumentMetadata(doc, date: nil, hospital: nil, kind: nil, clearDate: true, clearHospital: false)

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        #expect(vm.visibleCandidateIndices == [1] && vm.pendingIndices.isEmpty)

        // 清空后改走「手动补一条 → 补日期」：原位替换 user_cleared 槽位，不新增第二行日期、不误伤 index 1 已确认指标
        vm.addCandidate(of: .date, context: ctx)
        #expect(vm.candidates.count == 2)
        #expect(vm.candidates[1].kind == .observation)
        let dateIdx = try #require(vm.candidates.firstIndex { $0.kind == .date })
        #expect(vm.candidates[dateIdx].provider == "manual_add")
        #expect(!doc.rejectedIndices.contains(dateIdx) && doc.confirmedIndices.contains(1))
        #expect(vm.pendingIndices == [dateIdx])

        // 即使数组里残留了旧的 user_cleared 标记，mergeCandidates 也优先采用用户锁定值而非隐藏标记
        let ai = [ParsedCandidate(kind: .date, provider: "ai:stub", dateString: "2026-01-01")]
        let merged = AIService.mergeCandidates(rule: vm.candidates, ai: ai)
        #expect(merged.filter { $0.kind == .date }.count == 1)
        #expect(merged.first { $0.kind == .date }?.provider == "manual_add")
    }

    @Test func aiMergeKeepsWeakRuleDocTypeWhenAINil() {
        let rule = [
            ParsedCandidate(kind: .documentType, provider: "swift_rules_body", documentType: "other"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "血糖", valueNumeric: 5.6),
        ]
        let merged = AIService.mergeCandidates(rule: rule, ai: [])
        #expect(merged.contains { $0.kind == .documentType && $0.documentType == "other" })
        #expect(merged.contains { $0.kind == .observation })
    }

    private func makeReviewDoc(ctx: ModelContext, tag: String, dateStr: String = "2026-12-01", hospital: String = "市一医院") throws -> MedicalDocument {
        let member = try #require(try ctx.fetch(FetchDescriptor<FamilyMember>()).first)
        let doc = MedicalDocument(member: member, title: tag, storedFileName: "\(tag)-\(UUID().uuidString).png", originalFileName: "\(tag).png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.isReady = true
        ctx.insert(doc)
        let repo = ArchiveRepository(context: ctx)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: dateStr),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: hospital),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "空腹血糖", valueNumeric: 6.3, unit: "mmol/L", referenceLow: 3.9, referenceHigh: 6.1),
        ], on: doc)
        return doc
    }

    @Test func unifiedReviewConfirmArchivesNamedBatchIntoSingleEncounterWithUndoReceipt() throws {
        let c = try container()
        let ctx = c.mainContext
        ctx.insert(FamilyMember(displayName: "妈妈"))
        try ctx.save()
        let d1 = try makeReviewDoc(ctx: ctx, tag: "doc1")
        let d2 = try makeReviewDoc(ctx: ctx, tag: "doc2")
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        vm.loadCandidates(context: ctx)
        #expect(vm.draftTitle.isEmpty == false)
        vm.updateDraftTitle("查血传染四项·1")

        var advanced1 = false
        var finish1 = false
        vm.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: { advanced1 = true }, onFinish: { _ in finish1 = true })
        #expect(advanced1 && !finish1 && vm.currentIndex == 1)
        #expect(d1.title == "查血传染四项·1", "核对页改的名字应随确认落库到 title，实际 \(d1.title)")
        #expect(d1.encounter != nil)

        vm.loadCandidates(context: ctx)
        vm.updateDraftTitle("查血传染四项·2")
        var completion: ReviewBatchCompletion?
        vm.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: { #expect(Bool(false), "最后一张不应再翻页") }, onFinish: { completion = $0 })

        let result = try #require(completion)
        #expect(d1.encounter?.id != nil && d1.encounter?.id == d2.encounter?.id, "同批选择新建看病应共享同一次新建就诊，而不是每张各建一次")
        #expect(d2.title == "查血传染四项·2")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1, "两张核对归档全程只应创建一次就诊")
        #expect(try repoCountObs(ctx, docID: d1.id, encID: d1.encounter!.id) == 1, "确认的指标应挂到目标就诊下")
        #expect(result.archivedCount == 2 && result.primaryEncounterID == d1.encounter?.id)
        let receipt = try #require(result.undoReceipt)
        #expect(receipt.addedDocumentIDs.count == 2)

        // 一键撤销回执：两份文件精确退回待整理，不删原件与指标记录
        _ = try ArchiveRepository(context: ctx).undoQuickAttach(receipt)
        #expect(d1.encounter == nil && d2.encounter == nil)
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 2, "撤销归档不删除已确认指标")
    }

    private func repoCountObs(_ ctx: ModelContext, docID: UUID, encID: UUID) throws -> Int {
        try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter { $0.document?.id == docID && $0.encounter?.id == encID }.count
    }

    @Test func unifiedReviewExistingEncounterAndLeaveInInboxChoices() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let existing = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "市一医院")
        ctx.insert(existing)
        try ctx.save()
        let a = try makeReviewDoc(ctx: ctx, tag: "toExisting")
        let b = try makeReviewDoc(ctx: ctx, tag: "stayInbox")
        try ctx.save()

        let vmA = DocumentReviewViewModel(session: ReviewSession(docs: [a], isBatchImport: true))
        vmA.loadCandidates(context: ctx)
        vmA.archiveChoice = .existingEncounter(existing.id)
        var doneA: ReviewBatchCompletion?
        vmA.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: {}, onFinish: { doneA = $0 })
        #expect(a.encounter?.id == existing.id)
        #expect(doneA?.archivedCount == 1 && doneA?.undoReceipt?.targetEncounterID == existing.id)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1, "加到已有就诊不得新建额外就诊")

        let vmB = DocumentReviewViewModel(session: ReviewSession(docs: [b], isBatchImport: true))
        vmB.loadCandidates(context: ctx)
        vmB.archiveChoice = .leaveInInbox
        var doneB: ReviewBatchCompletion?
        vmB.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: {}, onFinish: { doneB = $0 })
        #expect(b.encounter == nil, "选择只存文件不归档时不得新建或修改就诊")
        #expect(vmB.pendingIndices.isEmpty && repoIsReviewComplete(ctx, b), "只存文件时指标候选仍应已确认入库")
        #expect(doneB?.keptInInboxCount == 1 && doneB?.primaryEncounterID == nil)
        #expect(doneB?.toastText.contains("保留在待整理") == true)
    }

    private func repoIsReviewComplete(_ ctx: ModelContext, _ doc: MedicalDocument) -> Bool {
        ArchiveRepository(context: ctx).isReviewComplete(doc)
    }

    @Test func unifiedReviewAlreadyAttachedDocKeepsEncounterAndSavesTitle() throws {
        let c = try container()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let existing = Encounter(member: member, encounterDate: ArchiveRepository.parseISODate("2026-12-01"), hospital: "市一医院")
        ctx.insert(existing)
        try ctx.save()
        let doc = try makeReviewDoc(ctx: ctx, tag: "attached")
        doc.encounter = existing
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)
        vm.archiveChoice = .newEncounter
        vm.updateDraftTitle("复查改名：血常规")
        var done: ReviewBatchCompletion?
        vm.confirmAndContinue(context: ctx, onMessage: { _ in }, onAdvance: {}, onFinish: { done = $0 })

        #expect(doc.encounter?.id == existing.id, "已归档单据核对只更新内容，不应被挪去新建就诊")
        #expect(doc.title == "复查改名：血常规")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1)
        #expect(done?.updatedAttachedCount == 1 && done?.archivedCount == 0 && done?.primaryEncounterID == nil)
    }

    @Test func openURLRoutingHandlesCustomSchemeAndKeepsFileRouting() throws {
        #expect(OpenURLRouting.target(for: URL(string: "lmaarchive://shared-inbox?autoReview=1")!) == .inboxReview)
        #expect(OpenURLRouting.target(for: URL(string: "lmaarchive://open-inbox")!) == .inboxReview)
        #expect(OpenURLRouting.target(for: URL(fileURLWithPath: "/tmp/report.pdf")) == .document)
        #expect(OpenURLRouting.target(for: URL(fileURLWithPath: "/tmp/backup.lma-backup")) == .backup)
    }
}

private final class RegressionBundleToken {}

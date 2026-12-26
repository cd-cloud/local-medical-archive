import CoreGraphics
import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct WaveOneSafetyRegressionTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempStore() throws -> (DocumentStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-w1-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (DocumentStore(originalsDirectory: dir), dir)
    }

    private func png(_ tag: String) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 80, height: 40))
            (tag as NSString).draw(at: CGPoint(x: 4, y: 10), withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black])
        }.pngData()!
    }

    private func makeEncryptedPDF(userPassword: String) throws -> Data {
        let plainPDF = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 300)).pdfData { ctx in
            ctx.beginPage()
            ("某医院检验报告单\n葡萄糖 5.6 mmol/L\n参考 3.9-6.1" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let encryptedData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let info: [CFString: Any] = [
            kCGPDFContextUserPassword: userPassword as CFString,
            kCGPDFContextOwnerPassword: "owner-secret" as CFString,
        ]
        let consumer = try #require(CGDataConsumer(data: encryptedData as CFMutableData))
        let pdfCtx = try #require(CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary))
        pdfCtx.beginPDFPage(nil)
        let page = try #require(PDFDocument(data: plainPDF)?.page(at: 0))
        page.draw(with: .mediaBox, to: pdfCtx)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        return encryptedData as Data
    }

    @Test func expenseDirectMemberBackfillKeepsDetachedExpenseVisibleAndDeletedWithMember() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()

        let exp = ExpenseRecord(encounter: nil, totalCents: 8800, member: mom)
        ctx.insert(exp)
        try ctx.save()

        #expect(exp.member?.id == mom.id, "ExpenseRecord init 应从 member 参数回填归属")
        #expect(ArchiveSummary.memberExpenses([exp], memberID: mom.id, memberEncounterIDs: []).count == 1)

        try repo.deleteMember(mom)
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).isEmpty, "删除成员时无就诊/单据的费用也不能残留成孤儿")
    }

    @Test func safeDeleteEncounterKeepsManualAndConfirmedRecordsVisibleAndDocumentsInInbox() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "人民医院", kind: .outpatient)
        ctx.insert(enc)
        let doc = try repo.ingest(data: png("enc-doc"), originalFileName: "a.png", mimeType: "image/png", member: mom)
        doc.encounter = enc
        let ind = try repo.findOrCreateIndicator(name: "空腹血糖")
        let manualObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 6.2, encounter: enc, sourceType: "manual", isConfirmed: true)
        let manualExp = ExpenseRecord(encounter: enc, totalCents: 5600, sourceType: "manual", isConfirmed: true)
        let manualMed = MedicationRecord(member: mom, drugName: "阿莫西林", encounter: enc, sourceType: "manual", isConfirmed: true)
        let docObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 5.8, document: doc, encounter: enc, sourceType: "rules", isConfirmed: true)
        ctx.insert(manualObs); ctx.insert(manualExp); ctx.insert(manualMed); ctx.insert(docObs)
        let tag = ConditionTag(name: "高血压")
        tag.encounterIDs = [enc.id]
        ctx.insert(tag)
        try ctx.save()
        let stored = doc.storedFileName

        try Persistence.transaction(ctx) { try repo.deleteEncounterDetachingRecords(enc) }

        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).isEmpty)
        #expect(doc.encounter == nil && !doc.isDeleted, "单据行保留回待整理")
        #expect(store.data(for: stored) != nil, "磁盘原件保留")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 2, "手工与单据派生指标全部保留")
        #expect(try ctx.fetch(FetchDescriptor<MedicationRecord>()).count == 1)
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).count == 1)
        for exp in try ctx.fetch(FetchDescriptor<ExpenseRecord>()) {
            #expect(exp.encounter == nil && exp.member?.id == mom.id && exp.isConfirmed)
        }
        #expect(ArchiveSummary.memberExpenses(try ctx.fetch(FetchDescriptor<ExpenseRecord>()), memberID: mom.id, memberEncounterIDs: []).count == 1, "解绑后的费用必须仍在成员费用页可见")
        #expect(tag.encounterIDs.isEmpty)
    }

    @Test func safeDeleteDocumentOnlyDeletesUnconfirmedDraftsAndRespectsOuterRollback() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()

        let doc = try repo.ingest(data: png("del-doc"), originalFileName: "b.png", mimeType: "image/png", member: mom)
        let ind = try repo.findOrCreateIndicator(name: "白细胞")
        let unconfirmed = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 99, document: doc, sourceType: "rules", isConfirmed: false)
        let confirmed = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 6.1, document: doc, sourceType: "rules", isConfirmed: true)
        let manualExp = ExpenseRecord(encounter: nil, totalCents: 3200, document: doc, sourceType: "manual_add", isConfirmed: true)
        ctx.insert(unconfirmed); ctx.insert(confirmed); ctx.insert(manualExp)
        try ctx.save()

        struct RollbackProbe: Error {}
        let rolledBack = Persistence.update(ctx) {
            try repo.deleteDocumentKeepingConfirmed(doc)
            throw RollbackProbe()
        }
        #expect(!rolledBack)
        #expect(!doc.isDeleted && store.data(for: doc.storedFileName) != nil, "外层回滚时 DB 与物理原件都必须恢复")

        try Persistence.transaction(ctx) { try repo.deleteDocumentKeepingConfirmed(doc) }
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).contains { $0.id == doc.id } == false)
        #expect(store.data(for: doc.storedFileName) == nil, "最外层提交后无引用原件物理删除")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).map(\.id) == [confirmed.id])
        let exps = try ctx.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(exps.count == 1 && exps[0].member?.id == mom.id && exps[0].document == nil)
        #expect(ArchiveSummary.memberExpenses(exps, memberID: mom.id, memberEncounterIDs: []).count == 1)
    }

    @Test func resumePendingDoesNotResetManualCompletedOrFailedExplicitlyAndResumesTruePending() async throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()

        let manualDone = try repo.ingest(data: png("manual-done"), originalFileName: "m1.png", mimeType: "image/png", member: mom)
        manualDone.isReady = true
        manualDone.ocrEngine = "failed"
        manualDone.recognitionError = nil
        let legacyFail = try repo.ingest(data: png("legacy-fail"), originalFileName: "m2.png", mimeType: "image/png", member: mom)
        legacyFail.isReady = false
        legacyFail.ocrEngine = "failed"
        legacyFail.recognitionError = nil
        let interrupted = try repo.ingest(data: png("interrupted"), originalFileName: "m3.png", mimeType: "image/png", member: mom)
        interrupted.isReady = false
        interrupted.ocrEngine = "none"
        interrupted.recognitionError = nil
        try ctx.save()

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
            func inc() { lock.lock(); value += 1; lock.unlock() }
        }
        let counter = CounterBox()
        DocumentIngestService.resumePending(context: ctx, store: store) { _, _ in
            counter.inc()
            return ("葡萄糖 5.5 mmol/L", "resume-test", [])
        }

        for _ in 0..<60 where !interrupted.isReady { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(interrupted.isReady, "真正中断的 pending 单据应在 resumePending 中自动续跑完成")
        #expect(interrupted.ocrText == "葡萄糖 5.5 mmol/L")
        #expect(counter.count == 1, "已完成手补和显式失败项均不应被自动重跑")
        #expect(manualDone.isReady && manualDone.ocrEngine == "failed", "已完成手补且 isReady=true 的单据不得被 oldFailures 打回")

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [legacyFail], isBatchImport: false))
        // legacyFail 当前已被 resumePending 标为显式失败（isReady=false, recognitionError 非空）
        #expect(legacyFail.isReady == false && legacyFail.recognitionError != nil)
        vm.enterManualEntry(context: ctx)
        #expect(legacyFail.isReady && legacyFail.recognitionError == nil && legacyFail.ocrEngine != "failed")
        DocumentIngestService.resumePending(context: ctx, store: store) { _, _ in
            counter.inc()
            return ("不应触发", "resume-test", [])
        }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(legacyFail.isReady, "手补完成后再次 resumePending 绝不能把单据打回识别未完成")
        #expect(counter.count == 1)
    }

    @Test func encryptedPDFCollisionKeepsDiskInvariantsAndSessionPlaintextWorksAcrossReentryAndReOCR() async throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        defer { /* session store cleaned per-id below */ }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()

        let enc = try makeEncryptedPDF(userPassword: "123456")
        let canonicalPlain = try #require(OCRService.unlockPDF(data: enc, password: "123456"))
        let docA = try repo.ingest(data: canonicalPlain, originalFileName: "已有明文.pdf", mimeType: "application/pdf", member: mom)
        let docB = try repo.ingest(data: enc, originalFileName: "加密副本.pdf", mimeType: "application/pdf", member: mom)
        try ctx.save()
        defer {
            UnlockedPDFSessionStore.remove(for: docB.id)
            UnlockedPDFSessionStore.remove(for: docA.id)
        }

        await #expect(throws: Error.self) {
            _ = try await DocumentIngestService.unlockStoredPDF(docB, password: "000000", store: store, context: ctx)
        }
        #expect(UnlockedPDFSessionStore.data(for: docB.id) == nil, "密码错误绝不能写入会话明文缓存")

        let deterministicUnlock: @Sendable (Data, String) -> Data? = { _, pwd in
            pwd == "123456" ? canonicalPlain : nil
        }
        let payload = try await DocumentIngestService.unlockStoredPDF(
            docB, password: "123456", store: store, context: ctx, unlockRunner: deterministicUnlock
        )
        #expect(!payload.replacedOriginal, "明文与已有 A 同哈希时应走会话缓存分支")
        #expect(docB.storedFileName != docA.storedFileName && docB.sha256 != docA.sha256)
        #expect(store.sha256(of: store.data(for: docB.storedFileName)!) == docB.sha256, "磁盘文件 sha256 与 doc.sha256 必须严格一致（备份导出强校验契约）")
        #expect(UnlockedPDFSessionStore.data(for: docB.id) == canonicalPlain)
        UnlockedPDFSessionStore.remove(for: docA.id)

        // 不传 payloadOverride：验证 recognizeExisting 自动读会话明文而不是误读磁盘密文把已解锁单据打回失败
        DocumentIngestService.recognizeExisting(docB, context: ctx, store: store, ocrRunner: { data, _ in
            #expect(data.count == canonicalPlain.count)
            return ("葡萄糖 5.6 mmol/L", "session-test", [])
        })
        for _ in 0..<60 where !docB.isReady { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(docB.isReady && docB.ocrEngine == "session-test" && docB.recognitionError == nil)
    }

    @Test func sessionPlaintextStoreIsBoundedToCapacityAndMimeNormalizerIsHonest() throws {
        var ids: [UUID] = []
        for i in 0..<6 {
            let id = UUID()
            ids.append(id)
            UnlockedPDFSessionStore.put(Data("doc-\(i)".utf8), for: id)
        }
        defer { ids.forEach { UnlockedPDFSessionStore.remove(for: $0) } }
        #expect(UnlockedPDFSessionStore.data(for: ids[0]) == nil, "超过容量 4 后最早项应被淘汰防内存膨胀")
        #expect(UnlockedPDFSessionStore.data(for: ids[5]) == Data("doc-5".utf8))

        let goodPNG = png("good")
        let ok = try #require(ImportImageNormalizer.prepare(data: goodPNG, originalName: "报告.PNG"))
        #expect(ok.mime == "image/jpeg" && ok.name.hasSuffix(".jpg") && UIImage(data: ok.data) != nil)

        let garbage = Data("这不是任何图片字节，只是一段损坏文本".utf8)
        #expect(ImportImageNormalizer.prepare(data: garbage, originalName: "坏文件.heic") == nil, "损坏文件绝不能以 image/jpeg 谎标入库")
        #expect(ImportImageNormalizer.mimeType(forExtension: "heif") == "image/heic")
        #expect(ImportImageNormalizer.mimeType(forExtension: "PNG") == "image/png")
    }

    @Test func sandboxInboxCopyDetectionRejectsTraversalAndOrUnmatchableStable() {
        let docs = URL(fileURLWithPath: "/tmp/lma-test-documents", isDirectory: true)
        #expect(OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Inbox/a.pdf"), documentsDirectory: docs))
        #expect(!OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Inbox/../secret.pdf"), documentsDirectory: docs))
        #expect(!OpenURLRouting.isSandboxInboxCopy(docs.appendingPathComponent("Originals/a.pdf"), documentsDirectory: docs))
        let nilID: UUID? = nil
        #expect(nilID.orUnmatchable == nilID.orUnmatchable, "orUnmatchable 必须是固定哨兵而不是每次随机新 UUID")
    }
}

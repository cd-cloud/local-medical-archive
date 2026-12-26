import Darwin
import Foundation
import PDFKit
import SwiftData
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import MedArchive

/// Goal 模式专业 QA 深查测试：事务回滚、跨成员隔离、草稿保护、搜索/命名边界与伪随机不变量。
@MainActor
struct DeepQATests {
    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(max(1, upper))) }
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempStore() -> (DocumentStore, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-dqa-\(UUID().uuidString)", isDirectory: true)
        return (DocumentStore(originalsDirectory: dir), { try? FileManager.default.removeItem(at: dir) })
    }

    private func tinyPNG(_ tag: String) -> Data {
        var h: UInt64 = 1469598103934665603
        for b in tag.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        var png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 80)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 64, height: 80))
            for bit in 0..<24 where (h >> UInt64(bit)) & 1 == 1 {
                UIColor(red: CGFloat((bit * 37) % 255) / 255.0, green: 0.2, blue: 0.4, alpha: 1).setFill()
                UIRectFill(CGRect(x: 4 + (bit % 6) * 9, y: 8 + (bit / 6) * 16, width: 8, height: 12))
            }
        }.pngData()!
        // 仅画低 24 位在 1200 张批量 fuzz 下存在 ~4.3% 生日碰撞导致 sha256 撞重：尾部附全量 64 位哈希保证字节唯一且不影响解码显示
        withUnsafeBytes(of: h.bigEndian) { png.append(contentsOf: $0) }
        return png
    }

    @Test func reviewDraftTitleThenMetaSheetSaveMustNotBeOverwrittenByStaleDraft() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let repo = ArchiveRepository(context: ctx)
        let doc = try repo.ingest(data: tinyPNG("title-draft"), originalFileName: "t.png", mimeType: "image/png", member: member)
        doc.isReady = true
        try repo.saveCandidates([ParsedCandidate(kind: .documentType, provider: "rules", documentType: "lab_report")], on: doc)
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: true))
        vm.loadCandidates(context: ctx)
        vm.updateDraftTitle("核对框里未保存的草稿")
        // 复现视图原打开方式：直接置 showDocMetaEdit，再走元数据表单保存
        #expect(vm.openDocMetaEdit(context: ctx))

        // 元数据表单保存另一个名字并关闭（视图 onDismiss 调 loadCandidates）
        try repo.renameDocument(doc, customTitle: "表单里保存的新名")
        vm.loadCandidates(context: ctx)
        #expect(vm.draftTitle == "表单里保存的新名", "元数据表单保存后核对框应同步新标题，实际 \(vm.draftTitle)")
        #expect(vm.saveDraftTitleIfNeeded(context: ctx))
        #expect(doc.title == "表单里保存的新名", "后续确认绝不能把旧草稿覆盖回表单保存的新标题")
    }

    @Test func reviewSessionDetectsMemberTransferSoViewCanDismissInsteadOfMixingMembers() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let doc = try repo.ingest(data: tinyPNG("transfer"), originalFileName: "tr.png", mimeType: "image/png", member: mom)
        doc.isReady = true
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: true))
        #expect(vm.sessionMemberID == mom.id)
        #expect(!vm.shouldDismissAfterMetaEdit())

        try repo.reassignDocument(doc, to: dad)
        #expect(vm.shouldDismissAfterMetaEdit(), "单据被转到其他成员后应关闭原批次核对，避免跨成员混批继续确认/归档")
    }

    @Test func searchEngineDeduplicatesRepeatedDocumentIDsAndOtherResultIDs() {
        let id = UUID(), obsID = UUID()
        let snapshot = GlobalSearchSnapshot(
            documents: [
                .init(id: id, title: "血常规", hospital: "A院", ocrText: "血常规"),
                .init(id: id, title: "血常规重复项", hospital: "A院", ocrText: "血常规"),
            ],
            observations: [
                .init(id: obsID, indicatorName: "血糖", aliasText: "", valueText: "5.5", hospitalOrLab: nil),
                .init(id: obsID, indicatorName: "血糖", aliasText: "", valueText: "5.5", hospitalOrLab: nil),
            ]
        )
        let r = GlobalSearchEngine.search(snapshot, query: "血常规")
        #expect(r.documentIDs == [id], "重复快照 ID 必须去重，防止 SwiftUI ForEach 重复 ID")
        let r2 = GlobalSearchEngine.search(snapshot, query: "血糖")
        #expect(r2.observationIDs == [obsID])
    }

    @Test func attachGroupsWithOverlappingDocIDsRollsBackCompletely() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let d1 = try repo.ingest(data: tinyPNG("ov1"), originalFileName: "ov1.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("ov2"), originalFileName: "ov2.png", mimeType: "image/png", member: mom)
        try ctx.save()

        let groups = [
            ClusterAttachItem(documentIDs: [d1.id, d2.id], existingEncounterID: nil, date: nil, hospital: "甲院", diagnosis: nil),
            ClusterAttachItem(documentIDs: [d1.id], existingEncounterID: nil, date: nil, hospital: "乙院", diagnosis: nil),
        ]
        #expect(throws: RepositoryError.self) {
            _ = try repo.attachGroupsAtomically(groups: groups, memberID: mom.id)
        }
        #expect(d1.encounter == nil && d2.encounter == nil)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).isEmpty, "重叠文件导致第二组失败时，第一组新建就诊也必须回滚")
    }

    @Test func unreadyDocGroupArchivedBeforeOCRFinishesKeepsEncounterWhenOCRWritesBack() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let doc = try repo.ingest(data: tinyPNG("ocr-later"), originalFileName: "ocr.png", mimeType: "image/png", member: mom)
        doc.isReady = false
        doc.documentDate = ArchiveRepository.parseISODate("2026-12-10")
        doc.hospital = "市一医院"
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: true))
        let completion = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
        let encID = try #require(doc.encounter?.id)
        #expect(completion.archivedCount == 1)

        // 模拟 OCR 后台完成回写（与 DocumentIngestService 同一写法）
        try Persistence.transaction(ctx) {
            doc.ocrText = "市一医院 报告日期 2026-12-10\n空腹血糖 5.5"
            doc.isReady = true
            try ArchiveRepository(context: ctx).saveCandidates([
                ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L"),
            ], on: doc)
        }
        #expect(doc.encounter?.id == encID, "先归档后完成 OCR 不得把文件从就诊里冲掉")
        #expect(doc.confirmedIndices.isEmpty, "OCR 回写候选后仍应保持未确认，等用户核对")
    }

    @Test nonisolated func fuzzTokenizeSearchPlannerAndShareNamingInvariants() {
        var rng = SplitMix64(state: 0x5EED_2026_1222)
        let alphabet: [Character] = Array("月日号血常规糖内分眼科泌外医院市诊报告单据病名0123456789-/:.,，、 \n😀abcXYZ\"\\<>|.")
        let depts = ["内分泌科", "眼科", "呼吸内科", "骨科", "心内科"]

        for iter in 0..<3000 {
            let len = rng.int(iter % 7 == 0 ? 80 : 18)
            var q = ""
            for _ in 0..<len { q.append(alphabet[rng.int(alphabet.count)]) }
            if iter % 5 == 0 { q = depts[rng.int(depts.count)] + q }
            if iter % 6 == 0 { q = "\(rng.int(14))月" + q }

            let tokens = GlobalSearchEngine.tokenize(q)
            #expect(tokens.allSatisfy { !$0.isEmpty }, "tokenize 不得产生空 token")

            var snap = GlobalSearchSnapshot()
            let docCount = rng.int(8)
            var docs: [GlobalSearchSnapshot.DocumentItem] = []
            for i in 0..<docCount {
                // 故意注入重复 id（最后插入重复）测试去重健壮性
                let did = i == docCount - 1 && !docs.isEmpty && rng.int(3) == 0 ? docs[0].id : UUID()
                docs.append(.init(
                    id: did, title: "报告\(rng.int(5))", hospital: rng.int(2) == 0 ? "市一医院" : nil,
                    ocrText: rng.int(2) == 0 ? "血常规 葡萄糖 5.5" : nil,
                    documentDate: rng.int(3) == 0 ? "2026-03-18" : "bad-date",
                    createdAt: "2026-05-01 09:00", kindRaw: "lab_report", kindLabel: "检验报告",
                    encounterDate: "2026-03-20", encounterHospital: "市一医院",
                    originalFileName: "原单\(i).pdf", encounterDepartment: "内分泌科"
                ))
            }
            snap.documents = docs
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs.count == Set(r.documentIDs).count, "任何随机查询下结果 documentIDs 不得有重复 UUID")

            // 分享命名：绝不包含路径分隔符、绝不以点开头的隐藏文件、大小写不敏感唯一
            let names = ShareFileNaming.uniqueFileNames(
                titles: docs.map { q.isEmpty ? "../\( $0.title )" : q },
                extensions: docs.map { _ in rng.int(2) == 0 ? "pdf" : "png" }
            )
            for name in names {
                #expect(!name.contains("/") && !name.contains("\\") && !name.hasPrefix("."), "外发文件名不得含路径分隔符或隐藏前缀：\(name)")
            }
            #expect(Set(names.map { $0.lowercased() }).count == names.count)

            _ = depts.count
        }
    }

    @Test func fuzzSimilarSelectionAlwaysSupersetAndWithinPool() throws {
        var rng = SplitMix64(state: 0xBEEF_1234)
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)

        for _ in 0..<60 {
            var pool: [MedicalDocument] = []
            for i in 0..<20 {
                let dISO = rng.int(3) == 0 ? nil : "2026-1\(rng.int(3))-0\(rng.int(8) + 1)"
                let hosp: String? = ["市一医院", "中医院", nil][rng.int(3)]
                let doc = try repo.ingest(data: tinyPNG("\(UUID().uuidString)-\(UUID().uuidString)-\(i)"), originalFileName: "f\(i)-\(UUID().uuidString).png", mimeType: "image/png", member: mom)
                doc.documentDate = dISO.flatMap(ArchiveRepository.parseISODate)
                doc.hospital = hosp
                pool.append(doc)
            }
            let selected = Set(pool.filter { _ in rng.int(3) == 0 }.map(\.id))
            let out = ReviewArchivePlanner.similarSelectionIDs(selectedIDs: selected, in: pool)
            #expect(selected.isSubset(of: out), "同组扩展必须保留原已选集合")
            #expect(out.isSubset(of: Set(pool.map(\.id))), "同组扩展不得超出传入单据池")
        }
    }

    private enum ProbeError: Error { case boom }

    private actor OCRWritebackGate {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { cont in
                if isOpen { cont.resume() } else { waiter = cont }
            }
        }
        func release() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    @Test func nestedPersistenceUpdateFailureRollsBackWholeOuterTransaction() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "原标题", storedFileName: "n1.png", originalFileName: "n1.png", mimeType: "image/png", sha256: UUID().uuidString)
        ctx.insert(doc)
        try ctx.save()

        let outerOK = Persistence.update(ctx) {
            ctx.insert(FamilyMember(displayName: "外层新成员"))
            let innerOK = Persistence.update(ctx) {
                doc.title = "内层失败脏写"
                doc.hospital = "内层脏医院"
                ctx.insert(FamilyMember(displayName: "内层脏成员"))
                throw ProbeError.boom
            }
            // 即使外层忽略内层返回的 false 继续返回，整笔事务也必须因内层失败而拒绝提交
            #expect(!innerOK)
        }
        #expect(!outerOK, "内层吞错失败也必须让最外层整体失败，不得部分提交")
        let freshDoc = try ctx.fetch(FetchDescriptor<MedicalDocument>()).first
        #expect(freshDoc?.title == "原标题", "整笔回滚后原标题必须保留，实际 \(freshDoc?.title ?? "nil")")
        #expect(freshDoc?.hospital == nil)
        let names = try ctx.fetch(FetchDescriptor<FamilyMember>()).map(\.displayName).sorted()
        #expect(names == ["妈妈"], "外层与内层插入的成员在失败事务后都不应落库，实际 \(names)")
        #expect(!ctx.hasChanges)
    }

    @Test func nestedPersistenceTransactionFailureRollsBackOuterEditsCleanly() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈", notes: "原备注")
        ctx.insert(member)
        let doc = MedicalDocument(member: member, title: "原标题", storedFileName: "n2.png", originalFileName: "n2.png", mimeType: "image/png", sha256: UUID().uuidString)
        ctx.insert(doc)
        try ctx.save()

        let outerOK = Persistence.update(ctx) {
            member.notes = "外层合法备注"
            _ = Persistence.update(ctx) {
                doc.title = "内层又脏写"
                throw ProbeError.boom
            }
        }
        #expect(!outerOK)
        let freshMember = try ctx.fetch(FetchDescriptor<FamilyMember>()).first
        let freshDoc = try ctx.fetch(FetchDescriptor<MedicalDocument>()).first
        #expect(freshMember?.notes == "原备注", "内层失败整笔回滚后不得残留外层部分修改，实际 \(String(describing: freshMember?.notes))")
        #expect(freshDoc?.title == "原标题")
        #expect(!ctx.hasChanges)
    }

    @Test func nestedSuccessSavesOnceAtOutermostOnly() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let member = FamilyMember(displayName: "妈妈")
        ctx.insert(member)
        try ctx.save()

        let saveCounter = SaveCounter()
        let token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: ctx, queue: nil) { _ in
            saveCounter.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let ok = Persistence.update(ctx) {
            member.notes = "第一层"
            try Persistence.transaction(ctx) {
                member.displayName = "内层成功"
                try Persistence.transaction(ctx) {
                    member.birthYear = 1962
                }
            }
        }
        #expect(ok)
        #expect(saveCounter.value == 1, "三层嵌套成功事务只应在最外层 save 一次，实际 \(saveCounter.value) 次")
        let fetched = try ctx.fetch(FetchDescriptor<FamilyMember>()).first
        #expect(fetched?.displayName == "内层成功" && fetched?.notes == "第一层" && fetched?.birthYear == 1962)
    }

    private final class SaveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func increment() { lock.lock(); count += 1; lock.unlock() }
    }

    @Test func failedUpdateDoesNotRollbackUnrelatedUnsavedForegroundPropertyEdits() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let foreground = FamilyMember(displayName: "前台表单", notes: "已保存初始值")
        ctx.insert(foreground)
        try ctx.save()

        // 前台表单直接改模型属性但尚未保存（纯属性修改，无 inserted/deleted）
        foreground.notes = "前台正在输入的新备注"
        #expect(ctx.hasChanges)

        let ok = Persistence.update(ctx) {
            contextInsertDirty(ctx)
            throw ProbeError.boom
        }
        #expect(!ok)
        let fetchedForeground = try #require(try ctx.fetch(FetchDescriptor<FamilyMember>()).first { $0.displayName == "前台表单" })
        #expect(fetchedForeground.notes == "前台正在输入的新备注", "失败操作不得用全局 rollback 抹掉另一表单的未保存属性输入，实际 \(String(describing: fetchedForeground.notes))")
        #expect(!ctx.insertedModelsArray.contains { ($0 as? FamilyMember)?.displayName == "失败脏插入" && !$0.isDeleted })
        let fetchedAll = try ctx.fetch(FetchDescriptor<FamilyMember>())
        #expect(!fetchedAll.contains { $0.displayName == "失败脏插入" })
    }

    private func contextInsertDirty(_ ctx: ModelContext) {
        ctx.insert(FamilyMember(displayName: "失败脏插入"))
    }

    @Test func documentMetaEditTransferAndLongNameMustBeAtomic() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let day = ArchiveRepository.parseISODate("2026-12-10")!
        let enc = Encounter(member: mom, encounterDate: day, hospital: "市一医院", department: "内科")
        ctx.insert(enc)
        let doc = MedicalDocument(member: mom, title: "血常规", storedFileName: "meta1.png", originalFileName: "meta1.png", mimeType: "image/png", sha256: UUID().uuidString)
        doc.documentDate = day
        doc.hospital = "市一医院"
        doc.encounter = enc
        ctx.insert(doc)
        try ctx.save()

        let longName = String(repeating: "超", count: 61)
        let ok = Persistence.update(ctx) {
            let repo = ArchiveRepository(context: ctx)
            try repo.reassignDocument(doc, to: dad)
            try repo.updateDocumentMetadata(doc, date: day, hospital: "新医院", kind: nil, clearDate: false, clearHospital: false)
            try repo.renameDocument(doc, customTitle: longName)
        }
        #expect(!ok)
        let fetched = try ctx.fetch(FetchDescriptor<MedicalDocument>()).first
        #expect(fetched?.member?.id == mom.id, "保存整体失败提示已撤回时，单据绝不能已被转到爸爸名下，实际 \(fetched?.member?.displayName ?? "nil")")
        #expect(fetched?.encounter?.id == enc.id, "失败回滚后原就诊归属也必须保留")
        #expect(fetched?.hospital == "市一医院")
        #expect(fetched?.title == "血常规")
        #expect(!ctx.hasChanges)
    }

    @Test func batchKindUpdateRollsBackAllDocsIfOneFails() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let d1 = try repo.ingest(data: tinyPNG("bk1"), originalFileName: "bk1.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("bk2"), originalFileName: "bk2.png", mimeType: "image/png", member: mom)
        d1.kind = .labReport
        d2.kind = .prescription
        try ctx.save()

        // 复刻批量改类型循环 + 第二张模拟异常（先插入冲突或直接抛错）：验证嵌套合并后整批回滚
        let ok = Persistence.update(ctx) {
            for (idx, doc) in [d1, d2].enumerated() {
                try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: doc.hospital, kind: .imagingReport)
                if idx == 1 { throw ProbeError.boom }
            }
        }
        #expect(!ok)
        let docs = try ctx.fetch(FetchDescriptor<MedicalDocument>()).sorted { $0.originalFileName < $1.originalFileName }
        #expect(docs.map { $0.kind } == [.labReport, .prescription], "批量改类型中途失败必须整批撤回，不能只改一半，实际 \(docs.map { String(describing: $0.kind) })")
        #expect(!ctx.hasChanges)
    }

    private func currentPhysFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    @Test func physicalOriginalDeletedOnlyAfterCommitNotOnOuterRollback() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)

        let d1 = try repo.ingest(data: tinyPNG("orig-lifecycle"), originalFileName: "s1.png", mimeType: "image/png", member: mom)
        let d1ID = d1.id
        try ctx.save()
        let stored = d1.storedFileName

        // 1) 外层事务回滚：删 d1 被撤回，DB 记录与物理原件都必须保留
        #expect(!Persistence.update(ctx) {
            try repo.deleteDocument(d1)
            throw ProbeError.boom
        })
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).contains { $0.id == d1ID })
        #expect(store.data(for: stored) != nil, "外层回滚后原件必须仍在磁盘")

        // 2) 正常提交删除：DB 记录删除，afterCommit 也必须真正清理无引用原件（防漏删泄漏）
        let liveD1 = try #require(try ctx.fetch(FetchDescriptor<MedicalDocument>()).first { $0.id == d1ID })
        try repo.deleteDocument(liveD1)
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(store.data(for: stored) == nil, "正常提交删除后应通过 afterCommit 清理无引用原件")
    }

    @Test func mergeWithPreviousRejectsMixingArchivedAndInboxDocs() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "市一医院")
        ctx.insert(enc)
        let d1 = try repo.ingest(data: tinyPNG("mx-p1"), originalFileName: "m1.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("mx-p2"), originalFileName: "m2.png", mimeType: "image/png", member: mom)
        d1.isReady = true; d2.isReady = true
        d1.encounter = enc // 上一张已归档到就诊
        d2.encounter = nil // 当前张仍在待整理
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2], isBatchImport: true))
        vm.currentIndex = 1
        #expect(!vm.canMergeWithPrevious, "上一张已归档、当前张待整理时不得直接提供合并上一张（会静默改变归属）")
        #expect(throws: RepositoryError.self) { try repo.mergeDocument(d2, into: d1) }
        #expect(d2.encounter == nil, "失败的合并不应把待整理单据悄悄塞进已归档就诊")
        #expect(d1.encounter?.id == enc.id)

        // 两张都待整理（同为 nil）仍允许合并
        let d3 = try repo.ingest(data: tinyPNG("mx-p3"), originalFileName: "m3.png", mimeType: "image/png", member: mom)
        d3.isReady = true
        try ctx.save()
        let vm2 = DocumentReviewViewModel(session: ReviewSession(docs: [d2, d3], isBatchImport: true))
        vm2.currentIndex = 1
        #expect(vm2.canMergeWithPrevious, "两张都未归档时应允许合并上一张")
    }

    @Test func deleteInsideOuterFailingTransactionMustNotDeletePhysicalOriginal() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let d1 = try repo.ingest(data: tinyPNG("del-outer"), originalFileName: "del.png", mimeType: "image/png", member: mom)
        try ctx.save()
        let stored = d1.storedFileName

        // 外层复合操作：先删 d1，后续步骤失败整笔回滚
        let ok = Persistence.update(ctx) {
            try repo.deleteDocument(d1)
            throw ProbeError.boom
        }
        #expect(!ok)
        let alive = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        #expect(alive.contains { $0.id == d1.id }, "外层回滚后 d1 的数据库记录应恢复")
        #expect(store.data(for: stored) != nil, "外层回滚恢复了 DB 记录，原件文件也必须仍在磁盘上，绝不能提前物理删除")
    }

    @Test func mergeInsideOuterFailingTransactionKeepsSourceOriginal() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let d1 = try repo.ingest(data: tinyPNG("mrg-outer-1"), originalFileName: "a.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("mrg-outer-2"), originalFileName: "b.png", mimeType: "image/png", member: mom)
        d1.isReady = true; d2.isReady = true
        try ctx.save()
        let s1 = d1.storedFileName, s2 = d2.storedFileName

        let ok = Persistence.update(ctx) {
            try repo.mergeDocument(d2, into: d1)
            throw ProbeError.boom
        }
        #expect(!ok)
        let alive = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        #expect(alive.count == 2, "外层回滚后两张单据记录都应存在")
        #expect(store.data(for: s1) != nil && store.data(for: s2) != nil, "外层回滚后两张原始文件都必须仍在磁盘上")
    }

    @Test func pdfAssemblerExifOrientationAndLargeBatchMemoryFootprint() throws {
        // 1) EXIF orientation = 6（右转 90°，竖拍照片常见）合成后页面应为竖向
        let rawLandscape = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 400, height: 200))
            UIColor.black.setFill(); UIRectFill(CGRect(x: 20, y: 20, width: 60, height: 160))
        }.cgImage!
        let exifData = NSMutableData()
        let dest = CGImageDestinationCreateWithData(exifData as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, rawLandscape, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let rotatedPDFData = try ScannedPDFAssembler.combineDocumentsThrowing([(exifData as Data, "image/jpeg")])
        let rotatedPDF = try #require(PDFDocument(data: rotatedPDFData))
        let bounds = rotatedPDF.page(at: 0)!.bounds(for: .mediaBox)
        print("EXIF page bounds: \(bounds)")
        #expect(bounds.height > bounds.width, "EXIF 方向 6 的照片合成 PDF 后应为竖版页面，实际 \(bounds)")

        // 2) 20 张 3000×4000 高清照片合并的驻留内存增量
        let big = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 4000)).image { ctx in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 3000, height: 4000))
            UIColor.darkGray.setFill()
            for i in 0..<60 { UIRectFill(CGRect(x: 100, y: CGFloat(60 + i * 62), width: 2600, height: 24)) }
        }
        let jpeg = big.jpegData(compressionQuality: 0.85)!
        let payloads = Array(repeating: (data: jpeg, mimeType: "image/jpeg"), count: 20)
        // 进程级 phys_footprint 在 Swift Testing 并行执行时会被同进程其他测试（如 256MB 加密备份测试）污染，
        // 因此仅作诊断记录；硬门禁改用确定性的输出规模断言：20 张 12MP 位图若未压缩/驻留原始位图将达数百 MB，
        // 逐页压缩合成 PDF 实测约 2.7MB（阈值 15MB 留足余量），且 20 页全部齐全、首页可渲染。
        let before = currentPhysFootprintMB()
        let out = try ScannedPDFAssembler.combineDocumentsThrowing(payloads)
        let after = currentPhysFootprintMB()
        let outPDF = try #require(PDFDocument(data: out))
        #expect(outPDF.pageCount == 20)
        #expect(out.count < 15_000_000, "20 页大图合并 PDF 应保持紧凑压缩体积（<15MB），实际 \(out.count) 字节")
        let delta = after - before
        print("PDF_FOOTPRINT_INFO 20x12MP before=\(String(format: "%.1f", before))MB after=\(String(format: "%.1f", after))MB deltaInfo=\(String(format: "%.1f", delta))MB outBytes=\(out.count)")
        #expect(outPDF.page(at: 0)?.thumbnail(of: CGSize(width: 300, height: 400), for: .mediaBox) != nil)
    }


    @Test func undoPromptIsIdempotentSkipsMovedDocsAndPreservesConfirmedRecords() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let day = Date()
        let encA = Encounter(member: mom, encounterDate: day, hospital: "甲院")
        let encB = Encounter(member: mom, encounterDate: day, hospital: "乙院")
        ctx.insert(encA); ctx.insert(encB)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let d1 = try repo.ingest(data: tinyPNG("undo-1"), originalFileName: "u1.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("undo-2"), originalFileName: "u2.png", mimeType: "image/png", member: mom)
        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖")
        ctx.insert(ind)
        let obs1 = ObservationRecord(member: mom, indicator: ind, observedAt: day, valueNumeric: 5.6, unit: "mmol/L", document: d1, isConfirmed: true)
        let obs2 = ObservationRecord(member: mom, indicator: ind, observedAt: day, valueNumeric: 6.1, unit: "mmol/L", document: d2, isConfirmed: true)
        ctx.insert(obs1); ctx.insert(obs2)
        try ctx.save()

        let receipt = try repo.attachDocuments(documentIDs: [d1.id, d2.id], memberID: mom.id, toEncounterID: encA.id)
        #expect(d1.encounter?.id == encA.id && d2.encounter?.id == encA.id)
        #expect(obs1.encounter?.id == encA.id && obs2.encounter?.id == encA.id)

        // 用户在撤销前手动把 d2 移到了另一次就诊 encB
        d2.encounter = encB
        try ctx.save()

        let state = AppState()
        state.selectedMemberID = mom.id
        let prompt = UndoAttachmentPrompt(message: "test", receipt: receipt, generation: state.attachmentGeneration)

        let first = AttachmentActions.undo(prompt, context: ctx, state: state)
        #expect(first == 1, "只应撤回仍在原就诊的 d1，实际 \(first)")
        #expect(d1.encounter == nil)
        #expect(d2.encounter?.id == encB.id, "用户已手动移到其他就诊的 d2 绝不能被旧回执强行拽回待整理")
        let obsAfter = try ctx.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obsAfter.count == 2, "撤销只解除就诊关联，不删除指标记录")
        #expect(obsAfter.allSatisfy { $0.isConfirmed }, "撤销后指标保持已确认状态")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 2, "新建/目标就诊在撤销后保留不删除")

        let second = AttachmentActions.undo(prompt, context: ctx, state: state)
        #expect(second == 0, "同一回执第二次撤销必须幂等返回 0")
        #expect(d2.encounter?.id == encB.id)

        // 切到其他成员后撤销被拒绝
        let receipt2 = try repo.attachDocuments(documentIDs: [d1.id], memberID: mom.id, toEncounterID: encA.id)
        state.selectedMemberID = dad.id
        let prompt2 = UndoAttachmentPrompt(message: "test2", receipt: receipt2, generation: 99)
        #expect(AttachmentActions.undo(prompt2, context: ctx, state: state) == 0)
        #expect(d1.encounter?.id == encA.id, "切换到爸爸视图时绝不能撤掉妈妈就诊里的文件")
    }

    @Test func mixedMemberBatchClusterArchiveNeverTouchesOtherMembersFiles() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let dMom = try repo.ingest(data: tinyPNG("mm-mom"), originalFileName: "mom.png", mimeType: "image/png", member: mom)
        let dDad = try repo.ingest(data: tinyPNG("mm-dad"), originalFileName: "dad.png", mimeType: "image/png", member: dad)
        let day = ArchiveRepository.parseISODate("2026-12-11")
        for d in [dMom, dDad] {
            d.documentDate = day
            d.hospital = "市一医院"
        }
        try ctx.save()

        // 防御性测试：即使外部传入了跨成员混合 session，也只能归档会话主成员（首个成员）的文件，另一成员原样保留
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [dMom, dDad], isBatchImport: true))
        let completion = try #require(vm.confirmAndArchiveByClusters(context: ctx, onMessage: { _ in }))
        #expect(completion.archivedCount == 1)
        #expect(dMom.encounter != nil && dMom.encounter?.member?.id == mom.id)
        #expect(dDad.encounter == nil, "混批中其他成员的单据绝不能被挂到当前成员的就诊下")
        #expect(dDad.member?.id == dad.id)
        #expect(completion.keptInInboxCount == 1, "未归档的另一成员单据必须计入待整理份数，不能从完成提示里凭空消失")
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1, "不得为其他成员单据创建任何就诊")
    }

    @Test func mergeSelectedDocumentsIsIdempotentAndRejectsStaleIDs() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let d1 = try repo.ingest(data: tinyPNG("ms-1"), originalFileName: "ms1.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: tinyPNG("ms-2"), originalFileName: "ms2.png", mimeType: "image/png", member: mom)
        let d3 = try repo.ingest(data: tinyPNG("ms-3"), originalFileName: "ms3.png", mimeType: "image/png", member: mom)
        for d in [d1, d2, d3] { d.isReady = true }
        try ctx.save()

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [d1, d2, d3], isBatchImport: true))
        vm.loadCandidates(context: ctx)
        #expect(vm.mergeSelectedDocuments(ids: [d1.id, d2.id], context: ctx, documentStore: store, onToast: { _ in }))
        #expect(vm.deletedIDs.contains(d2.id))
        #expect(PDFDocument(data: store.data(for: d1.storedFileName)!)?.pageCount == 2)

        // 重复提交相同 ID（含已删除的 d2）不得再次合并或崩溃
        #expect(!vm.mergeSelectedDocuments(ids: [d1.id, d2.id], context: ctx, documentStore: store, onToast: { _ in }))
        #expect(PDFDocument(data: store.data(for: d1.storedFileName)!)?.pageCount == 2, "过期 ID 重复提交不得改变目标 PDF 页数")
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).count == 2, "库里应只剩合并后的 d1 与未参与合并的 d3")
    }


    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return _value }
        func set() { lock.lock(); _value = true; lock.unlock() }
    }

    private func multiShareTempDirNames() -> Set<String> {
        let tmp = FileManager.default.temporaryDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        return Set(contents.filter { $0.hasPrefix("Share-Multi-") })
    }

    @Test func shareBatchStreamingPrepareIsAtomicAndLeavesZeroTempDirsOnFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-share-store-\(UUID().uuidString)", isDirectory: true)
        let store = DocumentStore(originalsDirectory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        let d1 = Data("report-one".utf8), d2 = Data("report-two".utf8), d3 = Data("report-three".utf8)
        let s1 = try store.save(data: d1, originalFileName: "a.png").storedFileName
        let s2 = try store.save(data: d2, originalFileName: "b.png").storedFileName
        let s3 = try store.save(data: d3, originalFileName: "c.pdf").storedFileName

        let beforeDirs = multiShareTempDirNames()
        // 1) 中间一份不可读 + 最后一份也不存在：应列出全部不可读项，且不残留任何 Share-Multi 目录
        let bad = ShareTempFileStore.prepareBatchFromStore(items: [
            (stored: s1, displayTitle: "血常规", fileName: "血常规.png"),
            (stored: "missing-1.png", displayTitle: "缺失一", fileName: "缺失一.png"),
            (stored: s2, displayTitle: "尿常规", fileName: "尿常规.png"),
            (stored: "missing-2.pdf", displayTitle: "缺失二", fileName: "缺失二.pdf"),
        ], store: store)
        #expect(bad.urls == nil && bad.dir == nil && !bad.cancelled)
        #expect(bad.failures.count == 2, "应一次性列出全部不可读文件，实际 \(bad.failures)")
        #expect(bad.failures[0].contains("缺失一") && bad.failures[1].contains("缺失二"))
        #expect(multiShareTempDirNames() == beforeDirs, "失败清理后绝不能残留半套 Share-Multi 临时目录")

        // 2) 全部可读：按指定外发名完整写出且内容逐字节一致
        let good = ShareTempFileStore.prepareBatchFromStore(items: [
            (stored: s1, displayTitle: "血常规", fileName: "血常规.png"),
            (stored: s2, displayTitle: "尿常规", fileName: "尿常规.png"),
            (stored: s3, displayTitle: "费用清单", fileName: "费用清单.pdf"),
        ], store: store)
        defer { ShareTempFileStore.remove(directory: good.dir) }
        let urls = try #require(good.urls)
        let goodDir = try #require(good.dir)
        #expect(urls.count == 3 && good.failures.isEmpty)
        #expect(urls.map { $0.lastPathComponent } == ["血常规.png", "尿常规.png", "费用清单.pdf"])
        let b0 = try Data(contentsOf: urls[0])
        let b1 = try Data(contentsOf: urls[1])
        let b2 = try Data(contentsOf: urls[2])
        #expect(b0 == d1 && b1 == d2 && b2 == d3)
        ShareTempFileStore.remove(directory: goodDir)
        #expect(multiShareTempDirNames() == beforeDirs)
    }

    @Test func shareBatchStreamingPrepareHonorsCancellationMidway() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-share-cancel-\(UUID().uuidString)", isDirectory: true)
        let store = DocumentStore(originalsDirectory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = Data(repeating: 0xAB, count: 4096)
        let saved = try store.save(data: data, originalFileName: "big.png").storedFileName

        let beforeDirs = multiShareTempDirNames()
        let checks = CancelFlag()
        let counter = SaveCounter()
        let items = (0..<10).map { idx in (stored: saved, displayTitle: "单\(idx)", fileName: "单\(idx).png") }
        let result = ShareTempFileStore.prepareBatchFromStore(items: items, store: store) {
            counter.increment()
            if counter.value >= 3 { checks.set() }
            return checks.value
        }
        #expect(result.cancelled && result.urls == nil && result.dir == nil)
        #expect(multiShareTempDirNames() == beforeDirs, "取消准备后临时目录必须立即整体删除，不残留磁盘文件")
    }

    @Test nonisolated func fuzzSearchAndFilterAlgebraicInvariants() {
        var rng = SplitMix64(state: 0xA1B2_C3D4_2026)
        let queryAtoms = ["血常规", "血糖", "市一医院", "中医院", "3月", "4月", "2026-03", "内分泌科", "发票", "葡萄糖", "尿常规"]
        let titles = ["血常规报告", "空腹葡萄糖测定", "尿常规分析", "收费发票", "内分泌复查", "普通病历"]
        let hosps: [String?] = ["市一医院", "中医院", "市一医院东院", nil]
        let kinds: [String?] = ["lab_report", "invoice", "outpatient_record", nil]

        for _ in 0..<400 {
            let nDocs = 4 + rng.int(20)
            var docs: [GlobalSearchSnapshot.DocumentItem] = []
            for i in 0..<nDocs {
                let month = 3 + rng.int(2)
                let day = 1 + rng.int(27)
                let dateStr = String(format: "2026-%02d-%02d", month, day)
                docs.append(.init(
                    id: UUID(), title: titles[rng.int(titles.count)],
                    hospital: hosps[rng.int(hosps.count)],
                    ocrText: rng.int(2) == 0 ? "血常规 葡萄糖 血糖" : nil,
                    documentDate: dateStr,
                    createdAt: "2026-04-01 10:00",
                    kindRaw: kinds[rng.int(kinds.count)],
                    kindLabel: kinds[rng.int(4)] == "invoice" ? "发票" : "",
                    encounterDate: rng.int(2) == 0 ? dateStr : nil,
                    encounterHospital: hosps[rng.int(hosps.count)],
                    originalFileName: "扫描\(i).pdf",
                    encounterDepartment: rng.int(2) == 0 ? "内分泌科" : nil
                ))
            }
            let snapshot = GlobalSearchSnapshot(documents: docs)
            let k = 1 + rng.int(3)
            var qTokens: [String] = []
            for _ in 0..<k { qTokens.append(queryAtoms[rng.int(queryAtoms.count)]) }
            let q = qTokens.joined(separator: rng.int(3) == 0 ? "，" : " ")

            let base = GlobalSearchEngine.search(snapshot, query: q).documentIDs
            #expect(Set(base).count == base.count)
            let allSnapshotIDs = Set(docs.map(\.id))
            #expect(Set(base).isSubset(of: allSnapshotIDs))

            // 性质 1：交换律——原子 token 任意重排后结果集合一致
            var shuffled = qTokens
            for i in shuffled.indices.reversed() where i > 0 {
                let j = rng.int(i + 1)
                shuffled.swapAt(i, j)
            }
            let perm = GlobalSearchEngine.search(snapshot, query: shuffled.joined(separator: " ")).documentIDs
            #expect(Set(perm) == Set(base), "AND 查询结果集合应与词序无关：q=\(q) shuffled=\(shuffled)")

            // 性质 2：单调收窄——追加约束词只能减少或保持结果集合（不因日期线索改变排序而误判，按集合比较）
            let extra = queryAtoms[rng.int(queryAtoms.count)]
            let narrowed = GlobalSearchEngine.search(snapshot, query: q + " " + extra).documentIDs
            #expect(Set(narrowed).isSubset(of: Set(base)), "追加约束词后结果不得增多：q=\(q) extra=\(extra)")

            // 性质 3：筛选分配律——IDs(q, filter) == IDs(q, 无筛选) ∩ IDs(空查询, filter)
            var filter = GlobalSearchEngine.DocumentFilter()
            if rng.int(2) == 0 { filter.hospital = hosps[rng.int(3)] }
            if rng.int(3) == 0 { filter.kindRaw = kinds[rng.int(3)] }
            if rng.int(3) == 0 { filter.yearMonth = rng.int(2) == 0 ? "2026-03" : "2026-04" }
            let withFilter = GlobalSearchEngine.search(snapshot, query: q, filter: filter).documentIDs
            let filterOnly = GlobalSearchEngine.search(snapshot, query: "", filter: filter).documentIDs
            #expect(Set(withFilter).count == withFilter.count)
            #expect(Set(filterOnly).count == filterOnly.count)
            #expect(Set(withFilter).isSubset(of: Set(base)), "带筛选结果必须是同关键词无筛选结果的子集")
            if filter.isEmpty {
                #expect(Set(withFilter) == Set(base), "空筛选不得改变关键词搜索结果集合")
            } else {
                #expect(Set(withFilter) == Set(base).intersection(Set(filterOnly)),
                        "非空筛选与关键词应按交集组合：q=\(q) filter=\(filter) withFilter=\(withFilter.count) inter=\(Set(base).intersection(Set(filterOnly)).count) filterOnly=\(filterOnly.count)")
            }
        }
    }


    @Test func previewDecodeDownsamplesLargeImageToMaxPixelSize() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 4500)).image { ctx in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 3000, height: 4500))
            UIColor.blue.setFill()
            for i in 0..<30 { UIRectFill(CGRect(x: CGFloat(i * 90), y: 0, width: 40, height: 4500)) }
        }
        let png = try #require(big.pngData())
        let thumb = try #require(DocumentPreview.decodePreviewImage(from: png, maxPixelSize: 400))
        let w = try #require(thumb.cgImage?.width)
        let h = try #require(thumb.cgImage?.height)
        #expect(max(w, h) <= 401, "预览缩略图最长边不得超过 maxPixelSize（400），实际 \(w)x\(h)")
        #expect(max(w, h) >= 350, "预览缩略图不应被过度缩小，实际 \(w)x\(h)")

        let preview = try #require(DocumentPreview.decodePreviewImage(from: png, maxPixelSize: 1600))
        let pw = try #require(preview.cgImage?.width)
        let ph = try #require(preview.cgImage?.height)
        #expect(max(pw, ph) <= 1601 && max(pw, ph) >= 1500, "1600 上限预览应等比缩放到约 1600px，实际 \(pw)x\(ph)")

        #expect(ShareFileNaming.sanitizedBaseName(String(repeating: "长", count: 80)).count == 60)
        #expect(ShareFileNaming.sanitizedBaseName("  ...  ") == "单据")
        let injected = ShareFileNaming.sanitizedBaseName("  ../..  ")
        #expect(!injected.hasPrefix(".") && !injected.contains("/"))
    }


    @Test func lateOCRWritebackMustNotOverwriteUserEditsMadeWhileRecognizing() async throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)

        let png = tinyPNG("ocr-gate-race")
        let doc = try repo.ingest(data: png, originalFileName: "race-lab.png", mimeType: "image/png", member: mom)
        doc.isReady = false
        try repo.saveCandidates([
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "lab_report"),
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-11-01"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "旧医院"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "血红蛋白", valueNumeric: 130, unit: "g/L"),
        ], on: doc)
        try ctx.save()

        let gate = OCRWritebackGate()
        var readyCalled = false
        let ocrCandidates: [ParsedCandidate] = [
            ParsedCandidate(kind: .documentType, provider: "swift_rules", documentType: "lab_report"),
            ParsedCandidate(kind: .date, provider: "swift_rules", dateString: "2026-12-10"),
            ParsedCandidate(kind: .hospital, provider: "swift_rules", hospital: "市第一人民医院"),
            ParsedCandidate(kind: .observation, provider: "swift_rules", name: "白细胞计数", valueNumeric: 6.5, unit: "10^9/L"),
        ]
        // 门控保证 OCR 严格在用户完成全部修改与确认之后才返回，消除时序巧合与并行 Vision CPU 争抢
        DocumentIngestService.recognizeExisting(
            doc, context: ctx, payloadOverride: png,
            onReady: { _ in readyCalled = true },
            ocrRunner: { _, _ in
                await gate.wait()
                return (text: "市第一人民医院\n报告日期 2026-12-10\n白细胞计数 6.50", engine: "apple_vision", candidates: ocrCandidates)
            }
        )

        try repo.updateDocumentMetadata(doc, date: ArchiveRepository.parseISODate("2026-12-11"), hospital: "用户指定医院", kind: nil, clearDate: false, clearHospital: false)
        try repo.updateDocumentMetadata(doc, date: nil, hospital: nil, kind: nil, clearDate: true, clearHospital: false)

        var list = repo.candidates(of: doc)
        list.append(ParsedCandidate(kind: .observation, provider: "manual_add", name: "C反应蛋白", valueNumeric: 12.5, unit: "mg/L"))
        try repo.saveCandidates(list, on: doc)
        let manualIdx = try #require(repo.candidates(of: doc).firstIndex { $0.name == "C反应蛋白" })
        try repo.confirmCandidate(on: doc, at: manualIdx)
        #expect(!doc.confirmedIndices.isEmpty)

        await gate.release()
        for _ in 0..<100 where !readyCalled {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(readyCalled, "放行门控后 OCR 应及时完成回写（ocrEngine=\(doc.ocrEngine), err=\(doc.recognitionError ?? "nil")）")

        let after = repo.candidates(of: doc)
        let activeAfter = after.indices.filter { !doc.rejectedIndices.contains($0) && after[$0].provider != "user_cleared" }.map { after[$0] }

        let activeHosp = activeAfter.filter { $0.kind == .hospital }
        #expect(activeHosp.count == 1 && activeHosp.first?.hospital == "用户指定医院",
                "OCR 晚到不得冲掉用户修改的医院，实际活跃医院候选 \(activeHosp.map { $0.hospital ?? "nil" })")

        #expect(after.contains { $0.kind == .date && $0.provider == "user_cleared" }, "user_cleared 日期标记必须保留")
        #expect(activeAfter.filter { $0.kind == .date }.isEmpty, "用户清空日期后晚到 OCR 日期不得复活")
        #expect(doc.documentDate == nil)

        if let idxAfter = after.firstIndex(where: { $0.name == "C反应蛋白" && $0.valueNumeric == 12.5 }) {
            #expect(doc.confirmedIndices.contains(idxAfter), "用户已确认的手动指标在 OCR 回写后必须仍在 confirmedIndices 中")
        } else {
            Issue.record("用户手动补录并确认的 C反应蛋白 候选被 OCR 回写冲掉了，实际候选：\(after.map(\.displaySummary))")
        }
        let obsRecords = try ctx.fetch(FetchDescriptor<ObservationRecord>()).filter { $0.document?.id == doc.id }
        #expect(obsRecords.count == 1 && obsRecords.first?.valueNumeric == 12.5)

        // 不冲突的新 OCR 发现项仍应作为未确认候选合入，供用户后续核对
        #expect(activeAfter.contains { $0.name == "白细胞计数" && $0.valueNumeric == 6.5 }, "新 OCR 发现的非冲突指标应补充进候选")
        if let wbcIdx = after.firstIndex(where: { $0.name == "白细胞计数" }) {
            #expect(!doc.confirmedIndices.contains(wbcIdx), "新补充的 OCR 指标不得被自动确认")
        }
        #expect(doc.isReady && doc.ocrText?.contains("市第一人民医院") == true)
    }


    @Test func sharedInboxCleansOnlyStaleUnpairedBins() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-inbox-orphan-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let staleOrphan = dir.appendingPathComponent("\(UUID().uuidString).bin")
        let freshOrphan = dir.appendingPathComponent("\(UUID().uuidString).bin")
        let pairedID = UUID().uuidString
        let pairedBin = dir.appendingPathComponent("\(pairedID).bin")
        let pairedJSON = dir.appendingPathComponent("\(pairedID).json")

        try Data("stale".utf8).write(to: staleOrphan)
        try Data("fresh".utf8).write(to: freshOrphan)
        try Data("paired".utf8).write(to: pairedBin)
        let item = SharedInboxItem(id: pairedID, originalFileName: "keep.png", mimeType: "image/png", createdAt: "2026-12-22T00:00:00Z", seq: 0)
        try JSONEncoder().encode(item).write(to: pairedJSON)

        let oldDate = Date(timeIntervalSinceNow: -3600)
        for u in [staleOrphan, pairedBin] {
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: u.path)
        }
        let allFiles = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        SharedInboxService.cleanupStaleOrphanBins(files: allFiles, in: dir)

        #expect(!fm.fileExists(atPath: staleOrphan.path), "超宽限期且无 .json 的孤儿 .bin 应清理")
        #expect(fm.fileExists(atPath: freshOrphan.path), "宽限期内新写入的孤儿 .bin 可能正在写，不得误删")
        #expect(fm.fileExists(atPath: pairedBin.path) && fm.fileExists(atPath: pairedJSON.path), "有配对 .json 的原件无论多旧都保留")
    }


    @Test func cancelledOCRResumesContinuationImmediatelyWithoutWaitingVisionReturn() async throws {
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

        // 计时与 OCR 都放在全局执行器，严格测量「取消信号发出 → continuation 恢复」耗时，排除 MainActor 并行测试排队噪声
        for attempt in 0..<5 {
            let seconds: Double = await Task.detached {
                let clock = ContinuousClock()
                let task = Task.detached {
                    _ = try? await OCRService().recognize(data: png, mimeType: "image/png")
                }
                try? await Task.sleep(for: .milliseconds(30))
                let start = clock.now
                task.cancel()
                _ = await task.value
                let dur = start.duration(to: clock.now)
                return Double(dur.components.seconds) + Double(dur.components.attoseconds) / 1e18
            }.value
            print("OCR_CANCEL_LATENCY attempt=\(attempt) seconds=\(String(format: "%.4f", seconds))")
            #expect(seconds < 5.0, "在途已取消 OCR 任务的 continuation 应立即恢复（<5s），实际 \(seconds)s（第 \(attempt) 次）")
        }

        let okText = try await OCRService().recognize(data: png, mimeType: "image/png")
        #expect(!okText.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

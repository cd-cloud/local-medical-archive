import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct CollectionTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempStore() -> (DocumentStore, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lma-coll-store-\(UUID().uuidString)", isDirectory: true)
        return (DocumentStore(originalsDirectory: dir), { try? FileManager.default.removeItem(at: dir) })
    }

    private func png(_ tag: String) -> Data {
        var h: UInt64 = 1469598103934665603
        for b in tag.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return UIGraphicsImageRenderer(size: CGSize(width: 48, height: 64)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 48, height: 64))
            UIColor(red: CGFloat(h & 255) / 255.0, green: CGFloat((h >> 8) & 255) / 255.0, blue: 0.5, alpha: 1).setFill()
            UIRectFill(CGRect(x: 6, y: 6, width: 20, height: 20))
        }.pngData()!
    }

    private func makeEnc(_ member: FamilyMember, _ dateISO: String?, hospital: String = "市第一医院", hospitalKind: EncounterKind = .outpatient, ctx: ModelContext) -> Encounter {
        let e = Encounter(member: member, encounterDate: dateISO.flatMap(ArchiveRepository.parseISODate), hospital: hospital, department: "口腔科", kind: hospitalKind)
        ctx.insert(e)
        return e
    }

    @Test func collectionCRUDValidationAndFailureRollback() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()
        let repo = ArchiveRepository(context: ctx)

        let coll = try repo.createCollection(name: "  拔智齿  ", note: "  ", member: mom)
        #expect(coll.name == "拔智齿" && coll.note == nil && !coll.isDone)
        #expect(try ctx.fetch(FetchDescriptor<CareCollection>()).count == 1)

        #expect(throws: RepositoryError.self) { _ = try repo.createCollection(name: "   ", member: mom) }
        #expect(throws: RepositoryError.self) { _ = try repo.createCollection(name: String(repeating: "长", count: 31), member: mom) }
        _ = try repo.createCollection(name: String(repeating: "满", count: 30), member: mom)

        // 更新时超长抛错：原名称不被改动，整体不残留脏修改
        #expect(throws: RepositoryError.self) {
            try repo.updateCollection(coll, name: String(repeating: "超", count: 31), note: "新备注", isDone: true)
        }
        #expect(coll.name == "拔智齿" && !coll.isDone)

        try repo.updateCollection(coll, name: "智齿拔除疗程", note: "初诊到拆线", isDone: true)
        #expect(coll.name == "智齿拔除疗程" && coll.note == "初诊到拆线" && coll.isDone && coll.summaryInfo.statusLabel == "已完成")
        try repo.setCollectionDone(coll, isDone: false)
        #expect(!coll.isDone && coll.summaryInfo.statusLabel == "进行中")

        // 未入库成员不能创建事项
        let ghost = FamilyMember(displayName: "不存在成员")
        #expect(throws: RepositoryError.self) { _ = try repo.createCollection(name: "测试", member: ghost) }
        #expect(try ctx.fetch(FetchDescriptor<CareCollection>()).count == 2)
    }

    @Test func crossMemberAssignmentRejectedAndSingleCollectionOwnershipMovesCleanly() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈"), dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let repo = ArchiveRepository(context: ctx)
        let momCol1 = try repo.createCollection(name: "拔智齿", member: mom)
        let momCol2 = try repo.createCollection(name: "补牙", member: mom)
        let dadCol = try repo.createCollection(name: "爸爸体检", member: dad)
        let eMom = makeEnc(mom, "2026-12-10", ctx: ctx)
        let eDad = makeEnc(dad, "2026-12-10", ctx: ctx)
        try ctx.save()

        #expect(throws: RepositoryError.self) { try repo.assignEncounterToCollection(eDad, to: momCol1) }
        #expect(eDad.collection == nil)
        #expect(momCol1.orderedLiveEncounters.isEmpty)

        try repo.assignEncounterToCollection(eMom, to: momCol1)
        #expect(eMom.collection?.id == momCol1.id)
        try repo.assignEncounterToCollection(eMom, to: momCol2)
        #expect(eMom.collection?.id == momCol2.id, "一次就诊只能属于一个事项，移入新事项应自动离开旧事项")
        #expect(momCol1.orderedLiveEncounters.isEmpty)
        #expect(momCol2.orderedLiveEncounters.map(\.id) == [eMom.id])

        // 从错误的事项移除时不应误动它在正确事项里的归属
        try repo.removeEncounterFromCollection(eMom, from: momCol1)
        #expect(eMom.collection?.id == momCol2.id)
        try repo.removeEncounterFromCollection(eMom, from: momCol2)
        #expect(eMom.collection == nil)
        _ = dadCol
    }

    @Test func membershipSyncReconcilesOnlyCurrentAndSelectedNeverStealsUnselectedOtherCollection() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈"), dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let repo = ArchiveRepository(context: ctx)
        let colA = try repo.createCollection(name: "事项A", member: mom)
        let colB = try repo.createCollection(name: "事项B", member: mom)
        let e1 = makeEnc(mom, "2026-12-01", ctx: ctx)
        let e2 = makeEnc(mom, "2026-12-02", ctx: ctx)
        let e3 = makeEnc(mom, "2026-12-03", ctx: ctx)
        let e4 = makeEnc(mom, "2026-12-04", ctx: ctx)
        let eDad = makeEnc(dad, "2026-12-05", ctx: ctx)
        e1.collection = colA; e2.collection = colA; e3.collection = colB
        try ctx.save()

        // 目标：勾 1、3、4（1 原在 A 保留，2 从 A 取消移出，3 从 B 移入 A，4 新加入 A；刻意混入 eDad.id 也不得越权）
        let res = try repo.setCollectionMembership(collection: colA, selectedEncounterIDs: [e1.id, e3.id, e4.id, eDad.id])
        #expect(res.added == 2 && res.removed == 1, "加入 e3、e4 计 2，移出 e2 计 1，实际 \(res)")
        #expect(Set(colA.orderedLiveEncounters.map(\.id)) == Set([e1.id, e3.id, e4.id]))
        #expect(e2.collection == nil)
        #expect(colB.orderedLiveEncounters.isEmpty, "e3 移走后 B 内不再保留；B 里未勾的其他就诊不应被误伤")
        #expect(eDad.collection == nil, "其他成员 ID 即使混入选择集合也不得进入本事项")
    }

    @Test func dissolvingCollectionKeepsEncountersDocumentsConfirmedRecordsAndOriginalFiles() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let (store, cleanup) = makeTempStore()
        defer { cleanup() }
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let e1 = makeEnc(mom, "2026-12-10", ctx: ctx)
        let e2 = makeEnc(mom, "2026-12-17", ctx: ctx)
        let d1 = try repo.ingest(data: png("col-doc-1"), originalFileName: "c1.png", mimeType: "image/png", member: mom)
        d1.encounter = e1
        d1.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L"),
        ], on: d1)
        #expect(repo.confirmAll(on: d1).isEmpty)
        try repo.saveCandidates([
            ParsedCandidate(kind: .observation, provider: "rules", name: "空腹血糖", valueNumeric: 5.5, unit: "mmol/L"),
        ], on: d1)
        // 保持确认状态（确认后 saveCandidates 同指纹仍继承 confirmedIndices）
        #expect(!d1.confirmedIndices.isEmpty)
        let stored = d1.storedFileName
        let coll = try repo.createCollection(name: "拔牙", member: mom)
        try repo.assignEncounterToCollection(e1, to: coll)
        try repo.assignEncounterToCollection(e2, to: coll)
        try ctx.save()

        // 先验证删除其中一次就诊不影响事项与其他就诊
        try repo.deleteEncounter(e2)
        #expect(coll.orderedLiveEncounters.count == 1)
        #expect(coll.orderedLiveEncounters.first?.id == e1.id)

        // 再解散事项：只解组不删任何东西
        try repo.deleteCollection(coll)
        #expect(try ctx.fetch(FetchDescriptor<CareCollection>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).count == 1)
        #expect(e1.collection == nil && e1.encounterDate != nil)
        #expect(d1.encounter?.id == e1.id)
        #expect(!d1.confirmedIndices.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 1)
        #expect(store.data(for: stored) != nil, "解散事项绝不能删除磁盘原件")
    }

    @Test func collectionSummaryOrdersChronologicallyAndFormatsCountsAndRanges() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let eLate = makeEnc(mom, "2026-12-24", ctx: ctx)
        let eEarly = makeEnc(mom, "2026-12-10", ctx: ctx)
        let coll = CareCollection(member: mom, name: "复查")
        ctx.insert(coll)
        eLate.collection = coll; eEarly.collection = coll

        let d1 = MedicalDocument(member: mom, title: "单1", storedFileName: "s1.png", originalFileName: "s1.png", mimeType: "image/png", sha256: UUID().uuidString)
        d1.encounter = eLate
        let d2 = MedicalDocument(member: mom, title: "单2", storedFileName: "s2.png", originalFileName: "s2.png", mimeType: "image/png", sha256: UUID().uuidString)
        d2.encounter = eEarly
        ctx.insert(d1); ctx.insert(d2)
        try ctx.save()

        let s = coll.summaryInfo
        #expect(s.encounterCount == 2 && s.documentCount == 2)
        #expect(s.dateRangeText == "12月10日 – 12月24日")
        #expect(coll.orderedLiveEncounters.map(\.id) == [eEarly.id, eLate.id])

        let single = CareCollection(member: mom, name: "单日")
        ctx.insert(single)
        eEarly.collection = single
        #expect(single.summaryInfo.dateRangeText == "2026-12-10")
        #expect(CareCollection.dateRangeLabel(for: []) == "日期待补")
    }

    @Test func searchFindsEncountersAndDocumentsByCollectionName() {
        let eid = UUID(), did = UUID()
        let snap = GlobalSearchSnapshot(
            encounters: [
                .init(id: eid, hospital: "市第一医院", department: "口腔科", diagnosisText: "拔牙", summaryText: nil, collectionName: "拔智齿疗程"),
            ],
            documents: [
                .init(id: did, title: "血常规报告", hospital: "市第一医院", ocrText: "白细胞 5.6", collectionName: "拔智齿疗程"),
            ]
        )
        let r1 = GlobalSearchEngine.search(snap, query: "拔智齿疗程")
        #expect(r1.encounterIDs == [eid] && r1.documentIDs == [did])
        let r2 = GlobalSearchEngine.search(snap, query: "拔智齿 血常规")
        #expect(r2.documentIDs == [did], "事项名与其他词 AND 组合搜索应命中对应文件")
        let r3 = GlobalSearchEngine.search(snap, query: "洗牙")
        #expect(r3.encounterIDs.isEmpty && r3.documentIDs.isEmpty)
    }

    @Test func encryptedBackupRoundTripPreservesCollectionsAndLegacyArchiveWithoutFieldsImportsCleanly() async throws {
        let srcC = try makeContainer()
        let srcCtx = srcC.mainContext
        let (srcStore, clean1) = makeTempStore()
        defer { clean1() }
        let repo = ArchiveRepository(context: srcCtx, store: srcStore)
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        srcCtx.insert(mom); srcCtx.insert(dad)
        let e1 = makeEnc(mom, "2026-12-10", hospital: "市一医院", ctx: srcCtx)
        let e2 = makeEnc(mom, "2026-12-17", hospital: "市一医院", ctx: srcCtx)
        let e3 = makeEnc(dad, "2026-12-11", hospital: "市一医院", ctx: srcCtx)
        let coll = try repo.createCollection(name: "拔智齿", note: "疗程记录", isDone: true, member: mom)
        try repo.assignEncounterToCollection(e1, to: coll)
        try repo.assignEncounterToCollection(e2, to: coll)
        let d1 = try repo.ingest(data: png("bk-coll-1"), originalFileName: "d1.png", mimeType: "image/png", member: mom)
        d1.encounter = e1
        let d2 = try repo.ingest(data: png("bk-coll-2"), originalFileName: "d2.png", mimeType: "image/png", member: dad)
        d2.encounter = e3
        _ = (d1, d2)
        try srcCtx.save()

        let expURL = try await BackupService(context: srcCtx, store: srcStore).exportBackup(password: "pw-col")
        defer { try? FileManager.default.removeItem(at: expURL) }
        let archiveData = try Data(contentsOf: expURL)

        // 1) 完整往返：事项名称、备注（经 EncounterDTO 可选字段）关联、成员归属恢复一致
        let dstC = try makeContainer()
        let dstCtx = dstC.mainContext
        let (dstStore, clean2) = makeTempStore()
        defer { clean2() }
        _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-col")
        let restoredColls = try dstCtx.fetch(FetchDescriptor<CareCollection>())
        #expect(restoredColls.count == 1, "备份恢复后只应有 1 个事项，实际 \(restoredColls.count)")
        let rc = try #require(restoredColls.first)
        #expect(rc.name == "拔智齿" && rc.note == "疗程记录" && rc.isDone && rc.member?.displayName == "妈妈")
        #expect(rc.orderedLiveEncounters.count == 2)
        #expect(rc.orderedLiveEncounters.allSatisfy { $0.member?.displayName == "妈妈" })
        #expect(try dstCtx.fetch(FetchDescriptor<MedicalDocument>()).count == 2, "两份单据原件也应完整恢复")

        // 重复导入幂等：不重复建事项，也不打乱归属
        _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-col")
        #expect(try dstCtx.fetch(FetchDescriptor<CareCollection>()).count == 1)
        #expect(rc.orderedLiveEncounters.count == 2)

        // 非破坏合并：本地已把其中一次就诊归到别的本地事项时，重导备份不得抢走，也不得留下空壳新事项
        let dstRepo = ArchiveRepository(context: dstCtx)
        let keptEnc = try #require(rc.orderedLiveEncounters.first)
        let localMom = try #require(keptEnc.member)
        let localColl = try dstRepo.createCollection(name: "本地已整理分组", member: localMom)
        try dstRepo.assignEncounterToCollection(keptEnc, to: localColl)
        _ = try await BackupService(context: dstCtx, store: dstStore).importBackup(archiveData: archiveData, password: "pw-col")
        #expect(keptEnc.collection?.id == localColl.id, "导入旧备份绝不能覆盖本地已归入的事项")
        #expect(rc.orderedLiveEncounters.count == 1, "另一次就诊未在本地归入，仍保留在备份恢复的事项内")
        #expect(localColl.orderedLiveEncounters.count == 1)
        #expect(try dstCtx.fetch(FetchDescriptor<CareCollection>()).count == 2, "不重复建备份事项，也不产生额外空壳事项")

        // 2) 构造「老版本备份 JSON」：从 encounters 中剥掉 collectionId/collectionName/collectionStatus 再重新封包
        let opened = try BackupArchiveCodec.decode(archiveData, password: "pw-col")
        var jsonObj = try #require(try JSONSerialization.jsonObject(with: opened.payload) as? [String: Any])
        var encArr = try #require(jsonObj["encounters"] as? [[String: Any]])
        for idx in encArr.indices {
            encArr[idx].removeValue(forKey: "collectionId")
            encArr[idx].removeValue(forKey: "collectionName")
            encArr[idx].removeValue(forKey: "collectionStatus")
            encArr[idx].removeValue(forKey: "collectionNote")
        }
        jsonObj["encounters"] = encArr
        let legacyPayload = try JSONSerialization.data(withJSONObject: jsonObj)

        let decodedBackup = try JSONDecoder().decode(PortableBackup.self, from: legacyPayload)
        #expect(decodedBackup.encounters.allSatisfy { $0.collectionId == nil && $0.collectionName == nil })

        var originals: [String: Data] = [:]
        for dto in decodedBackup.documents {
            guard let stored = try srcCtx.fetch(FetchDescriptor<MedicalDocument>()).first(where: { $0.sha256 == dto.sha256 })?.storedFileName,
                  let data = srcStore.data(for: stored) else {
                Issue.record("找不到测试单据原件")
                continue
            }
            originals[dto.archiveFile] = data
        }
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat, createdAt: ISO8601DateFormatter().string(from: Date()),
            appVersion: "test-legacy", encrypted: true, documentsCount: originals.count
        )
        let legacyArchive = try BackupArchiveCodec.encode(
            payload: legacyPayload, originals: originals, password: "pw-legacy", manifest: manifest
        )

        let legacyDstC = try makeContainer()
        let legacyDstCtx = legacyDstC.mainContext
        let (legacyDstStore, clean3) = makeTempStore()
        defer { clean3() }
        let importedLegacy = try await BackupService(context: legacyDstCtx, store: legacyDstStore)
            .importBackup(archiveData: legacyArchive, password: "pw-legacy")
        _ = importedLegacy
        #expect(try legacyDstCtx.fetch(FetchDescriptor<MedicalDocument>()).count == 2, "老格式包两份单据应正常恢复")
        #expect(try legacyDstCtx.fetch(FetchDescriptor<CareCollection>()).isEmpty, "老格式包没有事项字段，恢复后不应凭空创建事项")
        #expect(try legacyDstCtx.fetch(FetchDescriptor<Encounter>()).count == 3)
        #expect(try legacyDstCtx.fetch(FetchDescriptor<Encounter>()).allSatisfy { $0.collection == nil })
    }

    @Test func backupWithSameCollectionIDAcrossTwoMembersRejectedAndRollsBack() async throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈"), dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom); ctx.insert(dad)
        let e1 = makeEnc(mom, "2026-12-10", ctx: ctx)
        let e2 = makeEnc(dad, "2026-12-11", ctx: ctx)
        try ctx.save()

        // 手工构造一份把同一个 collectionId 分给妈妈和爸爸的单据包（仅结构校验阶段就应抛错回滚）
        let collUUID = UUID().uuidString
        let encDTO1 = PortableBackup.EncounterDTO(
            id: e1.id.uuidString, memberId: mom.id.uuidString, encounterDate: "2026-12-10", hospital: "A院", department: nil,
            encounterType: "outpatient", diagnosisText: nil, summaryText: nil, sourceType: "manual", createdAt: "2026-12-10T08:00:00Z",
            collectionId: collUUID, collectionName: "共用事项", collectionStatus: "active"
        )
        let encDTO2 = PortableBackup.EncounterDTO(
            id: e2.id.uuidString, memberId: dad.id.uuidString, encounterDate: "2026-12-11", hospital: "B院", department: nil,
            encounterType: "outpatient", diagnosisText: nil, summaryText: nil, sourceType: "manual", createdAt: "2026-12-11T08:00:00Z",
            collectionId: collUUID, collectionName: "共用事项", collectionStatus: "active"
        )
        let m1 = PortableBackup.MemberDTO(id: mom.id.uuidString, displayName: "妈妈", birthYear: nil, notes: nil, createdAt: "2026-12-10T08:00:00Z")
        let m2 = PortableBackup.MemberDTO(id: dad.id.uuidString, displayName: "爸爸", birthYear: nil, notes: nil, createdAt: "2026-12-10T08:00:00Z")
        let payload = PortableBackup(
            createdAt: "2026-12-22T00:00:00Z", source: "ios", members: [m1, m2], encounters: [encDTO1, encDTO2],
            documents: [], conditions: [], indicators: [], observations: [], expenses: [], medications: []
        )
        let jsonData = try JSONEncoder().encode(payload)
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat, createdAt: "2026-12-22T00:00:00Z",
            appVersion: "test-collision", encrypted: true, documentsCount: 0
        )
        let archive = try BackupArchiveCodec.encode(payload: jsonData, originals: [:], password: "pw-x", manifest: manifest)
        let (store, clean) = makeTempStore()
        defer { clean() }

        // 目标库先放一位已有成员（本地已有未保存状态时不污染）
        let targetC = try makeContainer()
        let targetCtx = targetC.mainContext
        let existingMember = FamilyMember(displayName: "原有成员")
        targetCtx.insert(existingMember)
        try targetCtx.save()

        let _ = (repo, manifest)
        await #expect(throws: BackupError.self) {
            _ = try await BackupService(context: targetCtx, store: store).importBackup(archiveData: archive, password: "pw-x")
        }
        #expect(try targetCtx.fetch(FetchDescriptor<CareCollection>()).isEmpty, "跨成员事项 ID 冲突时必须回滚，不得残留半截事项")
        #expect(try targetCtx.fetch(FetchDescriptor<FamilyMember>()).map(\.displayName) == ["原有成员"])
    }
}

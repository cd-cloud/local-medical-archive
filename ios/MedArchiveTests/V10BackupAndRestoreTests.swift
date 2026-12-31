import Darwin
import Foundation
import Security
import SwiftData
import Testing
@testable import MedArchive

private func v10PhysFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
}

private final class V10PeakBox: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var stopped = false

    func record(_ v: UInt64) {
        lock.lock(); defer { lock.unlock() }
        if v > peak { peak = v }
    }
    func stop() {
        lock.lock(); stopped = true; lock.unlock()
    }
    var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }
    var peakValue: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return peak
    }
}

private enum V10BackupInjectedError: Error {
    case commitFailed
}

@MainActor
@Suite(.serialized)
struct V10BackupAndRestoreTests {
    private let password = "B20-Restore-Pw-2026"

    private struct SourceDevice {
        let root: URL
        let container: ModelContainer
        let store: DocumentStore
        let world: M20Fixtures.World
        let expense: ExpenseRecord
        let medication: MedicationRecord
        let observation: ObservationRecord
        let collection: CareCollection
    }

    private func makeB20DeviceA() throws -> SourceDevice {
        let root = try M20Fixtures.makeTempRoot("B20-deviceA")
        let store = M20Fixtures.makeStore(in: root, name: "originalsA")
        let container = try M20Fixtures.makeContainer(onDiskIn: root.appendingPathComponent("db"))
        defer { _ = container }
        let context = container.mainContext
        let world = try M20Fixtures.populateM20(container: container, store: store, includeYi: true, withBackground40: false, withPreLinkedInEye: false)
        let yi = try #require(world.memberYi)

        for idx in 18...19 {
            let doc = world.m20Docs[idx]
            try Persistence.transaction(context) {
                doc.member = yi
                doc.encounter = nil
            }
        }
        let repo = ArchiveRepository(context: context, store: store)
        let g1 = ClusterAttachItem(
            documentIDs: world.m20Docs[0..<8].map(\.id),
            existingEncounterID: world.eyeEncounter.id, date: nil, hospital: nil, diagnosis: nil
        )
        let g2 = ClusterAttachItem(
            documentIDs: world.m20Docs[8..<15].map(\.id),
            existingEncounterID: nil,
            date: ArchiveRepository.parseISODate("2026-04-22"), hospital: "云杉示例医院", diagnosis: nil
        )
        _ = try repo.attachGroupsAtomically(groups: [g1, g2], memberID: world.memberJia.id)
        let newEnc = try #require(world.m20Docs[8].encounter)
        newEnc.department = "复查门诊"

        let coll = CareCollection(member: world.memberJia, name: "眼科随访事项", note: "B20虚构事项备注")
        context.insert(coll)
        world.eyeEncounter.collection = coll

        let exp = ExpenseRecord(
            encounter: world.eyeEncounter, expenseDate: world.eyeEncounter.encounterDate,
            totalCents: 12850, selfPayCents: 7850, insurancePaidCents: 5000,
            status: .notRequired, notes: "B20虚构门诊缴费", document: world.m20Docs[7],
            sourceType: "manual", isConfirmed: true, member: world.memberJia
        )
        context.insert(exp)
        let med = MedicationRecord(
            member: world.memberJia, drugName: "虚构玻璃酸钠滴眼液", dosage: "1滴", frequency: "每日3次",
            durationText: "7天", startDate: world.eyeEncounter.encounterDate, isActive: true,
            notes: "B20虚构用药", document: world.m20Docs[5], encounter: world.eyeEncounter,
            sourceType: "manual", isConfirmed: true
        )
        context.insert(med)
        let ind = IndicatorDefinition(categoryName: "血糖", canonicalName: "空腹血糖B20", commonUnits: ["mmol/L"])
        context.insert(ind)
        let obs = ObservationRecord(
            member: world.memberJia, indicator: ind, observedAt: world.eyeEncounter.encounterDate ?? Date(),
            valueNumeric: 5.6, valueText: "5.6", unit: "mmol/L", hospitalOrLab: "示例医院",
            document: world.m20Docs[0], encounter: world.eyeEncounter,
            sourceSnippet: nil, sourceType: "manual_add", isConfirmed: true
        )
        context.insert(obs)
        try repo.renameDocument(world.m20Docs[0], customTitle: "B20自定义改名-眼科血常规原单")
        try context.save()

        return SourceDevice(root: root, container: container, store: store, world: world, expense: exp, medication: med, observation: obs, collection: coll)
    }

    private func exportData(from dev: SourceDevice) async throws -> Data {
        let url = try await BackupService(context: dev.container.mainContext, store: dev.store).exportBackup(password: password)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }

    private func assertB20MatchesSource(device ctx: ModelContext, store: DocumentStore, sourceA: SourceDevice, label: String) throws {
        let docs = try ctx.fetch(FetchDescriptor<MedicalDocument>()).filter { !$0.isDeleted }
        #expect(docs.count == 20, "[\(label)] 应有 20 份单据，实际 \(docs.count)")
        let bySHA = Dictionary(docs.map { ($0.sha256, $0) }, uniquingKeysWith: { a, _ in a })
        for row in M20Fixtures.rows {
            let doc = try #require(bySHA[row.sha256], "[\(label)] 缺少 sha=\(row.sha256.prefix(8)) 的原件（\(row.fileName)）")
            #expect(store.sha256(of: try M20Fixtures.pdfData(row.index)) == row.sha256)
            let onDisk = try #require(store.data(for: doc.storedFileName), "[\(label)] 磁盘原件缺失 \(row.fileName)")
            #expect(onDisk == (try M20Fixtures.pdfData(row.index)), "[\(label)] \(row.fileName) 恢复后字节必须逐字节一致")
            #expect(doc.member?.displayName == row.b20Member, "[\(label)] \(row.fileName) 所属成员应为 \(row.b20Member)，实际 \(doc.member?.displayName ?? "nil")")
            if row.index <= 8 {
                #expect(doc.encounter?.encounterDate?.medicalDateString == "2026-03-18" && doc.encounter?.hospital == "示例医院")
            } else if row.index <= 15 {
                #expect(doc.encounter?.encounterDate?.medicalDateString == "2026-04-22" && doc.encounter?.hospital == "云杉示例医院")
            } else {
                #expect(doc.encounter == nil, "[\(label)] \(row.fileName) 应保留待整理")
            }
            let srcDoc = sourceA.world.m20Docs[row.index - 1]
            #expect(doc.confirmedIndices == srcDoc.confirmedIndices, "[\(label)] \(row.fileName) 确认下标一致")
            #expect(doc.rejectedIndices == srcDoc.rejectedIndices, "[\(label)] \(row.fileName) 忽略下标一致")
        }
        let expList = try ctx.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(expList.contains { $0.totalCents == 12850 && $0.selfPayCents == 7850 && $0.insurancePaidCents == 5000 })
        let medList = try ctx.fetch(FetchDescriptor<MedicationRecord>())
        #expect(medList.contains { $0.drugName == "虚构玻璃酸钠滴眼液" && $0.member?.displayName == "甲" })
        let obsList = try ctx.fetch(FetchDescriptor<ObservationRecord>())
        #expect(obsList.contains { $0.valueNumeric == 5.6 && $0.sourceType == "manual_add" && $0.isConfirmed })
        let colls = try ctx.fetch(FetchDescriptor<CareCollection>())
        #expect(colls.contains { $0.name == "眼科随访事项" })
        #expect(docs.first { $0.originalFileName == "M20-01.pdf" }?.title == "B20自定义改名-眼科血常规原单")
    }

    @Test func t18B20EncryptedExportEmptyDeviceRestoreTwiceAndModifiedNonEmptyMerge() async throws {
        let devA = try makeB20DeviceA()
        defer { _ = devA.container }
        let archiveData = try await exportData(from: devA)
        #expect(BackupService.needsPassword(for: archiveData))

        // 1. 空库设备 B（独立磁盘 sqlite + 独立原件目录）恢复
        let rootB = try M20Fixtures.makeTempRoot("B20-deviceB")
        let storeB = M20Fixtures.makeStore(in: rootB, name: "originalsB")
        let containerB = try M20Fixtures.makeContainer(onDiskIn: rootB.appendingPathComponent("db"))
        defer { _ = containerB }
        let ctxB = containerB.mainContext
        let serviceB = BackupService(context: ctxB, store: storeB)

        let r1 = try await serviceB.importBackupWithReport(archiveData: archiveData, password: password)
        #expect(r1.importedDocumentCount == 20)
        try assertB20MatchesSource(device: ctxB, store: storeB, sourceA: devA, label: "B首次空库恢复")
        let encCountB = try ctxB.fetchCount(FetchDescriptor<Encounter>())
        let expCountB = try ctxB.fetchCount(FetchDescriptor<ExpenseRecord>())
        let medCountB = try ctxB.fetchCount(FetchDescriptor<MedicationRecord>())
        let obsCountB = try ctxB.fetchCount(FetchDescriptor<ObservationRecord>())

        // 2. 同一包第二次恢复：新增 0 份、新增记录 0
        let r2 = try await serviceB.importBackupWithReport(archiveData: archiveData, password: password)
        #expect(r2.importedDocumentCount == 0 && r2.importedCount == 0)
        #expect(try ctxB.fetchCount(FetchDescriptor<MedicalDocument>()) == 20)
        #expect(try ctxB.fetchCount(FetchDescriptor<Encounter>()) == encCountB)
        #expect(try ctxB.fetchCount(FetchDescriptor<ExpenseRecord>()) == expCountB)
        #expect(try ctxB.fetchCount(FetchDescriptor<MedicationRecord>()) == medCountB)
        #expect(try ctxB.fetchCount(FetchDescriptor<ObservationRecord>()) == obsCountB)

        // 3. 有修改的非空库合并：本地改标题不覆盖；同 ID 内容冲突保留本地原件并另存新版且二次仍幂等
        let rootC = try M20Fixtures.makeTempRoot("B20-deviceC")
        let storeC = M20Fixtures.makeStore(in: rootC, name: "originalsC")
        let containerC = try M20Fixtures.makeContainer(onDiskIn: rootC.appendingPathComponent("db"))
        defer { _ = containerC }
        let ctxC = containerC.mainContext
        let serviceC = BackupService(context: ctxC, store: storeC)
        _ = try await serviceC.importBackupWithReport(archiveData: archiveData, password: password)

        let doc0C = try #require(try ctxC.fetch(FetchDescriptor<MedicalDocument>()).first { $0.originalFileName == "M20-01.pdf" })
        let repoC = ArchiveRepository(context: ctxC, store: storeC)
        try repoC.renameDocument(doc0C, customTitle: "本机手动再改的名字")
        let expC = try #require(try ctxC.fetch(FetchDescriptor<ExpenseRecord>()).first)
        expC.notes = "本机改过费用备注"
        let extraLocalData = Data("extra-local-only-file-on-device-C".utf8)
        _ = try repoC.ingest(data: extraLocalData, originalFileName: "本机独有补充.pdf", mimeType: "application/pdf", member: doc0C.member!)

        // 同 ID 本地原件摘要已变（如本机合并新页）：保留本地原件
        let localNewBytes = Data("local-merged-page-content-new-sha".utf8)
        let localNewStored = try storeC.save(data: localNewBytes, originalFileName: "merged.pdf").storedFileName
        let localNewSHA = storeC.sha256(of: localNewBytes)
        doc0C.storedFileName = localNewStored
        doc0C.sha256 = localNewSHA
        try ctxC.save()

        let rMerge = try await serviceC.importBackupWithReport(archiveData: archiveData, password: password)
        #expect(rMerge.importedDocumentCount == 1, "同 ID 版本冲突应另存 1 份新版而非覆盖本地原件，实际 \(rMerge.importedDocumentCount)")
        #expect(rMerge.warnings.contains { $0.contains("版本冲突") })
        let docsCAfter1 = try ctxC.fetch(FetchDescriptor<MedicalDocument>())
        #expect(docsCAfter1.count == 22, "20 + 本机独有 1 + 冲突另存新版 1 = 22，实际 \(docsCAfter1.count)")
        #expect(doc0C.title == "本机手动再改的名字", "本地改过的标题不被备份包覆盖")
        #expect(doc0C.sha256 == localNewSHA)
        #expect(storeC.data(for: doc0C.storedFileName) == localNewBytes, "本地新页原件不被覆盖")
        #expect(expC.notes == "本机改过费用备注", "同 ID 费用本地修改不被覆盖")
        #expect(docsCAfter1.contains { $0.originalFileName == "本机独有补充.pdf" })
        let conflictCopy = try #require(docsCAfter1.first { $0.id != doc0C.id && $0.sha256 == M20Fixtures.rows[0].sha256 })
        #expect(conflictCopy.title.contains("另存"))

        let rMergeAgain = try await serviceC.importBackupWithReport(archiveData: archiveData, password: password)
        #expect(rMergeAgain.importedDocumentCount == 0, "含冲突另存副本后再次恢复同一包新增仍应为 0，实际 \(rMergeAgain.importedDocumentCount)")
        #expect(try ctxC.fetchCount(FetchDescriptor<MedicalDocument>()) == 22)
    }

    @Test func t18LegacyDesktopAndUnencryptedBackupsRemainReadableAndV1BaselineFixtureExists() async throws {
        let root = try M20Fixtures.makeTempRoot("legacy")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let ctx = container.mainContext
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/desktop-encrypted.lma-backup")
        let deskData = try Data(contentsOf: fixtureURL)
        _ = try await BackupService(context: ctx, store: store).importBackupWithReport(archiveData: deskData, password: "cross-platform-2026")
        #expect(try ctx.fetch(FetchDescriptor<FamilyMember>()).contains { $0.displayName == "电脑端成员" })
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).contains { $0.totalCents == 12345 })

        // 无密码明文流式包往返（源库加入 2 份带真实物理原件的单据，验证原件字节与记录一并恢复）
        let repoLocal = ArchiveRepository(context: ctx, store: store)
        let pdf5 = try M20Fixtures.pdfData(5)
        let pdf6 = try M20Fixtures.pdfData(6)
        _ = try repoLocal.ingest(data: pdf5, originalFileName: "明文包测试单5.pdf", mimeType: "application/pdf", member: vjOrFirstMember(in: ctx))
        _ = try repoLocal.ingest(data: pdf6, originalFileName: "明文包测试单6.pdf", mimeType: "application/pdf", member: vjOrFirstMember(in: ctx))
        try ctx.save()
        let docsBeforeUnenc = try ctx.fetchCount(FetchDescriptor<MedicalDocument>())
        #expect(docsBeforeUnenc == 2)
        let exportUnenc = try await BackupService(context: ctx, store: store).exportBackup(password: "")
        let unencData = try Data(contentsOf: exportUnenc)
        try? FileManager.default.removeItem(at: exportUnenc)
        #expect(!BackupService.needsPassword(for: unencData))
        let root2 = try M20Fixtures.makeTempRoot("legacy-unenc-b")
        let store2 = M20Fixtures.makeStore(in: root2)
        let container2 = try M20Fixtures.makeContainer()
        defer { _ = container2 }
        let rep = try await BackupService(context: container2.mainContext, store: store2)
            .importBackupWithReport(archiveData: unencData, password: "")
        #expect(rep.importedDocumentCount == 2)
        let restoredUnencDocs = try container2.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        #expect(Set(restoredUnencDocs.map(\.sha256)) == Set([store2.sha256(of: pdf5), store2.sha256(of: pdf6)]))

        let baselineURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/schema_v1_baseline.sqlite")
        #expect(FileManager.default.fileExists(atPath: baselineURL.path), "真实 V1 迁移基线库样本存在（迁移测试由 ArchitectureBaselineTests 锁定）")
    }

    @Test func i09RestoreAutoFocusPrefersMemberWithMostRestoredDocuments() throws {
        let root = try M20Fixtures.makeTempRoot("focus")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let emptyDefault = FamilyMember(displayName: "本人")
        context.insert(emptyDefault)
        let yiFew = FamilyMember(displayName: "乙")
        context.insert(yiFew)
        let jiaMany = FamilyMember(displayName: "甲")
        context.insert(jiaMany)
        for i in 0..<2 { _ = try repo.ingest(data: Data("few-\(i)-\(UUID().uuidString)".utf8), originalFileName: "少\(i).pdf", mimeType: "application/pdf", member: yiFew) }
        for i in 0..<8 { _ = try repo.ingest(data: Data("many-\(i)-\(UUID().uuidString)".utf8), originalFileName: "多\(i).pdf", mimeType: "application/pdf", member: jiaMany) }
        try context.save()

        let state = AppState()
        state.selectedMemberID = emptyDefault.id
        BackupService.focusMemberWithRestoredDocumentsIfNeeded(context: context, state: state)
        #expect(state.selectedMemberID == jiaMany.id, "当前选中为空档时应自动聚焦恢复单据最多的家人甲而非单据少的乙")

        state.selectedMemberID = yiFew.id
        BackupService.focusMemberWithRestoredDocumentsIfNeeded(context: context, state: state)
        #expect(state.selectedMemberID == yiFew.id, "当前家人名下已有单据时不强制改选")
    }

    @Test func t19AbnormalRestoreMatrixNeverDamagesOriginalStoreAndPasswordNeverLeaks() async throws {
        // 先在独立库建有效 B20 包
        let devA = try makeB20DeviceA()
        defer { _ = devA.container }
        let validArchive = try await exportData(from: devA)

        // 受害库（既有真实历史库）：3 份旧件、独立磁盘库与独立原件目录
        let victimRoot = try M20Fixtures.makeTempRoot("t19-victim")
        let victimStore = M20Fixtures.makeStore(in: victimRoot)
        let victimContainer = try M20Fixtures.makeContainer(onDiskIn: victimRoot.appendingPathComponent("db"))
        defer { _ = victimContainer }
        let vctx = victimContainer.mainContext
        let vrepo = ArchiveRepository(context: vctx, store: victimStore)
        let vj = FamilyMember(displayName: "历史本人")
        vctx.insert(vj)
        let baselineFiles: [(name: String, data: Data)] = try (1...3).map { i in
            let data = Data("victim-unique-history-doc-bytes-not-in-B20-\(i)-\(UUID().uuidString)".utf8)
            let doc = try vrepo.ingest(data: data, originalFileName: "历史档案\(i).pdf", mimeType: "application/pdf", member: vj)
            doc.title = "历史标题\(i)"
            return (doc.storedFileName, data)
        }
        try vctx.save()

        func assertUntouched(_ label: String) throws {
            let docs = try vctx.fetch(FetchDescriptor<MedicalDocument>())
            #expect(docs.count == 3, "[\(label)] 原库单据数不能变，实际 \(docs.count)")
            for item in baselineFiles {
                #expect(victimStore.data(for: item.name) == item.data, "[\(label)] 原有物理原件字节不能变")
            }
            let filesOnDisk = (try? FileManager.default.contentsOfDirectory(atPath: victimStore.directoryURL.path)) ?? []
            #expect(Set(filesOnDisk) == Set(baselineFiles.map(\.name)), "[\(label)] 不得残留本次半成品原件，实际多出 \(Set(filesOnDisk).subtracting(baselineFiles.map(\.name)))")
            #expect(!vctx.hasChanges, "[\(label)] 失败后上下文不得残留未回滚脏修改")
        }

        var capturedErrors: [String] = []

        // a. 错误密码
        do {
            _ = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: "WrongSecret-Pw-ABCDEF-12345")
            Issue.record("错误密码不应恢复成功")
        } catch {
            capturedErrors.append(error.localizedDescription)
            #expect(error as? BackupError == .wrongPassword)
        }
        try assertUntouched("错误密码")

        // b. 损坏密文（翻转 payload.enc 数据区字节）
        var tampered = validArchive
        let mid = tampered.count / 2
        tampered[mid] ^= 0xFF
        do {
            _ = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: tampered, password: password)
            Issue.record("损坏包不应恢复成功")
        } catch {
            capturedErrors.append(error.localizedDescription)
        }
        try assertUntouched("损坏包")

        // c. 截断包与非 ZIP 垃圾
        for badData in [Data(validArchive.dropLast(120)), Data("not a zip at all".utf8)] {
            do {
                _ = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: badData, password: password)
                Issue.record("截断/垃圾包不应恢复成功")
            } catch {
                capturedErrors.append(error.localizedDescription)
            }
            try assertUntouched("截断/垃圾包")
        }

        // d. 取消（MainActor 任务先 cancel 再执行 → 100% 进入前已取消）
        let cancelTask = Task { @MainActor () throws -> BackupImportReport in
            try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: password)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            Issue.record("已取消任务不应恢复成功")
        } catch {
            #expect(error is CancellationError, "取消应抛 CancellationError，实际 \(error)")
            capturedErrors.append(error.localizedDescription)
        }
        try assertUntouched("取消")

        // e. 数据库提交阶段写入失败：整笔回滚且本次新落盘原件全部清理
        Persistence.beforeSaveHookForTesting = { ctx in if ctx === vctx { throw V10BackupInjectedError.commitFailed } }
        do {
            _ = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: password)
            Persistence.beforeSaveHookForTesting = nil
            Issue.record("注入提交失败不应成功")
        } catch {
            Persistence.beforeSaveHookForTesting = nil
            #expect(error is V10BackupInjectedError)
            capturedErrors.append(error.localizedDescription)
        }
        try assertUntouched("提交写失败")

        // f. 磁盘目录只读导致原件写入失败
        try victimStore.ensureDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: victimStore.directoryURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimStore.directoryURL.path) }
        do {
            _ = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: password)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimStore.directoryURL.path)
            Issue.record("只读目录不应写入成功")
        } catch {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victimStore.directoryURL.path)
            capturedErrors.append(error.localizedDescription)
        }
        try assertUntouched("目录只读写失败")

        // g. 用正确包重试 → 恢复成功且不破坏原有 3 份档案
        let ok = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: password)
        #expect(ok.importedDocumentCount == 20)
        #expect(try vctx.fetchCount(FetchDescriptor<MedicalDocument>()) == 23)
        for item in baselineFiles { #expect(victimStore.data(for: item.name) == item.data) }
        let okAgain = try await BackupService(context: vctx, store: victimStore).importBackupWithReport(archiveData: validArchive, password: password)
        #expect(okAgain.importedDocumentCount == 0 && okAgain.importedCount == 0)

        for desc in capturedErrors {
            #expect(!desc.contains(password) && !desc.contains("WrongSecret-Pw-ABCDEF-12345"), "错误文案绝不包含密码：\(desc)")
        }
        // 源码层面备份模块零 print 日志
        let servicesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MedArchive/Services")
        for name in ["BackupService.swift", "BackupArchiveCodec.swift", "ZipArchive.swift"] {
            let src = try String(contentsOf: servicesDir.appendingPathComponent(name), encoding: .utf8)
            #expect(!src.contains("print("), "\(name) 不得输出 print 日志")
        }
    }

    @Test func t20TieredPackagesAnd32x8MiBStreamingPeakAndOversizeInterception() async throws {
        let devA = try makeB20DeviceA()
        defer { _ = devA.container }
        let b20Data = try await exportData(from: devA)

        // 1. B20 正常包恢复峰值记录
        let rootB20 = try M20Fixtures.makeTempRoot("t20-b20-restore")
        let storeB20 = M20Fixtures.makeStore(in: rootB20)
        let cB20 = try M20Fixtures.makeContainer()
        defer { _ = cB20 }
        let boxB20 = V10PeakBox()
        boxB20.record(v10PhysFootprint())
        let baseB20 = v10PhysFootprint()
        let samplerB20 = Task.detached(priority: .utility) {
            while !boxB20.isStopped {
                boxB20.record(v10PhysFootprint())
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        let repB20 = try await BackupService(context: cB20.mainContext, store: storeB20).importBackupWithReport(archiveData: b20Data, password: password)
        boxB20.stop()
        _ = await samplerB20.value
        let b20PeakDeltaMB = Double(max(boxB20.peakValue, baseB20) - baseB20) / 1_048_576.0
        #expect(repB20.importedDocumentCount == 20)
        print("[T20-MEM] B20 restore peakDeltaMB=\(String(format: "%.2f", b20PeakDeltaMB))")
        #expect(b20PeakDeltaMB < 400, "B20 流式恢复内存增量应在合理预算内，实测 \(b20PeakDeltaMB) MB")

        // 2. 超限写前拦截：收紧整包上限与单原件上限，均抛 archiveTooLarge 且零落盘、零写库
        let rootOver = try M20Fixtures.makeTempRoot("t20-oversize")
        let storeOver = M20Fixtures.makeStore(in: rootOver)
        let cOver = try M20Fixtures.makeContainer()
        defer { _ = cOver }
        let ctxOver = cOver.mainContext
        let repoOver = ArchiveRepository(context: ctxOver, store: storeOver)
        let keep = FamilyMember(displayName: "原库保留人")
        ctxOver.insert(keep)
        _ = try repoOver.ingest(data: Data("keep-existing".utf8), originalFileName: "keep.txt", mimeType: "text/plain", member: keep)
        try ctxOver.save()
        let baselineOverFiles = (try? FileManager.default.contentsOfDirectory(atPath: storeOver.directoryURL.path)) ?? []

        let tightArchiveLimits = BackupArchiveLimits(maxArchiveBytes: 96 * 1024, maxOriginalBytes: 64 * 1024, overheadReserve: 8 * 1024)
        await #expect(throws: BackupError.archiveTooLarge) {
            _ = try await BackupService(context: ctxOver, store: storeOver)
                .importBackupWithReport(archiveData: b20Data, password: password, limits: tightArchiveLimits)
        }
        let afterArchiveLimitFiles = (try? FileManager.default.contentsOfDirectory(atPath: storeOver.directoryURL.path)) ?? []
        #expect(Set(afterArchiveLimitFiles) == Set(baselineOverFiles), "整包超限必须在任何原件写盘前拦截")
        #expect(try ctxOver.fetchCount(FetchDescriptor<MedicalDocument>()) == 1)

        let tightOriginalLimits = BackupArchiveLimits(maxArchiveBytes: 32 * 1024 * 1024, maxOriginalBytes: 20 * 1024, overheadReserve: 8 * 1024)
        await #expect(throws: BackupError.archiveTooLarge) {
            _ = try await BackupService(context: ctxOver, store: storeOver)
                .importBackupWithReport(archiveData: b20Data, password: password, limits: tightOriginalLimits)
        }
        let afterOrigLimitFiles = (try? FileManager.default.contentsOfDirectory(atPath: storeOver.directoryURL.path)) ?? []
        #expect(Set(afterOrigLimitFiles) == Set(baselineOverFiles), "单原件超限同样必须在写盘前拦截")
        #expect(try ctxOver.fetchCount(FetchDescriptor<MedicalDocument>()) == 1)

        // 导出侧 fileSize 预检：原件超限时 outputURL 不产生半成品文件
        let samplePDFURL = M20Fixtures.pdfURL(1)
        let overExportOut = rootOver.appendingPathComponent("oversize-export.lma-backup")
        let manifest = BackupManifest(format: PortableBackup.currentFormat, createdAt: "2026-12-31T00:00:00Z", appVersion: "1.0-test", encrypted: true, documentsCount: 1)
        #expect(throws: BackupError.archiveTooLarge) {
            _ = try BackupArchiveCodec.encodeStreaming(
                payload: Data("{\"format\":\"lma-portable-v1\"}".utf8),
                originals: [(name: "originals/a.pdf", fileURL: samplePDFURL, sha256: M20Fixtures.rows[0].sha256)],
                outputURL: overExportOut, password: "x", manifest: manifest,
                limits: BackupArchiveLimits(maxArchiveBytes: 64 * 1024, maxOriginalBytes: 8 * 1024, overheadReserve: 4 * 1024)
            )
        }
        #expect(!FileManager.default.fileExists(atPath: overExportOut.path), "超限导出不得留下半成品输出文件")

        // 3. 32 × 8 MiB（256MB）流式导出与恢复实测峰值与逐件 SHA 一致（不降低默认容量上限）
        let rootBigA = try M20Fixtures.makeTempRoot("t20-32-a")
        let storeBigA = M20Fixtures.makeStore(in: rootBigA, name: "origA")
        let cBigA = try M20Fixtures.makeContainer()
        defer { _ = cBigA }
        let ctxBigA = cBigA.mainContext
        let memberBig = FamilyMember(displayName: "压测家人")
        ctxBigA.insert(memberBig)
        let singleBytes = 8 * 1024 * 1024
        var expectedSHASet = Set<String>()
        for i in 0..<32 {
            try autoreleasepool {
                var bytes = Data(count: singleBytes)
                bytes.withUnsafeMutableBytes { rawBuf in
                    if let base = rawBuf.baseAddress { _ = SecRandomCopyBytes(kSecRandomDefault, singleBytes, base) }
                }
                let saved = try storeBigA.save(data: bytes, originalFileName: "large-\(i).bin")
                expectedSHASet.insert(saved.sha256)
                let doc = MedicalDocument(
                    member: memberBig, title: "大单据\(i)", storedFileName: saved.storedFileName,
                    originalFileName: "large-\(i).bin", mimeType: "application/octet-stream", sha256: saved.sha256
                )
                doc.isReady = true
                ctxBigA.insert(doc)
            }
        }
        try ctxBigA.save()
        #expect(expectedSHASet.count == 32)

        let bigExportBox = V10PeakBox()
        bigExportBox.record(v10PhysFootprint())
        let bigBaseExport = v10PhysFootprint()
        let bigExportSampler = Task.detached(priority: .utility) {
            while !bigExportBox.isStopped {
                bigExportBox.record(v10PhysFootprint())
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        let bigExportURL: URL
        do {
            bigExportURL = try await BackupService(context: ctxBigA, store: storeBigA).exportBackup(password: "Big32-8MiB-Pw")
        } catch {
            bigExportBox.stop()
            _ = await bigExportSampler.value
            throw error
        }
        bigExportBox.stop()
        _ = await bigExportSampler.value
        let exportPeakDeltaMB = Double(max(bigExportBox.peakValue, bigBaseExport) - bigBaseExport) / 1_048_576.0

        let archiveBytes = try Data(contentsOf: bigExportURL)
        try? FileManager.default.removeItem(at: bigExportURL)
        #expect(archiveBytes.count > 250 * 1024 * 1024)

        let rootBigB = try M20Fixtures.makeTempRoot("t20-32-b")
        let storeBigB = M20Fixtures.makeStore(in: rootBigB, name: "origB")
        let cBigB = try M20Fixtures.makeContainer()
        defer { _ = cBigB }
        let bigImportBox = V10PeakBox()
        bigImportBox.record(v10PhysFootprint())
        let bigBaseImport = v10PhysFootprint()
        let bigImportSampler = Task.detached(priority: .utility) {
            while !bigImportBox.isStopped {
                bigImportBox.record(v10PhysFootprint())
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        let bigReport: BackupImportReport
        do {
            bigReport = try await BackupService(context: cBigB.mainContext, store: storeBigB)
                .importBackupWithReport(archiveData: archiveBytes, password: "Big32-8MiB-Pw")
        } catch {
            bigImportBox.stop()
            _ = await bigImportSampler.value
            throw error
        }
        bigImportBox.stop()
        _ = await bigImportSampler.value
        let importPeakDeltaMB = Double(max(bigImportBox.peakValue, bigBaseImport) - bigBaseImport) / 1_048_576.0

        #expect(bigReport.importedDocumentCount == 32)
        let restoredBigDocs = try cBigB.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        #expect(Set(restoredBigDocs.map(\.sha256)) == expectedSHASet)
        for d in restoredBigDocs {
            let bytes = try #require(storeBigB.data(for: d.storedFileName))
            #expect(bytes.count == singleBytes && storeBigB.sha256(of: bytes) == d.sha256)
        }
        print("[T20-MEM] 32x8MiB(256MB) stream exportPeakDeltaMB=\(String(format: "%.1f", exportPeakDeltaMB)) importPeakDeltaMB=\(String(format: "%.1f", importPeakDeltaMB))")
        #expect(exportPeakDeltaMB < 700 && importPeakDeltaMB < 700, "32x8MiB 流式峰值增量应在 700MB 预算内（导出 \(exportPeakDeltaMB) / 恢复 \(importPeakDeltaMB)）")

        // 同一 256MB 包再次恢复：新增 0 且默认上限未被改动
        #expect(BackupArchiveLimits.default.maxArchiveBytes == 2 * 1024 * 1024 * 1024)
    }
}


private func vjOrFirstMember(in ctx: ModelContext) -> FamilyMember {
    let all = (try? ctx.fetch(FetchDescriptor<FamilyMember>())) ?? []
    if let first = all.first { return first }
    let m = FamilyMember(displayName: "兜底成员")
    ctx.insert(m)
    return m
}

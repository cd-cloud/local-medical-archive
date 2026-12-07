import Foundation
import SwiftData
import Testing
@testable import MedArchive

struct ZipArchiveTests {
    @Test func zipRoundTripAndCorruptionDetection() throws {
        let entries = [
            (name: "manifest.json", data: Data("{\"ok\":true}".utf8)),
            (name: "originals/abc.pdf", data: Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF, 0x42])),
        ]
        let zip = try ZipArchive.write(entries: entries)
        let read = try ZipArchive.read(data: zip)
        #expect(read["manifest.json"] == entries[0].data)
        #expect(read["originals/abc.pdf"] == entries[1].data)

        // 翻转正文 payload 中的一个字节应触发 CRC 校验失败
        var corrupted = zip
        let payloadIdx = corrupted.lastIndex(of: 0x42)!
        corrupted[payloadIdx] ^= 0xFF
        #expect(throws: ZipArchiveError.self) { _ = try ZipArchive.read(data: corrupted) }

        // 路径穿越与重复条目名应在写入侧直接拒绝(防止静默丢条目或解压越界)
        #expect(throws: ZipArchiveError.self) {
            _ = try ZipArchive.write(entries: [(name: "../escape.txt", data: Data("x".utf8))])
        }
        #expect(throws: ZipArchiveError.self) {
            _ = try ZipArchive.write(entries: [
                (name: "a.txt", data: Data("1".utf8)),
                (name: "a.txt", data: Data("2".utf8)),
            ])
        }
    }

    @Test func readsStandardDeflateCompressedZip() throws {
        // 用 Python zipfile(ZIP_DEFLATED) 生成标准压缩 ZIP 的极简合法二进制夹具(单条目 hello.txt = "hello world")
        // 通过内置 Process 之外的方式:直接构造带 method=8 的 ZIP 数据(使用 Apple Compression 压缩 raw deflate)
        let plain = Data("hello local medical archive deflate test 1234567890".utf8)
        let rawDeflate = Data(base64Encoded: "y0jNyclXyMlPTsxRyE1NyQTRiUXJGZllqQopqWk5iSWpCiWpxSUKhkbGJqZm5haWBgA=")!
        let crc = ZipArchive.crc32(of: plain)
        let name = Data("hello.txt".utf8)
        var out = Data()
        func appendLE<T: FixedWidthInteger>(_ v: T, to d: inout Data) {
            var le = v.littleEndian
            Swift.withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        appendLE(UInt32(0x04034b50), to: &out)
        appendLE(UInt16(20), to: &out); appendLE(UInt16(0x0800), to: &out); appendLE(UInt16(8), to: &out)
        appendLE(UInt16(0), to: &out); appendLE(UInt16(0x21), to: &out)
        appendLE(crc, to: &out); appendLE(UInt32(rawDeflate.count), to: &out); appendLE(UInt32(plain.count), to: &out)
        appendLE(UInt16(name.count), to: &out); appendLE(UInt16(0), to: &out)
        out.append(name); out.append(rawDeflate)
        let centralOffset = UInt32(out.count)
        var central = Data()
        appendLE(UInt32(0x02014b50), to: &central)
        appendLE(UInt16(20), to: &central); appendLE(UInt16(20), to: &central)
        appendLE(UInt16(0x0800), to: &central); appendLE(UInt16(8), to: &central)
        appendLE(UInt16(0), to: &central); appendLE(UInt16(0x21), to: &central)
        appendLE(crc, to: &central); appendLE(UInt32(rawDeflate.count), to: &central); appendLE(UInt32(plain.count), to: &central)
        appendLE(UInt16(name.count), to: &central); appendLE(UInt16(0), to: &central); appendLE(UInt16(0), to: &central)
        appendLE(UInt16(0), to: &central); appendLE(UInt16(0), to: &central); appendLE(UInt32(0), to: &central)
        appendLE(UInt32(0), to: &central); central.append(name)
        out.append(central)
        appendLE(UInt32(0x06054b50), to: &out)
        appendLE(UInt16(0), to: &out); appendLE(UInt16(0), to: &out)
        appendLE(UInt16(1), to: &out); appendLE(UInt16(1), to: &out)
        appendLE(UInt32(central.count), to: &out); appendLE(centralOffset, to: &out); appendLE(UInt16(0), to: &out)

        let files = try ZipArchive.read(data: out)
        #expect(files["hello.txt"] == plain)
    }
}

@MainActor
struct BackupAndShareTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self, MedicationRecord.self,
        ])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
    }

    @Test func encryptedBackupExportAndImportRoundTrip() async throws {
        let c1 = try makeContainer()
        let repo1 = ArchiveRepository(context: c1.mainContext)
        try repo1.ensureSeedIndicators()
        try repo1.loadDemoIfNeeded()

        let service1 = BackupService(context: c1.mainContext)
        let fileURL = try await service1.exportBackup(password: "secret-pw-123")
        let archiveData = try Data(contentsOf: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(BackupService.needsPassword(for: archiveData))

        let c2 = try makeContainer()
        let service2 = BackupService(context: c2.mainContext)
        await #expect(throws: BackupError.self) {
            _ = try await service2.importBackup(archiveData: archiveData, password: "wrong-pw")
        }

        let imported = try await service2.importBackup(archiveData: archiveData, password: "secret-pw-123")
        #expect(imported >= 4)
        let members = try c2.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let obs = try c2.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        let exp = try c2.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(members.contains { $0.displayName == "妈妈(演示)" })
        #expect(obs.contains { $0.indicator?.canonicalName == "糖化血红蛋白" && $0.valueNumeric == 7.8 })
        #expect(exp.first?.totalCents == 48650)
        #expect(exp.first?.selfPayCents == 17450)

        // 再次导入同一备份包应幂等,不重复记录
        let again = try await service2.importBackup(archiveData: archiveData, password: "secret-pw-123")
        #expect(again == 0)
        #expect(try c2.mainContext.fetch(FetchDescriptor<ObservationRecord>()).count == obs.count)
    }

    @Test func decryptsDesktopPythonEncryptedBackupFixture() async throws {
        // 由电脑端 Python cryptography 按同一规范生成的加密夹具,验证 CryptoKit 跨平台兼容
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/desktop-encrypted.lma-backup")
        let data = try Data(contentsOf: fixtureURL)
        #expect(BackupService.needsPassword(for: data))

        let container = try makeContainer()
        let service = BackupService(context: container.mainContext)
        _ = try await service.importBackup(archiveData: data, password: "cross-platform-2026")
        let members = try container.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let exp = try container.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(members.contains { $0.displayName == "电脑端成员" })
        #expect(exp.first?.totalCents == 12345)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LMA_LIVE_DESKTOP_BACKUP"] != nil, "Optional live desktop backup requires LMA_LIVE_DESKTOP_BACKUP; tracked fixture is tested separately")) func importsLiveDesktopExportedBackupWhenProvided() async throws {
        let password = ProcessInfo.processInfo.environment["LMA_LIVE_DESKTOP_BACKUP_PW"] ?? "portable-audit-pw"
        let path = ProcessInfo.processInfo.environment["LMA_LIVE_DESKTOP_BACKUP"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/live-desktop-audit.lma-backup").path
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let container = try makeContainer()
        let service = BackupService(context: container.mainContext)
        await #expect(throws: BackupError.self) {
            _ = try await service.importBackup(archiveData: data, password: "wrong-password")
        }
        _ = try await service.importBackup(archiveData: data, password: password)
        let members = try container.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let obs = try container.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        let exp = try container.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        let todos = try container.mainContext.fetch(FetchDescriptor<ActionItemRecord>())
        let docs = try container.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        let meds = try container.mainContext.fetch(FetchDescriptor<MedicationRecord>())
        #expect(members.contains { $0.displayName == "妈妈" && $0.birthYear == 1958 })
        #expect(members.contains { $0.displayName == "爸爸" })
        #expect(obs.contains { $0.valueNumeric == 69.0 })
        #expect(exp.contains { $0.totalCents == 48650 && $0.selfPayCents == 17450 })
        #expect(todos.contains { $0.title.contains("AI建议") })
        #expect(docs.count == 5)
        #expect(meds.contains { $0.drugName == "盐酸二甲双胍缓释片" && $0.dosage == "0.5g" })
    }

    @Test func shareExtensionDropBoxDrainsIntoInboxAndCleansUp() throws {
        let container = try makeContainer()
        let member = FamilyMember(displayName: "本人")
        container.mainContext.insert(member)
        try container.mainContext.save()

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let id = UUID().uuidString
        let payload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        try payload.write(to: tmpDir.appendingPathComponent("\(id).bin"))
        let meta = SharedInboxItem(id: id, originalFileName: "微信分享.jpg", mimeType: "image/jpeg", createdAt: "")
        try JSONEncoder().encode(meta).write(to: tmpDir.appendingPathComponent("\(id).json"))

        let docs = SharedInboxService.drain(inboxDirectory: tmpDir, into: container.mainContext)
        #expect(docs.count == 1)
        #expect(docs[0].title == "微信分享")
        #expect(docs[0].member?.id == member.id)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        #expect(remaining.isEmpty)
    }

    @Test func sharedInboxPrefersCurrentlySelectedMember() throws {
        let key = "lma_selected_member_id"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let container = try makeContainer()
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        container.mainContext.insert(mom)
        container.mainContext.insert(dad)
        try container.mainContext.save()
        UserDefaults.standard.set(dad.id.uuidString, forKey: key)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let id = UUID().uuidString
        try Data([0x01, 0x02, 0x03]).write(to: tmpDir.appendingPathComponent("\(id).bin"))
        let meta = SharedInboxItem(id: id, originalFileName: "爸爸的单据.jpg", mimeType: "image/jpeg", createdAt: "")
        try JSONEncoder().encode(meta).write(to: tmpDir.appendingPathComponent("\(id).json"))

        let docs = SharedInboxService.drain(inboxDirectory: tmpDir, into: container.mainContext)
        #expect(docs.count == 1)
        #expect(docs[0].member?.id == dad.id)
    }

    @Test func importMergesSameNameMemberAndRemapsSameHashDocument() async throws {
        let payload = Data("shared-original-\(UUID().uuidString)".utf8)
        let src = try makeContainer()
        let srcRepo = ArchiveRepository(context: src.mainContext)
        try srcRepo.ensureSeedIndicators()
        let srcMember = FamilyMember(displayName: "妈妈", birthYear: 1958, notes: "青霉素过敏")
        src.mainContext.insert(srcMember)
        let srcDoc = try srcRepo.ingest(data: payload, originalFileName: "lab.pdf", mimeType: "application/pdf", member: srcMember)
        let ind = try srcRepo.findOrCreateIndicator(name: "肌酐")
        src.mainContext.insert(ObservationRecord(
            member: srcMember, indicator: ind, observedAt: ArchiveRepository.parseISODate("2026-11-20")!,
            valueNumeric: 68.5, unit: "umol/L", document: srcDoc, isConfirmed: true
        ))
        try src.mainContext.save()

        let dst = try makeContainer()
        let dstRepo = ArchiveRepository(context: dst.mainContext)
        let dstMember = FamilyMember(displayName: " 妈妈 ")
        dst.mainContext.insert(dstMember)
        let dstDoc = try dstRepo.ingest(data: payload, originalFileName: "copy.pdf", mimeType: "application/pdf", member: dstMember)
        try dst.mainContext.save()

        let url = try await BackupService(context: src.mainContext).exportBackup(password: "pw-remap")
        defer { try? FileManager.default.removeItem(at: url) }
        let archiveData = try Data(contentsOf: url)
        let imported = try await BackupService(context: dst.mainContext).importBackup(archiveData: archiveData, password: "pw-remap")
        #expect(imported == 1)

        let members = try dst.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let docs = try dst.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        let obs = try dst.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        #expect(members.count == 1)
        #expect(members[0].id == dstMember.id && members[0].birthYear == 1958 && members[0].notes == "青霉素过敏")
        #expect(docs.count == 1 && docs[0].id == dstDoc.id)
        #expect(obs.count == 1)
        #expect(obs[0].document?.id == dstDoc.id)
        #expect(obs[0].member?.id == dstMember.id)

        // 再次导入按内容去重不翻倍
        let again = try await BackupService(context: dst.mainContext).importBackup(archiveData: archiveData, password: "pw-remap")
        #expect(again == 0)
    }

    @Test func desktopCandidatesWithoutIdDecodeAndRestore() async throws {
        let json = """
        {"kind":"observation","provider":"rule","name":"肌酐","valueNumeric":68.5,"unit":"umol/L","snippet":"肌酐 68.5"}
        """.data(using: .utf8)!
        let cand = try JSONDecoder().decode(ParsedCandidate.self, from: json)
        #expect(cand.name == "肌酐" && cand.valueNumeric == 68.5)

        let container = try makeContainer()
        let m = FamilyMember(displayName: "妈妈")
        container.mainContext.insert(m)
        try container.mainContext.save()
        let docPayload = Data("desktop-doc-\(UUID().uuidString)".utf8)
        let digest = DocumentStore().sha256(of: docPayload)
        let dto = PortableBackup.DocumentDTO(
            id: UUID().uuidString, memberId: m.id.uuidString, encounterId: nil, title: "化验单",
            documentType: "lab_report", documentDate: "2026-11-20", hospital: "市一医院",
            archiveFile: "originals/\(digest).pdf", originalFilename: "lab.pdf", mimeType: "application/pdf",
            sha256: digest, ocrText: nil, ocrEngine: "none", isReady: true,
            candidates: [cand], confirmedIndices: [], rejectedIndices: [], createdAt: "2026-11-20T00:00:00Z"
        )
        let backup = PortableBackup(
            createdAt: "2026-11-28T00:00:00Z", source: "desktop", members: [], encounters: [],
            documents: [dto], conditions: [], indicators: [], observations: [], actionItems: [], expenses: []
        )
        let jsonData = try JSONEncoder().encode(backup)
        let manifest = try JSONEncoder().encode(BackupManifest(
            format: "lma-portable-v1", createdAt: "2026-11-28T00:00:00Z", appVersion: "0.2.4",
            encrypted: false, kdf: nil, saltHex: nil, documentsCount: 1
        ))
        let zip = try ZipArchive.write(entries: [
            ("manifest.json", manifest), ("data.json", jsonData), ("originals/\(digest).pdf", docPayload),
        ])
        _ = try await BackupService(context: container.mainContext).importBackup(archiveData: zip, password: "")
        let docs = try container.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        let repo = ArchiveRepository(context: container.mainContext)
        #expect(docs.count == 1)
        #expect(repo.candidates(of: docs[0]).count == 1)
        #expect(!repo.isReviewComplete(docs[0]))
    }

    @Test func medicationRecordsSurviveEncryptedBackupRoundTrip() async throws {
        let c1 = try makeContainer()
        let ctx = c1.mainContext
        let m = FamilyMember(displayName: "本人")
        ctx.insert(m)
        let enc = Encounter(member: m, encounterDate: Date(), hospital: "北京大学第三医院")
        ctx.insert(enc)
        ctx.insert(MedicationRecord(
            member: m, drugName: "盐酸二甲双胍缓释片", dosage: "0.5g", frequency: "每日2次 口服",
            durationText: "长期", encounter: enc
        ))
        try ctx.save()

        let url = try await BackupService(context: ctx).exportBackup(password: "secret-123")
        let data = try Data(contentsOf: url)

        let c2 = try makeContainer()
        let imported = try await BackupService(context: c2.mainContext).importBackup(archiveData: data, password: "secret-123")
        #expect(imported == 1)
        let meds = try c2.mainContext.fetch(FetchDescriptor<MedicationRecord>())
        #expect(meds.count == 1)
        #expect(meds[0].drugName == "盐酸二甲双胍缓释片")
        #expect(meds[0].dosage == "0.5g")
        #expect(meds[0].frequency == "每日2次 口服")
        #expect(meds[0].isActive)
        #expect(meds[0].encounter != nil)
    }

    @Test func legacyPortableBackupWithoutMedicationsStillDecodes() throws {
        let json = """
        {
          "format": "lma-portable-v1",
          "createdAt": "2026-11-01T00:00:00Z",
          "source": "ios",
          "members": [],
          "encounters": [],
          "documents": [],
          "conditions": [],
          "indicators": [],
          "observations": [],
          "actionItems": [],
          "expenses": []
        }
        """
        let decoded = try JSONDecoder().decode(PortableBackup.self, from: Data(json.utf8))
        #expect(decoded.medications.isEmpty)
        #expect(decoded.format == "lma-portable-v1")
    }

    @Test func importBackupRejectsCrossMemberOrMalformedMedicationAndRollsBack() async throws {
        let container = try makeContainer()
        let ctx = container.mainContext
        let mom = FamilyMember(displayName: "妈妈")
        let dad = FamilyMember(displayName: "爸爸")
        ctx.insert(mom)
        ctx.insert(dad)
        let dadEnc = Encounter(member: dad, encounterDate: Date(), hospital: "测试医院")
        ctx.insert(dadEnc)
        try ctx.save()

        func makeArchive(medicationJSON: String, includeNewMember: Bool) throws -> Data {
            let memberRows = includeNewMember
                ? #"[{"id":"99999999-9999-9999-9999-999999999999","displayName":"不应落库的新成员","birthYear":null,"notes":null,"createdAt":"2026-12-05T00:00:00Z"}]"#
                : "[]"
            let json = """
            {
              "format": "lma-portable-v1", "createdAt": "2026-12-05T00:00:00Z", "source": "desktop",
              "members": \(memberRows), "encounters": [], "documents": [], "conditions": [],
              "indicators": [], "observations": [], "actionItems": [], "expenses": [],
              "medications": [\(medicationJSON)]
            }
            """
            let manifest = try JSONEncoder().encode(BackupManifest(
                format: "lma-portable-v1", createdAt: "2026-12-05T00:00:00Z", appVersion: "0.2.17",
                encrypted: false, kdf: nil, saltHex: nil, documentsCount: 0
            ))
            return try ZipArchive.write(entries: [
                ("manifest.json", manifest), ("data.json", Data(json.utf8)),
            ])
        }

        let service = BackupService(context: ctx)
        let crossMed = """
        {"id":"\(UUID().uuidString)","memberId":"\(mom.id.uuidString)","encounterId":"\(dadEnc.id.uuidString)",
         "documentId":null,"drugName":"阿莫西林胶囊","dosage":"0.5g","frequency":null,"durationText":null,
         "startDate":"2026-12-05","isActive":true,"notes":null,"sourceSnippet":null,"sourceType":"rule","isConfirmed":true}
        """
        await #expect(throws: BackupError.self) {
            _ = try await service.importBackup(archiveData: try makeArchive(medicationJSON: crossMed, includeNewMember: true), password: "")
        }
        let badDateMed = """
        {"id":"\(UUID().uuidString)","memberId":"\(mom.id.uuidString)","encounterId":null,
         "documentId":null,"drugName":"阿莫西林胶囊","dosage":"0.5g","frequency":null,"durationText":null,
         "startDate":"not-a-date","isActive":true,"notes":null,"sourceSnippet":null,"sourceType":"rule","isConfirmed":true}
        """
        await #expect(throws: BackupError.self) {
            _ = try await service.importBackup(archiveData: try makeArchive(medicationJSON: badDateMed, includeNewMember: true), password: "")
        }

        let members = try ctx.fetch(FetchDescriptor<FamilyMember>())
        #expect(members.count == 2)
        #expect(!members.contains { $0.displayName == "不应落库的新成员" })
        #expect(try ctx.fetch(FetchDescriptor<MedicationRecord>()).isEmpty)
    }
}

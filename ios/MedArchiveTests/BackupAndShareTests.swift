import Foundation
import SwiftData
import Testing
@testable import MedArchive

@Suite(.serialized)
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

    @Test func resolvesOriginalPathsAcrossPlatformsAndRejectsAmbiguousCopies() throws {
        let pdf = Data([0x25, 0x50, 0x44, 0x46, 0x42])
        let legacyAndroid = ["documents/abc.pdf": pdf]
        #expect(try BackupService.resolveOriginal(archiveFile: "documents/abc.pdf", in: legacyAndroid).data == pdf)
        #expect(try BackupService.resolveOriginal(archiveFile: "originals/abc.pdf", in: legacyAndroid).data == pdf)
        let bare = ["abc.pdf": pdf]
        #expect(try BackupService.resolveOriginal(archiveFile: "abc.pdf", in: bare).data == pdf)
        let standard = ["originals/abc.pdf": pdf]
        #expect(try BackupService.resolveOriginal(archiveFile: "abc.pdf", in: standard).data == pdf)
        let sameCopies = ["originals/abc.pdf": pdf, "documents/abc.pdf": pdf]
        #expect(try BackupService.resolveOriginal(archiveFile: "originals/abc.pdf", in: sameCopies).data == pdf)
        let conflicting = ["originals/abc.pdf": pdf, "documents/abc.pdf": Data([0x00, 0x01])]
        #expect(throws: BackupError.self) {
            _ = try BackupService.resolveOriginal(archiveFile: "originals/abc.pdf", in: conflicting)
        }
        #expect(throws: BackupError.self) {
            _ = try BackupService.resolveOriginal(archiveFile: "originals/missing.pdf", in: standard)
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

    @Test func largeEncryptedBackup32x8MiBRecognizesPasswordAndRoundTrips() throws {
        try autoreleasepool {
            var rng = SystemRandomNumberGenerator()
            let chunk = Data((0..<(8 * 1024 * 1024)).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
            var originals: [String: Data] = [:]
            var expectedSHA: [String: String] = [:]
            for idx in 0..<32 {
                let name = "originals/report-\(idx).jpg"
                originals[name] = chunk
                expectedSHA[name] = DocumentStore().sha256(of: chunk)
            }
            let payload = Data("{\"format\":\"lma-portable-v1\"}".utf8)
            let manifest = BackupManifest(
                format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.60",
                encrypted: true, documentsCount: 32
            )
            let archive = try BackupArchiveCodec.encode(payload: payload, originals: originals, password: "pw-large-32", manifest: manifest)
            originals.removeAll(keepingCapacity: false)
            #expect(archive.count > 256 * 1024 * 1024)
            #expect(BackupArchiveCodec.needsPassword(archive), "大型 v2 加密包必须仍被识别为需要密码")
            let opened = try BackupArchiveCodec.decode(archive, password: "pw-large-32")
            #expect(opened.payload == payload)
            for (name, sha) in expectedSHA {
                let restored = try #require(opened.files[name])
                #expect(DocumentStore().sha256(of: restored) == sha, "\(name) SHA-256 必须一致")
            }
        }
    }

    @Test func configurableCapacityLimitsDistinguishOversizeFromCorruptionAndKeepLegacyReadable() throws {
        let tight = BackupArchiveLimits(
            maxArchiveBytes: 64 * 1024, maxOriginalBytes: 32 * 1024,
            maxMetadataBytes: 16 * 1024, maxEntries: 16, overheadReserve: 4 * 1024
        )
        let payload = Data("{\"format\":\"lma-portable-v1\"}".utf8)
        let manifest = BackupManifest(
            format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.60",
            encrypted: true, documentsCount: 2
        )
        let small = try BackupArchiveCodec.encode(
            payload: payload,
            originals: ["originals/a.jpg": Data(repeating: 0x11, count: 12 * 1024),
                        "originals/b.jpg": Data(repeating: 0x22, count: 12 * 1024)],
            password: "pw-tight", manifest: manifest, limits: tight
        )
        #expect(BackupArchiveCodec.needsPassword(small, limits: tight))
        let opened = try BackupArchiveCodec.decode(small, password: "pw-tight", limits: tight)
        #expect(opened.files["originals/a.jpg"]?.count == 12 * 1024)

        // 超过上限时在导出前即明确报 archiveTooLarge，而非模糊的 invalidArchive
        #expect(throws: BackupError.archiveTooLarge) {
            _ = try BackupArchiveCodec.encode(
                payload: payload,
                originals: ["originals/big.jpg": Data(repeating: 0x33, count: 40 * 1024)],
                password: "pw-tight", manifest: manifest, limits: tight
            )
        }

        // 历史上已生成的超限包：仍能识别为需要密码，并在超限时给出 archiveTooLarge 而非损坏报错
        let generous = BackupArchiveLimits(maxArchiveBytes: 256 * 1024, maxOriginalBytes: 128 * 1024, overheadReserve: 8 * 1024)
        let legacyBig = try BackupArchiveCodec.encode(
            payload: payload,
            originals: ["originals/big.jpg": Data(repeating: 0x44, count: 80 * 1024)],
            password: "pw-legacy-big", manifest: manifest, limits: generous
        )
        #expect(BackupArchiveCodec.needsPassword(legacyBig, limits: tight), "超限历史包仍应识别为加密包")
        #expect(throws: BackupError.archiveTooLarge) {
            _ = try BackupArchiveCodec.decode(legacyBig, password: "pw-legacy-big", limits: tight)
        }
    }
}

@MainActor
struct BackupAndShareTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ExpenseRecord.self, MedicationRecord.self,
        ])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
    }

    private func makeIsolatedStore() -> DocumentStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lma-backup-test-\(UUID().uuidString)", isDirectory: true)
        return DocumentStore(originalsDirectory: dir)
    }

    @Test func encryptedBackupExportAndImportRoundTrip() async throws {
        let store = makeIsolatedStore()
        let c1 = try makeContainer()
        let repo1 = ArchiveRepository(context: c1.mainContext, store: store)
        try repo1.ensureSeedIndicators()
        try repo1.loadDemoIfNeeded()

        let service1 = BackupService(context: c1.mainContext, store: store)
        let fileURL = try await service1.exportBackup(password: "secret-pw-123")
        let archiveData = try Data(contentsOf: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(BackupService.needsPassword(for: archiveData))

        let c2 = try makeContainer()
        let service2 = BackupService(context: c2.mainContext, store: makeIsolatedStore())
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
        #expect(exp.contains { $0.totalCents == 48650 && $0.selfPayCents == 17450 })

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
        let docs = try container.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        let meds = try container.mainContext.fetch(FetchDescriptor<MedicationRecord>())
        #expect(members.contains { $0.displayName == "妈妈" && $0.birthYear == 1958 })
        #expect(members.contains { $0.displayName == "爸爸" })
        #expect(obs.contains { $0.valueNumeric == 69.0 })
        #expect(exp.contains { $0.totalCents == 48650 && $0.selfPayCents == 17450 })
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
        let srcStore = makeIsolatedStore()
        let srcRepo = ArchiveRepository(context: src.mainContext, store: srcStore)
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
        let dstStore = makeIsolatedStore()
        let dstRepo = ArchiveRepository(context: dst.mainContext, store: dstStore)
        let dstMember = FamilyMember(displayName: " 妈妈 ")
        dst.mainContext.insert(dstMember)
        let dstDoc = try dstRepo.ingest(data: payload, originalFileName: "copy.pdf", mimeType: "application/pdf", member: dstMember)
        try dst.mainContext.save()

        let url = try await BackupService(context: src.mainContext, store: srcStore).exportBackup(password: "pw-remap")
        defer { try? FileManager.default.removeItem(at: url) }
        let archiveData = try Data(contentsOf: url)
        let imported = try await BackupService(context: dst.mainContext, store: dstStore).importBackup(archiveData: archiveData, password: "pw-remap")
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
            documents: [dto], conditions: [], indicators: [], observations: [], expenses: []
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

    @Test func desktopEncryptedBackupWithActionItemCandidateDecodesAndRemapsIndices() async throws {
        let docPayload = Data("desktop-action-item-\(UUID().uuidString)".utf8)
        let digest = DocumentStore().sha256(of: docPayload)
        let json = """
        {
          "format": "lma-portable-v1", "createdAt": "2026-12-13T00:00:00Z", "source": "desktop",
          "members": [{"id": "m-desk", "displayName": "桌面成员", "birthYear": 1960, "notes": null, "createdAt": "2026-12-01T00:00:00Z"}],
          "encounters": [], "conditions": [], "indicators": [], "observations": [], "expenses": [], "medications": [],
          "documents": [{
            "id": "doc-desk", "memberId": "m-desk", "encounterId": null, "title": "门诊病历",
            "documentType": "outpatient_record", "documentDate": "2026-12-01", "hospital": "某医院",
            "archiveFile": "originals/\(digest).pdf", "originalFilename": "visit.pdf", "mimeType": "application/pdf",
            "sha256": "\(digest)", "ocrText": "某医院门诊病历\\n1周后复查血常规", "ocrEngine": "paperless", "isReady": true,
            "candidates": [
              {"kind": "observation", "provider": "rule", "name": "肌酐", "valueNumeric": 68.5, "unit": "umol/L"},
              {"kind": "action_item", "provider": "rule", "name": "1周后复查血常规", "dateString": "2026-12-08", "actionType": "followup"},
              {"kind": "expense", "provider": "rule", "amountYuan": "120.00"}
            ],
            "confirmedIndices": [0], "rejectedIndices": [2], "createdAt": "2026-12-01T00:00:00Z"
          }]
        }
        """
        let manifest = BackupManifest(
            format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.60",
            encrypted: true, documentsCount: 1
        )
        let archive = try BackupArchiveCodec.encode(
            payload: Data(json.utf8), originals: ["originals/\(digest).pdf": docPayload],
            password: "desk-pw", manifest: manifest
        )
        let container = try makeContainer()
        let ctx = container.mainContext
        _ = try await BackupService(context: ctx).importBackup(archiveData: archive, password: "desk-pw")
        let doc = try #require(ctx.fetch(FetchDescriptor<MedicalDocument>()).first)
        let repo = ArchiveRepository(context: ctx)
        let cands = repo.candidates(of: doc)
        #expect(cands.count == 2)
        #expect(doc.confirmedIndices == [0], "移除中间未知候选后，确认下标应保持为 0")
        #expect(doc.rejectedIndices == [1], "移除中间未知候选后，拒绝下标应重映射为 1")
        #expect(repo.isReviewComplete(doc))
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).isEmpty, "恢复备份不得自动确认生成指标")
        #expect(try ctx.fetch(FetchDescriptor<ExpenseRecord>()).isEmpty)

        // 已知候选类型字段损坏应明确报错，而非静默吞掉
        let corruptJSON = json.replacingOccurrences(of: "\"valueNumeric\": 68.5", with: "\"valueNumeric\": \"bad\"")
        let corruptArchive = try BackupArchiveCodec.encode(
            payload: Data(corruptJSON.utf8), originals: ["originals/\(digest).pdf": docPayload],
            password: "desk-pw", manifest: manifest
        )
        let c2 = try makeContainer()
        await #expect(throws: Error.self) {
            _ = try await BackupService(context: c2.mainContext).importBackup(archiveData: corruptArchive, password: "desk-pw")
        }
        #expect(try c2.mainContext.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
    }

    @Test func sameNameMembersAndUnlinkedSameDayEncountersNeverAutoMerge() async throws {
        func memberPayload(_ by1: Int?, _ by2: Int?) -> Data {
            let b1 = by1.map(String.init) ?? "null"
            let b2 = by2.map(String.init) ?? "null"
            return Data("""
            {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"ios",
             "members":[
               {"id":"\(UUID().uuidString)","displayName":"妈妈","birthYear":\(b1),"notes":null,"createdAt":"2026-12-01T00:00:00Z"},
               {"id":"\(UUID().uuidString)","displayName":"妈妈","birthYear":\(b2),"notes":null,"createdAt":"2026-12-01T00:00:00Z"}
             ],
             "encounters":[],"documents":[],"conditions":[],"indicators":[],"observations":[],"expenses":[],"medications":[]}
            """.utf8)
        }
        for (by1, by2) in [(1950, 1980), (1958, 1958), (nil, nil)] as [(Int?, Int?)] {
            let manifest = BackupManifest(format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.60", encrypted: false, documentsCount: 0)
            let zip = try ZipArchive.write(entries: [("manifest.json", try JSONEncoder().encode(manifest)), ("data.json", memberPayload(by1, by2))])
            let c = try makeContainer()
            _ = try await BackupService(context: c.mainContext).importBackup(archiveData: zip, password: "")
            let members = try c.mainContext.fetch(FetchDescriptor<FamilyMember>())
            #expect(members.count == 2, "同名(\(by1 ?? -1),\(by2 ?? -1))必须保留两个独立 ID")
            #expect(Set(members.map(\.id)).count == 2)
            _ = try await BackupService(context: c.mainContext).importBackup(archiveData: zip, password: "")
            #expect(try c.mainContext.fetch(FetchDescriptor<FamilyMember>()).count == 2, "重复导入必须幂等")
        }

        // 本地已有同名成员但无共享原件或出生年冲突时，不得合并
        let existing = try makeContainer()
        let localMom = FamilyMember(displayName: "妈妈", birthYear: 1950)
        existing.mainContext.insert(localMom)
        let day = ArchiveRepository.parseISODate("2026-12-05")
        existing.mainContext.insert(Encounter(member: localMom, encounterDate: day, hospital: "某三甲医院", department: "内分泌科", diagnosisText: "本地空壳"))
        try existing.mainContext.save()

        let src = try makeContainer()
        let srcMom = FamilyMember(displayName: " 妈妈 ", birthYear: 1980)
        src.mainContext.insert(srcMom)
        src.mainContext.insert(Encounter(member: srcMom, encounterDate: day, hospital: "某三甲医院", department: "内分泌科", diagnosisText: "上午抽血"))
        src.mainContext.insert(Encounter(member: srcMom, encounterDate: day, hospital: "某三甲医院", department: "内分泌科", diagnosisText: "下午复诊"))
        try src.mainContext.save()
        let url = try await BackupService(context: src.mainContext).exportBackup(password: "pw")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        _ = try await BackupService(context: existing.mainContext).importBackup(archiveData: data, password: "pw")
        #expect(try existing.mainContext.fetch(FetchDescriptor<FamilyMember>()).count == 2, "出生年冲突不得合并")
        let encs = try existing.mainContext.fetch(FetchDescriptor<Encounter>())
        #expect(encs.count == 3, "缺乏共享原件来源关联时，同日同院同科就诊不得自动配对合并")
    }

    @Test func sameDayDistinctTimeObservationsPreservedAndInvalidOrCrossMemberRejected() async throws {
        let src = try makeContainer()
        let srcCtx = src.mainContext
        let repo = ArchiveRepository(context: srcCtx)
        try repo.ensureSeedIndicators()
        let m = FamilyMember(displayName: "本人")
        srcCtx.insert(m)
        let ind = try repo.findOrCreateIndicator(name: "空腹血糖")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let t08 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 8, minute: 0)))
        let t10 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 10, minute: 0)))
        srcCtx.insert(ObservationRecord(member: m, indicator: ind, observedAt: t08, valueNumeric: 5.6, unit: "mmol/L"))
        srcCtx.insert(ObservationRecord(member: m, indicator: ind, observedAt: t10, valueNumeric: 5.6, unit: "mmol/L"))
        let other = FamilyMember(displayName: "爸爸")
        srcCtx.insert(other)
        let dadEnc = Encounter(member: other, encounterDate: t08, hospital: "某医院")
        srcCtx.insert(dadEnc)
        try srcCtx.save()

        let url = try await BackupService(context: srcCtx).exportBackup(password: "pw-time")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        let dst = try makeContainer()
        let added = try await BackupService(context: dst.mainContext).importBackup(archiveData: data, password: "pw-time")
        #expect(added == 2, "同日 08:00 与 10:00 的同值手工测量必须全部保留")
        let hours = try dst.mainContext.fetch(FetchDescriptor<ObservationRecord>()).map { cal.component(.hour, from: $0.observedAt) }.sorted()
        #expect(hours == [8, 10])
        #expect(try await BackupService(context: dst.mainContext).importBackup(archiveData: data, password: "pw-time") == 0)

        // 非法时间禁止兜底成今天；跨成员关联必须回滚
        let badTimeJSON = """
        {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"desktop",
         "members":[{"id":"m1","displayName":"本人","birthYear":1990,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}],
         "encounters":[],"documents":[],"conditions":[],
         "indicators":[{"id":"i1","categoryName":"血常规","canonicalName":"空腹血糖","aliases":[],"commonUnits":["mmol/L"],"loinc":null,"isActive":true}],
         "observations":[{"id":"o1","memberId":"m1","indicatorId":"i1","observedAt":"not-a-date","valueNumeric":5.6,"unit":"mmol/L","isConfirmed":true}],
         "expenses":[],"medications":[]}
        """
        let crossJSON = """
        {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"desktop",
         "members":[{"id":"m1","displayName":"妈妈","birthYear":1960,"notes":null,"createdAt":"2026-12-01T00:00:00Z"},
                    {"id":"m2","displayName":"爸爸","birthYear":1958,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}],
         "encounters":[{"id":"e2","memberId":"m2","encounterDate":"2026-12-05","hospital":"某医院","department":null,"encounterType":"outpatient","diagnosisText":null,"summaryText":null,"sourceType":"manual","createdAt":"2026-12-01T00:00:00Z"}],
         "documents":[],"conditions":[],
         "indicators":[{"id":"i1","categoryName":"血常规","canonicalName":"空腹血糖","aliases":[],"commonUnits":["mmol/L"],"loinc":null,"isActive":true}],
         "observations":[{"id":"o1","memberId":"m1","encounterId":"e2","indicatorId":"i1","observedAt":"2026-12-05T08:00:00+08:00","valueNumeric":5.6,"unit":"mmol/L","isConfirmed":true}],
         "expenses":[],"medications":[]}
        """
        let manifest = try JSONEncoder().encode(BackupManifest(format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.60", encrypted: false, documentsCount: 0))
        for raw in [badTimeJSON, crossJSON] {
            let zip = try ZipArchive.write(entries: [("manifest.json", manifest), ("data.json", Data(raw.utf8))])
            let c = try makeContainer()
            await #expect(throws: BackupError.self) {
                _ = try await BackupService(context: c.mainContext).importBackup(archiveData: zip, password: "")
            }
            #expect(try c.mainContext.fetch(FetchDescriptor<ObservationRecord>()).isEmpty)
        }
    }

    @Test func r7MemberPairingIsOrderIndependentAndFlagsCompetition() async throws {
        let pdf = Data("r7-shared-\(UUID().uuidString)".utf8)
        let store = makeIsolatedStore()
        let sha = store.sha256(of: pdf)
        for order in [["local-a", "other-b"], ["other-b", "local-a"]] {
            let dst = try makeContainer()
            let dstCtx = dst.mainContext
            let localA = FamilyMember(displayName: "妈妈")
            localA.id = BackupService.deterministicUUID(for: "local-a")
            dstCtx.insert(localA)
            let stored = try store.save(data: pdf, originalFileName: "a.pdf")
            let localDoc = MedicalDocument(member: localA, title: "化验单", storedFileName: stored.storedFileName, originalFileName: "a.pdf", mimeType: "application/pdf", sha256: sha)
            dstCtx.insert(localDoc)
            try dstCtx.save()

            let aID = BackupService.deterministicUUID(for: "local-a").uuidString
            let bID = BackupService.deterministicUUID(for: "other-b").uuidString
            let memberRows: [String: String] = [
                "local-a": #"{"id":""# + aID + #"","displayName":"妈妈","birthYear":null,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}"#,
                "other-b": #"{"id":""# + bID + #"","displayName":"妈妈","birthYear":null,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}"#,
            ]
            let json = """
            {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"desktop",
             "members":[\(memberRows[order[0]]!),\(memberRows[order[1]]!)],
             "encounters":[{"id":"enc-b","memberId":"\(bID)","encounterDate":"2026-12-01","hospital":"乙医院","department":null,"encounterType":"outpatient","diagnosisText":"B的就诊","summaryText":null,"sourceType":"manual","createdAt":"2026-12-01T00:00:00Z"}],
             "documents":[{"id":"doc-b","memberId":"\(bID)","encounterId":"enc-b","title":"化验单","documentType":"lab_report","documentDate":"2026-12-01","hospital":null,"archiveFile":"originals/\(sha).pdf","originalFilename":"a.pdf","mimeType":"application/pdf","sha256":"\(sha)","ocrText":null,"ocrEngine":"none","isReady":false,"confirmedIndices":[],"rejectedIndices":[],"createdAt":"2026-12-01T00:00:00Z"}],
             "conditions":[],"indicators":[],"observations":[],"expenses":[],"medications":[]}
            """
            let manifest = try JSONEncoder().encode(BackupManifest(format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.62", encrypted: false, documentsCount: 1))
        let zip = try ZipArchive.write(entries: [("manifest.json", manifest), ("data.json", Data(json.utf8)), ("originals/\(sha).pdf", pdf)])
            _ = try await BackupService(context: dstCtx, store: makeIsolatedStore()).importBackup(archiveData: zip, password: "")
            #expect(try dstCtx.fetch(FetchDescriptor<FamilyMember>()).count == 2, "顺序 \(order) 必须保留两位独立成员")
            let encB = try #require(dstCtx.fetch(FetchDescriptor<Encounter>()).first { $0.diagnosisText == "B的就诊" })
            #expect(encB.member?.id == BackupService.deterministicUUID(for: "other-b"), "顺序 \(order) 下 B 的就诊不得挂到 A 名下")
        }

        // 两名未匹配同名成员争用同一本地成员时：均保持独立并给出冲突警告
        let dst2 = try makeContainer()
        let ctx2 = dst2.mainContext
        let localMom = FamilyMember(displayName: "妈妈")
        ctx2.insert(localMom)
        let s2 = try DocumentStore().save(data: pdf, originalFileName: "a.pdf")
        ctx2.insert(MedicalDocument(member: localMom, title: "化验单", storedFileName: s2.storedFileName, originalFileName: "a.pdf", mimeType: "application/pdf", sha256: sha))
        try ctx2.save()
        let b1 = UUID().uuidString, b2 = UUID().uuidString
        let compJSON = """
        {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"desktop",
         "members":[{"id":"\(b1)","displayName":"妈妈","birthYear":null,"notes":null,"createdAt":"2026-12-01T00:00:00Z"},
                    {"id":"\(b2)","displayName":"妈妈","birthYear":null,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}],
         "encounters":[],
         "documents":[{"id":"d1","memberId":"\(b1)","title":"化验单","archiveFile":"originals/\(sha).pdf","originalFilename":"a.pdf","mimeType":"application/pdf","sha256":"\(sha)","ocrEngine":"none","isReady":false,"confirmedIndices":[],"rejectedIndices":[],"createdAt":"2026-12-01T00:00:00Z"},
                      {"id":"d2","memberId":"\(b2)","title":"化验单","archiveFile":"originals/\(sha).pdf","originalFilename":"a.pdf","mimeType":"application/pdf","sha256":"\(sha)","ocrEngine":"none","isReady":false,"confirmedIndices":[],"rejectedIndices":[],"createdAt":"2026-12-01T00:00:00Z"}],
         "conditions":[],"indicators":[],"observations":[],"expenses":[],"medications":[]}
        """
        let manifest = try JSONEncoder().encode(BackupManifest(format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.62", encrypted: false, documentsCount: 2))
        let zip2 = try ZipArchive.write(entries: [("manifest.json", manifest), ("data.json", Data(compJSON.utf8)), ("originals/\(sha).pdf", pdf)])
        let report = try await BackupService(context: ctx2).importBackupWithReport(archiveData: zip2, password: "")
        #expect(try ctx2.fetch(FetchDescriptor<FamilyMember>()).count == 3)
        #expect(report.warnings.contains { $0.contains("冲突") })
    }

    @Test func r6SameDocumentIDWithChangedContentSavesNewVersionAndLinksRecords() async throws {
        let v1 = Data("r6-v1-\(UUID().uuidString)".utf8)
        let v2 = Data("r6-v2-merged-\(UUID().uuidString)".utf8)
        let sha1 = DocumentStore().sha256(of: v1), sha2 = DocumentStore().sha256(of: v2)
        func makeV(_ sha: String, _ bytes: Data, _ obsID: String) throws -> Data {
            let json = """
            {"format":"lma-portable-v1","createdAt":"2026-12-13T00:00:00Z","source":"desktop",
             "members":[{"id":"m-1","displayName":"本人","birthYear":1990,"notes":null,"createdAt":"2026-12-01T00:00:00Z"}],
             "encounters":[],
             "documents":[{"id":"doc-merge","memberId":"m-1","title":"检验单","documentType":"lab_report","documentDate":"2026-12-01","hospital":null,"archiveFile":"originals/\(sha).pdf","originalFilename":"lab.pdf","mimeType":"application/pdf","sha256":"\(sha)","ocrText":null,"ocrEngine":"none","isReady":false,"confirmedIndices":[],"rejectedIndices":[],"createdAt":"2026-12-01T00:00:00Z"}],
             "conditions":[],
             "indicators":[{"id":"ind-1","categoryName":"血常规","canonicalName":"空腹血糖","aliases":[],"commonUnits":["mmol/L"],"loinc":null,"isActive":true}],
             "observations":[{"id":"\(obsID)","memberId":"m-1","documentId":"doc-merge","indicatorId":"ind-1","observedAt":"2026-12-01T08:00:00+08:00","valueNumeric":5.6,"unit":"mmol/L","sourceType":"manual","isConfirmed":true}],
             "expenses":[],"medications":[]}
            """
            let manifest = try JSONEncoder().encode(BackupManifest(format: "lma-portable-v1", createdAt: "2026-12-13T00:00:00Z", appVersion: "0.2.62", encrypted: false, documentsCount: 1))
            return try ZipArchive.write(entries: [("manifest.json", manifest), ("data.json", Data(json.utf8)), ("originals/\(sha).pdf", bytes)])
        }
        let c = try makeContainer()
        let ctx = c.mainContext
        let svc = BackupService(context: ctx)
        _ = try await svc.importBackup(archiveData: makeV(sha1, v1, "obs-v1"), password: "")
        let report = try await svc.importBackupWithReport(archiveData: makeV(sha2, v2, "obs-v2"), password: "")
        let docs = try ctx.fetch(FetchDescriptor<MedicalDocument>())
        #expect(docs.count == 2, "同 ID 异摘要必须保留本地旧件并另存新版")
        #expect(Set(docs.map(\.sha256)) == [sha1, sha2])
        #expect(report.warnings.contains { $0.contains("版本冲突") })
        let obs2 = try #require(ctx.fetch(FetchDescriptor<ObservationRecord>()).first { $0.valueNumeric == 5.6 && $0.id == BackupService.deterministicUUID(for: "obs-v2") })
        #expect(obs2.document?.sha256 == sha2, "新版指标必须关联到新版单据")
        let again = try await svc.importBackupWithReport(archiveData: makeV(sha2, v2, "obs-v2"), password: "")
        #expect(again.importedCount == 0)
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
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

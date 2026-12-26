import CryptoKit
import Darwin
import Foundation
import Security
import SwiftData
import Testing
import UIKit
@testable import MedArchive

private func currentPhysFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
}

private final class FootprintSampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var stopped = false

    func record(_ value: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if value > peak { peak = value }
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    var peakFootprint: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
}

@Suite(.serialized)
@MainActor
struct StreamingBackupAndSafetyTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LMAStreamTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeStore(in root: URL, name: String) -> DocumentStore {
        DocumentStore(originalsDirectory: root.appendingPathComponent(name, isDirectory: true))
    }

    private func samplePNG(_ tag: String, color: UIColor = .white) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
            UIColor.black.setFill()
            (tag as NSString).draw(at: CGPoint(x: 6, y: 14), withAttributes: [
                .font: UIFont.systemFont(ofSize: 14),
                .foregroundColor: UIColor.black,
            ])
        }.pngData()!
    }

    private func randomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status: OSStatus = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return OSStatus(-1) }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: "StreamingBackupAndSafetyTests", code: Int(status))
        }
        return data
    }

    private func makePortablePayload(
        originals: [(name: String, data: Data)]
    ) -> (backup: PortableBackup, member1ID: String, member2ID: String, expenseMemberID: String) {
        let m1 = PortableBackup.MemberDTO(
            id: UUID().uuidString, displayName: "妈妈", birthYear: 1962, notes: "高血压随访",
            createdAt: "2026-12-01T08:00:00Z"
        )
        let m2 = PortableBackup.MemberDTO(
            id: UUID().uuidString, displayName: "爸爸", birthYear: 1960, notes: nil,
            createdAt: "2026-12-01T08:05:00Z"
        )
        let enc = PortableBackup.EncounterDTO(
            id: UUID().uuidString, memberId: m1.id, encounterDate: "2026-12-10",
            hospital: "示例市人民医院", department: "消化内科", encounterType: "exam",
            diagnosisText: "慢性胃炎", summaryText: "定期复查", sourceType: "manual",
            createdAt: "2026-12-10T09:00:00Z",
            collectionId: nil, collectionName: nil, collectionStatus: nil, collectionNote: nil,
            examItemsText: "胃镜、幽门螺杆菌检测"
        )
        let docs = originals.enumerated().map { idx, item in
            PortableBackup.DocumentDTO(
                id: UUID().uuidString,
                memberId: idx == 0 ? m1.id : m2.id,
                encounterId: idx == 0 ? enc.id : nil,
                title: "单据\(idx + 1)",
                documentType: "lab_report",
                documentDate: "2026-12-10",
                hospital: "示例市人民医院",
                archiveFile: item.name,
                originalFilename: (item.name as NSString).lastPathComponent,
                mimeType: "image/png",
                sha256: ZipArchive.sha256Hex(of: item.data),
                ocrText: nil,
                ocrEngine: "none",
                isReady: true,
                candidates: nil,
                confirmedIndices: [],
                rejectedIndices: [],
                createdAt: "2026-12-10T10:00:00Z",
                droppedUnsupportedCandidates: false
            )
        }
        // 独立费用：挂在 m2（成员2）名下，不挂任何 encounter
        let exp = PortableBackup.ExpenseDTO(
            id: UUID().uuidString,
            encounterId: nil,
            documentId: nil,
            expenseDate: "2026-12-11",
            totalAmountCents: 12850,
            selfPayAmountCents: 12850,
            insurancePaidAmountCents: 0,
            reimbursedAmountCents: nil,
            reimbursementStatus: "not_required",
            notes: "独立门诊费用",
            sourceType: "manual",
            isConfirmed: true,
            memberId: m2.id
        )
        let backup = PortableBackup(
            createdAt: "2026-12-12T00:00:00Z",
            source: "ios",
            members: [m1, m2],
            encounters: [enc],
            documents: docs,
            conditions: [],
            indicators: [],
            observations: [],
            expenses: [exp],
            medications: []
        )
        return (backup, m1.id, m2.id, m2.id)
    }

    // MARK: 1. 流式加密导出 → 原 decode 解码（向后兼容新写旧读）

    @Test func streamingEncryptedExportDecodesWithLegacyDecodeAndPreservesBytesAndMemberIDs() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let png1 = samplePNG("A1", color: .systemBlue)
        let png2 = samplePNG("B2", color: .systemGreen)
        let origSpecs: [(name: String, data: Data)] = [
            (name: "originals/report-1.png", data: png1),
            (name: "originals/report-2.png", data: png2),
        ]
        let (backup, m1ID, m2ID, expMemberID) = makePortablePayload(originals: origSpecs)
        let payloadData = try JSONEncoder().encode(backup)

        var originalsArg: [(name: String, fileURL: URL, sha256: String)] = []
        for (idx, spec) in origSpecs.enumerated() {
            let fileURL = tempRoot.appendingPathComponent("orig-\(idx).png")
            try spec.data.write(to: fileURL)
            originalsArg.append((
                name: spec.name,
                fileURL: fileURL,
                sha256: ZipArchive.sha256Hex(of: spec.data)
            ))
        }

        let outURL = tempRoot.appendingPathComponent("stream-v2.lma-backup")
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat,
            createdAt: "2026-12-12T00:00:00Z",
            appVersion: "test-stream",
            encrypted: true,
            documentsCount: origSpecs.count
        )
        let writtenURL = try BackupArchiveCodec.encodeStreaming(
            payload: payloadData,
            originals: originalsArg,
            outputURL: outURL,
            password: "TestPass123",
            manifest: manifest
        )
        #expect(writtenURL == outURL)
        #expect(FileManager.default.fileExists(atPath: outURL.path))

        let archiveData = try Data(contentsOf: outURL)
        #expect(BackupService.needsPassword(for: archiveData))
        #expect(BackupArchiveCodec.needsPassword(archiveData))

        let outerHeaders = try ZipArchive.listEntries(in: archiveData)
        let outerNames = Set(outerHeaders.map(\.name))
        #expect(outerNames.contains("payload.enc"))
        #expect(outerNames.contains("manifest.json"))
        #expect(outerNames.contains("checksums.txt"))
        #expect(!outerNames.contains("data.json"), "v2 加密包外层不得明文暴露 data.json")

        // 原有读取器 decode（未标注第一参数 archive:）
        let opened = try BackupArchiveCodec.decode(archiveData, password: "TestPass123")
        #expect(opened.payload == payloadData)
        let decoded = try JSONDecoder().decode(PortableBackup.self, from: opened.payload)
        #expect(decoded.format == PortableBackup.currentFormat)
        #expect(decoded.members.map(\.id) == [m1ID, m2ID])
        #expect(decoded.encounters.count == 1)
        #expect(decoded.encounters.first?.examItemsText == "胃镜、幽门螺杆菌检测")
        #expect(decoded.documents.count == 2)
        #expect(Set(decoded.documents.compactMap(\.memberId)) == Set([m1ID, m2ID]))
        #expect(decoded.documents.first(where: { $0.memberId == m1ID })?.encounterId == decoded.encounters.first?.id)
        #expect(decoded.expenses.count == 1)
        #expect(decoded.expenses.first?.memberId == expMemberID)
        #expect(decoded.expenses.first?.encounterId == nil)

        for spec in origSpecs {
            let restored = try #require(opened.files[spec.name])
            #expect(restored == spec.data, "\(spec.name) 字节必须与原件完全一致")
            #expect(ZipArchive.sha256Hex(of: restored) == ZipArchive.sha256Hex(of: spec.data))
        }
        for item in originalsArg {
            let diskData = try Data(contentsOf: item.fileURL)
            #expect(ZipArchive.sha256Hex(of: diskData) == item.sha256)
        }
    }

    // MARK: 2. 原 encode 旧包 → openStreaming（新读兼容旧写 + 明文 + legacy session）

    @Test func legacyEncodePackagesOpenWithStreamingSessionAcrossEncryptedPlaintextAndLegacyFiles() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dataA = samplePNG("oldA", color: .systemOrange)
        let dataB = samplePNG("oldB", color: .systemPurple)
        let originalsDict: [String: Data] = [
            "originals/legacy-a.png": dataA,
            "documents/legacy-b.png": dataB,
        ]
        let (backup, _, _, _) = makePortablePayload(originals: [
            (name: "originals/legacy-a.png", data: dataA),
            (name: "originals/legacy-b.png", data: dataB),
        ])
        let jsonData = try JSONEncoder().encode(backup)
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat,
            createdAt: "2026-12-12T00:00:00Z",
            appVersion: "test-legacy",
            encrypted: true,
            documentsCount: originalsDict.count
        )

        // 原 encode 加密 v2 包 → openStreaming
        let legacyEncArchive = try BackupArchiveCodec.encode(
            payload: jsonData, originals: originalsDict, password: "LegacyPw1", manifest: manifest
        )
        #expect(BackupService.needsPassword(for: legacyEncArchive))
        let encSession = try BackupArchiveCodec.openStreaming(archiveData: legacyEncArchive, password: "LegacyPw1")
        defer { encSession.cleanup() }
        #expect(encSession.legacyFiles == nil)
        #expect(encSession.payload == jsonData)
        #expect(try encSession.dataForEntry(named: "data.json") == jsonData)
        let decoded = try JSONDecoder().decode(PortableBackup.self, from: encSession.payload)
        #expect(decoded.members.count == 2)
        #expect(decoded.expenses.first?.memberId == decoded.members[1].id)

        // archiveFile 写 originals/ 但包内是 documents/ 路径也应通过候选路径解析到
        let resA = try encSession.resolveOriginalData(archiveFile: "originals/legacy-a.png")
        #expect(resA.key == "originals/legacy-a.png" && resA.data == dataA)
        let resB = try encSession.resolveOriginalData(archiveFile: "originals/legacy-b.png")
        #expect(resB.key == "documents/legacy-b.png" && resB.data == dataB)
        #expect(try encSession.dataForEntry(named: "originals/absent.png") == nil)
        #expect(throws: BackupError.missingOriginal) {
            _ = try encSession.resolveOriginalData(archiveFile: "originals/absent.png")
        }
        encSession.cleanup()
        encSession.cleanup() // 重复 cleanup 必须幂等安全

        // 原 encode 明文包（password = ""）→ openStreaming
        let plainArchive = try BackupArchiveCodec.encode(
            payload: jsonData, originals: originalsDict, password: "", manifest: manifest
        )
        #expect(!BackupService.needsPassword(for: plainArchive))
        let plainSession = try BackupArchiveCodec.openStreaming(archiveData: plainArchive, password: "")
        defer { plainSession.cleanup() }
        #expect(plainSession.legacyFiles == nil)
        #expect(plainSession.payload == jsonData)
        #expect(try plainSession.dataForEntry(named: "data.json") == jsonData)
        #expect(try plainSession.resolveOriginalData(archiveFile: "originals/legacy-a.png").data == dataA)
        plainSession.cleanup()

        // v1 老包回退：sessionFromLegacyDecoded 把内存 files 包成统一 session
        let legacyOpened = BackupArchiveCodec.Opened(
            payload: jsonData,
            files: ["documents/legacy-a.png": dataA]
        )
        let legacySession = try BackupArchiveCodec.sessionFromLegacyDecoded(legacyOpened)
        defer { legacySession.cleanup() }
        #expect(legacySession.payload == jsonData)
        #expect(legacySession.legacyFiles != nil)
        let legacyRes = try legacySession.resolveOriginalData(archiveFile: "originals/legacy-a.png")
        #expect(legacyRes.key == "documents/legacy-a.png" && legacyRes.data == dataA)
        #expect(try legacySession.dataForEntry(named: "documents/legacy-a.png") == nil)
        legacySession.cleanup()
    }

    // MARK: 3. 错密码与篡改拒绝 + 明文流式 roundtrip + StreamingZipWriter 原语

    @Test func wrongPasswordAndTamperedChecksumsAreRejectedAtOpenAndPlaintextStreamingRoundTrips() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pngData = samplePNG("tamper", color: .systemTeal)
        let origFile = tempRoot.appendingPathComponent("tamper-orig.png")
        try pngData.write(to: origFile)
        let payload = Data("{\"format\":\"lma-portable-v1\",\"ok\":true}".utf8)
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat, createdAt: "2026-12-12T00:00:00Z",
            appVersion: "test-tamper", encrypted: true, documentsCount: 1
        )
        let encURL = tempRoot.appendingPathComponent("enc.lma-backup")
        _ = try BackupArchiveCodec.encodeStreaming(
            payload: payload,
            originals: [(name: "originals/tamper-orig.png", fileURL: origFile, sha256: ZipArchive.sha256Hex(of: pngData))],
            outputURL: encURL, password: "TestPass123", manifest: manifest
        )
        let encArchive = try Data(contentsOf: encURL)

        // 错密码与空密码都必须抛 .wrongPassword
        #expect(throws: BackupError.wrongPassword) {
            _ = try BackupArchiveCodec.openStreaming(archiveData: encArchive, password: "WrongPassword!")
        }
        #expect(throws: BackupError.wrongPassword) {
            _ = try BackupArchiveCodec.openStreaming(archiveData: encArchive, password: "")
        }

        // 外层 checksums.txt 篡改：openStreaming 一开始就会校验外层 checksums，直接抛 checksumMismatch
        let outerHeaders = try ZipArchive.listEntries(in: encArchive)
        var outerFiles: [String: Data] = [:]
        for header in outerHeaders {
            outerFiles[header.name] = try ZipArchive.entryData(header, in: encArchive)
        }
        let payloadEnc = try #require(outerFiles["payload.enc"])
        let manifestJSON = try #require(outerFiles["manifest.json"])
        let badOuterChecksums = Data((
            "\(String(repeating: "0", count: 64))  payload.enc\n" +
            "\(ZipArchive.sha256Hex(of: manifestJSON))  manifest.json\n"
        ).utf8)
        let tamperedOuter = try ZipArchive.write(entries: [
            (name: "payload.enc", data: payloadEnc),
            (name: "manifest.json", data: manifestJSON),
            (name: "checksums.txt", data: badOuterChecksums),
        ])
        #expect(throws: BackupError.checksumMismatch) {
            _ = try BackupArchiveCodec.openStreaming(archiveData: tamperedOuter, password: "TestPass123")
        }

        // 内层 checksums.txt 篡改（外层 hash 与 AES-GCM tag 全部合法，只有内层 data.json 的 sha 不符）：
        // 读 openStreaming 源码确认：解密后写临时 zip 并 verifyStreamingChecksums(required: true) 在 openStreaming 内执行 → 当场抛 checksumMismatch
        let innerBadChecksums = Data((
            "\(String(repeating: "0", count: 64))  data.json\n" +
            "\(ZipArchive.sha256Hex(of: pngData))  originals/tamper-orig.png\n"
        ).utf8)
        let innerTampered = try ZipArchive.write(entries: [
            (name: "data.json", data: payload),
            (name: "originals/tamper-orig.png", data: pngData),
            (name: "checksums.txt", data: innerBadChecksums),
        ])
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let key = BackupArchiveCodec.deriveKey(password: "TestPass123", salt: salt)
        let sealed = try AES.GCM.seal(innerTampered, using: key)
        let combined = try #require(sealed.combined)
        let saltHex = salt.map { String(format: "%02x", $0) }.joined()
        var encManifest = manifest
        encManifest.format = BackupArchiveCodec.encryptedFormat
        encManifest.encrypted = true
        encManifest.kdf = "HKDF-SHA256-128bit-info-lma-backup-v1"
        encManifest.saltHex = saltHex
        let encManifestData = try JSONEncoder().encode(encManifest)
        let validOuterChecksums = Data((
            "\(ZipArchive.sha256Hex(of: combined))  payload.enc\n" +
            "\(ZipArchive.sha256Hex(of: encManifestData))  manifest.json\n"
        ).utf8)
        let innerTamperedArchive = try ZipArchive.write(entries: [
            (name: "payload.enc", data: combined),
            (name: "manifest.json", data: encManifestData),
            (name: "checksums.txt", data: validOuterChecksums),
        ])
        #expect(throws: BackupError.checksumMismatch) {
            _ = try BackupArchiveCodec.openStreaming(archiveData: innerTamperedArchive, password: "TestPass123")
        }

        // 明文 encodeStreaming（password = ""）→ openStreaming 非加密 session roundtrip
        let plainURL = tempRoot.appendingPathComponent("plain-stream.lma-backup")
        _ = try BackupArchiveCodec.encodeStreaming(
            payload: payload,
            originals: [(name: "originals/tamper-orig.png", fileURL: origFile, sha256: ZipArchive.sha256Hex(of: pngData))],
            outputURL: plainURL, password: "", manifest: manifest
        )
        let plainArchive = try Data(contentsOf: plainURL)
        #expect(!BackupService.needsPassword(for: plainArchive))
        let plainSession = try BackupArchiveCodec.openStreaming(archiveData: plainArchive, password: "")
        defer { plainSession.cleanup() }
        #expect(plainSession.legacyFiles == nil)
        #expect(plainSession.payload == payload)
        #expect(try plainSession.dataForEntry(named: "data.json") == payload)
        #expect(try plainSession.resolveOriginalData(archiveFile: "originals/tamper-orig.png").data == pngData)
        plainSession.cleanup()

        // StreamingZipWriter / EntryHeader 字段与 CRC、容量与 abortAndRemove 行为
        let zipURL = tempRoot.appendingPathComponent("writer-direct.zip")
        let writer = try ZipArchive.StreamingZipWriter(url: zipURL)
        let smallA = Data("hello streaming zip".utf8)
        let smallB = pngData
        let fileBURL = tempRoot.appendingPathComponent("b.png")
        try smallB.write(to: fileBURL)
        let resA = try writer.appendData(name: "a.txt", data: smallA)
        #expect(resA.shaHex == ZipArchive.sha256Hex(of: smallA) && resA.byteCount == smallA.count)
        let resB = try writer.appendFile(name: "originals/b.png", fileURL: fileBURL, expectedSHA256: ZipArchive.sha256Hex(of: smallB))
        #expect(resB.shaHex == ZipArchive.sha256Hex(of: smallB))
        #expect(writer.shaLines.count == 2)
        #expect(throws: ZipArchiveError.invalidArchive) {
            _ = try writer.appendData(name: "a.txt", data: Data("dup".utf8))
        }
        let finishedURL = try writer.finish()
        #expect(finishedURL == zipURL)
        let zipData = try Data(contentsOf: zipURL)
        let headers = try ZipArchive.listEntries(in: zipData)
        #expect(headers.count == 2)
        let headerB = try #require(headers.first { $0.name == "originals/b.png" })
        #expect(headerB.method == 0)
        #expect(headerB.rawSize == smallB.count && headerB.compSize == smallB.count)
        #expect(headerB.crc == ZipArchive.crc32(of: smallB))
        #expect(headerB.localOffset >= 0)
        #expect(try ZipArchive.entryData(headerB, in: zipData) == smallB)
        #expect(try ZipArchive.read(data: zipData)["a.txt"] == smallA)

        // expectedSHA256 不匹配时 appendFile 抛 corruptedEntry，abortAndRemove 清理半成品文件
        let badZipURL = tempRoot.appendingPathComponent("aborted.zip")
        let badWriter = try ZipArchive.StreamingZipWriter(url: badZipURL)
        #expect(throws: ZipArchiveError.corruptedEntry) {
            _ = try badWriter.appendFile(name: "originals/b.png", fileURL: fileBURL, expectedSHA256: String(repeating: "f", count: 64))
        }
        badWriter.abortAndRemove()
        #expect(!FileManager.default.fileExists(atPath: badZipURL.path))
    }

    // MARK: 4. 双向幂等恢复与 importedDocumentCount / memberId 恢复

    @Test func serviceExportToFreshContainerStoreRestoresDocumentsExpensesAndMemberLinksIdempotently() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storeA = makeStore(in: tempRoot, name: "originals-A")
        let storeB = makeStore(in: tempRoot, name: "originals-B")
        let cA = try makeContainer()
        let ctxA = cA.mainContext
        let repoA = ArchiveRepository(context: ctxA, store: storeA)

        let mom = FamilyMember(displayName: "妈妈", birthYear: 1962)
        let dad = FamilyMember(displayName: "爸爸", birthYear: 1960)
        ctxA.insert(mom)
        ctxA.insert(dad)
        let enc = Encounter(
            member: mom, encounterDate: Date(timeIntervalSince1970: 1_794_000_000),
            hospital: "华山医院", department: "呼吸科", kind: .exam, examItemsText: "肺功能、胸部CT"
        )
        ctxA.insert(enc)

        let png1 = samplePNG("doc1", color: .systemBlue)
        let png2 = samplePNG("doc2", color: .systemPink)
        let doc1 = try repoA.ingest(data: png1, originalFileName: "ct-report.png", mimeType: "image/png", member: mom)
        doc1.encounter = enc
        doc1.isReady = true
        let doc2 = try repoA.ingest(data: png2, originalFileName: "receipt.png", mimeType: "image/png", member: dad)
        doc2.isReady = true

        // 独立费用：不挂 encounter，member 显式挂爸爸
        let independentExp = ExpenseRecord(
            encounter: nil, expenseDate: Date(timeIntervalSince1970: 1_794_100_000),
            totalCents: 9900, selfPayCents: 9900, status: .notSubmitted,
            notes: "独立自费票据", sourceType: "manual", isConfirmed: true, member: dad
        )
        // 挂就诊的费用：member 由 encounter.member 自动回填妈妈
        let encExp = ExpenseRecord(
            encounter: enc, expenseDate: Date(timeIntervalSince1970: 1_794_000_000),
            totalCents: 35000, selfPayCents: 12000, insurancePaidCents: 23000,
            status: .reimbursed, notes: "检查费用", sourceType: "manual", isConfirmed: true
        )
        ctxA.insert(independentExp)
        ctxA.insert(encExp)
        try ctxA.save()

        #expect(doc1.sha256 == storeA.sha256(of: png1))
        #expect(doc2.sha256 == storeA.sha256(of: png2))

        let exportURL = try await BackupService(context: ctxA, store: storeA).exportBackup(password: "Passw0rd!")
        defer { try? FileManager.default.removeItem(at: exportURL) }
        #expect(FileManager.default.fileExists(atPath: exportURL.path))
        let archiveData = try Data(contentsOf: exportURL)
        #expect(BackupService.needsPassword(for: archiveData))

        // 全新空容器 B + 独立空原件目录 storeB：原件必须从备份包内 session 流式写入 B 自己的 store
        let cB = try makeContainer()
        let ctxB = cB.mainContext
        #expect(try ctxB.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(storeB.data(for: doc1.storedFileName) == nil)

        await #expect(throws: BackupError.wrongPassword) {
            _ = try await BackupService(context: ctxB, store: storeB)
                .importBackupWithReport(archiveData: archiveData, password: "WrongPass")
        }
        #expect(try ctxB.fetch(FetchDescriptor<MedicalDocument>()).isEmpty, "错密码导入绝不能写入任何单据")

        let serviceB = BackupService(context: ctxB, store: storeB)
        let report1 = try await serviceB.importBackupWithReport(archiveData: archiveData, password: "Passw0rd!")
        #expect(report1.importedDocumentCount == 2)
        #expect(report1.importedCount > 0, "2 笔费用首次恢复应计入 importedCount")

        let docsB = try ctxB.fetch(FetchDescriptor<MedicalDocument>())
        #expect(docsB.count == 2)
        let restoredDoc1 = try #require(docsB.first { $0.sha256 == doc1.sha256 })
        let restoredDoc2 = try #require(docsB.first { $0.sha256 == doc2.sha256 })
        let restoredBytes1 = try #require(storeB.data(for: restoredDoc1.storedFileName))
        let restoredBytes2 = try #require(storeB.data(for: restoredDoc2.storedFileName))
        #expect(restoredBytes1 == png1)
        #expect(restoredBytes2 == png2)
        #expect(storeB.sha256(of: restoredBytes1) == restoredDoc1.sha256)
        #expect(restoredDoc1.encounter?.examItemsText == "肺功能、胸部CT")
        #expect(restoredDoc1.member?.displayName == "妈妈")
        #expect(restoredDoc2.member?.displayName == "爸爸")

        let restoredMom = try #require(try ctxB.fetch(FetchDescriptor<FamilyMember>()).first { $0.displayName == "妈妈" })
        let restoredDad = try #require(try ctxB.fetch(FetchDescriptor<FamilyMember>()).first { $0.displayName == "爸爸" })
        let expsB = try ctxB.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(expsB.count == 2)
        let restoredIndependent = try #require(expsB.first { $0.totalCents == 9900 })
        #expect(restoredIndependent.encounter == nil, "独立费用不得被错误绑到就诊上")
        #expect(restoredIndependent.member?.id == restoredDad.id, "独立费用的 member 归属必须恢复为爸爸")
        #expect(restoredIndependent.notes == "独立自费票据")
        let restoredEncExp = try #require(expsB.first { $0.totalCents == 35000 })
        #expect(restoredEncExp.encounter?.id == restoredDoc1.encounter?.id)
        #expect(restoredEncExp.member?.id == restoredMom.id)
        #expect(restoredDad.expenses.contains { $0.id == restoredIndependent.id })

        // 再次导入同一包：幂等，不重复建单据/费用，importedDocumentCount == 0
        let report2 = try await serviceB.importBackupWithReport(archiveData: archiveData, password: "Passw0rd!")
        #expect(report2.importedDocumentCount == 0)
        #expect(report2.importedCount == 0)
        #expect(try ctxB.fetch(FetchDescriptor<MedicalDocument>()).count == 2)
        #expect(try ctxB.fetch(FetchDescriptor<ExpenseRecord>()).count == 2)
        #expect(try ctxB.fetch(FetchDescriptor<FamilyMember>()).count == 2)
        #expect(try ctxB.fetch(FetchDescriptor<Encounter>()).count == 1)
    }

    // MARK: 5. 流式导出/恢复 160MB 大文件峰值内存实测（phys_footprint）

    @Test func streamingExportAndImportOf40LargeFilesKeepPeakFootprintBounded() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storeA = makeStore(in: tempRoot, name: "big-originals-A")
        let storeB = makeStore(in: tempRoot, name: "big-originals-B")
        let cA = try makeContainer()
        let ctxA = cA.mainContext

        // 生成 40 个物理内容互不相同、不可压缩的 4MB 随机文件（共 160MB）直接落盘，不在内存堆数组
        let fileCount = 40
        let singleSize = 4 * 1024 * 1024
        var fileInfos: [(stored: String, sha: String)] = []
        fileInfos.reserveCapacity(fileCount)
        for idx in 0..<fileCount {
            try autoreleasepool {
                let bytes = try randomData(count: singleSize)
                let saved = try storeA.save(data: bytes, originalFileName: "scan-\(idx).jpg")
                fileInfos.append((stored: saved.storedFileName, sha: saved.sha256))
            }
        }
        #expect(Set(fileInfos.map(\.sha)).count == fileCount, "40 份随机原件 sha256 必须互不相同")
        #expect(Set(fileInfos.map(\.stored)).count == fileCount)

        // 单事务保存 40 个 MedicalDocument，sha256/storedFileName 与磁盘原件一致
        let savedOK = Persistence.update(ctxA) {
            let mom = FamilyMember(displayName: "大文件测试成员")
            ctxA.insert(mom)
            for (idx, info) in fileInfos.enumerated() {
                let doc = MedicalDocument(
                    member: mom, title: "大单据\(idx)", storedFileName: info.stored,
                    originalFileName: "scan-\(idx).jpg", mimeType: "image/jpeg", sha256: info.sha
                )
                doc.isReady = true
                ctxA.insert(doc)
            }
        }
        #expect(savedOK)
        #expect(try ctxA.fetch(FetchDescriptor<MedicalDocument>()).count == fileCount)

        // 预热哈希与 SwiftData fetch，再读基线 footprint
        _ = ZipArchive.sha256Hex(of: Data(repeating: 0x5A, count: 1_048_576))
        _ = try ctxA.fetch(FetchDescriptor<FamilyMember>())

        let exportBox = FootprintSampleBox()
        exportBox.record(currentPhysFootprint())
        let baseExport = currentPhysFootprint()
        let exportSampler = Task.detached(priority: .utility) {
            while !exportBox.isStopped {
                exportBox.record(currentPhysFootprint())
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        let exportURL: URL
        do {
            exportURL = try await BackupService(context: ctxA, store: storeA).exportBackup(password: "BigMemPass1")
        } catch {
            exportBox.stop()
            _ = await exportSampler.value
            throw error
        }
        exportBox.stop()
        _ = await exportSampler.value
        defer { try? FileManager.default.removeItem(at: exportURL) }

        #expect(FileManager.default.fileExists(atPath: exportURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: exportURL.path)
        let exportBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let exportPeak = exportBox.peakFootprint
        let exportDelta = exportPeak >= baseExport ? exportPeak - baseExport : 0
        #expect(exportBytes > Int64(150 * 1024 * 1024), "160MB 原件流式 Stored 打包后体积应大于 150MB，实际 \(exportBytes)")
        print("[BACKUP-MEM] export bytes=\(exportBytes) peakDeltaMB=\(String(format: "%.1f", Double(exportDelta) / 1_048_576.0))")
        #expect(exportDelta < 700_000_000, "流式导出 160MB 原件的 phys_footprint 峰值增量应小于 700MB，实测 \(exportDelta)")

        // 在新空内存容器 B 中恢复（先读入压缩包再取基线，保证基线包含入参 Data 本身）
        let archiveData = try Data(contentsOf: exportURL)
        let cB = try makeContainer()
        let ctxB = cB.mainContext
        _ = ZipArchive.sha256Hex(of: Data(repeating: 0xA5, count: 1_048_576))

        let importBox = FootprintSampleBox()
        importBox.record(currentPhysFootprint())
        let baseImport = currentPhysFootprint()
        let importSampler = Task.detached(priority: .utility) {
            while !importBox.isStopped {
                importBox.record(currentPhysFootprint())
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        let report: BackupImportReport
        do {
            report = try await BackupService(context: ctxB, store: storeB)
                .importBackupWithReport(archiveData: archiveData, password: "BigMemPass1")
        } catch {
            importBox.stop()
            _ = await importSampler.value
            throw error
        }
        importBox.stop()
        _ = await importSampler.value

        let importPeak = importBox.peakFootprint
        let importDelta = importPeak >= baseImport ? importPeak - baseImport : 0
        #expect(report.importedDocumentCount == fileCount)
        let restoredDocs = try ctxB.fetch(FetchDescriptor<MedicalDocument>())
        #expect(restoredDocs.count == fileCount)
        #expect(Set(restoredDocs.map(\.sha256)) == Set(fileInfos.map(\.sha)), "40 份恢复单据的 sha256 必须与导出前逐一相等")

        // 采样停止后再逐份核验落盘物理文件字节哈希，避免校验读盘干扰峰值统计
        for doc in restoredDocs {
            let restoredData = try #require(storeB.data(for: doc.storedFileName))
            #expect(storeB.sha256(of: restoredData) == doc.sha256)
        }
        print("[BACKUP-MEM] import peakDeltaMB=\(String(format: "%.1f", Double(importDelta) / 1_048_576.0))")
        #expect(importDelta < 700_000_000, "流式恢复 160MB 原件的 phys_footprint 峰值增量应小于 700MB，实测 \(importDelta)")
    }

    // MARK: 6. 数据安全原语回归

    @Test func referencesStoredFileProtectsSharedOriginalUntilLastReferenceRemoved() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = makeStore(in: tempRoot, name: "store-ref")
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        try ctx.save()

        let dataA = samplePNG("refA", color: .systemBlue)
        let dataB = samplePNG("refB", color: .systemRed)
        let docA = try repo.ingest(data: dataA, originalFileName: "a.png", mimeType: "image/png", member: mom)
        let docB = try repo.ingest(data: dataB, originalFileName: "b.png", mimeType: "image/png", member: mom)
        let sharedStored = docA.storedFileName
        let docBOriginalStored = docB.storedFileName
        #expect(sharedStored != docBOriginalStored)

        // 手工把第二份单据的 storedFileName 改为指向同一份物理原件（sha256 保持各自唯一，避开 .unique 合并）
        let updated = Persistence.update(ctx) {
            docB.storedFileName = sharedStored
        }
        #expect(updated)
        #expect(repo.referencesStoredFile(sharedStored))

        // 删第一份：仍有第二份引用同一 storedFileName，磁盘原件必须保留
        try repo.deleteDocumentKeepingConfirmed(docA)
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).count == 1)
        #expect(repo.referencesStoredFile(sharedStored))
        #expect(store.data(for: sharedStored) == dataA, "仍有单据引用时物理原件不得被删除")

        // 删第二份：无其他引用后，afterCommit 才物理删除原件
        try repo.deleteDocumentKeepingConfirmed(docB)
        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).isEmpty)
        #expect(!repo.referencesStoredFile(sharedStored))
        #expect(store.data(for: sharedStored) == nil)
        // 清理第二份原本 ingest 产生的未共享原件（整个 tempRoot 已由 defer 兜底清理）
        store.delete(storedFileName: docBOriginalStored)
    }

    @Test func deleteEncounterDetachingRecordsKeepsDocumentsExpensesMedicationsAndBackfillsMember() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = makeStore(in: tempRoot, name: "store-enc-del")
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "瑞金医院", kind: .outpatient)
        ctx.insert(enc)

        let doc = try repo.ingest(data: samplePNG("encKeep", color: .white), originalFileName: "e.png", mimeType: "image/png", member: mom)
        doc.encounter = enc
        doc.isReady = true
        try repo.saveCandidates([ParsedCandidate(kind: .documentType, provider: "manual", documentType: "lab_report")], on: doc)
        doc.confirmedIndices = [0]

        let manualExp = ExpenseRecord(encounter: enc, totalCents: 5600, sourceType: "manual", isConfirmed: true)
        let nilMemberExp = ExpenseRecord(encounter: enc, totalCents: 1200, sourceType: "manual", isConfirmed: false)
        nilMemberExp.member = nil // 人为构造 member 为 nil 的老数据，验证删除时回填
        let med = MedicationRecord(member: mom, drugName: "阿莫西林", encounter: enc, sourceType: "manual", isConfirmed: true)
        ctx.insert(manualExp)
        ctx.insert(nilMemberExp)
        ctx.insert(med)
        let tag = ConditionTag(name: "胃炎")
        tag.encounterIDs = [enc.id]
        ctx.insert(tag)
        try ctx.save()
        let stored = doc.storedFileName

        // 直接调用（自身已包 Persistence.transaction 并 throws）
        try repo.deleteEncounterDetachingRecords(enc)

        #expect(try ctx.fetch(FetchDescriptor<Encounter>()).isEmpty, "就诊记录被删除")
        #expect(!doc.isDeleted && doc.encounter == nil, "已确认单据回到待整理（encounter == nil）且不被删除")
        #expect(doc.member?.id == mom.id && doc.isReady && doc.confirmedIndices == [0])
        #expect(store.data(for: stored) != nil, "磁盘原件必须保留")

        let exps = try ctx.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(exps.count == 2, "手工费用记录必须全部保留")
        #expect(exps.allSatisfy { $0.encounter == nil && $0.member?.id == mom.id }, "费用解绑 encounter 且 member 归属回填为妈妈")

        let meds = try ctx.fetch(FetchDescriptor<MedicationRecord>())
        #expect(meds.count == 1)
        #expect(meds.first?.encounter == nil && meds.first?.member?.id == mom.id && meds.first?.drugName == "阿莫西林")
        #expect(tag.encounterIDs.isEmpty, "疾病标签对就诊的引用同步移除")
    }

    @Test func deleteDocumentKeepingConfirmedPreservesConfirmedAndManualRecordsAndHonorsAfterCommit() throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = makeStore(in: tempRoot, name: "store-doc-del")
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx, store: store)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let otherEnc = Encounter(member: mom, encounterDate: Date(), hospital: "中山医院", kind: .outpatient)
        ctx.insert(otherEnc)
        try ctx.save()

        let doc = try repo.ingest(data: samplePNG("docDel", color: .systemYellow), originalFileName: "d.png", mimeType: "image/png", member: mom)
        doc.encounter = nil // 草稿单据本身不挂就诊（未归档）
        doc.isReady = true
        try ctx.save()
        let stored = doc.storedFileName
        let docID = doc.id

        let ind = try repo.findOrCreateIndicator(name: "白细胞")
        let draftObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 99, document: doc, sourceType: "rules", isConfirmed: false)
        let confirmedObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 6.1, document: doc, sourceType: "rules", isConfirmed: true)
        let manualObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 7.2, document: doc, sourceType: "manual", isConfirmed: false)
        let encLinkedDraftObs = ObservationRecord(member: mom, indicator: ind, observedAt: Date(), valueNumeric: 8.8, document: doc, encounter: otherEnc, sourceType: "rules", isConfirmed: false)

        let draftExp = ExpenseRecord(encounter: nil, totalCents: 100, document: doc, sourceType: "rules", isConfirmed: false)
        let confirmedExp = ExpenseRecord(encounter: nil, totalCents: 200, document: doc, sourceType: "rules", isConfirmed: true)
        confirmedExp.member = nil // 验证解绑时回填 doc.member

        let draftMed = MedicationRecord(member: mom, drugName: "草稿药", document: doc, sourceType: "rules", isConfirmed: false)
        let manualMed = MedicationRecord(member: mom, drugName: "手补药", document: doc, sourceType: "manual", isConfirmed: false)

        for item in [draftObs, confirmedObs, manualObs, encLinkedDraftObs] { ctx.insert(item) }
        ctx.insert(draftExp); ctx.insert(confirmedExp); ctx.insert(draftMed); ctx.insert(manualMed)
        try ctx.save()

        // 先验证外层事务回滚时 afterCommit 不执行：单据与磁盘原件都必须原样恢复
        struct RollbackSentinel: Error {}
        let rolledBackOK = Persistence.update(ctx) {
            try repo.deleteDocumentKeepingConfirmed(doc)
            throw RollbackSentinel()
        }
        #expect(!rolledBackOK)
        #expect(!doc.isDeleted && store.data(for: stored) != nil, "回滚后草稿单据记录与物理原件都不得丢失")
        #expect(try ctx.fetch(FetchDescriptor<ObservationRecord>()).count == 4)

        // 真正提交：按源码真实语义，单据行本身删除；已确认/手输/已挂就诊的关联记录保留并解绑 document，未确认非手输的未归档草稿记录一并清除
        try repo.deleteDocumentKeepingConfirmed(doc)

        #expect(try ctx.fetch(FetchDescriptor<MedicalDocument>()).allSatisfy { $0.id != docID })
        #expect(store.data(for: stored) == nil, "无其他单据引用同一 storedFileName 时最外层提交后物理原件删除")

        let obs = try ctx.fetch(FetchDescriptor<ObservationRecord>())
        #expect(Set(obs.map(\.id)) == Set([confirmedObs.id, manualObs.id, encLinkedDraftObs.id]))
        #expect(obs.allSatisfy { $0.document == nil })
        #expect(obs.first { $0.id == encLinkedDraftObs.id }?.encounter?.id == otherEnc.id)

        let exps = try ctx.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(exps.map(\.id) == [confirmedExp.id])
        #expect(exps.first?.document == nil)
        #expect(exps.first?.member?.id == mom.id, "费用解绑后 member 必须回填为单据所属成员避免隐形孤儿")

        let meds = try ctx.fetch(FetchDescriptor<MedicationRecord>())
        #expect(Set(meds.map(\.id)) == Set([manualMed.id]))
        #expect(meds.allSatisfy { $0.document == nil })
    }

    @Test func expenseDTODecodesLegacyJSONWithoutMemberIdAndRoundTripsExplicitMemberId() throws {
        let legacyJSON = Data("""
        {
          "id": "exp-legacy-1",
          "encounterId": null,
          "documentId": null,
          "expenseDate": "2026-11-20",
          "totalAmountCents": 12345,
          "selfPayAmountCents": 2345,
          "insurancePaidAmountCents": 10000,
          "reimbursedAmountCents": null,
          "reimbursementStatus": "not_required",
          "notes": "老包无 memberId 字段",
          "sourceType": "manual",
          "isConfirmed": true
        }
        """.utf8)

        let legacyDTO = try JSONDecoder().decode(PortableBackup.ExpenseDTO.self, from: legacyJSON)
        #expect(legacyDTO.memberId == nil, "老包缺少 memberId 字段时必须 decode 为 nil 而非抛 keyNotFound")
        #expect(legacyDTO.id == "exp-legacy-1" && legacyDTO.totalAmountCents == 12345)

        let explicitID = UUID().uuidString
        var withMember = legacyDTO
        withMember.memberId = explicitID
        let encoded = try JSONEncoder().encode(withMember)
        let jsonObj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObj["memberId"] as? String == explicitID, "memberId 非空时编码 JSON 必须保留该键")

        let roundTrip = try JSONDecoder().decode(PortableBackup.ExpenseDTO.self, from: encoded)
        #expect(roundTrip.memberId == explicitID && roundTrip.totalAmountCents == 12345)

        // 显式 init 默认 memberId = nil 也可用
        let defaultNil = PortableBackup.ExpenseDTO(
            id: "exp-2", encounterId: nil, documentId: nil, expenseDate: nil,
            totalAmountCents: 100, selfPayAmountCents: nil, insurancePaidAmountCents: nil,
            reimbursedAmountCents: nil, reimbursementStatus: "not_required", notes: nil,
            sourceType: "manual", isConfirmed: true
        )
        #expect(defaultNil.memberId == nil)
    }

    @Test func syncConditionEncounterLinksBindsOnlyConfirmedNonRejectedConditionCandidates() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let enc = Encounter(member: mom, encounterDate: Date(), hospital: "华西医院", kind: .outpatient)
        ctx.insert(enc)

        let data = samplePNG("cond", color: .systemMint)
        let doc = MedicalDocument(
            member: mom, title: "诊断单", storedFileName: "cond-\(UUID().uuidString).png",
            originalFileName: "cond.png", mimeType: "image/png", sha256: ZipArchive.sha256Hex(of: data)
        )
        doc.encounter = enc
        let candidates = [
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "2型糖尿病"),     // idx 0 已确认
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "未确认诊断"),     // idx 1 未确认
            ParsedCandidate(kind: .conditionLink, provider: "rules", name: "已忽略诊断"),     // idx 2 被忽略（rejectedIndices）
            ParsedCandidate(kind: .observation, provider: "rules", name: "高血压指标", valueNumeric: 5.5), // idx 3 非 conditionLink
        ]
        doc.candidatesData = try JSONEncoder().encode(candidates)
        doc.confirmedIndices = [0, 2, 3]
        doc.rejectedIndices = [2]
        ctx.insert(doc)

        // syncConditionEncounterLinks 只匹配库内已存在的同名 ConditionTag（大小写不敏感），不会自动新建标签
        let tagDiabetes = ConditionTag(name: "2型糖尿病")
        let tagUnconfirmed = ConditionTag(name: "未确认诊断")
        let tagRejected = ConditionTag(name: "已忽略诊断")
        let tagNonCond = ConditionTag(name: "高血压指标")
        let tagMissingCase = ConditionTag(name: "不存在于候选的标签")
        for tag in [tagDiabetes, tagUnconfirmed, tagRejected, tagNonCond, tagMissingCase] { ctx.insert(tag) }
        try ctx.save()

        repo.syncConditionEncounterLinks(for: doc)
        #expect(tagDiabetes.encounterIDs == [enc.id])
        #expect(tagUnconfirmed.encounterIDs.isEmpty, "未确认候选绝不能写入就诊关联")
        #expect(tagRejected.encounterIDs.isEmpty, "已忽略候选即使在 confirmedIndices 残留也绝不能写入")
        #expect(tagNonCond.encounterIDs.isEmpty, "非 conditionLink 候选不能触发疾病标签绑定")
        #expect(tagMissingCase.encounterIDs.isEmpty)

        // 幂等：再次同步不重复追加 encounterID
        repo.syncConditionEncounterLinks(for: doc)
        #expect(tagDiabetes.encounterIDs == [enc.id])

        // 未挂就诊的单据直接跳过
        let unfiled = MedicalDocument(
            member: mom, title: "未归档", storedFileName: "unfiled-\(UUID().uuidString).png",
            originalFileName: "u.png", mimeType: "image/png", sha256: ZipArchive.sha256Hex(of: samplePNG("u"))
        )
        unfiled.candidatesData = doc.candidatesData
        unfiled.confirmedIndices = [0]
        ctx.insert(unfiled)
        try ctx.save()
        repo.syncConditionEncounterLinks(for: unfiled)
        #expect(tagDiabetes.encounterIDs == [enc.id])
    }
}

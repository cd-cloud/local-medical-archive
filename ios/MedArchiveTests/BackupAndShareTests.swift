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

        // 路径穿越条目应被拒绝
        let evil = try ZipArchive.write(entries: [(name: "../escape.txt", data: Data("x".utf8))])
        let readEvil = try ZipArchive.read(data: evil)
        #expect(readEvil.isEmpty)
    }
}

@MainActor
struct BackupAndShareTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self,
        ])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
    }

    @Test func encryptedBackupExportAndImportRoundTrip() throws {
        let c1 = try makeContainer()
        let repo1 = ArchiveRepository(context: c1.mainContext)
        repo1.ensureSeedIndicators()
        repo1.loadDemoIfNeeded()

        let service1 = BackupService(context: c1.mainContext)
        let fileURL = try service1.exportBackup(password: "secret-pw-123")
        let archiveData = try Data(contentsOf: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(BackupService.needsPassword(for: archiveData))

        let c2 = try makeContainer()
        let service2 = BackupService(context: c2.mainContext)
        #expect(throws: BackupError.self) {
            _ = try service2.importBackup(archiveData: archiveData, password: "wrong-pw")
        }

        let imported = try service2.importBackup(archiveData: archiveData, password: "secret-pw-123")
        #expect(imported >= 4)
        let members = try c2.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let obs = try c2.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        let exp = try c2.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(members.contains { $0.displayName == "妈妈(演示)" })
        #expect(obs.contains { $0.indicator?.canonicalName == "糖化血红蛋白" && $0.valueNumeric == 7.8 })
        #expect(exp.first?.totalCents == 48650)
        #expect(exp.first?.selfPayCents == 17450)

        // 再次导入同一备份包应幂等,不重复记录
        let again = try service2.importBackup(archiveData: archiveData, password: "secret-pw-123")
        #expect(again == 0)
        #expect(try c2.mainContext.fetch(FetchDescriptor<ObservationRecord>()).count == obs.count)
    }

    @Test func decryptsDesktopPythonEncryptedBackupFixture() throws {
        // 由电脑端 Python cryptography 按同一规范生成的加密夹具,验证 CryptoKit 跨平台兼容
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/desktop-encrypted.lma-backup")
        let data = try Data(contentsOf: fixtureURL)
        #expect(BackupService.needsPassword(for: data))

        let container = try makeContainer()
        let service = BackupService(context: container.mainContext)
        _ = try service.importBackup(archiveData: data, password: "cross-platform-2026")
        let members = try container.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let exp = try container.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        #expect(members.contains { $0.displayName == "电脑端成员" })
        #expect(exp.first?.totalCents == 12345)
    }

    @Test func importsLiveDesktopExportedBackupWhenProvided() throws {
        let password = ProcessInfo.processInfo.environment["LMA_LIVE_DESKTOP_BACKUP_PW"] ?? "portable-audit-pw"
        let path = ProcessInfo.processInfo.environment["LMA_LIVE_DESKTOP_BACKUP"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/live-desktop-audit.lma-backup").path
        guard FileManager.default.fileExists(atPath: path) else { return }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let container = try makeContainer()
        let service = BackupService(context: container.mainContext)
        #expect(throws: BackupError.self) {
            _ = try service.importBackup(archiveData: data, password: "wrong-password")
        }
        _ = try service.importBackup(archiveData: data, password: password)
        let members = try container.mainContext.fetch(FetchDescriptor<FamilyMember>())
        let obs = try container.mainContext.fetch(FetchDescriptor<ObservationRecord>())
        let exp = try container.mainContext.fetch(FetchDescriptor<ExpenseRecord>())
        let todos = try container.mainContext.fetch(FetchDescriptor<ActionItemRecord>())
        let docs = try container.mainContext.fetch(FetchDescriptor<MedicalDocument>())
        #expect(members.contains { $0.displayName == "妈妈" && $0.birthYear == 1958 })
        #expect(members.contains { $0.displayName == "爸爸" })
        #expect(obs.contains { $0.valueNumeric == 69.0 })
        #expect(exp.contains { $0.totalCents == 48650 && $0.selfPayCents == 17450 })
        #expect(todos.contains { $0.title.contains("AI建议") })
        #expect(docs.count == 5)
    }

    @Test func shareExtensionDropBoxDrainsIntoInboxAndCleansUp() throws {
        let container = try makeContainer()
        let repo = ArchiveRepository(context: container.mainContext)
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
}

import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
@Suite(.serialized)
struct V10SearchAndSharePrecheckTests {
    private func formattedLocalDate(_ date: Date, format: String, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = format
        return f.string(from: date)
    }

    @Test func t14ReportAndEncounterCalendarDaysStableAcrossTimezonesSavedDayFollowsLocal() throws {
        // 当前进程真实格式化器往返（在 SIMCTL_CHILD_TZ 下分别跑 UTC/上海/洛杉矶）
        #expect(ArchiveRepository.parseISODate("2026-04-18")?.medicalDateString == "2026-04-18")
        #expect(ArchiveRepository.parseISODate("2026-03-31")?.medicalDateString == "2026-03-31")

        let targetID = UUID()
        let neighborID = UUID()
        for tzName in ["UTC", "Asia/Shanghai", "America/Los_Angeles"] {
            let tz = try #require(TimeZone(identifier: tzName))
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            let report = cal.date(from: DateComponents(year: 2026, month: 4, day: 18))!
            let visit = cal.date(from: DateComponents(year: 2026, month: 3, day: 31))!
            let saved = cal.date(from: DateComponents(year: 2026, month: 5, day: 1, hour: 9))!

            // 日历值在不同本地时区各自构造各自格式化后保持稳定
            let reportStr = formattedLocalDate(report, format: "yyyy-MM-dd", tz: tz)
            let visitStr = formattedLocalDate(visit, format: "yyyy-MM-dd", tz: tz)
            let savedStr = formattedLocalDate(saved, format: "yyyy-MM-dd HH:mm", tz: tz)
            #expect(reportStr == "2026-04-18")
            #expect(visitStr == "2026-03-31")
            #expect(savedStr.hasPrefix("2026-05-01"))

            let snapshot = GlobalSearchSnapshot(documents: [
                .init(id: targetID, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖",
                      documentDate: reportStr, createdAt: savedStr, kindRaw: "lab_report", kindLabel: "检验",
                      encounterDate: visitStr, encounterHospital: "市第一医院", originalFileName: "回访原单.pdf",
                      encounterDepartment: "内分泌科", collectionName: "糖代谢复查"),
                .init(id: neighborID, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖",
                      documentDate: "2026-04-19", createdAt: "2026-05-02 09:00", kindRaw: "lab_report", kindLabel: "检验",
                      encounterDate: "2026-03-30", encounterHospital: "市第一医院", originalFileName: "次日单.pdf",
                      encounterDepartment: "内分泌科", collectionName: "糖代谢复查"),
            ])

            for q in ["4月18日", "2026-04-18", "2026/04/18", "2026.04.18", "2026年4月18日", "4月18日 血常规", "4月18日血常规"] {
                let r = GlobalSearchEngine.search(snapshot, query: q, filter: GlobalSearchEngine.DocumentFilter(referenceDate: saved))
                #expect(r.documentIDs.contains(targetID) && !r.documentIDs.contains(neighborID), "[\(tzName)] 查询 \(q) 应命中目标排除相邻日，实际 \(r.documentIDs)")
            }
            for q in ["3月31日", "2026-03-31", "3月31日 血常规"] {
                let r = GlobalSearchEngine.search(snapshot, query: q, filter: GlobalSearchEngine.DocumentFilter(referenceDate: saved))
                #expect(r.documentIDs.contains(targetID) && !r.documentIDs.contains(neighborID), "[\(tzName)] 就诊日查询 \(q) 命中目标")
            }
            let savedMonth = GlobalSearchEngine.search(snapshot, query: "5月1日 血常规", filter: GlobalSearchEngine.DocumentFilter(referenceDate: saved))
            #expect(savedMonth.documentIDs.contains(targetID), "[\(tzName)] 按本地保存日 5月1日 应能找回")
            #expect(savedMonth.documentDateNotes[targetID] != nil || savedMonth.documentReasonNotes[targetID] != nil || savedMonth.documentCrossDateNotes[targetID] != nil)

            // 完整日期不被拆成月份+日碎片
            let tokens = GlobalSearchEngine.tokenize("4月18日血常规")
            #expect(tokens.contains("4月18日") && !tokens.contains("18日"), "[\(tzName)] 分词应保持完整日期词，实际 \(tokens)")
        }
    }

    @Test func t13CombinationSearchIsolatesMembersAndDistinguishesSameNameDocs() throws {
        let root = try M20Fixtures.makeTempRoot("t13")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let jia = FamilyMember(displayName: "甲")
        let yi = FamilyMember(displayName: "乙")
        context.insert(jia)
        context.insert(yi)
        let day = ArchiveRepository.parseISODate("2026-03-18")!
        let encJia = Encounter(member: jia, encounterDate: day, hospital: "市第一医院", department: "眼科", kind: .outpatient)
        let encYi = Encounter(member: yi, encounterDate: day, hospital: "市第一医院", department: "眼科", kind: .outpatient)
        context.insert(encJia)
        context.insert(encYi)

        func makeDoc(_ data: Data, owner: FamilyMember, enc: Encounter, hosp: String, orig: String) throws -> MedicalDocument {
            let d = try repo.ingest(data: data, originalFileName: orig, mimeType: "application/pdf", member: owner)
            d.title = "血常规"
            d.documentDate = day
            d.hospital = hosp
            d.encounter = enc
            d.ocrText = "血常规 眼科 复查"
            d.kindRaw = "lab_report"
            d.isReady = true
            return d
        }
        let jiaA = try makeDoc(try M20Fixtures.pdfData(1), owner: jia, enc: encJia, hosp: "市第一医院", orig: "回访原单甲A.pdf")
        let jiaB = try makeDoc(try M20Fixtures.pdfData(2), owner: jia, enc: encJia, hosp: "市第一医院", orig: "复查原单甲B.pdf")
        let yiSame = try makeDoc(try M20Fixtures.pdfData(3), owner: yi, enc: encYi, hosp: "市第一医院", orig: "回访原单乙.pdf")
        try context.save()

        let allEncs = try context.fetch(FetchDescriptor<Encounter>())
        let allDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        let memberJiaDocs = ArchiveSummary.memberDocuments(allDocs, memberID: jia.id, memberEncounterIDs: Set([encJia.id]))
        let jiaIDs = Set([jiaA.id, jiaB.id])
        let snap = GlobalSearchSnapshot(
            encounters: [GlobalSearchSnapshot.EncounterItem(id: encJia.id, hospital: "市第一医院", department: "眼科", diagnosisText: nil, summaryText: nil, encounterDate: "2026-03-18")],
            documents: memberJiaDocs.map {
                .init(id: $0.id, title: $0.title, hospital: $0.hospital, ocrText: $0.ocrText,
                      documentDate: $0.documentDate?.medicalDateString, createdAt: "2026-03-18 10:00", kindRaw: $0.kindRaw, kindLabel: "检验",
                      encounterDate: $0.encounter?.encounterDate?.medicalDateString, encounterHospital: $0.encounter?.hospital,
                      originalFileName: $0.originalFileName, encounterDepartment: $0.encounter?.department)
            },
            members: [GlobalSearchSnapshot.MemberItem(id: jia.id, displayName: "甲", notes: nil, birthYear: nil)]
        )
        #expect(allEncs.count == 2)
        for q in ["3月 血常规", "市第一医院 血常规", "眼科 血常规", "回访原单甲A", "回访原单"] {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs.allSatisfy { jiaIDs.contains($0) }, "查询 \(q) 不得混入乙的文件：\(r.documentIDs)")
            #expect(!r.documentIDs.contains(yiSame.id))
            if q == "回访原单甲A" {
                #expect(r.documentIDs == [jiaA.id])
            }
        }
    }

    @Test func t15ShareSelectionPruningNeverResurrectsOldFilterSelection() {
        let a = UUID()
        let b = UUID()
        let initial: Set<UUID> = [a]
        // 加载中的临时空列表不清选择
        let loading = ShareSelectionPruning.prune(selectedIDs: initial, visibleIDs: [], isSnapshotStable: false)
        #expect(loading.selection == [a] && loading.removedCount == 0)
        // 最终快照稳定到不相交的 B：A 的勾选被移除
        let onB = ShareSelectionPruning.prune(selectedIDs: initial, visibleIDs: [b], isSnapshotStable: true)
        #expect(onB.selection.isEmpty && onB.removedCount == 1)
        // 用户在 B 勾 1 份，再放宽筛选回 A∪B：A 绝不自动复活选回
        let selectedB: Set<UUID> = [b]
        let widened = ShareSelectionPruning.prune(selectedIDs: selectedB, visibleIDs: [a, b], isSnapshotStable: true)
        #expect(widened.selection == [b] && widened.removedCount == 0)

        // 搜索源码接线：快照稳定标记与切成员关闭预览都在
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MedArchive/Views/GlobalSearchView.swift")
        let src = try? String(contentsOf: root, encoding: .utf8)
        #expect(src?.contains(".onChange(of: shareSnapshotStable)") == true)
        #expect(src?.contains("let selectedDocs = matchedDocs.filter { liveIDs.contains($0.id) }") == true)
    }

    @Test func t15T16T17SharePrecheckFreezesOrderAndBlocksChangesAndTempCleanupIsolated() throws {
        let root = try M20Fixtures.makeTempRoot("share")
        let store = M20Fixtures.makeStore(in: root)
        let container = try M20Fixtures.makeContainer()
        defer { _ = container }
        let context = container.mainContext
        let repo = ArchiveRepository(context: context, store: store)
        let jia = FamilyMember(displayName: "甲")
        let yi = FamilyMember(displayName: "乙")
        context.insert(jia)
        context.insert(yi)
        let otherEnc = Encounter(member: jia, encounterDate: ArchiveRepository.parseISODate("2026-01-01"), hospital: "其他医院", kind: .outpatient)
        context.insert(otherEnc)

        let pdf1 = try M20Fixtures.pdfData(1)
        let pdf2 = try M20Fixtures.pdfData(2)
        let d1 = try repo.ingest(data: pdf1, originalFileName: "原1.pdf", mimeType: "application/pdf", member: jia)
        let d2 = try repo.ingest(data: pdf2, originalFileName: "原2.pdf", mimeType: "application/pdf", member: jia)
        for d in [d1, d2] {
            d.title = "血常规"
            d.kindRaw = "lab_report"
            d.isReady = true
        }
        try context.save()

        // S2 反向勾选顺序：快照顺序与唯一文件名严格按输入顺序冻结
        let snapshot = SharePrecheck.makeSnapshot(docs: [d2, d1])
        #expect(snapshot.map(\.id) == [d2.id, d1.id])
        #expect(snapshot[0].fileName == "血常规.pdf" && snapshot[1].fileName == "血常规 2.pdf")
        #expect(SharePrecheck.verify(snapshot: snapshot, liveDocs: [d2, d1]).ok)

        // 预览后改标题/改归属/改成员/删除分别被拦截且文案明确
        let origTitle = d1.title
        d1.title = "改名后的标题"
        let vTitle = SharePrecheck.verify(snapshot: snapshot, liveDocs: [d2, d1])
        #expect(!vTitle.ok && vTitle.problems.contains { $0.contains("名称已修改") })
        d1.title = origTitle

        d1.encounter = otherEnc
        let vEnc = SharePrecheck.verify(snapshot: snapshot, liveDocs: [d2, d1])
        #expect(!vEnc.ok && vEnc.problems.contains { $0.contains("归属就诊已变化") })
        d1.encounter = nil

        d1.member = yi
        let vMember = SharePrecheck.verify(snapshot: snapshot, liveDocs: [d2, d1])
        #expect(!vMember.ok && vMember.problems.contains { $0.contains("所属家人已变化") })
        d1.member = jia

        // 顺序被对调也判为不一致（不暗中调换交付顺序）
        #expect(!SharePrecheck.verify(snapshot: snapshot, liveDocs: [d1, d2]).ok)

        context.delete(d2)
        let vDeleted = SharePrecheck.verify(snapshot: snapshot, liveDocs: [d2, d1])
        #expect(!vDeleted.ok && vDeleted.problems.contains { $0.contains("已被删除") })
        context.rollback()

        // T16 真实写出：接收端读到的每份字节与原 SHA 一致、顺序与预览一致、文件名唯一（PDF+PNG 混合格式）
        let pngData = try #require(MedArchiveTestImageFactory.pngData(tag: "share-png-unique"))
        let pngDoc = try repo.ingest(data: pngData, originalFileName: "发票原图.png", mimeType: "image/png", member: jia)
        pngDoc.title = "血常规" // 故意同名跨格式
        try context.save()
        let mixSnapshot = SharePrecheck.makeSnapshot(docs: [d2, d1, pngDoc])
        #expect(mixSnapshot[0].fileName == "血常规.pdf" && mixSnapshot[1].fileName == "血常规 2.pdf" && mixSnapshot[2].fileName == "血常规.png", "唯一名按完整文件名（含扩展名）去重")
        let batchItems = mixSnapshot.map { (stored: $0.storedFileName, displayTitle: $0.displayTitle, fileName: $0.fileName) }
        let good = ShareTempFileStore.prepareBatchFromStore(items: batchItems, store: store)
        let urlsA = try #require(good.urls)
        let dirA = try #require(good.dir)
        #expect(urlsA.count == 3)
        #expect(urlsA.map(\.lastPathComponent) == mixSnapshot.map(\.fileName))
        for (idx, url) in urlsA.enumerated() {
            #expect(try Data(contentsOf: url) == store.data(for: mixSnapshot[idx].storedFileName))
        }

        // T17 第二批末件不可读：无半批交付、点名未读项、不残留第二批临时文件、第一批与原件不受影响
        let markerB2 = "B2Marker-\(UUID().uuidString)"
        let badItems: [(stored: String, displayTitle: String, fileName: String)] = [
            (d1.storedFileName, "第一份好件", "\(markerB2)-1.pdf"),
            (d2.storedFileName, "第二份好件", "\(markerB2)-2.pdf"),
            ("missing-nonexistent-\(UUID().uuidString).pdf", "末件不可读", "\(markerB2)-3.pdf"),
        ]
        let bad = ShareTempFileStore.prepareBatchFromStore(items: badItems, store: store)
        #expect(bad.urls == nil && bad.dir == nil)
        #expect(bad.failures.count == 1 && bad.failures.first?.contains("末件不可读") == true)
        #expect(!Self.tempContainsFileMarker(markerB2), "失败的第二批不得残留任何已写好的前半截临时文件")

        // T17 写入失败注入（第 2 份写失败）
        let markerB3 = "B3Marker-\(UUID().uuidString)"
        let writeItems: [(stored: String, displayTitle: String, fileName: String)] = [
            (d1.storedFileName, "甲", "\(markerB3)-a.pdf"),
            (d2.storedFileName, "乙", "\(markerB3)-b.pdf"),
        ]
        let writeFail = ShareTempFileStore.prepareBatchCore(
            items: writeItems, store: store,
            writeData: { data, dest in
                if dest.lastPathComponent.hasSuffix("-b.pdf") {
                    throw NSError(domain: "InjectedWrite", code: 28, userInfo: [NSLocalizedDescriptionKey: "模拟空间不足写入失败"])
                }
                try data.write(to: dest, options: [.atomic])
            },
            isCancelled: { false }
        )
        #expect(writeFail.urls == nil && writeFail.dir == nil && !writeFail.failures.isEmpty)
        #expect(!Self.tempContainsFileMarker(markerB3))

        // T17 中途取消
        let markerB4 = "B4Marker-\(UUID().uuidString)"
        var cancelChecks = 0
        let cancelled = ShareTempFileStore.prepareBatchCore(
            items: writeItems.map { ($0.stored, $0.displayTitle, "\(markerB4)-\($0.fileName)") }, store: store,
            isCancelled: { cancelChecks += 1; return cancelChecks >= 3 }
        )
        #expect(cancelled.cancelled && cancelled.urls == nil && cancelled.dir == nil)
        #expect(!Self.tempContainsFileMarker(markerB4))

        // 先前批次 dirA 完好无损、原件仍可读；清理 dirA 后目录删除且原件仍在
        #expect(FileManager.default.fileExists(atPath: dirA.path))
        for url in urlsA { #expect(FileManager.default.fileExists(atPath: url.path)) }
        ShareTempFileStore.remove(directory: dirA)
        #expect(!FileManager.default.fileExists(atPath: dirA.path))
        #expect(store.data(for: d1.storedFileName) == pdf1 && store.data(for: d2.storedFileName) == pdf2)

        // 单份 write 写入失败时自清理临时目录
        #expect(throws: Error.self) {
            _ = try ShareTempFileStore.write(data: Data("x".utf8), fileName: "nonexistent-subdir-\(UUID().uuidString)/a.jpg")
        }
    }

    private static func tempContainsFileMarker(_ marker: String) -> Bool {
        let tmp = FileManager.default.temporaryDirectory
        guard let subdirs = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else { return false }
        for dir in subdirs where dir.lastPathComponent.hasPrefix("Share-Multi-") {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if files.contains(where: { $0.contains(marker) }) { return true }
        }
        return false
    }
}

enum MedArchiveTestImageFactory {
    static func pngData(tag: String) -> Data? {
        let size = CGSize(width: 120, height: 160)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            (tag as NSString).draw(at: CGPoint(x: 6, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black])
        }
    }
}

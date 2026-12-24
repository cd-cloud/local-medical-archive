import Foundation
import SwiftData
import Testing
import UIKit
@testable import MedArchive

@MainActor
struct WaveOneUXRegressionTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = MedArchiveSchema.make()
        let c = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        c.mainContext.autosaveEnabled = false
        return c
    }

    private func png(_ tag: String) -> Data {
        var seed: UInt8 = 0
        for b in tag.utf8 { seed = seed &+ b }
        return UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { _ in
            UIColor(red: CGFloat(seed) / 255.0, green: 0.3, blue: 0.7, alpha: 1).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }.pngData()!
    }

    @Test func savedConfirmationConflictDetectionUsesOcrCandidatesWhenMainFieldsNil() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)

        let d1 = try repo.ingest(data: png("a"), originalFileName: "w1a.png", mimeType: "image/png", member: mom)
        let d2 = try repo.ingest(data: png("b"), originalFileName: "w1b.png", mimeType: "image/png", member: mom)
        d1.isReady = true; d2.isReady = true
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-12"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "市第一医院"),
        ], on: d1)
        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-11-05"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "中医院"),
        ], on: d2)
        #expect(d1.documentDate == nil && d1.hospital == nil, "模拟真实 OCR 只写候选、主字段未写回的状态")

        #expect(SavedFilesConfirmationSheet.hasKnownConflict([d1, d2]),
                "真实 OCR 只写候选时跨日期/医院也必须识别为冲突")
        #expect(ReviewArchivePlanner.dateISO(for: d1) == "2026-12-12" && ReviewArchivePlanner.hospitalName(for: d1) == "市第一医院")

        try repo.saveCandidates([
            ParsedCandidate(kind: .date, provider: "rules", dateString: "2026-12-12"),
            ParsedCandidate(kind: .hospital, provider: "rules", hospital: "市第一医院"),
        ], on: d2)
        #expect(!SavedFilesConfirmationSheet.hasKnownConflict([d1, d2]), "同日期同院候选不应误报冲突")
    }

    @Test func addCandidateNeverDefaultsTodayOrOtherAndDoesNotDuplicateSingleValueKinds() throws {
        let c = try makeContainer()
        let ctx = c.mainContext
        let repo = ArchiveRepository(context: ctx)
        let mom = FamilyMember(displayName: "妈妈")
        ctx.insert(mom)
        let doc = try repo.ingest(data: png("blank"), originalFileName: "blank.png", mimeType: "image/png", member: mom)
        doc.isReady = true
        doc.kindRaw = nil
        doc.documentDate = nil

        let vm = DocumentReviewViewModel(session: ReviewSession(docs: [doc], isBatchImport: false))
        vm.loadCandidates(context: ctx)

        vm.addCandidate(of: .date, context: ctx)
        let dateCand = try #require(vm.candidates.first { $0.kind == .date })
        #expect(dateCand.dateString == nil, "手动补日期不得默认填今天，dateString 必须保持 nil")
        let countAfterDate = vm.candidates.count

        vm.addCandidate(of: .date, context: ctx)
        #expect(vm.candidates.count == countAfterDate, "已有可见日期候选时再次点补日期不得追加第二条")
        #expect(vm.candidates.filter { $0.kind == .date }.count == 1)

        vm.addCandidate(of: .documentType, context: ctx)
        let typeCand = try #require(vm.candidates.first { $0.kind == .documentType })
        #expect(typeCand.documentType == nil, "未分类单据手动补类型不得静默预填 other")
        let countAfterType = vm.candidates.count
        vm.addCandidate(of: .documentType, context: ctx)
        #expect(vm.candidates.count == countAfterType && vm.candidates.filter { $0.kind == .documentType }.count == 1)
        #expect(DocumentKind.init(rawValue: typeCand.documentType ?? "") == nil || typeCand.displaySummary != "其他")
    }

    @Test func smartSuggestMultiValueUsesTailForQueryAndOnlyReplacesTail() {
        #expect(SmartSuggestField.querySegment(from: "胃镜、wj", allowsMultiple: true) == "wj")
        #expect(SmartSuggestField.querySegment(from: "胃镜、", allowsMultiple: true) == "")
        #expect(SmartSuggestField.querySegment(from: "wj", allowsMultiple: true) == "wj")
        #expect(SmartSuggestField.querySegment(from: "胃镜、wj", allowsMultiple: false) == "胃镜、wj")

        #expect(SmartSuggestField.replacingSelection(in: "血常规、wj", with: "胃镜", allowsMultiple: true) == "血常规、胃镜")
        #expect(SmartSuggestField.replacingSelection(in: "血常规、", with: "胃镜", allowsMultiple: true) == "血常规、胃镜")
        #expect(SmartSuggestField.replacingSelection(in: "wj", with: "胃镜", allowsMultiple: true) == "胃镜")
        #expect(SmartSuggestField.replacingSelection(in: "血常规、wj", with: "胃镜", allowsMultiple: false) == "胃镜")
    }
}

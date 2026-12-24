import Foundation
import Testing
@testable import MedArchive

@MainActor
struct WaveThreeUXRegressionTests {
    @Test func monthDayAndMonthSuffixCluesWithoutDecimalFalsePositive() throws {
        let m1 = try #require(GlobalSearchEngine.datePrefixes(for: "3月份"))
        #expect(m1.month == "03" && m1.fullDate == nil)
        let d1 = try #require(GlobalSearchEngine.datePrefixes(for: "4/18"))
        #expect(d1.month == "04-18" && d1.fullDate == nil)
        let d2 = try #require(GlobalSearchEngine.datePrefixes(for: "4-18"))
        #expect(d2.month == "04-18")
        #expect(GlobalSearchEngine.datePrefixes(for: "2/30") == nil)
        #expect(GlobalSearchEngine.datePrefixes(for: "13/5") == nil)

        for decimal in ["5.5", "6.8", "7.2", "5.50"] {
            #expect(GlobalSearchEngine.datePrefixes(for: decimal) == nil, "化验小数 \(decimal) 绝不能被当成月日")
        }
        #expect(GlobalSearchEngine.tokenize("3月份") == ["3月份"])
        #expect(GlobalSearchEngine.tokenize("4/18 血常规") == ["4/18", "血常规"])

        let docID = UUID()
        let snap = GlobalSearchSnapshot(documents: [
            .init(id: docID, title: "血常规", hospital: "市一医院", ocrText: nil,
                  documentDate: "2026-04-18", createdAt: "2026-04-20 10:00", kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: UUID(), title: "血常规", hospital: "市一医院", ocrText: nil,
                  documentDate: "2026-04-17", createdAt: "2026-04-17 10:00", kindRaw: "lab_report", kindLabel: "检验报告"),
        ])
        for q in ["4/18 血常规", "4-18 血常规", "4月18日 血常规"] {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs == [docID], "\(q) 应只命中 4 月 18 日报告，实际 \(r.documentIDs)")
            #expect(r.documentReasonNotes[docID]?.contains("4月18日") == true || q.contains("月"),
                    "4/18 简写命中原因应写明 4月18日，实际 \(String(describing: r.documentReasonNotes[docID]))")
        }

        let decSnap = GlobalSearchSnapshot(documents: [
            .init(id: UUID(), title: "化验单", hospital: "市一医院", ocrText: "某比值 5.5",
                  documentDate: "2026-03-01", createdAt: "2026-05-05 10:00", kindRaw: "lab_report", kindLabel: "检验报告"),
        ])
        let decR = GlobalSearchEngine.search(decSnap, query: "5.5")
        #expect(decR.documentIDs.count == 1, "小数 5.5 应按文本匹配到指标值")
        #expect(decR.documentDateNotes[decSnap.documents[0].id] == nil)
    }

    @Test func suffixStrippedSynonymExpansionFindsCoreTerm() {
        let expanded = GlobalSearchEngine.expandedTerms(for: "血常规报告")
        #expect(expanded.contains("血常规") && expanded.contains("血细胞分析"))
        let docID = UUID()
        let snap = GlobalSearchSnapshot(documents: [
            .init(id: docID, title: "检验报告", hospital: "市一医院", ocrText: "血细胞分析 白细胞 6.2",
                  documentDate: "2026-03-12", createdAt: "2026-03-12 09:00", kindRaw: "lab_report", kindLabel: "检验报告"),
        ])
        #expect(GlobalSearchEngine.search(snap, query: "血常规报告").documentIDs == [docID])
        #expect(GlobalSearchEngine.expandedTerms(for: "医院报告") == ["医院报告"], "不剥非医疗后缀词以免扩出噪声")
    }

    @Test func observationSourceDocumentIsRecalledAndRespectsFilter() throws {
        let docID = UUID(), otherDocID = UUID()
        let snap = GlobalSearchSnapshot(
            documents: [
                .init(id: docID, title: "门诊检验单", hospital: "市一医院", ocrText: "葡萄糖 6.8",
                      documentDate: "2026-04-18", createdAt: "2026-04-18 09:00", kindRaw: "lab_report", kindLabel: "检验报告"),
                .init(id: otherDocID, title: "另一张化验单", hospital: "中医院", ocrText: "无相关词",
                      documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", kindRaw: "lab_report", kindLabel: "检验报告"),
            ],
            observations: [
                .init(id: UUID(), indicatorName: "空腹血糖", aliasText: "血糖", valueText: "6.8",
                      hospitalOrLab: "市一医院", observedAt: "2026-04-18", documentID: docID),
            ]
        )
        let r = GlobalSearchEngine.search(snap, query: "空腹血糖")
        #expect(r.observationIDs.count == 1)
        #expect(r.documentIDs == [docID], "指标命中的来源报告应一并召回且排在直接命中之后，实际 \(r.documentIDs)")
        #expect(r.documentReasonNotes[docID] == "含已确认指标：空腹血糖")

        var f = GlobalSearchEngine.DocumentFilter()
        f.hospital = "中医院"
        let rf = GlobalSearchEngine.search(snap, query: "空腹血糖", filter: f)
        #expect(rf.documentIDs.isEmpty, "来源单据不满足医院筛选时不得经指标召回绕过筛选")
    }

    @Test func multiValueSuggestionHandlesSpaceAndMixedSeparators() {
        #expect(SmartSuggestField.querySegment(from: "胃镜 cj", allowsMultiple: true) == "cj")
        #expect(SmartSuggestField.replacingSelection(in: "胃镜 cj", with: "肠镜", allowsMultiple: true) == "胃镜、肠镜")
        #expect(SmartSuggestField.replacingSelection(in: "胃镜、 ", with: "肠镜", allowsMultiple: true) == "胃镜、肠镜")
        #expect(SmartSuggestField.replacingSelection(in: "胃镜、肠", with: "肠镜", allowsMultiple: true) == "胃镜、肠镜")
        #expect(SmartSuggestField.replacingSelection(in: "胃镜", with: "肠镜", allowsMultiple: false) == "肠镜")
    }

    @Test func shareFileNamingDoesNotDoubleExtension() {
        let names = ShareFileNaming.uniqueFileNames(
            titles: ["血常规.pdf", "血常规.pdf", "CT.PDF"],
            extensions: ["pdf", "pdf", "pdf"]
        )
        #expect(names == ["血常规.pdf", "血常规 2.pdf", "CT.pdf"])
    }
}

import Foundation
import Testing
@testable import MedArchive

struct SearchAndOrganizeRecheckTests {
    private func makeReportSample() -> (snap: GlobalSearchSnapshot, target: UUID, prev: UUID, next: UUID, oct: UUID, nov: UUID, dec: UUID) {
        let target = UUID(), prev = UUID(), next = UUID(), oct = UUID(), nov = UUID(), dec = UUID()
        var snap = GlobalSearchSnapshot()
        // 复现审阅报告固定样本：3/31 市第一医院内分泌科就诊，4/18 出报告，5/1 保存，标题「复查报告」，原名「回访原单.pdf」
        // snapshot.documents 与 GlobalSearchView 一致为当前成员文档集（成员过滤由 GlobalSearchView 先行完成）
        snap.documents = [
            .init(id: target, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖 血常规",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00", kindRaw: "lab_report", kindLabel: "检验报告",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院", originalFileName: "回访原单.pdf", encounterDepartment: "内分泌科"),
            .init(id: prev, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖 血常规",
                  documentDate: "2026-04-17", createdAt: "2026-05-01 10:05", kindRaw: "lab_report", kindLabel: "检验报告",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院", originalFileName: "回访原单前日.pdf", encounterDepartment: "内分泌科"),
            .init(id: next, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖 血常规",
                  documentDate: "2026-04-19", createdAt: "2026-05-01 10:06", kindRaw: "lab_report", kindLabel: "检验报告",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院", originalFileName: "回访原单次日.pdf", encounterDepartment: "内分泌科"),
            .init(id: oct, title: "检验报告", hospital: "市第一医院", ocrText: "血常规 白细胞",
                  documentDate: "2026-10-12", createdAt: "2026-10-12 11:00", kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: nov, title: "检验报告", hospital: "市第一医院", ocrText: "血常规 白细胞",
                  documentDate: "2026-11-30", createdAt: "2026-11-30 11:00", kindRaw: "lab_report", kindLabel: "检验报告"),
            .init(id: dec, title: "检验报告", hospital: "市第一医院", ocrText: "血常规 白细胞",
                  documentDate: "2026-12-05", createdAt: "2026-12-05 11:00", kindRaw: "lab_report", kindLabel: "检验报告"),
        ]
        return (snap, target, prev, next, oct, nov, dec)
    }

    @Test func pureDatesAreNeverSplitAndSuffixMonthsTakeLongestValidMonth() {
        for dateStr in ["4月18日", "10月12日", "11月30日", "12月5日", "2026-04-18", "2026/04/18", "2026.04.18", "2026年4月18日", "2026-04", "2026-4", "2026年4月", "2026/04"] {
            #expect(GlobalSearchEngine.tokenize(dateStr) == [dateStr], "完整日期「\(dateStr)」必须整体保留，不得拆碎，实际：\(GlobalSearchEngine.tokenize(dateStr))")
        }
        #expect(GlobalSearchEngine.tokenize("血常规11月") == ["血常规", "11月"])
        #expect(GlobalSearchEngine.tokenize("血常规10月") == ["血常规", "10月"])
        #expect(GlobalSearchEngine.tokenize("血常规12月") == ["血常规", "12月"])
        #expect(GlobalSearchEngine.tokenize("血常规4月18日") == ["血常规", "4月18日"])
        #expect(GlobalSearchEngine.tokenize("4月18日血常规") == ["4月18日", "血常规"])

        // 非法月/日不得被当成日期前缀吞掉
        for bad in ["13月", "0月", "4月31日", "2月30日", "2026-13-01", "2026-04-31"] {
            #expect(GlobalSearchEngine.datePrefixes(for: bad) == nil, "非法日期 \(bad) 不应解析为日期前缀")
        }
        #expect(GlobalSearchEngine.datePrefixes(for: "2月29日") != nil, "29 日闰年兼容上限允许")
    }

    @Test func reportTwelveQueriesAndExactDateVariantsHitSameOriginalExcludingAdjacentDays() {
        let (snap, target, prev, next, _, _, _) = makeReportSample()

        let tableQueries = [
            "3月 血常规", "4月 血常规", "5月 血常规", "内分泌科 血常规", "市第一医院 内分泌科", "3月 血糖",
            "回访原单", "4月血常规", "血常规", "市第一医院 血常规", "4月18日 血常规", "内分泌科",
        ]
        for q in tableQueries {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs.contains(target), "报告基准表查询「\(q)」必须命中目标报告，实际：\(r.documentIDs)")
        }

        let exactQueries = [
            "4月18日 血常规", "4月18日血常规", "血常规 4月18日", "血常规4月18日", "4月18日",
            "2026-04-18", "2026/04/18", "2026.04.18", "2026年4月18日",
            "2026-04-18 血常规", "2026/04/18 血常规", "2026年4月18日 血常规", "市第一医院 4月18日 血常规",
        ]
        for q in exactQueries {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs.contains(target), "精确日期查询「\(q)」必须命中 4-18 目标报告，实际：\(r.documentIDs)")
            #expect(!r.documentIDs.contains(prev), "精确日期「\(q)」不得混入前一天 4-17 同名报告")
            #expect(!r.documentIDs.contains(next), "精确日期「\(q)」不得混入后一天 4-19 同名报告")
        }
        #expect(GlobalSearchEngine.search(snap, query: "4月18日 血常规").documentIDs == [target])
        #expect(GlobalSearchEngine.search(snap, query: "2026-04-18").documentIDs == [target])
    }

    @Test func suffixMonthsAndOctToDecFullDatesMatchCorrectDocuments() {
        let (snap, target, _, _, oct, nov, dec) = makeReportSample()

        let octHit = GlobalSearchEngine.search(snap, query: "血常规10月")
        #expect(octHit.documentIDs.contains(oct) && !octHit.documentIDs.contains(nov) && !octHit.documentIDs.contains(dec) && !octHit.documentIDs.contains(target))

        let novHit = GlobalSearchEngine.search(snap, query: "血常规11月")
        #expect(novHit.documentIDs.contains(nov) && !novHit.documentIDs.contains(oct) && !novHit.documentIDs.contains(dec))

        let decHit = GlobalSearchEngine.search(snap, query: "血常规12月")
        #expect(decHit.documentIDs.contains(dec) && !decHit.documentIDs.contains(oct) && !decHit.documentIDs.contains(nov))

        for q in ["10月12日 血常规", "10月12日血常规", "血常规10月12日", "血常规 10月12日", "2026-10-12 血常规", "2026/10/12 血常规", "2026年10月12日 血常规"] {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs == [oct], "10 月完整日期变体「\(q)」应只命中 10-12 报告，实际：\(r.documentIDs)")
        }
        for q in ["11月30日 血常规", "血常规11月30日", "2026-11-30 血常规"] {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs == [nov], "11 月完整日期变体「\(q)」应只命中 11-30 报告，实际：\(r.documentIDs)")
        }
        for q in ["12月5日 血常规", "血常规12月5日", "2026-12-05 血常规"] {
            let r = GlobalSearchEngine.search(snap, query: q)
            #expect(r.documentIDs == [dec], "12 月完整日期变体「\(q)」应只命中 12-05 报告，实际：\(r.documentIDs)")
        }
    }

    @Test func savedConfirmationGroupPrimaryTitlesAreExplicitAndStable() {
        #expect(SavedFilesConfirmationSheet.primaryGroupButtonTitle(selectedCount: 0, totalCount: 6) == "预览全部 6 份分组")
        #expect(SavedFilesConfirmationSheet.primaryGroupButtonTitle(selectedCount: 2, totalCount: 6) == "预览所选 2 份分组")
        #expect(SavedFilesConfirmationSheet.primaryGroupButtonTitle(selectedCount: 1, totalCount: 2) == "预览所选 1 份分组")
        #expect(SavedFilesConfirmationSheet.primaryGroupButtonTitle(selectedCount: 6, totalCount: 6) == "预览这 6 份分组")
    }
}

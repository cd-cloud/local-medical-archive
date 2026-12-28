import Foundation
import Testing
@testable import MedArchive

struct SearchCompoundTokenFixTests {
    private let targetDocID = UUID()

    private func makeAppendixSnapshot() -> GlobalSearchSnapshot {
        var snap = GlobalSearchSnapshot()
        snap.encounters = [
            .init(id: UUID(), hospital: "市第一医院", department: "内分泌科", diagnosisText: nil, summaryText: nil,
                  conditionNames: "", encounterDate: "2026-03-31", collectionName: "糖代谢复查", examItemsText: nil),
        ]
        snap.documents = [
            .init(id: targetDocID, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00", kindRaw: "lab_report", kindLabel: "检验报告",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院", originalFileName: "回访原单.pdf",
                  encounterDepartment: "内分泌科", collectionName: "糖代谢复查"),
        ]
        snap.observations = [
            .init(id: UUID(), indicatorName: "葡萄糖", aliasText: "血糖", valueText: "5.6",
                  hospitalOrLab: "市第一医院", observedAt: "2026-03-31", documentID: targetDocID),
        ]
        return snap
    }

    @Test func appendixAll34QueriesHitAndTokenizeAsExpected() {
        let snap = makeAppendixSnapshot()
        let rows: [(input: String, expectedHits: Int, expectedTokens: [String])] = [
            ("3月 血常规", 1, ["3月", "血常规"]),
            ("4月 血常规", 1, ["4月", "血常规"]),
            ("5月 血常规", 1, ["5月", "血常规"]),
            ("内分泌科 血常规", 1, ["内分泌科", "血常规"]),
            ("市第一医院 内分泌科", 1, ["市第一医院", "内分泌科"]),
            ("3月 血糖", 1, ["3月", "血糖"]),
            ("回访原单", 1, ["回访原单"]),
            ("4月血常规", 1, ["4月", "血常规"]),
            ("血常规", 1, ["血常规"]),
            ("市第一医院 血常规", 1, ["市第一医院", "血常规"]),
            ("4月18日 血常规", 1, ["4月18日", "血常规"]),
            ("内分泌科", 1, ["内分泌科"]),
            ("2026-04-18", 1, ["2026-04-18"]),
            ("2026/04/18", 1, ["2026/04/18"]),
            ("2026年4月18日", 1, ["2026年4月18日"]),
            ("3月31日 血常规", 1, ["3月31日", "血常规"]),
            ("4月份血常规", 1, ["4月份", "血常规"]),
            ("4月18日血常规", 1, ["4月18日", "血常规"]),
            ("内分泌科血常规", 1, ["内分泌科", "血常规"]),
            ("3月内分泌科血常规", 1, ["3月", "内分泌科", "血常规"]),
            ("血常规4月", 1, ["血常规", "4月"]),
            ("市第一医院血常规", 1, ["市第一医院", "血常规"]),
            ("4月19日", 0, ["4月19日"]),
            ("2026-04-19", 0, ["2026-04-19"]),
            ("2026-04", 1, ["2026-04"]),
            ("4/18 血常规", 1, ["4/18", "血常规"]),
            ("2026年4月份血常规", 1, ["2026年4月份", "血常规"]),
            ("2026年4月18日血常规", 1, ["2026年4月18日", "血常规"]),
            ("4月18号血常规", 1, ["4月18号", "血常规"]),
            ("3月份 血常规", 1, ["3月份", "血常规"]),
            ("5月1日 血常规", 1, ["5月1日", "血常规"]),
            ("2026年3月31日", 1, ["2026年3月31日"]),
            ("糖代谢复查 血常规", 1, ["糖代谢复查", "血常规"]),
            ("4月18日 复查报告", 1, ["4月18日", "复查报告"]),
        ]
        #expect(rows.count == 34)
        for row in rows {
            let tokens = GlobalSearchEngine.tokenize(row.input)
            #expect(tokens == row.expectedTokens, "输入「\(row.input)」分词不符，实际：\(tokens)")
            #expect(!tokens.contains { $0.hasPrefix("份") }, "输入「\(row.input)」不得产生「份」开头碎片：\(tokens)")
            let r = GlobalSearchEngine.search(snap, query: row.input)
            #expect(r.documentIDs.count == row.expectedHits, "输入「\(row.input)」命中数应为 \(row.expectedHits)，实际：\(r.documentIDs.count)")
            if row.expectedHits == 1 {
                #expect(r.documentIDs == [targetDocID])
            }
        }
        #expect(GlobalSearchEngine.tokenize("市第一医院血常规", knownHospitals: ["市第一医院"]) == ["市第一医院", "血常规"])
    }

    @Test func monthWordCluesRespectMonthAndYearWithoutFragments() {
        let april = GlobalSearchEngine.datePrefixes(for: "4月份")
        #expect(april?.month == "04" && april?.yearMonth == nil && april?.fullDate == nil)
        let ym = GlobalSearchEngine.datePrefixes(for: "2026年4月份")
        #expect(ym?.year == "2026" && ym?.yearMonth == "2026-04" && ym?.month == "04")
        #expect(GlobalSearchEngine.tokenize("4月份") == ["4月份"])
        #expect(GlobalSearchEngine.tokenize("2026年4月份") == ["2026年4月份"])
        #expect(GlobalSearchEngine.tokenize("3月份") == ["3月份"])

        let target = targetDocID, mayOnly = UUID(), lastYearApril = UUID()
        var snap = GlobalSearchSnapshot()
        snap.documents = [
            .init(id: target, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00", encounterDate: "2026-03-31"),
            .init(id: mayOnly, title: "五月复查报告", hospital: "市第一医院", ocrText: "血细胞分析",
                  documentDate: "2026-05-18", createdAt: "2026-05-20 10:00", encounterDate: "2026-05-10"),
            .init(id: lastYearApril, title: "去年四月报告", hospital: "市第一医院", ocrText: "血细胞分析",
                  documentDate: "2025-04-18", createdAt: "2025-04-20 10:00", encounterDate: "2025-04-17"),
        ]

        let aprilOnly = GlobalSearchEngine.search(snap, query: "4月份血常规").documentIDs
        #expect(Set(aprilOnly) == Set([target, lastYearApril]), "4月份 按月份过滤不误召 5 月单据")
        #expect(!GlobalSearchEngine.search(snap, query: "4月份血常规").documentIDs.contains(mayOnly))
        #expect(GlobalSearchEngine.search(snap, query: "2026年4月份血常规").documentIDs == [target])
        #expect(GlobalSearchEngine.search(snap, query: "2025年4月份血常规").documentIDs == [lastYearApril])
        let mayHits = GlobalSearchEngine.search(snap, query: "5月份血常规").documentIDs
        #expect(mayHits.contains(mayOnly) && !mayHits.contains(lastYearApril))

        #expect(GlobalSearchEngine.search(snap, query: "4月份血常规").documentReasonNotes[target] == "按 4 月报告找到")
        #expect(GlobalSearchEngine.search(snap, query: "3月份 血常规").documentReasonNotes[target] == "按 3 月就诊找到")

        #expect(GlobalSearchEngine.tokenize("血常规4月份") == ["血常规", "4月份"])
        #expect(GlobalSearchEngine.tokenize("血常规11月份") == ["血常规", "11月份"])
        #expect(GlobalSearchEngine.tokenize("血常规11月") == ["血常规", "11月"])

        for invalid in ["13月份", "0月份", "4月31日", "2月30日", "4月份31日"] {
            #expect(GlobalSearchEngine.datePrefixes(for: invalid) == nil, "非法日期 \(invalid) 不得解析")
        }
        for invalidCompound in ["13月份血常规", "0月份血常规", "4月31日血常规", "2月30日血常规"] {
            let tokens = GlobalSearchEngine.tokenize(invalidCompound)
            #expect(!tokens.contains { $0.hasPrefix("份") }, "非法日期前缀不得留下「份」碎片：\(tokens)")
            #expect(tokens == [invalidCompound])
        }
    }

    @Test func hospitalCompoundCombinesHospitalAndItemWithStrictAND() {
        let target = targetDocID, otherHosp = UUID(), otherItem = UUID()
        var snap = GlobalSearchSnapshot()
        snap.documents = [
            .init(id: target, title: "复查报告", hospital: "市第一医院", ocrText: "血细胞分析 葡萄糖",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院"),
            .init(id: otherHosp, title: "复查报告", hospital: "市第二医院", ocrText: "血细胞分析 葡萄糖",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00",
                  encounterDate: "2026-03-31", encounterHospital: "市第二医院"),
            .init(id: otherItem, title: "尿常规报告", hospital: "市第一医院", ocrText: "尿液分析 白细胞",
                  documentDate: "2026-04-18", createdAt: "2026-05-01 10:00",
                  encounterDate: "2026-03-31", encounterHospital: "市第一医院"),
        ]

        #expect(Set(GlobalSearchEngine.search(snap, query: "血常规").documentIDs) == Set([target, otherHosp]))
        #expect(Set(GlobalSearchEngine.search(snap, query: "市第一医院").documentIDs) == Set([target, otherItem]))

        #expect(GlobalSearchEngine.search(snap, query: "市第一医院 血常规").documentIDs == [target])
        #expect(GlobalSearchEngine.search(snap, query: "市第一医院血常规").documentIDs == [target])
        #expect(GlobalSearchEngine.search(snap, query: "市第二医院血常规").documentIDs == [otherHosp])
        #expect(GlobalSearchEngine.search(snap, query: "市第一医院尿常规").documentIDs == [otherItem])
        #expect(GlobalSearchEngine.tokenize("市第一医院胃镜") == ["市第一医院", "胃镜"])
        #expect(GlobalSearchEngine.search(snap, query: "市第一医院胃镜").documentIDs.isEmpty)
        #expect(GlobalSearchEngine.search(snap, query: "市第一医院血常规报告").documentIDs == [target])
    }

    @Test func hospitalCompoundDoesNotOverSplitExactHospitalDeptOrNonExamSuffix() {
        #expect(GlobalSearchEngine.tokenize("市第一医院", knownHospitals: ["市第一医院"]) == ["市第一医院"])
        #expect(GlobalSearchEngine.tokenize("市第一医院") == ["市第一医院"])
        #expect(GlobalSearchEngine.tokenize("市第一医院内科", knownHospitals: ["市第一医院"]) == ["市第一医院内科"])
        #expect(GlobalSearchEngine.tokenize("市第一医院内科") == ["市第一医院内科"])
        #expect(GlobalSearchEngine.tokenize("市第一医院外科", knownHospitals: ["市第一医院"]) == ["市第一医院外科"])
        #expect(GlobalSearchEngine.tokenize("市第一医院内分泌科", knownHospitals: ["市第一医院"]) == ["市第一医院内分泌科"])

        let neikeDoc = UUID()
        var snap = GlobalSearchSnapshot()
        snap.documents = [
            .init(id: neikeDoc, title: "门诊病历", hospital: "市第一医院", ocrText: "血常规",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterDepartment: "内科"),
        ]
        #expect(GlobalSearchEngine.search(snap, query: "市第一医院内科").documentIDs.isEmpty)

        let branchKnown = ["市第一医院", "市第一医院分院"]
        #expect(GlobalSearchEngine.tokenize("市第一医院分院血常规", knownHospitals: branchKnown) == ["市第一医院分院", "血常规"])

        let branchDoc = UUID(), shortDoc = UUID(), titleDoc = UUID()
        var snap2 = GlobalSearchSnapshot()
        snap2.documents = [
            .init(id: targetDocID, title: "本部血常规报告", hospital: "市第一医院", ocrText: "血细胞分析",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterHospital: "市第一医院"),
            .init(id: branchDoc, title: "分院血常规报告", hospital: "市第一医院分院", ocrText: "血细胞分析",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterHospital: "市第一医院分院"),
            .init(id: shortDoc, title: "北医三院化验单", hospital: nil, ocrText: "血细胞分析",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterHospital: "北医三院"),
            .init(id: titleDoc, title: "市第一医院血常规汇总单", hospital: "市第二医院", ocrText: "白细胞 6.0",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00"),
        ]
        #expect(GlobalSearchEngine.search(snap2, query: "市第一医院分院血常规").documentIDs == [branchDoc])
        #expect(GlobalSearchEngine.tokenize("北医三院血常规", knownHospitals: ["北医三院"]) == ["北医三院", "血常规"])
        #expect(GlobalSearchEngine.search(snap2, query: "北医三院血常规").documentIDs == [shortDoc])
        #expect(GlobalSearchEngine.search(snap2, query: "市第一医院血常规").documentIDs.contains(titleDoc))
    }

    @Test func hospitalSynonymsByTokenStayAlignedWhenSnapshotSplitAddsTokens() {
        let docC = UUID(), docD = UUID()
        var snap = GlobalSearchSnapshot()
        snap.documents = [
            .init(id: docC, title: "化验单", hospital: "市第一医院", ocrText: "葡萄糖",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterHospital: "北医三院"),
            .init(id: docD, title: "化验单", hospital: "市第一医院", ocrText: "血细胞分析",
                  documentDate: "2026-04-18", createdAt: "2026-04-18 10:00", encounterHospital: "北医三院"),
        ]

        // 与 GlobalSearchView 一致：外部用不带 knownHospitals 的 tokenize 计算同义词数组
        let query = "北医三院血常规 市第一医院"
        let externalTokens = GlobalSearchEngine.tokenize(query)
        #expect(externalTokens == ["北医三院血常规", "市第一医院"])
        let synonymsByToken = externalTokens.map { token in
            GlobalSearchEngine.datePrefixes(for: token) == nil && token == "市第一医院" ? ["市第一医院"] : []
        }
        let r = GlobalSearchEngine.search(snap, query: query, hospitalSynonymsByToken: synonymsByToken)
        #expect(r.documentIDs == [docD], "血常规 不得错配外部后一个词的医院同义词而命中无血常规单据")

        let bySanSnap = GlobalSearchSnapshot(
            documents: [.init(id: docD, title: "化验单", hospital: "北京大学第三医院", ocrText: "葡萄糖")]
        )
        let aliasHit = GlobalSearchEngine.search(bySanSnap, query: "北医三院", hospitalSynonymsByToken: [["北京大学第三医院"]])
        #expect(aliasHit.documentIDs == [docD])
    }

    @Test func existingDateDepartmentAndSynonymRedLinesRemainIntact() {
        for dateStr in ["4月18日", "10月12日", "11月30日", "12月5日", "2026-04-18", "2026/04/18", "2026.04.18", "2026年4月18日", "2026-04", "2026年4月"] {
            #expect(GlobalSearchEngine.tokenize(dateStr) == [dateStr])
        }
        #expect(GlobalSearchEngine.tokenize("血常规10月") == ["血常规", "10月"])
        #expect(GlobalSearchEngine.tokenize("血常规11月") == ["血常规", "11月"])
        #expect(GlobalSearchEngine.tokenize("血常规12月") == ["血常规", "12月"])
        #expect(GlobalSearchEngine.tokenize("血常规4月18日") == ["血常规", "4月18日"])
        #expect(GlobalSearchEngine.tokenize("4月18日血常规") == ["4月18日", "血常规"])
        #expect(GlobalSearchEngine.tokenize("内分泌科血常规") == ["内分泌科", "血常规"])
        #expect(GlobalSearchEngine.expandedTerms(for: "医院报告") == ["医院报告"])
        #expect(GlobalSearchEngine.expandedTerms(for: "血常规").contains("血细胞分析"))

        let snap = makeAppendixSnapshot()
        #expect(GlobalSearchEngine.search(snap, query: "4月19日").documentIDs.isEmpty)
        #expect(GlobalSearchEngine.search(snap, query: "2026-04-19").documentIDs.isEmpty)
        #expect(GlobalSearchEngine.search(snap, query: "4月18日").documentIDs == [targetDocID])
        #expect(GlobalSearchEngine.search(snap, query: "3月31日").documentIDs == [targetDocID])
        #expect(GlobalSearchEngine.search(snap, query: "5月1日").documentIDs == [targetDocID])
    }
}

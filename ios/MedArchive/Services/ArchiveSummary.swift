import Foundation
import SwiftData

/// 统一派生摘要层：费用去重与四维汇总、就诊异常计数、附件分类与类型统计的唯一事实来源。
/// 各页面只负责渲染，不再各自手写重复的合并去重与统计逻辑。
enum ArchiveSummary {
    /// 合并两路关联查询结果并按实体 ID 去重（规避双跳可选关系 INNER JOIN 漏查，同时防止两路重复计数）
    static func uniqueByID<Model>(_ primary: [Model], _ secondary: [Model], id: KeyPath<Model, UUID>) -> [Model] {
        var seen = Set<UUID>()
        return (primary + secondary).filter { seen.insert($0[keyPath: id]).inserted }
    }

    /// 规避旧版 iOS 真机上 SwiftData `#Predicate` 双跳可选关系（`encounter?.member?.id`）生成 SQL 时崩溃：
    /// 存储层仅做单表/单跳安全查询，跨层成员归属统一在内存中按成员就诊 ID 与单据成员 ID 判定。
    static func memberExpenses(
        _ expenses: [ExpenseRecord], memberID: UUID?, memberEncounterIDs: Set<UUID>
    ) -> [ExpenseRecord] {
        guard let memberID else { return [] }
        return expenses.filter {
            $0.member?.id == memberID
                || $0.encounter.map { memberEncounterIDs.contains($0.id) } == true
                || $0.document?.member?.id == memberID
        }
    }

    static func memberDocuments(
        _ documents: [MedicalDocument], memberID: UUID?, memberEncounterIDs: Set<UUID>
    ) -> [MedicalDocument] {
        guard let memberID else { return [] }
        var seen = Set<UUID>()
        return documents.filter { doc in
            guard seen.insert(doc.id).inserted else { return false }
            return doc.member?.id == memberID
                || doc.encounter.map { memberEncounterIDs.contains($0.id) } == true
        }
    }

    struct ExpenseTotals: Equatable, Sendable {
        var total: Decimal = .zero
        var selfPay: Decimal = .zero
        var insurancePaid: Decimal = .zero
        var reimbursed: Decimal = .zero
    }

    static func expenseTotals(_ expenses: [ExpenseRecord]) -> ExpenseTotals {
        ExpenseTotals(
            total: MoneyParser.sumCents(expenses.map(\.totalCents)),
            selfPay: MoneyParser.sumCents(expenses.map(\.selfPayCents)),
            insurancePaid: MoneyParser.sumCents(expenses.map(\.insurancePaidCents)),
            reimbursed: MoneyParser.sumCents(expenses.map(\.reimbursedCents))
        )
    }

    static func yearExpenseTotal(
        _ expenses: [ExpenseRecord], year: Int, calendar: Calendar = .current
    ) -> Decimal {
        let inYear = expenses.filter {
            guard let d = $0.expenseDate else { return false }
            return calendar.component(.year, from: d) == year
        }
        return MoneyParser.sumCents(inYear.map(\.totalCents))
    }

    static func availableExpenseYears(
        _ expenses: [ExpenseRecord], calendar: Calendar = .init(identifier: .gregorian)
    ) -> [Int] {
        let years = Set(expenses.compactMap(\.expenseDate).map { calendar.component(.year, from: $0) })
        return years.sorted(by: >)
    }

    /// 单遍统计各就诊异常指标数（统一走 `ObservationAbnormality`，覆盖数值越界、显式箭头与定性加号/阳性/检出）
    static func abnormalCountsByEncounter(_ observations: [ObservationRecord]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for obs in observations {
            guard let encID = obs.encounter?.id,
                  ObservationValueParser.isVisibleInIndicatorList(
                      sourceType: obs.sourceType, numeric: obs.valueNumeric, text: obs.valueText, indicatorName: obs.indicator?.canonicalName
                  ),
                  ObservationAbnormality.isAbnormal(obs) else { continue }
            counts[encID, default: 0] += 1
        }
        return counts
    }

    struct DocumentGroups {
        let sortedDocuments: [MedicalDocument]
        let kindCounts: [(kind: DocumentKind?, count: Int)]
        let categories: [DocumentCategory]

        /// 超过 3 份单据且跨多个大类时才按分类分组展示，与看病详情页交互规则一致
        var shouldGroupByCategory: Bool { sortedDocuments.count > 3 && categories.count > 1 }

        func documents(in category: DocumentCategory) -> [MedicalDocument] {
            sortedDocuments.filter { ($0.kind?.category ?? .other) == category }
        }
    }

    static func documentGroups(_ documents: [MedicalDocument]) -> DocumentGroups {
        let sorted = documents.sorted { a, b in
            let oa = (a.kind?.category ?? .other).sortOrder
            let ob = (b.kind?.category ?? .other).sortOrder
            if oa != ob { return oa < ob }
            return a.createdAt < b.createdAt
        }
        var counts: [DocumentKind?: Int] = [:]
        var seenCategories = Set<DocumentCategory>()
        for doc in sorted {
            counts[doc.kind, default: 0] += 1
            seenCategories.insert(doc.kind?.category ?? .other)
        }
        let kinds = counts.keys.sorted { a, b in
            let oa = (a?.category ?? .other).sortOrder
            let ob = (b?.category ?? .other).sortOrder
            if oa != ob { return oa < ob }
            return (counts[a] ?? 0) > (counts[b] ?? 0)
        }
        let categories = seenCategories.sorted { $0.sortOrder < $1.sortOrder }
        return DocumentGroups(
            sortedDocuments: sorted,
            kindCounts: kinds.map { ($0, counts[$0] ?? 0) },
            categories: categories
        )
    }
}

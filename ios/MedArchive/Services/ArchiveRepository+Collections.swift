import Foundation
import SwiftData

/// 「事项」纯读汇总与文案：不改变任何模型状态，可在视图渲染中安全调用。
struct CareCollectionSummary: Equatable, Sendable {
    var encounterCount: Int
    var documentCount: Int
    var dateRangeText: String
    var statusLabel: String
}

@MainActor
extension ArchiveRepository {
    static let maxCollectionNameLength = 30
    static let maxCollectionNoteLength = 200

    static func normalizedCollectionName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RepositoryError.invalidInput("请填写事项名称")
        }
        guard trimmed.count <= maxCollectionNameLength else {
            throw RepositoryError.invalidInput("事项名称最长 \(maxCollectionNameLength) 字")
        }
        return trimmed
    }

    private static func normalizedCollectionNote(_ raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxCollectionNoteLength))
    }

    @discardableResult
    func createCollection(name: String, note: String? = nil, isDone: Bool = false, member: FamilyMember) throws -> CareCollection {
        let cleanName = try Self.normalizedCollectionName(name)
        let cleanNote = Self.normalizedCollectionNote(note)
        return try Persistence.transaction(context) {
            let mid = member.id
            guard member.modelContext != nil, !member.isDeleted,
                  let liveMember = try context.fetch(FetchDescriptor<FamilyMember>(predicate: #Predicate { $0.id == mid })).first,
                  !liveMember.isDeleted else {
                throw RepositoryError.memberRequired
            }
            let coll = CareCollection(member: liveMember, name: cleanName, note: cleanNote, isDone: isDone)
            context.insert(coll)
            return coll
        }
    }

    func updateCollection(_ collection: CareCollection, name: String, note: String?, isDone: Bool) throws {
        let cleanName = try Self.normalizedCollectionName(name)
        let cleanNote = Self.normalizedCollectionNote(note)
        try Persistence.transaction(context) {
            guard collection.modelContext != nil, !collection.isDeleted else {
                throw RepositoryError.invalidInput("事项已不存在，请刷新后重试")
            }
            collection.name = cleanName
            collection.note = cleanNote
            collection.isDone = isDone
            collection.updatedAt = Date()
        }
    }

    func setCollectionDone(_ collection: CareCollection, isDone: Bool) throws {
        try Persistence.transaction(context) {
            guard collection.modelContext != nil, !collection.isDeleted else {
                throw RepositoryError.invalidInput("事项已不存在，请刷新后重试")
            }
            collection.isDone = isDone
            collection.updatedAt = Date()
        }
    }

    /// 将一次就诊归入事项（0 或 1 归属：若原在另一事项，移入新事项即自动离开原事项）；严格校验成员一致。
    func assignEncounterToCollection(_ encounter: Encounter, to collection: CareCollection) throws {
        try Persistence.transaction(context) {
            guard collection.modelContext != nil, !collection.isDeleted, let cm = collection.member, !cm.isDeleted else {
                throw RepositoryError.invalidInput("事项已不存在，请刷新后重试")
            }
            guard encounter.modelContext != nil, !encounter.isDeleted, encounter.member?.id == cm.id else {
                throw RepositoryError.invalidInput("只能把同一位家人的就诊放进该事项")
            }
            encounter.collection = collection
            collection.updatedAt = Date()
        }
    }

    /// 从事项移出：仅解除分组关系，就诊、单据原件、指标确认状态与文件全部保留。
    func removeEncounterFromCollection(_ encounter: Encounter, from collection: CareCollection) throws {
        try Persistence.transaction(context) {
            guard encounter.modelContext != nil, !encounter.isDeleted else { return }
            guard encounter.collection?.id == collection.id else { return }
            encounter.collection = nil
            collection.updatedAt = Date()
        }
    }

    /// 「关联已有就诊」勾选结果原子对账：以本次勾选的 ID 集合作为该事项最终成员。
    /// 只影响「当前已在本事项」或「本次被勾选」的就诊；未被勾选且属于其他事项的就诊保持不动。
    @discardableResult
    func setCollectionMembership(collection: CareCollection, selectedEncounterIDs: [UUID]) throws -> (added: Int, removed: Int) {
        let targetSet = Set(selectedEncounterIDs)
        return try Persistence.transaction(context) {
            guard collection.modelContext != nil, !collection.isDeleted, let cm = collection.member, !cm.isDeleted else {
                throw RepositoryError.invalidInput("事项已不存在，请刷新后重试")
            }
            let mid = cm.id
            let cid = collection.id
            let memberEncounters = try context.fetch(FetchDescriptor<Encounter>(
                predicate: #Predicate { $0.member?.id == mid }
            )).filter { !$0.isDeleted && $0.modelContext != nil }

            var added = 0
            var removed = 0
            for enc in memberEncounters {
                let wasInThis = enc.collection?.id == cid
                let shouldBeInThis = targetSet.contains(enc.id)
                if shouldBeInThis && !wasInThis {
                    enc.collection = collection
                    added += 1
                } else if !shouldBeInThis && wasInThis {
                    enc.collection = nil
                    removed += 1
                }
            }
            if added > 0 || removed > 0 { collection.updatedAt = Date() }
            return (added, removed)
        }
    }

    /// 解散事项：仅清空组内就诊的分组引用并删除事项本身，绝不删除就诊、单据、指标或磁盘原件。
    func deleteCollection(_ collection: CareCollection) throws {
        let cid = collection.id
        try Persistence.transaction(context) {
            guard let live = try context.fetch(FetchDescriptor<CareCollection>(predicate: #Predicate { $0.id == cid })).first,
                  live.modelContext != nil, !live.isDeleted else { return }
            for enc in live.encounters where enc.collection?.id == cid {
                enc.collection = nil
            }
            context.delete(live)
        }
    }
}

extension CareCollection {
    /// 按时间先后（先发生的在前）排列的存活就诊：适合「先看初诊、再看复查」的事内时间线。
    var orderedLiveEncounters: [Encounter] {
        encounters.filter { !$0.isDeleted && $0.modelContext != nil }.sorted { lhs, rhs in
            let ld = lhs.encounterDate ?? lhs.createdAt
            let rd = rhs.encounterDate ?? rhs.createdAt
            if ld != rd { return ld < rd }
            return lhs.createdAt < rhs.createdAt
        }
    }

    var summaryInfo: CareCollectionSummary {
        let list = orderedLiveEncounters
        let docCount = list.reduce(0) { $0 + $1.documents.filter { !$0.isDeleted }.count }
        return CareCollectionSummary(
            encounterCount: list.count,
            documentCount: docCount,
            dateRangeText: Self.dateRangeLabel(for: list),
            statusLabel: isDone ? "已完成" : "进行中"
        )
    }

    static func dateRangeLabel(for list: [Encounter]) -> String {
        let dates = list.compactMap(\.encounterDate).sorted()
        guard let first = dates.first else { return "日期待补" }
        guard let last = dates.last, last.medicalDateString != first.medicalDateString else {
            return first.medicalDateString
        }
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: first) == cal.component(.year, from: last)
        if sameYear {
            let m1 = cal.component(.month, from: first), d1 = cal.component(.day, from: first)
            let m2 = cal.component(.month, from: last), d2 = cal.component(.day, from: last)
            return "\(m1)月\(d1)日 – \(m2)月\(d2)日"
        }
        return "\(first.medicalDateString) – \(last.medicalDateString)"
    }
}

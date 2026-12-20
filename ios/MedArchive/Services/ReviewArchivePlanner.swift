import Foundation
import SwiftData

/// 混合批次智能归档规划纯逻辑：从主字段与未拒绝候选中提取报告日期/医院线索，匹配已有就诊或按「日期+医院」分簇新建。
/// 所有函数只做内存读取，不写模型、不触发渲染期状态修改，便于单测与在任意非阻塞时机调用。
@MainActor
enum ReviewArchivePlanner {
    static func normHospital(_ raw: String?) -> String {
        (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    static func isPlaceholderHospital(_ raw: String?) -> Bool {
        let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 2 { return true }
        let placeholders: Set<String> = ["不详", "未知", "未知医院", "医院未知", "医院待补", "结果", "未填写", "未填", "无", "本院", "该院"]
        return placeholders.contains(t) || t.hasPrefix("未知医院")
    }

    private static func activeCandidates(_ doc: MedicalDocument) -> [ParsedCandidate] {
        let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
        return snapshot.items.indices.compactMap { idx in
            guard !doc.rejectedIndices.contains(idx), snapshot.items[idx].provider != "user_cleared" else { return nil }
            return snapshot.items[idx]
        }
    }

    static func dateISO(for doc: MedicalDocument) -> String? {
        if let d = doc.documentDate { return d.medicalDateString }
        for cand in activeCandidates(doc) where cand.kind == .date {
            if let s = cand.dateString, let d = ArchiveRepository.parseISODate(s) {
                return d.medicalDateString
            }
        }
        return nil
    }

    static func hospitalName(for doc: MedicalDocument) -> String? {
        if !isPlaceholderHospital(doc.hospital) {
            return doc.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for cand in activeCandidates(doc) where cand.kind == .hospital {
            if !isPlaceholderHospital(cand.hospital) {
                return cand.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    static func newClusterKey(dateISO: String?, hospital: String?) -> String {
        "\(dateISO ?? "no-date")|\(normHospital(hospital))"
    }

    private static func hospitalMatches(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let shorter = min(a.count, b.count)
        return shorter >= 3 && (a.contains(b) || b.contains(a))
    }

    /// 智能匹配已有就诊（保守、可解释）：
    /// 1) 日期与医院都明确：同成员同日期且医院名归一化相等（或长度≥3互相包含）→ 命中最近创建的一次；
    /// 2) 只有明确日期：当天同成员恰好只有 1 次就诊（医院非空）→ 唯一候选可归属，命中；
    /// 3) 只有医院无日期：不自动匹配（防把同医院不同次看病合并），交由用户指定。
    static func matchExistingEncounter(
        dateISO: String?, hospital: String?, encounters: [Encounter], memberID: UUID
    ) -> UUID? {
        let live = encounters.filter {
            !$0.isDeleted && $0.modelContext != nil && $0.member?.id == memberID
        }
        guard !live.isEmpty else { return nil }

        if let dateISO, let hospital {
            let targetH = normHospital(hospital)
            let matches = live.filter { enc in
                guard enc.encounterDate?.medicalDateString == dateISO else { return false }
                let eh = normHospital(enc.hospital)
                guard !eh.isEmpty else { return false }
                return eh == targetH || hospitalMatches(eh, targetH)
            }.sorted { $0.createdAt > $1.createdAt }
            if let first = matches.first { return first.id }
        }

        if let dateISO, hospital == nil {
            let sameDay = live.filter { $0.encounterDate?.medicalDateString == dateISO }
            if sameDay.count == 1, let only = sameDay.first, !isPlaceholderHospital(only.hospital) {
                return only.id
            }
        }
        return nil
    }

    /// 每张单据的默认去向（不修改任何状态）：优先智能匹配已有就诊；其次有可靠日期按「日期+医院」分簇新建；完全无日期则默认留在待整理。
    static func defaultPlan(
        for doc: MedicalDocument, encounters: [Encounter], memberID: UUID
    ) -> (choice: DocumentReviewViewModel.ArchiveTarget, newClusterKey: String?, matchedExisting: Bool) {
        defaultPlan(dateISO: dateISO(for: doc), hospital: hospitalName(for: doc), encounters: encounters, memberID: memberID)
    }

    static func defaultPlan(
        dateISO: String?, hospital: String?, encounters: [Encounter], memberID: UUID
    ) -> (choice: DocumentReviewViewModel.ArchiveTarget, newClusterKey: String?, matchedExisting: Bool) {
        if let existingID = matchExistingEncounter(dateISO: dateISO, hospital: hospital, encounters: encounters, memberID: memberID) {
            return (.existingEncounter(existingID), nil, true)
        }
        if let dateISO {
            return (.newEncounter, newClusterKey(dateISO: dateISO, hospital: hospital), false)
        }
        return (.leaveInInbox, nil, false)
    }

    /// 待整理「同组一起选」：已选中有明确日期时扩展「同日期且医院兼容（相同或一方缺失）」的待整理单据；
    /// 已选都无日期但有明确医院时扩展同医院单据；否则返回原选中集合。
    static func similarSelectionIDs(selectedIDs: Set<UUID>, in docs: [MedicalDocument]) -> Set<UUID> {
        guard !selectedIDs.isEmpty else { return selectedIDs }
        let selectedDocs = docs.filter { selectedIDs.contains($0.id) }
        let selectedDates = Set(selectedDocs.compactMap { dateISO(for: $0) })

        if !selectedDates.isEmpty {
            var out = selectedIDs
            for doc in docs where !selectedIDs.contains(doc.id) {
                guard let dISO = dateISO(for: doc), selectedDates.contains(dISO) else { continue }
                let dHosp = hospitalName(for: doc)
                let compatible = selectedDocs.contains { sel in
                    guard dateISO(for: sel) == dISO else { return false }
                    let sH = hospitalName(for: sel)
                    if sH == nil || dHosp == nil { return true }
                    return normHospital(sH) == normHospital(dHosp)
                }
                if compatible { out.insert(doc.id) }
            }
            return out
        }

        let selectedHospitals = Set(selectedDocs.compactMap { hospitalName(for: $0) }.map(normHospital)).filter { !$0.isEmpty }
        guard !selectedHospitals.isEmpty else { return selectedIDs }
        var out = selectedIDs
        for doc in docs where !selectedIDs.contains(doc.id) {
            if let h = hospitalName(for: doc), selectedHospitals.contains(normHospital(h)) {
                out.insert(doc.id)
            }
        }
        return out
    }
}

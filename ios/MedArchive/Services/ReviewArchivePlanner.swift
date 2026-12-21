import Foundation
import SwiftData

/// 混合批次智能归档规划纯逻辑：从主字段与未拒绝候选中提取报告日期/医院线索。
/// 自动匹配只在「日期+医院都明确且同成员同日同院恰好唯一」时发生；同日同院多次或只有日期只给候选不自动归入。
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

    private static func liveMemberEncounters(_ encounters: [Encounter], memberID: UUID) -> [Encounter] {
        encounters.filter { !$0.isDeleted && $0.modelContext != nil && $0.member?.id == memberID }
    }

    static func hospitalDateMatches(dateISO: String?, hospital: String?, encounters: [Encounter], memberID: UUID) -> [Encounter] {
        guard let dateISO, let hospital, !isPlaceholderHospital(hospital) else { return [] }
        let targetH = normHospital(hospital)
        return liveMemberEncounters(encounters, memberID: memberID).filter { enc in
            guard enc.encounterDate?.medicalDateString == dateISO else { return false }
            let eh = normHospital(enc.hospital)
            guard !eh.isEmpty, !isPlaceholderHospital(enc.hospital) else { return false }
            return eh == targetH || hospitalMatches(eh, targetH)
        }.sorted { ($0.encounterDate ?? $0.createdAt) < ($1.encounterDate ?? $1.createdAt) }
    }

    /// 供用户手动挑选的候选就诊：有日期+医院时给同日同院全部候选；只有日期时给当天全部候选（只给候选，不自动归入）。
    static func candidateEncounters(dateISO: String?, hospital: String?, encounters: [Encounter], memberID: UUID) -> [Encounter] {
        guard let dateISO else { return [] }
        if let hospital, !isPlaceholderHospital(hospital) {
            return hospitalDateMatches(dateISO: dateISO, hospital: hospital, encounters: encounters, memberID: memberID)
        }
        return liveMemberEncounters(encounters, memberID: memberID)
            .filter { $0.encounterDate?.medicalDateString == dateISO }
            .sorted { ($0.encounterDate ?? $0.createdAt) < ($1.encounterDate ?? $1.createdAt) }
    }

    /// 自动归属唯一且保守：仅当日期与医院都明确、且同成员同日同院恰好只有 1 次就诊时命中；
    /// 同日同院多个就诊（如内分泌科/眼科两科室）或仅有日期一律返回 nil，交由用户手动选。
    static func matchExistingEncounter(
        dateISO: String?, hospital: String?, encounters: [Encounter], memberID: UUID
    ) -> UUID? {
        let matches = hospitalDateMatches(dateISO: dateISO, hospital: hospital, encounters: encounters, memberID: memberID)
        return matches.count == 1 ? matches.first?.id : nil
    }

    /// 每张单据的默认去向（不修改任何状态）：唯一日期+医院匹配已有就诊；有候选但不确定则留待整理待用户选；
    /// 其余有可靠日期按「日期+医院」分簇新建；完全无日期默认留在待整理。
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
        if !candidateEncounters(dateISO: dateISO, hospital: hospital, encounters: encounters, memberID: memberID).isEmpty {
            return (.leaveInInbox, nil, false)
        }
        if let dateISO {
            return (.newEncounter, newClusterKey(dateISO: dateISO, hospital: hospital), false)
        }
        return (.leaveInInbox, nil, false)
    }

    /// 候选就诊可区分线索：有可靠时刻给「上午/下午 HH:mm」，优先科室 + 诊断/摘要（都无则回退类型名）
    static func candidateClueLabel(for enc: Encounter) -> String {
        var parts: [String] = []
        if let d = enc.encounterDate {
            let cal = Calendar.current
            let h = cal.component(.hour, from: d)
            let m = cal.component(.minute, from: d)
            if h != 0 || m != 0 {
                let period = h < 12 ? "上午" : (h < 18 ? "下午" : "晚上")
                parts.append(String(format: "%@ %02d:%02d", period, h, m))
            }
        }
        if let dept = enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            parts.append(dept)
        }
        let detail = (enc.diagnosisText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
            ?? enc.summaryText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let detail, !detail.isEmpty { parts.append(String(detail.prefix(12))) }
        if parts.isEmpty { parts.append(enc.kind.label) }
        return parts.joined(separator: " · ")
    }

    /// 菜单中的就诊条目：日期 · 医院 · 科室（无科室时带类型/摘要线索），避免同日同院不同科室显示成两行一样的文字
    static func encounterMenuLabel(for enc: Encounter) -> String {
        let dateStr = enc.encounterDate?.medicalDateString ?? "未定"
        let hosp = enc.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "未知医院"
        var parts = [dateStr, hosp]
        if let dept = enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            parts.append(dept)
        } else {
            parts.append(candidateClueLabel(for: enc))
        }
        return parts.joined(separator: " · ")
    }

    /// 待整理「同组一起选」：在传入集合范围内，已选中有明确日期时扩展「同日期且医院兼容（相同或一方缺失）」的单据；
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

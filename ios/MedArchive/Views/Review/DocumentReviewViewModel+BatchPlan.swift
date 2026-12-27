import Foundation
import SwiftData
import UIKit

/// 核对批次按去向聚合出的归档分组：已有就诊、新建就诊分组（默认按「日期+医院」，也可手动合并或单独成组）、留在待整理。
struct ReviewArchiveCluster: Identifiable, Equatable {
    enum GroupKind: Equatable {
        case existingEncounter(UUID)
        case newGroup
        case inbox
    }

    let id: String
    var kind: GroupKind
    var clusterKey: String?
    var title: String
    var subtitle: String
    var dateISO: String?
    var hospital: String?
    var docIDs: [UUID]

    var existingEncounterID: UUID? {
        if case .existingEncounter(let id) = kind { return id }
        return nil
    }

    var isInbox: Bool { kind == .inbox }
}

extension DocumentReviewViewModel {
    // MARK: - 每张单据的日期/医院线索与智能默认去向

    func clueDateAndHospital(for doc: MedicalDocument) -> (dateISO: String?, hospital: String?) {
        var dateISO: String?
        var hospital: String?

        if doc.id == currentDoc.id {
            for (idx, c) in candidates.enumerated()
            where !doc.rejectedIndices.contains(idx) && c.provider != "user_cleared" {
                if c.kind == .date, dateISO == nil, let s = c.dateString, let d = ArchiveRepository.parseISODate(s) {
                    dateISO = d.medicalDateString
                }
                if c.kind == .hospital, hospital == nil, !ReviewArchivePlanner.isPlaceholderHospital(c.hospital) {
                    hospital = c.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if dateISO == nil, let d = doc.documentDate {
            dateISO = d.medicalDateString
        }
        if hospital == nil, !ReviewArchivePlanner.isPlaceholderHospital(doc.hospital) {
            hospital = doc.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if dateISO == nil { dateISO = ReviewArchivePlanner.dateISO(for: doc) }
        if hospital == nil { hospital = ReviewArchivePlanner.hospitalName(for: doc) }
        return (dateISO, hospital)
    }

    func computedDefaultPlan(
        for doc: MedicalDocument, encounters: [Encounter]
    ) -> (choice: ArchiveTarget, newClusterKey: String?, matchedExisting: Bool) {
        let clues = clueDateAndHospital(for: doc)
        let mid = doc.member?.id ?? UUID()
        return ReviewArchivePlanner.defaultPlan(
            dateISO: clues.dateISO, hospital: clues.hospital, encounters: encounters, memberID: mid
        )
    }

    /// 当前单据的有效去向：优先用户对该张的显式选择；其次兼容旧调用直接改 `archiveChoice`；否则实时计算该张自己的智能默认（不粘滞到其它张）
    func choice(for doc: MedicalDocument, encounters: [Encounter]) -> ArchiveTarget {
        if let explicit = perDocChoices[doc.id] { return explicit }
        if legacyChoiceOverridden {
            if archiveChoice == .newEncounter && !userExplicitlyChoseArchiveTarget {
                return computedDefaultPlan(for: doc, encounters: encounters).choice
            }
            return archiveChoice
        }
        return computedDefaultPlan(for: doc, encounters: encounters).choice
    }

    func newClusterKey(for doc: MedicalDocument) -> String {
        if let key = perDocNewClusterKeys[doc.id] { return key }
        let clues = clueDateAndHospital(for: doc)
        return ReviewArchivePlanner.newClusterKey(dateISO: clues.dateISO, hospital: clues.hospital)
    }

    func isChoiceExplicitlySet(for doc: MedicalDocument) -> Bool {
        perDocChoices[doc.id] != nil || userTouchedChoiceDocIDs.contains(doc.id)
    }

    /// 当前张存在同日候选但尚未由用户明确选定的候选就诊（用于「待选就诊」提示与候选菜单，不自动归入）
    func ambiguousCandidates(for doc: MedicalDocument, encounters: [Encounter]) -> [Encounter] {
        guard !isChoiceExplicitlySet(for: doc), doc.encounter == nil else { return [] }
        guard case .leaveInInbox = choice(for: doc, encounters: encounters) else { return [] }
        let clues = clueDateAndHospital(for: doc)
        guard let mid = doc.member?.id else { return [] }
        return ReviewArchivePlanner.candidateEncounters(
            dateISO: clues.dateISO, hospital: clues.hospital, encounters: encounters, memberID: mid
        )
    }

    /// 只修改指定单据（默认当前张）的去向，绝不影响同批其它单据的智能默认
    func setChoice(_ choice: ArchiveTarget, forDocID: UUID? = nil, customNewClusterKey: String? = nil) {
        let targetID = forDocID ?? currentDoc.id
        perDocChoices[targetID] = choice
        userTouchedChoiceDocIDs.insert(targetID)
        if case .newEncounter = choice {
            if let customNewClusterKey {
                perDocNewClusterKeys[targetID] = customNewClusterKey
            } else if let doc = session.docs.first(where: { $0.id == targetID }) {
                let clues = clueDateAndHospital(for: doc)
                perDocNewClusterKeys[targetID] = ReviewArchivePlanner.newClusterKey(dateISO: clues.dateISO, hospital: clues.hospital)
            }
        }
    }

    /// 显式「应用到剩余全部」：把当前张界面展示的去向应用到同批所有仍未归档的单据；新建就诊共享当前张的分簇键（只建一次新就诊）
    func applyCurrentChoiceToRemaining(encounters: [Encounter]) {
        let source = currentDoc
        let choiceToApply = choice(for: source, encounters: encounters)
        let sharedClusterKey = newClusterKey(for: source)
        for doc in unfiledBatchDocs where doc.id != source.id {
            perDocChoices[doc.id] = choiceToApply
            userTouchedChoiceDocIDs.insert(doc.id)
            if case .newEncounter = choiceToApply {
                perDocNewClusterKeys[doc.id] = sharedClusterKey
            }
        }
    }

    var unfiledBatchDocs: [MedicalDocument] {
        batchDocs.filter { !$0.isDeleted && $0.modelContext != nil && $0.encounter == nil }
    }

    func archiveTargetTitle(
        summary: ArchiveRepository.BatchSummary, encounters: [Encounter], doc: MedicalDocument? = nil
    ) -> String {
        let targetDoc = doc ?? currentDoc
        switch choice(for: targetDoc, encounters: encounters) {
        case .newEncounter:
            let clues = clueDateAndHospital(for: targetDoc)
            let dateStr = clues.dateISO ?? "报告日期待补"
            let parts = [dateStr, clues.hospital].compactMap { $0 }
            return "新建就诊 · \(parts.joined(separator: " · "))"
        case .existingEncounter(let id):
            guard let enc = encounters.first(where: { $0.id == id && !$0.isDeleted }) else { return "选择已有就诊" }
            let dept = enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let deptSuffix = dept.map { " · \($0)" } ?? ""
            return "加到：\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")\(deptSuffix)"
        case .leaveInInbox:
            return ambiguousCandidates(for: targetDoc, encounters: encounters).isEmpty ? "留在待整理" : "待选就诊 · 留在待整理"
        }
    }

    /// 底部去向下方的简短说明：解释「为什么去这里」，消除自动归档的不确定性
    func archiveHintText(summary: ArchiveRepository.BatchSummary, encounters: [Encounter]) -> String? {
        _ = summary
        let amb = ambiguousCandidates(for: currentDoc, encounters: encounters)
        if !amb.isEmpty {
            let labels = amb.prefix(3).map { enc -> String in
                var parts: [String] = []
                if let d = enc.encounterDate {
                    let h = Calendar.current.component(.hour, from: d)
                    let m = Calendar.current.component(.minute, from: d)
                    if h != 0 || m != 0 { parts.append(String(format: "%02d:%02d", h, m)) }
                }
                let dept = enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? enc.kind.label
                parts.append(dept)
                return parts.joined(separator: " · ")
            }.joined(separator: " / ")
            return "同日有 \(amb.count) 次可能对应的就诊（\(labels)），暂不替你选，点「去向」选择"
        }
        let plan = buildClusterPlan(encounters: encounters)
        let currentChoice = choice(for: currentDoc, encounters: encounters)
        if !isChoiceExplicitlySet(for: currentDoc), case .existingEncounter = currentChoice {
            return "已按日期和医院匹配到这次已有就诊，如需改请点「去向」切换"
        }
        if plan.count > 1 {
            return "本批不同日期/医院已自动分成 \(plan.count) 组，不会混进同一次就诊；可点「分组添加」按组添加"
        }
        if case .leaveInInbox = currentChoice {
            if isChoiceExplicitlySet(for: currentDoc) {
                return "你已选择这份留在待整理（不放入就诊）；点主按钮仍会确认本张指标，随后保留在待整理"
            }
            return "没有识别到可靠报告日期，默认先留在待整理（不会乱填今天）；点主按钮仍会确认本张指标并保留在待整理"
        }
        return nil
    }

    // MARK: - 下一张优先级（优先已识别就绪的单据，不让未跑完 OCR 的张卡住整批）

    func nextUnprocessedIndexAfterCurrent() -> Int? {
        let remaining = remainingUnprocessedIndices.filter { $0 != currentIndex }
        let readyRemaining = remaining.filter { session.docs[$0].isReady }
        return readyRemaining.first(where: { $0 > currentIndex })
            ?? readyRemaining.first
            ?? remaining.first(where: { $0 > currentIndex })
            ?? remaining.first
    }

    // MARK: - 分簇总览与改归

    func fetchLiveEncounters(context: ModelContext, memberID: UUID) -> [Encounter] {
        let all = (try? context.fetch(FetchDescriptor<Encounter>())) ?? []
        return all.filter { !$0.isDeleted && $0.modelContext != nil && $0.member?.id == memberID }
    }

    func buildClusterPlan(encounters: [Encounter]) -> [ReviewArchiveCluster] {
        let docs = unfiledBatchDocs
        guard !docs.isEmpty else { return [] }
        var order: [String] = []
        var buckets: [String: (kind: ReviewArchiveCluster.GroupKind, clusterKey: String?, docIDs: [UUID])] = [:]

        for doc in docs {
            let choice = choice(for: doc, encounters: encounters)
            let cid: String
            let kind: ReviewArchiveCluster.GroupKind
            var ckey: String?
            switch choice {
            case .existingEncounter(let eid):
                cid = "existing:\(eid.uuidString)"
                kind = .existingEncounter(eid)
            case .leaveInInbox:
                cid = "inbox"
                kind = .inbox
            case .newEncounter:
                let key = newClusterKey(for: doc)
                cid = "new:\(key)"
                kind = .newGroup
                ckey = key
            }
            if buckets[cid] == nil {
                order.append(cid)
                buckets[cid] = (kind, ckey, [doc.id])
            } else {
                buckets[cid]?.docIDs.append(doc.id)
            }
        }

        let byID = Dictionary(docs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var clusters: [ReviewArchiveCluster] = order.compactMap { cid in
            guard let entry = buckets[cid] else { return nil }
            switch entry.kind {
            case .existingEncounter(let eid):
                let enc = encounters.first(where: { $0.id == eid })
                let dateISO = enc?.encounterDate?.medicalDateString
                let hospital = enc?.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = "\(dateISO ?? "未定日期") · \(hospital?.isEmpty == false ? hospital! : "未知医院")"
                let sub = enc.map { "并入已有就诊（\($0.kind.label)）" } ?? "并入已有就诊"
                return ReviewArchiveCluster(
                    id: cid, kind: entry.kind, clusterKey: nil,
                    title: title, subtitle: sub, dateISO: dateISO, hospital: hospital, docIDs: entry.docIDs
                )
            case .newGroup:
                let sample = entry.docIDs.first.flatMap { byID[$0] }
                let clues = sample.map { clueDateAndHospital(for: $0) }
                let dateISO = clues?.dateISO
                let hospital = clues?.hospital
                let datePart = dateISO ?? "报告日期待补"
                let title = hospital.map { "\(datePart) · \($0)" } ?? datePart
                return ReviewArchiveCluster(
                    id: cid, kind: entry.kind, clusterKey: entry.clusterKey,
                    title: title, subtitle: "新建一次就诊", dateISO: dateISO, hospital: hospital, docIDs: entry.docIDs
                )
            case .inbox:
                return ReviewArchiveCluster(
                    id: "inbox", kind: .inbox, clusterKey: nil,
                    title: "留在待整理", subtitle: "只保存原件，指标确认状态不变",
                    dateISO: nil, hospital: nil, docIDs: entry.docIDs
                )
            }
        }

        clusters.sort { a, b in
            if a.isInbox != b.isInbox { return !a.isInbox }
            switch (a.dateISO, b.dateISO) {
            case let (da?, db?):
                if da != db { return da > db }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                break
            }
            return a.title < b.title
        }
        return clusters
    }

    func reassignDoc(_ docID: UUID, toCluster cluster: ReviewArchiveCluster) {
        switch cluster.kind {
        case .existingEncounter(let eid):
            setChoice(.existingEncounter(eid), forDocID: docID)
        case .inbox:
            setChoice(.leaveInInbox, forDocID: docID)
        case .newGroup:
            setChoice(.newEncounter, forDocID: docID, customNewClusterKey: cluster.clusterKey)
        }
    }

    /// 单独新建一次就诊（不与其它同日期单据合并）
    func moveDocToSeparateNewGroup(_ docID: UUID) {
        setChoice(.newEncounter, forDocID: docID, customNewClusterKey: "solo:\(docID.uuidString)")
    }

    // MARK: - 记账辅助

    func recordArchived(encID: UUID, docID: UUID, receipt: AttachmentReceipt?) {
        if !encounterAttachOrder.contains(encID) { encounterAttachOrder.append(encID) }
        var ids = archivedDocIDsByEncounter[encID] ?? []
        if !ids.contains(docID) { ids.append(docID) }
        archivedDocIDsByEncounter[encID] = ids
        if let receipt {
            archiveReceiptsByEncounter[encID] = archiveReceiptsByEncounter[encID].map { $0.merging(receipt) } ?? receipt
        }
    }

    private func recordReceipt(_ receipt: AttachmentReceipt) {
        guard !receipt.addedDocumentIDs.isEmpty else { return }
        for docID in receipt.addedDocumentIDs {
            if !encounterAttachOrder.contains(receipt.targetEncounterID) {
                encounterAttachOrder.append(receipt.targetEncounterID)
            }
            var ids = archivedDocIDsByEncounter[receipt.targetEncounterID] ?? []
            if !ids.contains(docID) { ids.append(docID) }
            archivedDocIDsByEncounter[receipt.targetEncounterID] = ids
        }
        archiveReceiptsByEncounter[receipt.targetEncounterID] = archiveReceiptsByEncounter[receipt.targetEncounterID]
            .map { $0.merging(receipt) } ?? receipt
    }

    func makeCompletion(keptInInboxCount: Int, blockedInInboxCount: Int, hasCreatedEncounter: Bool = false) -> ReviewBatchCompletion {
        let liveByID = Dictionary(batchDocs.filter { !$0.isDeleted && $0.modelContext != nil }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var archivedSet = Set<UUID>()
        for docIDs in archivedDocIDsByEncounter.values {
            for docID in docIDs where liveByID[docID]?.encounter != nil {
                archivedSet.insert(docID)
            }
        }

        var primaryID: UUID?
        var bestCount = 0
        for id in encounterAttachOrder {
            let count = (archivedDocIDsByEncounter[id] ?? []).filter { liveByID[$0]?.encounter?.id == id }.count
            if count > bestCount {
                bestCount = count
                primaryID = id
            }
        }

        let receiptEncOrder: [UUID] = {
            var ids: [UUID] = []
            if let primaryID { ids.append(primaryID) }
            for id in encounterAttachOrder where id != primaryID { ids.append(id) }
            return ids
        }()
        let receipts = receiptEncOrder.compactMap { archiveReceiptsByEncounter[$0] }.filter { !$0.addedDocumentIDs.isEmpty }

        return ReviewBatchCompletion(
            archivedCount: archivedSet.count,
            keptInInboxCount: keptInInboxCount,
            updatedAttachedCount: updatedAttachedDocIDs.count,
            primaryEncounterID: primaryID,
            primaryEncounterDocIDs: primaryID.flatMap { id in
                (archivedDocIDsByEncounter[id] ?? []).filter { liveByID[$0]?.encounter?.id == id }
            } ?? [],
            undoReceipt: receipts.first,
            extraUndoReceipts: receipts.isEmpty ? [] : Array(receipts.dropFirst()),
            blockedInInboxCount: blockedInInboxCount,
            hasCreatedEncounter: hasCreatedEncounter
        )
    }

    // MARK: - 逐张「确认并继续 / 确认并完成」

    func confirmAndContinue(
        context: ModelContext,
        onMessage: (String) -> Void,
        onAdvance: () -> Void,
        onFinish: (ReviewBatchCompletion) -> Void
    ) {
        guard !analyzing, !aiExtracting, !isArchivingBatch, currentDoc.isReady else { return }
        guard saveDraftTitleIfNeeded(context: context) else { return }

        var confirmed = false
        confirmAll(context: context, onAdvance: { confirmed = true })
        guard confirmed else { return }

        let repo = ArchiveRepository(context: context)
        let doc = currentDoc
        let member = doc.member

        if doc.encounter != nil {
            updatedAttachedDocIDs.insert(doc.id)
            keptInInboxDocIDs.remove(doc.id)
        } else if let member {
            let encounters = fetchLiveEncounters(context: context, memberID: member.id)
            let targetChoice = choice(for: doc, encounters: encounters)
            let clues = clueDateAndHospital(for: doc)
            let draftDate = clues.dateISO.flatMap(ArchiveRepository.parseISODate) ?? doc.documentDate
            let draftHospital = clues.hospital ?? doc.hospital
            let diagnosis = repo.summarizeBatch([doc]).diagnosis

            switch targetChoice {
            case .leaveInInbox:
                keptInInboxDocIDs.insert(doc.id)
            case .existingEncounter(let targetID):
                let mid = member.id
                let found = (try? context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == targetID })))?
                    .first { !$0.isDeleted && $0.modelContext != nil && $0.member?.id == mid }
                if let found {
                    archiveSingle(
                        doc: doc, to: found, member: member, isNew: false,
                        draftDate: draftDate, draftHospital: draftHospital, diagnosis: diagnosis,
                        repo: repo, onMessage: onMessage
                    )
                } else {
                    keptInInboxDocIDs.insert(doc.id)
                    onMessage("所选就诊已不存在，这份文件已核对并保留在待整理")
                }
            case .newEncounter:
                let key = newClusterKey(for: doc)
                var target: Encounter?
                if let existingNewID = clusterNewEncounterIDs[key] {
                    target = (try? context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == existingNewID })))?
                        .first { !$0.isDeleted && $0.modelContext != nil && $0.member?.id == member.id }
                }
                if let target {
                    archiveSingle(
                        doc: doc, to: target, member: member, isNew: false,
                        draftDate: draftDate, draftHospital: draftHospital, diagnosis: diagnosis,
                        repo: repo, onMessage: onMessage
                    )
                } else if ArchiveRepository.isDemoMember(member) {
                    if let created = try? repo.organize(
                        documents: [doc], member: member,
                        draft: OrganizeDraft(date: draftDate, hospital: draftHospital, diagnosis: diagnosis)
                    ) {
                        clusterNewEncounterIDs[key] = created.id
                        recordArchived(encID: created.id, docID: doc.id, receipt: nil)
                    } else {
                        keptInInboxDocIDs.insert(doc.id)
                        onMessage("新建就诊未完成，这份文件已核对并保留在待整理")
                    }
                } else {
                    do {
                        let (created, receipt) = try repo.createEncounterAndAttach(
                            documentIDs: [doc.id], memberID: member.id,
                            date: draftDate, hospital: draftHospital, department: nil,
                            kind: .outpatient, diagnosis: diagnosis
                        )
                        clusterNewEncounterIDs[key] = created.id
                        recordArchived(encID: created.id, docID: doc.id, receipt: receipt)
                    } catch {
                        keptInInboxDocIDs.insert(doc.id)
                        onMessage("新建就诊未完成，文件已核对保留在待整理：\(error.localizedDescription)")
                    }
                }
            }
        } else {
            keptInInboxDocIDs.insert(doc.id)
        }

        _ = Persistence.update(context, { repo.syncConditionEncounterLinks(for: doc) })
        processedDocIDs.insert(doc.id)
        if let nextIdx = nextUnprocessedIndexAfterCurrent() {
            currentIndex = nextIdx
            onAdvance()
            return
        }

        let liveBatch = batchDocs.filter { !$0.isDeleted && $0.modelContext != nil }
        let keptNow = liveBatch.filter { $0.encounter == nil }.count
        onFinish(makeCompletion(keptInInboxCount: keptNow, blockedInInboxCount: 0, hasCreatedEncounter: !clusterNewEncounterIDs.isEmpty))
    }

    private func archiveSingle(
        doc: MedicalDocument, to target: Encounter, member: FamilyMember, isNew: Bool,
        draftDate: Date?, draftHospital: String?, diagnosis: String?,
        repo: ArchiveRepository, onMessage: (String) -> Void
    ) {
        if ArchiveRepository.isDemoMember(member) {
            let draft = isNew
                ? OrganizeDraft(date: draftDate, hospital: draftHospital, diagnosis: diagnosis)
                : OrganizeDraft(encounterID: target.id, diagnosis: diagnosis)
            if let done = try? repo.organize(documents: [doc], member: member, draft: draft) {
                recordArchived(encID: done.id, docID: doc.id, receipt: nil)
            } else {
                keptInInboxDocIDs.insert(doc.id)
                onMessage("放入就诊未完成，文件已核对保留在待整理")
            }
            return
        }
        do {
            let receipt = try repo.attachDocuments(documentIDs: [doc.id], memberID: member.id, toEncounterID: target.id)
            recordArchived(encID: target.id, docID: doc.id, receipt: receipt)
        } catch {
            keptInInboxDocIDs.insert(doc.id)
            onMessage("放入就诊未完成，文件已核对保留在待整理：\(error.localizedDescription)")
        }
    }

    // MARK: - 分簇总览一键归档（跨多就诊原子写入 + 多回执整体撤销）

    /// 按分组添加（P0：归档只决定文件放在哪里，绝不确认指标）：
    /// - 只把本批仍处于未归档状态的文件按分簇计划写入目标就诊（已有归属的文件不动，指标确认状态保持原样）；
    /// - 不要求原件已核对、也不因候选指标校验错误拦住归档；用户选「留在待整理」的文件继续留在待整理；
    /// - 非演示成员所有目标组在一个事务内原子写入（任一组失败整批回滚），多回执供一次整体撤销；
    /// - 返回 nil 表示硬失败（未发生归属变更，可留在当前界面重试）；非 nil 表示流程执行完成。
    func confirmAndArchiveByClusters(
        context: ModelContext,
        onMessage: (String) -> Void
    ) -> ReviewBatchCompletion? {
        guard !isArchivingBatch, !analyzing, !aiExtracting else { return nil }
        isArchivingBatch = true
        defer { isArchivingBatch = false }

        // 仅保存当前张已输入但未落库的候选草稿与名称草稿，绝不调用 confirmAll（confirmedIndices 不变、不生成指标/费用/用药）
        if currentDoc.isReady {
            guard saveDrafts(context: context) else {
                onMessage("当前修改保存失败，请重试")
                return nil
            }
        }
        guard saveDraftTitleIfNeeded(context: context) else { return nil }

        let repo = ArchiveRepository(context: context)
        let liveBatch = batchDocs.filter { !$0.isDeleted && $0.modelContext != nil }
        guard let member = liveBatch.first(where: { $0.member != nil })?.member else {
            return makeCompletion(
                keptInInboxCount: liveBatch.filter { $0.encounter == nil }.count,
                blockedInInboxCount: 0,
                hasCreatedEncounter: false
            )
        }
        let mid = member.id
        let encounters = fetchLiveEncounters(context: context, memberID: mid)
        let plan = buildClusterPlan(encounters: encounters)
        var createdNewEncounters = false

        if ArchiveRepository.isDemoMember(member) {
            // 演示成员同样只改 doc.encounter 归属关系，不走 organize（避免回填覆盖单据日期/医院与标签），多组单事务原子写入
            let demoGroups: [(cluster: ReviewArchiveCluster, docs: [MedicalDocument])] = plan.compactMap { cluster in
                guard !cluster.isInbox else { return nil }
                let ids = cluster.docIDs.filter { id in
                    liveBatch.contains { $0.id == id && $0.encounter == nil && $0.member?.id == mid }
                }
                guard !ids.isEmpty else { return nil }
                let docs = ids.compactMap { id in liveBatch.first(where: { $0.id == id }) }
                return (cluster, docs)
            }
            do {
                let committedGroups: [(cluster: ReviewArchiveCluster, docs: [MedicalDocument])] = try Persistence.transaction(context) {
                    for (cluster, docs) in demoGroups {
                        let target: Encounter
                        if let eid = cluster.existingEncounterID {
                            guard let found = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == eid })).first,
                                  !found.isDeleted else {
                                throw RepositoryError.invalidInput("目标就诊已不存在")
                            }
                            guard found.member?.id == mid else {
                                throw RepositoryError.invalidInput("目标就诊不属于当前成员")
                            }
                            target = found
                        } else {
                            let summary = repo.summarizeBatch(docs)
                            let enc = Encounter(
                                member: member,
                                encounterDate: cluster.dateISO.flatMap(ArchiveRepository.parseISODate) ?? docs.compactMap(\.documentDate).first,
                                hospital: (cluster.hospital ?? docs.compactMap(\.hospital).first)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                                kind: .outpatient,
                                diagnosisText: summary.diagnosis
                            )
                            context.insert(enc)
                            target = enc
                            createdNewEncounters = true
                        }
                        for doc in docs {
                            doc.encounter = target
                        }
                    }
                    return demoGroups
                }
                for (_, docs) in committedGroups {
                    for doc in docs {
                        if let encID = doc.encounter?.id { recordArchived(encID: encID, docID: doc.id, receipt: nil) }
                    }
                }
            } catch {
                onMessage("添加未完成，演示文件归属未改动：\(error.localizedDescription)")
                return nil
            }
        } else {
            var items: [ClusterAttachItem] = []
            for cluster in plan where !cluster.isInbox {
                let ids = cluster.docIDs.filter { id in
                    liveBatch.contains { $0.id == id && $0.encounter == nil && $0.member?.id == mid }
                }
                guard !ids.isEmpty else { continue }
                let docs = ids.compactMap { id in liveBatch.first(where: { $0.id == id }) }
                let summary = repo.summarizeBatch(docs)
                if let eid = cluster.existingEncounterID {
                    items.append(ClusterAttachItem(
                        documentIDs: ids, existingEncounterID: eid,
                        date: nil, hospital: nil, diagnosis: summary.diagnosis
                    ))
                } else {
                    items.append(ClusterAttachItem(
                        documentIDs: ids, existingEncounterID: nil,
                        date: cluster.dateISO.flatMap(ArchiveRepository.parseISODate) ?? docs.compactMap(\.documentDate).first,
                        hospital: cluster.hospital ?? docs.compactMap(\.hospital).first,
                        diagnosis: summary.diagnosis
                    ))
                }
            }
            if !items.isEmpty {
                do {
                    let receipts = try repo.attachGroupsAtomically(groups: items, memberID: mid)
                    for receipt in receipts {
                        if receipt.createdEncounterID != nil { createdNewEncounters = true }
                        recordReceipt(receipt)
                    }
                } catch {
                    onMessage("添加未完成，所有文件归属与指标确认状态均未改动：\(error.localizedDescription)")
                    return nil
                }
            }
        }

        let remainingUnfiledCount = liveBatch.filter { $0.encounter == nil }.count
        return makeCompletion(
            keptInInboxCount: remainingUnfiledCount,
            blockedInInboxCount: 0,
            hasCreatedEncounter: createdNewEncounters
        )
    }

    // MARK: - 多选合并页（同一份多页报告勾选合并）

    func canMergeDocuments(ids: [UUID]) -> Bool {
        guard ids.count >= 2, !analyzing, !aiExtracting else { return false }
        let idSet = Set(ids)
        let docs = session.docs.filter { idSet.contains($0.id) && !deletedIDs.contains($0.id) }
        guard docs.count == idSet.count, docs.count >= 2 else { return false }
        guard docs.allSatisfy({ $0.isReady && $0.modelContext != nil && !$0.isDeleted }) else { return false }
        let memberIDs = Set(docs.compactMap { $0.member?.id })
        guard memberIDs.count <= 1 else { return false }
        let encIDs = Set(docs.map { $0.encounter?.id })
        guard encIDs.count == 1 else { return false }
        return true
    }

    /// 把勾选的若干页按批次原顺序合并到第一张：原件合成多页 PDF、候选去重合并、派生记录迁移；
    /// 同步修正会话内的已删除/已处理/去向/名称草稿记账，避免合并后误跳或跳过目标张。
    @discardableResult
    func mergeSelectedDocuments(
        ids: [UUID], context: ModelContext, documentStore: DocumentStore? = nil,
        onUndoableMerge: ((MergeUndoSnapshot, String) -> Void)? = nil, onToast: (String) -> Void
    ) -> Bool {
        let idSet = Set(ids)
        let orderedIDs = session.docs.map(\.id).filter { idSet.contains($0) }
        guard canMergeDocuments(ids: orderedIDs), let targetID = orderedIDs.first,
              let target = session.docs.first(where: { $0.id == targetID }) else {
            onToast("请选择同一位家人、同一归属下已识别完成的几页单据合并")
            return false
        }
        if currentDoc.id == targetID || idSet.contains(currentDoc.id) {
            if currentDoc.isReady { _ = saveDrafts(context: context) }
            if titleDirty, draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count <= 60 {
                _ = saveDraftTitleIfNeeded(context: context)
            }
        }

        let repo = documentStore.map { ArchiveRepository(context: context, store: $0) } ?? ArchiveRepository(context: context)
        let undoSnapshot: MergeUndoSnapshot? = onUndoableMerge != nil
            ? MergeUndoSnapshot(target: target, store: repo.store)
            : nil
        var snapshotComplete = undoSnapshot != nil
        var mergedSourceIDs: [UUID] = []
        var firstError: String?
        for sourceID in orderedIDs.dropFirst() {
            guard let source = session.docs.first(where: { $0.id == sourceID }), source.modelContext != nil else { continue }
            var capturedSource: MergeUndoSnapshot.SourceSnapshot?
            if snapshotComplete, let undoSnapshot {
                do {
                    capturedSource = try undoSnapshot.captureSource(source, context: context)
                } catch {
                    snapshotComplete = false
                }
            }
            do {
                try repo.mergeDocument(source, into: target)
                mergedSourceIDs.append(sourceID)
                if let undoSnapshot, let capturedSource {
                    undoSnapshot.addMergedSource(capturedSource)
                    undoSnapshot.recordMergedFile(target.storedFileName)
                }
            } catch {
                firstError = error.localizedDescription
                break
            }
        }

        guard !mergedSourceIDs.isEmpty else {
            onToast("合并未完成：\(firstError ?? "原件读取失败")")
            return false
        }

        let removedSet = Set(mergedSourceIDs)
        deletedIDs.formUnion(removedSet)
        processedDocIDs.remove(targetID)
        processedDocIDs.subtract(removedSet)
        perDocChoices.removeValue(forKey: targetID)
        perDocNewClusterKeys.removeValue(forKey: targetID)
        userTouchedChoiceDocIDs.remove(targetID)
        for sid in removedSet {
            perDocChoices.removeValue(forKey: sid)
            perDocNewClusterKeys.removeValue(forKey: sid)
            userTouchedChoiceDocIDs.remove(sid)
            autoAIAttempted.remove(sid)
            for (encID, docIDs) in archivedDocIDsByEncounter {
                archivedDocIDsByEncounter[encID] = docIDs.filter { $0 != sid }
            }
        }
        autoAIAttempted.remove(targetID)
        draftTitleDocID = nil
        if let targetIdx = session.docs.firstIndex(where: { $0.id == targetID }) {
            currentIndex = targetIdx
        }
        loadCandidates(context: context)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        let message: String
        if let firstError {
            message = "已合并 \(mergedSourceIDs.count + 1) 页，后续页未完成：\(firstError)"
        } else {
            message = "已将 \(mergedSourceIDs.count + 1) 页合并为一份单据"
        }
        if let onUndoableMerge, snapshotComplete, let undoSnapshot,
           undoSnapshot.sources.count == mergedSourceIDs.count {
            onUndoableMerge(undoSnapshot, message)
        } else {
            onToast(message)
        }
        return true
    }
}

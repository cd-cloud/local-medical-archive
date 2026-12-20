import Foundation
import Observation
import SwiftData
import UIKit

struct ReviewSession: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    /// 本次刚导入的一批单据:核对完最后一张后由用户选择如何归档;手动点开单张复查则不弹归档
    let isBatchImport: Bool
}

/// 单据核对页状态机：集中管理候选加载/草稿、确认入库、整批归档、多页合并、加密 PDF 解锁与 AI 重读。
/// 与 SwiftUI 弹窗生命周期解耦，可在单元测试中直接驱动完整核对归档流程。
@MainActor
@Observable
final class DocumentReviewViewModel {
    enum ArchiveTarget: Hashable {
        case newEncounter
        case existingEncounter(UUID)
        case leaveInInbox
    }

    let session: ReviewSession
    var currentIndex: Int
    var deletedIDs = Set<UUID>()
    var closingAfterDeletingCurrent = false
    var analyzing = false
    var candidates: [ParsedCandidate] = []
    var showIgnored = false
    var confirmError: String?
    var confirmErrorIndex: Int?
    var showDeleteConfirm = false
    var newlyAddedIndex: Int?
    var editingCandidateID: UUID?
    var aiExtracting = false
    var autoAIAttempted = Set<UUID>()
    var previewTab: PreviewTab?
    var showInlineOriginal = false
    var inlineOriginalData: Data?
    var showNormalObs = false
    var archiveChoice: ArchiveTarget = .newEncounter
    /// 批量单据日期或医院冲突时默认分开保存；仅用户主动确认「新建一次看病」才合并
    var userExplicitlyChoseArchiveTarget = false
    var showCustomOrganize = false
    var showDocMetaEdit = false
    var showEncounterPicker = false
    var isDocEncryptedPDF = false
    var pdfPassword = ""
    var pdfUnlocking = false
    var pdfUnlockError: String?
    var showPDFUnlockAlert = false

    init(session: ReviewSession) {
        self.session = session
        self.currentIndex = Self.initialIndex(for: session.docs)
    }

    static func initialIndex(for docs: [MedicalDocument]) -> Int {
        docs.firstIndex(where: { !$0.isReady })
            ?? docs.firstIndex(where: { doc in
                let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
                return snapshot.items.indices.contains {
                    !snapshot.confirmedIndices.contains($0) && !snapshot.rejectedIndices.contains($0)
                }
            }) ?? 0
    }

    var currentDoc: MedicalDocument { session.docs[min(max(currentIndex, 0), max(session.docs.count - 1, 0))] }

    var pendingIndices: [Int] {
        candidates.indices.filter {
            candidates[$0].provider != "user_cleared"
                && !currentDoc.confirmedIndices.contains($0)
                && !currentDoc.rejectedIndices.contains($0)
        }
    }

    var visibleCandidateIndices: [Int] {
        candidates.indices.filter { !currentDoc.rejectedIndices.contains($0) && candidates[$0].provider != "user_cleared" }
    }

    var visibleRejectedIndices: [Int] {
        currentDoc.rejectedIndices.filter { candidates.indices.contains($0) && candidates[$0].provider != "user_cleared" }
    }

    /// 手动补录或刚新增的条目必须固定在显眼位置展开，绝不吞进「正常指标」折叠区
    func shouldPin(_ idx: Int) -> Bool {
        idx == newlyAddedIndex || (candidates.indices.contains(idx) && candidates[idx].provider == "manual_add")
    }

    /// 关键信息（类型/日期/医院/费用）、手动新增、异常指标、用药与诊断优先展示；各段严格互斥，避免 ForEach ID 冲突
    var prioritizedIndices: [Int] {
        let keyKinds: [CandidateKind] = [.documentType, .date, .hospital, .expense]
        var out: [Int] = []
        for kind in keyKinds {
            out.append(contentsOf: visibleCandidateIndices.filter { candidates[$0].kind == kind })
        }
        out.append(contentsOf: visibleCandidateIndices.filter {
            candidates[$0].kind == .observation && (shouldPin($0) || ObservationAbnormality.isAbnormal(candidates[$0]))
        })
        let nonObservations = visibleCandidateIndices.filter {
            !keyKinds.contains(candidates[$0].kind) && candidates[$0].kind != .observation
        }
        out.append(contentsOf: nonObservations.filter { shouldPin($0) })
        out.append(contentsOf: nonObservations.filter { !shouldPin($0) })
        return out
    }

    var normalObservationIndices: [Int] {
        visibleCandidateIndices.filter {
            candidates[$0].kind == .observation && !shouldPin($0) && !ObservationAbnormality.isAbnormal(candidates[$0])
        }
    }

    var unfiledSessionDocs: [MedicalDocument] {
        session.docs.filter { !deletedIDs.contains($0.id) && $0.encounter == nil }
    }

    var currentCandidateDate: Date? {
        if let d = currentDoc.documentDate { return d }
        return candidates.indices
            .first(where: { !currentDoc.rejectedIndices.contains($0) && candidates[$0].kind == .date })
            .flatMap { candidates[$0].dateString }
            .flatMap(ArchiveRepository.parseISODate)
    }

    var currentCandidateHospital: String? {
        if let h = currentDoc.hospital, !h.isEmpty { return h }
        return candidates.indices
            .first(where: { !currentDoc.rejectedIndices.contains($0) && candidates[$0].kind == .hospital })
            .flatMap { candidates[$0].hospital?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 多张单据中任意一份缺少日期或医院线索（含一份有线索、一份无文字的混合批次），即默认分开保存，由用户确认是否同一次就诊
    func lacksVisitClues(summary: ArchiveRepository.BatchSummary) -> Bool {
        let docs = unfiledSessionDocs
        guard docs.count > 1 else { return false }
        if summary.date == nil || summary.hospital == nil { return true }
        for doc in docs {
            let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
            let active = snapshot.items.indices.filter {
                !snapshot.rejectedIndices.contains($0)
            }
            let hasDate = doc.documentDate != nil || active.contains { snapshot.items[$0].kind == .date }
            let hasHospital = (doc.hospital?.isEmpty == false) || active.contains {
                snapshot.items[$0].kind == .hospital && !(snapshot.items[$0].hospital?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            }
            if !hasDate || !hasHospital { return true }
        }
        return false
    }

    func effectiveArchiveChoice(summary: ArchiveRepository.BatchSummary) -> ArchiveTarget {
        if session.isBatchImport && archiveChoice == .newEncounter
            && (summary.hasConflict || lacksVisitClues(summary: summary)) && !userExplicitlyChoseArchiveTarget {
            return .leaveInInbox
        }
        return archiveChoice
    }

    func archiveTargetTitle(summary: ArchiveRepository.BatchSummary, encounters: [Encounter]) -> String {
        switch effectiveArchiveChoice(summary: summary) {
        case .newEncounter:
            let dateStr = (summary.date ?? currentCandidateDate)?.medicalDateString ?? "报告日期待补"
            let hospital = summary.hospital ?? currentCandidateHospital
            let parts = [dateStr, hospital].compactMap { $0 }
            return "新建看病 · \(parts.joined(separator: " · "))"
        case .existingEncounter(let id):
            guard let enc = encounters.first(where: { $0.id == id }) else { return "选择已有看病记录" }
            return "加到：\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")"
        case .leaveInInbox:
            return "先分开保存，稍后再整理"
        }
    }

    func remainingBatchCount(context: ModelContext) -> Int {
        let repo = ArchiveRepository(context: context)
        return session.docs.indices.filter {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }.count
    }

    func primaryActionTitle(context: ModelContext) -> String {
        if analyzing { return "正在识别…" }
        if aiExtracting { return "AI 正在重读…" }
        let repo = ArchiveRepository(context: context)
        let hasOtherUnreviewed = session.docs.indices.contains {
            $0 != currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }
        if hasOtherUnreviewed {
            return pendingIndices.isEmpty ? "核对下一张 →" : "确认并核对下一张"
        }
        return "确认指标"
    }

    var canMergeWithPrevious: Bool {
        guard session.docs.count > 1, currentIndex > 0, !analyzing, !aiExtracting, currentDoc.isReady else { return false }
        let prevDoc = session.docs[currentIndex - 1]
        guard prevDoc.isReady && !deletedIDs.contains(prevDoc.id) && !deletedIDs.contains(currentDoc.id) else { return false }
        if let pm = prevDoc.member, let cm = currentDoc.member, pm.id != cm.id { return false }
        if let pe = prevDoc.encounter, let ce = currentDoc.encounter, pe.id != ce.id { return false }
        return true
    }

    // MARK: - 候选读写

    /// 本次核对加载时的候选原始指纹（按候选稳定 UUID 记录）：用于 AI 重读时精准拦截「被用户改掉的旧值复活」，不误伤手补新项
    private var baselineFingerprintsByID: [UUID: String] = [:]

    func loadCandidates(context: ModelContext) {
        let snapshot = ArchiveRepository.decodeSnapshot(of: currentDoc)
        // 仅在核对页显式加载时通过事务持久化修复旧数据，绝不在列表渲染或 init 期间修改模型
        if snapshot.droppedInvalidEntries {
            guard Persistence.update(context, { try snapshot.applyRepairIfNeeded(to: currentDoc) }) else { return }
        }
        candidates = snapshot.items
        baselineFingerprintsByID = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0.fingerprint) })
        confirmError = nil
        confirmErrorIndex = nil
        newlyAddedIndex = nil
        editingCandidateID = nil
        showIgnored = false
        showNormalObs = false
    }

    @discardableResult
    func saveDrafts(context: ModelContext) -> Bool {
        guard currentDoc.isReady else { return true }
        return Persistence.update(context) {
            try ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: currentDoc)
        }
    }

    func saveDraftsOnDisappear(context: ModelContext) {
        // 所有显式操作（收起、忽略、确认、AI 重读前）均已即时 saveDrafts；仅在有行正处于展开编辑态时才需在消失时兜底回写，
        // 避免拿着未刷新的内存旧 candidates 覆盖内联元数据/后台识别刚写入数据库的新快照
        guard editingCandidateID != nil, !closingAfterDeletingCurrent, session.docs.indices.contains(currentIndex) else { return }
        let doc = session.docs[currentIndex]
        guard !deletedIDs.contains(doc.id), doc.modelContext != nil else { return }
        _ = saveDrafts(context: context)
    }

    func addCandidate(of kind: CandidateKind, context: ModelContext) {
        guard saveDrafts(context: context) else { return }
        let fresh: ParsedCandidate
        switch kind {
        case .documentType:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", documentType: currentDoc.kindRaw ?? DocumentKind.other.rawValue)
        case .date:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", dateString: (currentDoc.documentDate ?? Date()).medicalDateString)
        case .hospital:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", hospital: currentDoc.hospital ?? "")
        case .observation:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "", valueText: "")
        case .medication:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "")
        case .expense:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", amountYuan: "")
        case .conditionLink:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", name: "")
        }
        // 若该类型此前被用户清空留有 user_cleared 隐藏标记，直接原位替换该标记槽位（不新增第二行同 kind 候选、不平移其它下标），
        // 并同步移出 rejectedIndices 使其立即可见；避免后续 AI 重读时隐藏标记把刚补的行挤掉
        if let existingIdx = candidates.firstIndex(where: { $0.kind == kind && $0.provider == "user_cleared" }) {
            var updated = candidates
            updated[existingIdx] = fresh
            let targetDoc = currentDoc
            guard Persistence.update(context, {
                targetDoc.rejectedIndices.removeAll { $0 == existingIdx }
                targetDoc.candidatesData = try JSONEncoder().encode(updated)
            }) else { return }
            candidates = updated
            newlyAddedIndex = existingIdx
            editingCandidateID = fresh.id
            return
        }
        candidates.append(fresh)
        guard saveDrafts(context: context) else { return }
        newlyAddedIndex = candidates.count - 1
        editingCandidateID = fresh.id
    }

    /// 单行手风琴式展开：展开时不触发数据库写入与 @Query 刷新，避免 List 动画与滚动相互打架导致跳动/自动收合
    func toggleEditing(_ candidateID: UUID, context: ModelContext) {
        if editingCandidateID == candidateID {
            collapseEditing(context: context)
        } else {
            editingCandidateID = candidateID
        }
    }

    func collapseEditing(context: ModelContext) {
        guard editingCandidateID != nil else { return }
        _ = saveDrafts(context: context)
        editingCandidateID = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @discardableResult
    func setIgnored(_ idx: Int, _ ignored: Bool, context: ModelContext) -> Bool {
        let targetID = candidates.indices.contains(idx) ? candidates[idx].id : nil
        guard saveDrafts(context: context) else { return false }
        guard Persistence.update(context, {
            if ignored {
                if !currentDoc.rejectedIndices.contains(idx) { currentDoc.rejectedIndices.append(idx) }
            } else {
                currentDoc.rejectedIndices.removeAll { $0 == idx }
            }
        }) else { return false }
        if ignored && newlyAddedIndex == idx { newlyAddedIndex = nil }
        if ignored && editingCandidateID == targetID { editingCandidateID = nil }
        return true
    }

    func enterManualEntry(context: ModelContext) {
        guard Persistence.update(context, {
            currentDoc.isReady = true
            currentDoc.recognitionError = nil
        }) else { return }
        loadCandidates(context: context)
    }

    func updateInlineMetadata(date: Date?, hospital: String?, kind: DocumentKind?, context: ModelContext, clearDate: Bool = false, clearHospital: Bool = false) {
        let ok = Persistence.update(context) {
            try ArchiveRepository(context: context).updateDocumentMetadata(
                currentDoc, date: date, hospital: hospital, kind: kind, clearDate: clearDate, clearHospital: clearHospital
            )
        }
        if ok {
            // 原地更新数组内容、不重置编辑展开态，保证内存草稿与库内快照一致（数组下标未变，confirmed/rejected 仍对齐）
            candidates = ArchiveRepository(context: context).candidates(of: currentDoc)
        }
    }

    // MARK: - 原件加载与加密 PDF 解锁

    func loadOriginalAndCheckEncryption() async {
        let stored = currentDoc.storedFileName
        let mime = currentDoc.mimeType
        inlineOriginalData = nil
        pdfPassword = ""
        pdfUnlockError = nil
        let loaded = await Task.detached(priority: .userInitiated) {
            DocumentStore().data(for: stored)
        }.value
        guard !Task.isCancelled else { return }
        inlineOriginalData = loaded
        if let loaded, mime == "application/pdf" {
            isDocEncryptedPDF = OCRService.isLockedPDF(data: loaded)
        } else {
            isDocEncryptedPDF = false
        }
    }

    func unlockCurrentPDF(context: ModelContext, onToast: @escaping (String) -> Void) {
        guard !pdfPassword.isEmpty, !pdfUnlocking else { return }
        pdfUnlocking = true
        pdfUnlockError = nil
        let target = currentDoc
        let targetID = target.id
        let password = pdfPassword
        DocumentIngestService.unlockAndRecognize(
            target, password: password, context: context,
            onResult: { [weak self] ok, err in
                guard let self else { return }
                self.pdfUnlocking = false
                if !ok, self.currentDoc.id == targetID {
                    self.pdfUnlockError = err
                }
            },
            onReady: { _ in onToast("PDF 已解锁并完成识别") }
        )
    }

    // MARK: - OCR 与 AI

    func runAnalysis(context: ModelContext, onToast: @escaping (String) -> Void) {
        guard saveDrafts(context: context) else { return }
        analyzing = true
        confirmError = nil
        let target = currentDoc
        DocumentIngestService.recognizeExisting(target, context: context, onFinish: { [weak self] in
            guard let self else { return }
            self.analyzing = false
            if self.currentDoc.id == target.id { self.loadCandidates(context: context) }
        }, onReady: { _ in
            onToast("识别完成，请核对结果")
        })
    }

    func maybeAutoRunAI(context: ModelContext, onToast: @escaping (String) -> Void) {
        let s = AISettingsStore.shared
        guard s.isAPIReady, s.autoExtractOnScan, currentDoc.isReady,
              !(currentDoc.ocrText ?? "").isEmpty,
              !autoAIAttempted.contains(currentDoc.id) else { return }
        autoAIAttempted.insert(currentDoc.id)
        runAIExtraction(context: context, onToast: onToast)
    }

    func runAIExtraction(context: ModelContext, onToast: @escaping (String) -> Void) {
        let text = currentDoc.ocrText ?? ""
        guard !text.isEmpty, !aiExtracting else { return }
        guard saveDrafts(context: context) else { return }
        aiExtracting = true
        confirmError = nil
        let targetID = currentDoc.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.aiExtracting = false }
            do {
                let result = try await AIService().extractDocument(ocrText: text)
                guard self.currentDoc.id == targetID else { return }
                let aiCands = AIService.candidates(from: result, provider: "ai:\(AISettingsStore.shared.model)")
                let rejected = self.currentDoc.rejectedIndices
                let ruleForMerge = self.candidates.enumerated().compactMap { idx, cand in
                    (cand.kind == .documentType && rejected.contains(idx)) ? nil : cand
                }
                // 只拦截「本次加载后用户改过的已有候选」的原指纹，防止 AI 把旧值复活；manual_add 新补行不参与旧值替换，绝不误吞 AI 新发现项
                let superseded = Set(self.candidates.compactMap { cand -> String? in
                    guard ObservationValueParser.isUserAssertedProvider(cand.provider),
                          let baseFP = self.baselineFingerprintsByID[cand.id],
                          baseFP != cand.fingerprint else { return nil }
                    return baseFP
                })
                let merged = AIService.mergeCandidates(rule: ruleForMerge, ai: aiCands, supersededFingerprints: superseded)
                try ArchiveRepository(context: context).saveCandidates(merged, on: self.currentDoc)
                self.candidates = merged
                self.newlyAddedIndex = nil
                onToast("AI 已补充提取 \(aiCands.count) 项")
            } catch {
                self.confirmError = "AI 提取失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 确认、合并与归档流转

    private func allOverrides() -> [Int: ParsedCandidate] {
        Dictionary(uniqueKeysWithValues: candidates.indices.map { ($0, candidates[$0]) })
    }

    private static func friendlyValidationReason(_ raw: String) -> String {
        if raw.contains("下限不能大于上限") { return "参考范围反了" }
        if raw.contains("请填写结果") || raw.contains("有效结果") || raw.contains("缺少") { return "内容未填全" }
        if raw.contains("参考范围") { return "参考范围格式不对" }
        return String(raw.prefix(14))
    }

    private func applyConfirmErrors(_ errors: [Int: String]) {
        let first = errors.keys.sorted().first
        confirmErrorIndex = (first != nil && first! >= 0) ? first : nil
        let reason = errors.values.first.map { Self.friendlyValidationReason($0) } ?? "内容未填全"
        confirmError = confirmErrorIndex != nil
            ? "\(errors.count) 项需修改：\(reason)，点这里定位 ›"
            : reason
    }

    /// 点底部报错直接展开出错项（若在折叠的正常指标区则先展开该区）
    func revealErrorCandidate() {
        guard let idx = confirmErrorIndex, candidates.indices.contains(idx) else { return }
        if normalObservationIndices.contains(idx) { showNormalObs = true }
        editingCandidateID = candidates[idx].id
    }

    func confirmAll(context: ModelContext, onAdvance: @escaping () -> Void) {
        guard saveDrafts(context: context) else { return }
        let errors = ArchiveRepository(context: context).confirmAll(on: currentDoc, overrides: allOverrides())
        if errors.isEmpty {
            confirmError = nil
            confirmErrorIndex = nil
            newlyAddedIndex = nil
            editingCandidateID = nil
            onAdvance()
        } else {
            applyConfirmErrors(errors)
        }
    }

    func openCustomOrganize(context: ModelContext) {
        let repo = ArchiveRepository(context: context)
        if !pendingIndices.isEmpty {
            guard saveDrafts(context: context) else { return }
            let errors = repo.confirmAll(on: currentDoc, overrides: allOverrides())
            if !errors.isEmpty {
                applyConfirmErrors(errors)
                return
            }
            confirmError = nil
            confirmErrorIndex = nil
            newlyAddedIndex = nil
            editingCandidateID = nil
        }
        let otherUnreviewed = unfiledSessionDocs.filter { $0.id != currentDoc.id && !repo.isReviewComplete($0) }
        guard otherUnreviewed.isEmpty else {
            confirmErrorIndex = nil
            confirmError = "还有 \(otherUnreviewed.count) 张未核对，请先确认完"
            return
        }
        showCustomOrganize = true
    }

    func mergeWithPrevious(context: ModelContext, onToast: (String) -> Void) {
        guard canMergeWithPrevious, saveDrafts(context: context) else { return }
        let source = currentDoc
        let target = session.docs[currentIndex - 1]
        let sourceID = source.id
        let targetID = target.id
        let targetIndex = currentIndex - 1
        if Persistence.update(context, {
            try ArchiveRepository(context: context).mergeDocument(source, into: target)
        }) {
            deletedIDs.insert(sourceID)
            autoAIAttempted.remove(targetID)
            currentIndex = targetIndex
            loadCandidates(context: context)
            onToast("已与上一张合并为同一份单据")
        }
    }

    func deleteCurrentDocument(context: ModelContext, onToast: (String) -> Void, onDismiss: () -> Void) {
        let removedID = currentDoc.id
        guard Persistence.update(context, { try ArchiveRepository(context: context).deleteDocument(currentDoc) }) else { return }
        deletedIDs.insert(removedID)
        let repo = ArchiveRepository(context: context)
        if let nextIdx = nextUnreviewedIndex(repo: repo) {
            currentIndex = nextIdx
            onToast("已删除，继续核对第 \(nextIdx + 1) / \(session.docs.count) 张")
            return
        }
        closingAfterDeletingCurrent = true
        onToast("单据已删除，其余文件保留在原位置")
        onDismiss()
    }

    private func nextUnreviewedIndex(repo: ArchiveRepository) -> Int? {
        session.docs.indices.first(where: {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }) ?? session.docs.indices.first(where: {
            !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        })
    }

    func handleCurrentDocCompleted(
        context: ModelContext,
        onToast: (String) -> Void,
        onDismiss: () -> Void,
        onSingleFinished: (() -> Void)?
    ) {
        let repo = ArchiveRepository(context: context)
        let nextIdx = session.docs.indices.first(where: {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }) ?? session.docs.indices.first(where: {
            $0 != currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        })
        if let nextIdx {
            let finishedNo = currentIndex + 1
            currentIndex = nextIdx
            onToast("第 \(finishedNo) 张已确认，继续核对第 \(nextIdx + 1) / \(session.docs.count) 张")
            return
        }
        // 核对与归档解耦：核对完成只保存指标，不自动调用 finishBatchArchive；未归档文件留在待整理，由用户显式归档
        onDismiss()
        onToast("指标已确认保存，可随时添加到就诊")
        onSingleFinished?()
    }

    /// 显式归档按钮文案与真实去向严格一致；有效去向为留在待整理（含冲突默认回退）时返回 nil 不显示该按钮
    func explicitArchiveButtonTitle(context: ModelContext) -> String? {
        let unfiled = unfiledSessionDocs
        guard !unfiled.isEmpty else { return nil }
        let summary = ArchiveRepository(context: context).summarizeBatch(unfiled)
        switch effectiveArchiveChoice(summary: summary) {
        case .newEncounter:
            return "新建就诊并归档（\(unfiled.count)）"
        case .existingEncounter:
            return "加到所选就诊（\(unfiled.count)）"
        case .leaveInInbox:
            return nil
        }
    }

    /// 显式归档入口：先确认当前张未确认的候选，再只对仍处于未归档状态的 `unfiledSessionDocs` 执行归档
    func archiveUnfiledExplicitly(context: ModelContext, onToast: (String) -> Void, onDismiss: () -> Void) {
        if !pendingIndices.isEmpty {
            guard saveDrafts(context: context) else { return }
            let errors = ArchiveRepository(context: context).confirmAll(on: currentDoc, overrides: allOverrides())
            if !errors.isEmpty {
                applyConfirmErrors(errors)
                return
            }
            confirmError = nil
            confirmErrorIndex = nil
        }
        let liveUnfiled = unfiledSessionDocs.filter { !$0.isDeleted && $0.encounter == nil }
        guard !liveUnfiled.isEmpty else {
            onToast("所选文件已归入就诊")
            onDismiss()
            return
        }
        finishBatchArchive(unfiled: liveUnfiled, deletedLastDoc: false, context: context, onToast: onToast, onDismiss: onDismiss)
    }

    func finishBatchArchive(
        unfiled: [MedicalDocument],
        deletedLastDoc: Bool,
        context: ModelContext,
        onToast: (String) -> Void,
        onDismiss: () -> Void
    ) {
        let repo = ArchiveRepository(context: context)
        guard let member = unfiled.first?.member else {
            onDismiss()
            return
        }
        let summary = repo.summarizeBatch(unfiled)
        let prefix = deletedLastDoc ? "单据已删除，其余已核对单据" : "已确认并"
        switch effectiveArchiveChoice(summary: summary) {
        case .newEncounter:
            // 看不清报告日期时标「未定日期」，保留真实保存时间，绝不静默填入今天
            let draft = OrganizeDraft(
                date: summary.date ?? unfiled.compactMap(\.documentDate).first,
                hospital: summary.hospital ?? unfiled.compactMap(\.hospital).first,
                diagnosis: summary.diagnosis
            )
            if Persistence.update(context, { _ = try repo.organize(documents: unfiled, member: member, draft: draft) }) {
                onToast("\(prefix)记为一次看病")
                onDismiss()
            }
        case .existingEncounter(let encID):
            if Persistence.update(context, { _ = try repo.organize(documents: unfiled, member: member, draft: OrganizeDraft(encounterID: encID)) }) {
                onToast("\(prefix)加到这次就诊")
                onDismiss()
            }
        case .leaveInInbox:
            if summary.hasConflict && !userExplicitlyChoseArchiveTarget {
                onToast("本批单据日期或医院不同，已分别保存在档案中，可稍后再分批归入就诊")
            } else {
                onToast(deletedLastDoc ? "单据已删除，其余已保存" : "已保存到档案，可随时查看或稍后整理")
            }
            onDismiss()
        }
    }
}

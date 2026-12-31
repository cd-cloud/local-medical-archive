import Foundation
import ImageIO
import Observation
import SwiftData
import UIKit

struct ReviewSession: Identifiable {
    let id = UUID()
    var docs: [MedicalDocument]
    /// 本次刚导入的一批单据:核对完最后一张后由用户选择如何归档;手动点开单张复查则不弹归档
    let isBatchImport: Bool
}

/// 统一核对流程一次会话结束时的结果汇总（供视图层关闭弹窗、跳转目标就诊与展示可撤销横幅）
struct ReviewBatchCompletion: Sendable, Equatable {
    var archivedCount: Int
    var keptInInboxCount: Int
    var updatedAttachedCount: Int
    var primaryEncounterID: UUID?
    var primaryEncounterDocIDs: [UUID]
    var undoReceipt: AttachmentReceipt?
    var extraUndoReceipts: [AttachmentReceipt] = []
    var blockedInInboxCount: Int = 0
    var hasCreatedEncounter: Bool = false

    var allUndoReceipts: [AttachmentReceipt] {
        (undoReceipt.map { [$0] } ?? []) + extraUndoReceipts
    }

    var toastText: String {
        var parts: [String] = []
        if archivedCount > 0 { parts.append("已核对并放入就诊 \(archivedCount) 份") }
        if updatedAttachedCount > 0 && archivedCount == 0 { parts.append("已更新 \(updatedAttachedCount) 份就诊内文件") }
        if keptInInboxCount > 0 { parts.append("\(keptInInboxCount) 份保留在待整理") }
        if blockedInInboxCount > 0 { parts.append("\(blockedInInboxCount) 份有内容需修改，已留在待整理") }
        if parts.isEmpty { return "已保存核对结果" }
        return parts.joined(separator: "，")
    }
}

/// 单据核对页状态机：集中管理候选加载/草稿、确认入库、看图改名与随核对归档、多页合并、加密 PDF 解锁与 AI 重读。
/// 与 SwiftUI 弹窗生命周期解耦，可在单元测试中直接驱动完整核对归档流程。
@MainActor
@Observable
final class DocumentReviewViewModel {
    enum ArchiveTarget: Hashable {
        case newEncounter
        case existingEncounter(UUID)
        case leaveInInbox
    }

    var session: ReviewSession
    let sessionMemberID: UUID?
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
    /// 原图默认展开，核对时同屏对照；键盘弹起时视图层自动收成紧凑条
    var showInlineOriginal = true
    var inlineOriginalData: Data?
    var inlineOriginalLongAspect = false
    var showNormalObs = false
    var archiveChoice: ArchiveTarget = .newEncounter {
        didSet {
            if archiveChoice != oldValue { legacyChoiceOverridden = true }
        }
    }
    var legacyChoiceOverridden = false
    /// 批量单据日期或医院冲突时默认分开保存；仅用户主动确认「新建一次看病」才合并
    var userExplicitlyChoseArchiveTarget = false
    var showDocMetaEdit = false
    var showEncounterPicker = false
    var isDocEncryptedPDF = false
    var pdfPassword = ""
    var pdfUnlocking = false
    var pdfUnlockError: String?

    // MARK: - 统一「看图核对 + 命名 + 随核对归档」状态
    var draftTitle = ""
    private(set) var titleDirty = false
    var draftTitleDocID: UUID?
    var processedDocIDs = Set<UUID>()
    var archiveReceiptsByEncounter: [UUID: AttachmentReceipt] = [:]
    var archivedDocIDsByEncounter: [UUID: [UUID]] = [:]
    var encounterAttachOrder: [UUID] = []
    var keptInInboxDocIDs = Set<UUID>()
    var updatedAttachedDocIDs = Set<UUID>()

    /// 每张单据各自的去向覆盖（只存用户显式改过或显式批量应用的值；未设置的按该张自己的日期/医院线索实时计算智能默认）
    var perDocChoices: [UUID: ArchiveTarget] = [:]
    var perDocNewClusterKeys: [UUID: String] = [:]
    var userTouchedChoiceDocIDs = Set<UUID>()
    /// 本次会话内「新建就诊」按分簇键共享已建就诊 ID：同日期+同医院（或同一自定义分簇）多张只建一次就诊
    var clusterNewEncounterIDs: [String: UUID] = [:]
    var isArchivingBatch = false
    var largePreview = false
    var longImageAutoFit = true

    init(session: ReviewSession) {
        self.session = session
        self.sessionMemberID = session.docs.first?.member?.id
        self.currentIndex = Self.initialIndex(for: session.docs)
        self.processedDocIDs = Set(session.docs.filter { Self.isSnapshotReviewComplete($0) }.map(\.id))
    }

    private static func isSnapshotReviewComplete(_ doc: MedicalDocument) -> Bool {
        if !doc.isReady { return false }
        let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
        guard !snapshot.items.isEmpty else { return doc.isReady }
        return snapshot.items.indices.allSatisfy {
            snapshot.confirmedIndices.contains($0) || snapshot.rejectedIndices.contains($0)
        }
    }

    static func initialIndex(for docs: [MedicalDocument]) -> Int {
        docs.firstIndex(where: { $0.isReady && !isSnapshotReviewComplete($0) })
            ?? docs.firstIndex(where: { !isSnapshotReviewComplete($0) })
            ?? 0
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

    /// 本批次全部未删除单据（整批稳定，不随前面单据归档后移出 unfiledSessionDocs 而变化）
    var batchDocs: [MedicalDocument] {
        session.docs.filter { !deletedIDs.contains($0.id) }
    }

    /// 多张单据中任意一份缺少日期或医院线索（含一份有线索、一份无文字的混合批次），即默认分开保存，由用户确认是否同一次就诊
    func lacksVisitClues(summary: ArchiveRepository.BatchSummary) -> Bool {
        lacksClues(in: unfiledSessionDocs, summary: summary)
    }

    private func lacksClues(in docs: [MedicalDocument], summary: ArchiveRepository.BatchSummary) -> Bool {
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

    func unifiedLacksVisitClues(summary: ArchiveRepository.BatchSummary) -> Bool {
        lacksClues(in: batchDocs, summary: summary)
    }

    /// 统一核对流程的去向：基于整批稳定线索判断冲突回退，保证第 1 张到第 N 张去向判断标准一致、不中途漂移
    func unifiedArchiveChoice(summary: ArchiveRepository.BatchSummary) -> ArchiveTarget {
        if archiveChoice == .newEncounter && !userExplicitlyChoseArchiveTarget {
            let docs = batchDocs
            if docs.count > 1, summary.hasConflict || unifiedLacksVisitClues(summary: summary) {
                return .leaveInInbox
            }
        }
        return archiveChoice
    }

    func remainingBatchCount(context: ModelContext) -> Int {
        let repo = ArchiveRepository(context: context)
        return session.docs.indices.filter {
            $0 > currentIndex && !deletedIDs.contains(session.docs[$0].id) && !repo.isReviewComplete(session.docs[$0])
        }.count
    }

    var remainingUnprocessedIndices: [Int] {
        session.docs.indices.filter {
            !deletedIDs.contains(session.docs[$0].id) && !processedDocIDs.contains(session.docs[$0].id)
        }
    }

    var hasUnprocessedOtherDoc: Bool {
        remainingUnprocessedIndices.contains { $0 != currentIndex }
    }

    func primaryActionTitle(context: ModelContext) -> String {
        hasUnprocessedOtherDoc ? "确认并继续" : "确认并完成"
    }

    var canMergeWithPrevious: Bool {
        guard session.docs.count > 1, currentIndex > 0, !analyzing, !aiExtracting, currentDoc.isReady else { return false }
        let prevDoc = session.docs[currentIndex - 1]
        guard prevDoc.isReady && !deletedIDs.contains(prevDoc.id) && !deletedIDs.contains(currentDoc.id) else { return false }
        if let pm = prevDoc.member, let cm = currentDoc.member, pm.id != cm.id { return false }
        if prevDoc.encounter?.id != currentDoc.encounter?.id { return false }
        return true
    }

    // MARK: - 候选与名称草稿读写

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
        if draftTitleDocID != currentDoc.id {
            draftTitle = DocumentDisplayNaming.title(for: currentDoc)
            titleDirty = false
            draftTitleDocID = currentDoc.id
        } else if !titleDirty {
            draftTitle = DocumentDisplayNaming.title(for: currentDoc)
        }
        confirmError = nil
        confirmErrorIndex = nil
        newlyAddedIndex = nil
        editingCandidateID = nil
        showIgnored = false
        showNormalObs = false
    }

    func updateDraftTitle(_ text: String) {
        guard draftTitle != text else { return }
        draftTitle = text
        titleDirty = true
    }

    func resetDraftTitle() {
        draftTitle = DocumentDisplayNaming.title(for: currentDoc)
        titleDirty = false
    }

    @discardableResult
    func saveDraftTitleIfNeeded(context: ModelContext) -> Bool {
        guard titleDirty else { return true }
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 60 else {
            confirmError = "单据名称请控制在 60 字以内"
            confirmErrorIndex = nil
            return false
        }
        let ok = Persistence.update(context) {
            try ArchiveRepository(context: context).renameDocument(currentDoc, customTitle: trimmed)
        }
        if ok {
            titleDirty = false
            draftTitle = DocumentDisplayNaming.title(for: currentDoc)
        }
        return ok
    }

    /// 打开「修改名称/日期/医院」前先把核对页未落库的候选草稿与名称草稿保存，避免表单基于旧 title 初始化或保存后被旧草稿反向覆盖。
    /// 名称超长/保存失败时返回 false 不打开表单，让核对页直接显示错误。
    @discardableResult
    func openDocMetaEdit(context: ModelContext) -> Bool {
        guard saveBeforeLeavingDocument(context: context) else { return false }
        showDocMetaEdit = true
        return true
    }

    /// 元数据表单关闭后若当前单据已被删除或转移到其他成员，应关闭本批次核对，避免在旧成员的 @Query 与批次会话里继续混批处理。
    func shouldDismissAfterMetaEdit() -> Bool {
        if currentDoc.modelContext == nil || currentDoc.isDeleted { return true }
        if let smid = sessionMemberID, currentDoc.member?.id != smid { return true }
        return false
    }

    @discardableResult
    func saveDrafts(context: ModelContext) -> Bool {
        guard currentDoc.isReady else { return true }
        return Persistence.update(context) {
            try ArchiveRepository(context: context).saveCandidateDrafts(candidates, on: currentDoc)
        }
    }

    func saveDraftsOnDisappear(context: ModelContext) {
        guard !closingAfterDeletingCurrent, session.docs.indices.contains(currentIndex) else { return }
        let doc = session.docs[currentIndex]
        guard !deletedIDs.contains(doc.id), doc.modelContext != nil else { return }
        if editingCandidateID != nil {
            _ = saveDrafts(context: context)
        }
        if titleDirty, draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count <= 60 {
            _ = saveDraftTitleIfNeeded(context: context)
        }
    }

    /// 是否存在尚未落库的用户手改/手输/清空候选草稿（只比对用户锁定项，不把后台 OCR 新规则候选误判为手改）。
    var hasUnsavedUserCandidateDrafts: Bool {
        guard session.docs.indices.contains(currentIndex), !currentDoc.isDeleted, currentDoc.modelContext != nil else { return false }
        let storedByID = Dictionary(
            ArchiveRepository.decodeSnapshot(of: currentDoc).items.map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        for c in candidates where ObservationValueParser.isUserAssertedProvider(c.provider) || c.provider == "user_cleared" {
            guard let stored = storedByID[c.id], stored == c else { return true }
        }
        return false
    }

    /// 锁屏/切后台前静默落库未保存候选草稿与合法名称草稿：不关闭当前编辑行、不弹全局错误框；
    /// 成功落库后即使后台 OCR 完成触发重载也从库里读回同一份手改。失败保留内存草稿供返回后重试。
    @discardableResult
    func saveDraftsOnBackground(context: ModelContext) -> Bool {
        guard !closingAfterDeletingCurrent, session.docs.indices.contains(currentIndex) else { return true }
        let doc = session.docs[currentIndex]
        guard !doc.isDeleted, doc.modelContext != nil else { return true }
        let needCandidates = hasUnsavedUserCandidateDrafts
        let trimmedTitle = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let needTitle = titleDirty && trimmedTitle.count <= 60
        guard needCandidates || needTitle else { return true }
        let snapshotCandidates = candidates
        let priorCandidatesData = doc.candidatesData
        let priorTitle = doc.title
        let repo = ArchiveRepository(context: context)
        do {
            try Persistence.transaction(context) {
                if needCandidates {
                    try repo.saveCandidateDrafts(snapshotCandidates, on: doc)
                }
                if needTitle {
                    try repo.renameDocument(doc, customTitle: trimmedTitle)
                }
            }
            if needTitle {
                titleDirty = false
                draftTitle = DocumentDisplayNaming.title(for: doc)
            }
            return true
        } catch {
            if !doc.isDeleted, doc.modelContext != nil {
                doc.candidatesData = priorCandidatesData
                doc.title = priorTitle
            }
            confirmError = "修改尚未保存成功，返回后请重试保存"
            return false
        }
    }

    func addCandidate(of kind: CandidateKind, context: ModelContext) {
        guard saveDrafts(context: context) else { return }
        // 单值项（类型/日期/医院）已有可见候选时直接展开原行供修改，不追加第二条造成两行矛盾绿勾
        if kind == .documentType || kind == .date || kind == .hospital,
           let existingIdx = visibleCandidateIndices.first(where: { candidates[$0].kind == kind }) {
            newlyAddedIndex = existingIdx
            editingCandidateID = candidates[existingIdx].id
            return
        }
        let fresh: ParsedCandidate
        switch kind {
        case .documentType:
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", documentType: currentDoc.kindRaw)
        case .date:
            // 绝不默认填今天：未选日期时 dateString 保持 nil，由行内「已知单据日期」开关显式开启
            fresh = ParsedCandidate(kind: kind, provider: "manual_add", dateString: currentDoc.documentDate?.medicalDateString)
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
        guard editingCandidateID != nil, saveDrafts(context: context) else { return }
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
            if currentDoc.ocrEngine == "failed" { currentDoc.ocrEngine = "manual" }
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
        inlineOriginalLongAspect = false
        pdfPassword = ""
        pdfUnlockError = nil
        let docID = currentDoc.id
        let loadedPair = await Task.detached(priority: .userInitiated) { () -> (Data?, Bool) in
            let data = DocumentStore().data(for: stored)
            let isLong = mime != "application/pdf" && DocumentReviewViewModel.isLongImageData(data)
            return (data, isLong)
        }.value
        guard !Task.isCancelled else { return }
        if mime == "application/pdf", let sessionPlain = UnlockedPDFSessionStore.data(for: docID) {
            inlineOriginalData = sessionPlain
            inlineOriginalLongAspect = false
            isDocEncryptedPDF = false
            return
        }
        inlineOriginalData = loadedPair.0
        inlineOriginalLongAspect = loadedPair.1
        if let loaded = loadedPair.0, mime == "application/pdf" {
            isDocEncryptedPDF = OCRService.isLockedPDF(data: loaded)
        } else {
            isDocEncryptedPDF = false
        }
    }

    private nonisolated static func isLongImageData(_ data: Data?) -> Bool {
        guard let data, !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
              width > 0 else { return false }
        return height / width > 1.9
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
                if ok, self.currentDoc.id == targetID {
                    self.pdfUnlockError = nil
                    self.pdfPassword = ""
                    if let sessionPlain = UnlockedPDFSessionStore.data(for: targetID) {
                        self.inlineOriginalData = sessionPlain
                        self.isDocEncryptedPDF = false
                    }
                } else if !ok, self.currentDoc.id == targetID {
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
        guard LaunchCapabilities.externalAIEnabled else { return }
        let s = AISettingsStore.shared
        guard s.isAPIReady, s.autoExtractOnScan, currentDoc.isReady,
              !(currentDoc.ocrText ?? "").isEmpty,
              !autoAIAttempted.contains(currentDoc.id) else { return }
        autoAIAttempted.insert(currentDoc.id)
        runAIExtraction(context: context, onToast: onToast)
    }

    func runAIExtraction(context: ModelContext, onToast: @escaping (String) -> Void) {
        guard LaunchCapabilities.externalAIEnabled else { return }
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

    func allOverrides() -> [Int: ParsedCandidate] {
        Dictionary(uniqueKeysWithValues: candidates.indices.map { ($0, candidates[$0]) })
    }

    static func friendlyValidationReason(_ raw: String) -> String {
        if raw.contains("下限不能大于上限") { return "参考范围反了" }
        if raw.contains("请填写结果") || raw.contains("有效结果") || raw.contains("缺少") { return "内容未填全" }
        if raw.contains("参考范围") { return "参考范围格式不对" }
        return String(raw.prefix(14))
    }

    func applyConfirmErrors(_ errors: [Int: String]) {
        let first = errors.keys.sorted().first
        confirmErrorIndex = (first != nil && first! >= 0) ? first : nil
        let reason = errors.values.first.map { Self.friendlyValidationReason($0) } ?? "内容未填全"
        confirmError = confirmErrorIndex != nil
            ? "\(errors.count) 项需修改：\(reason)"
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

    /// 与上一张原子合并：草稿/名称先落库并确保 context 干净，任一原件/快照/拼页/事务失败时原有单据均未改动。
    func mergeWithPrevious(
        context: ModelContext,
        documentStore: DocumentStore? = nil,
        onUndoableMerge: ((MergeUndoSnapshot, String) -> Void)? = nil,
        beforeCaptureSourceHook: ((Int) throws -> Void)? = nil,
        beforeCommitHook: ((Int) throws -> Void)? = nil,
        draftSaveHook: ((ModelContext) -> Bool)? = nil,
        onToast: (String) -> Void
    ) {
        guard canMergeWithPrevious else { return }
        let source = currentDoc
        let target = session.docs[currentIndex - 1]
        guard !source.isDeleted, source.modelContext != nil, !target.isDeleted, target.modelContext != nil else {
            onToast("合并未完成：所选单据已变动，原有单据均未改动")
            return
        }
        let sourceID = source.id
        let targetID = target.id
        let targetIndex = currentIndex - 1
        guard prepareDraftsForAtomicMerge(
            context: context,
            draftSaveHook: draftSaveHook,
            onToast: onToast
        ) else { return }

        let repo = documentStore.map { ArchiveRepository(context: context, store: $0) } ?? ArchiveRepository(context: context)
        do {
            let (_, undoSnapshot) = try repo.mergeDocumentsAtomically(
                sources: [source],
                into: target,
                beforeCaptureSourceHook: beforeCaptureSourceHook,
                beforeCommitHook: beforeCommitHook
            )
            deletedIDs.insert(sourceID)
            processedDocIDs.remove(targetID)
            processedDocIDs.remove(sourceID)
            perDocChoices.removeValue(forKey: sourceID)
            perDocNewClusterKeys.removeValue(forKey: sourceID)
            userTouchedChoiceDocIDs.remove(sourceID)
            autoAIAttempted.remove(targetID)
            draftTitleDocID = nil
            currentIndex = targetIndex
            loadCandidates(context: context)
            if let onUndoableMerge {
                onUndoableMerge(undoSnapshot, "已与上一张合并为同一份单据")
            } else {
                onToast("已与上一张合并为同一份单据")
            }
        } catch {
            onToast("合并未完成：\(error.localizedDescription)，原有单据均未改动")
        }
    }

    // 切换文件前始终检查正在编辑的单据。合并的选区不一定包含它。
    func saveBeforeLeavingDocument(
        context: ModelContext,
        draftSaveHook: ((ModelContext) -> Bool)? = nil,
        mergeFeedback: (String) -> Void = { _ in }
    ) -> Bool {
        guard !session.docs.isEmpty else { return true }
        if currentDoc.isReady, !(draftSaveHook?(context) ?? saveDrafts(context: context)) {
            confirmError = "草稿保存失败，请重试"
            confirmErrorIndex = nil
            mergeFeedback("草稿保存失败，未执行合并，请重试")
            return false
        }
        guard saveDraftTitleIfNeeded(context: context) else {
            if draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).count > 60 {
                mergeFeedback("名称超过 60 字，请先修改后再合并")
            } else {
                confirmError = "名称保存失败，请重试"
                confirmErrorIndex = nil
                mergeFeedback("名称保存失败，未执行合并，请重试")
            }
            return false
        }
        return true
    }

    /// 合并写事务前落库当前页候选草稿与名称草稿，并把 context 保存干净，保证后续原子事务失败可走 `context.rollback()` 完整撤回。
    func prepareDraftsForAtomicMerge(
        context: ModelContext,
        draftSaveHook: ((ModelContext) -> Bool)? = nil,
        onToast: (String) -> Void
    ) -> Bool {
        guard saveBeforeLeavingDocument(context: context, draftSaveHook: draftSaveHook, mergeFeedback: onToast) else {
            return false
        }
        guard context.hasChanges else { return true }
        do {
            try context.save()
            return true
        } catch {
            onToast("草稿保存失败，未执行合并，请重试")
            return false
        }
    }

    /// 合并撤销落库成功后刷新核对会话：把重建后的源单据实例换回 `session.docs`、修正删除/处理/归档记账并回到目标单据重载候选
    func restoreSessionAfterUndoMerge(targetID: UUID, sourceIDs: [UUID], context: ModelContext) {
        let refreshIDs = Set([targetID] + sourceIDs)
        var liveByID: [UUID: MedicalDocument] = [:]
        for id in refreshIDs {
            let did = id
            let found = (try? context.fetch(FetchDescriptor<MedicalDocument>(
                predicate: #Predicate { $0.id == did }
            )))?.first(where: { !$0.isDeleted && $0.modelContext != nil })
            if let found { liveByID[id] = found }
        }
        for idx in session.docs.indices where refreshIDs.contains(session.docs[idx].id) {
            if let live = liveByID[session.docs[idx].id] {
                session.docs[idx] = live
            }
        }

        let sourceIDSet = Set(sourceIDs)
        deletedIDs.subtract(refreshIDs)
        processedDocIDs.remove(targetID)
        processedDocIDs.subtract(sourceIDSet)
        autoAIAttempted.remove(targetID)
        for sid in sourceIDs { autoAIAttempted.remove(sid) }
        for (encID, docIDs) in archivedDocIDsByEncounter {
            let remaining = docIDs.filter { $0 != targetID && !sourceIDSet.contains($0) }
            if remaining.isEmpty {
                archivedDocIDsByEncounter.removeValue(forKey: encID)
            } else {
                archivedDocIDsByEncounter[encID] = remaining
            }
        }
        draftTitleDocID = nil
        confirmError = nil
        confirmErrorIndex = nil
        editingCandidateID = nil
        inlineOriginalData = nil
        if let targetIdx = session.docs.firstIndex(where: { $0.id == targetID }) {
            currentIndex = targetIdx
        }
        guard session.docs.indices.contains(currentIndex), !currentDoc.isDeleted else { return }
        loadCandidates(context: context)
    }

    func deleteCurrentDocument(context: ModelContext, onToast: (String) -> Void, onDismiss: () -> Void) {
        let removedID = currentDoc.id
        guard Persistence.update(context, { try ArchiveRepository(context: context).deleteDocumentKeepingConfirmed(currentDoc) }) else { return }
        deletedIDs.insert(removedID)
        let repo = ArchiveRepository(context: context)
        if let nextIdx = nextUnreviewedIndex(repo: repo) {
            currentIndex = nextIdx
            let remainingLive = session.docs.indices.filter { !deletedIDs.contains(session.docs[$0].id) }
            let pos = (remainingLive.firstIndex(of: nextIdx) ?? 0) + 1
            onToast("已删除，继续核对第 \(pos) / \(remainingLive.count) 张")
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
        processedDocIDs.insert(currentDoc.id)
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
        guard saveBeforeLeavingDocument(context: context) else { return }
        if !pendingIndices.isEmpty {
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

    // MARK: - 统一「看图核对 + 命名 + 随核对归档」流转

    var liveDocIndices: [Int] {
        session.docs.indices.filter { !deletedIDs.contains(session.docs[$0].id) }
    }

    var canGoPreviousDoc: Bool {
        guard let pos = liveDocIndices.firstIndex(of: currentIndex) else { return false }
        return pos > 0 && !analyzing
    }

    var canGoNextDoc: Bool {
        guard let pos = liveDocIndices.firstIndex(of: currentIndex) else { return false }
        return pos < liveDocIndices.count - 1 && !analyzing
    }

    /// 手动前后翻看同批单据原图与字段：先保存当前草稿与合法名称草稿，再切换下标（不丢失未收起输入）
    @discardableResult
    func goToRelativeDoc(offset: Int, context: ModelContext) -> Bool {
        guard !analyzing, !aiExtracting, let pos = liveDocIndices.firstIndex(of: currentIndex) else { return false }
        let targetPos = pos + offset
        guard liveDocIndices.indices.contains(targetPos), liveDocIndices[targetPos] != currentIndex else { return false }
        guard saveBeforeLeavingDocument(context: context) else { return false }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        currentIndex = liveDocIndices[targetPos]
        return true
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

/// 合并撤销与重试的统一执行入口：成功恢复会话并弹普通短提示；可恢复写盘/保存失败保留快照并给「重试」按钮；状态失效提示不可撤销。
@MainActor
enum MergeUndoActions {
    static func runUndo(
        snapshot: MergeUndoSnapshot,
        vm: DocumentReviewViewModel?,
        context: ModelContext,
        state: AppState,
        fileSaveHook: ((Data, String) throws -> (storedFileName: String, sha256: String))? = nil,
        onUndoSucceeded: (@MainActor () -> Void)? = nil
    ) {
        let repo = ArchiveRepository(context: context, store: snapshot.store)
        let result = repo.undoDocumentMergeDetailed(snapshot, fileSaveHook: fileSaveHook)
        switch result {
        case .success:
            vm?.restoreSessionAfterUndoMerge(
                targetID: snapshot.targetID,
                sourceIDs: snapshot.sourceIDs,
                context: context
            )
            onUndoSucceeded?()
            state.presentToast("已撤销合并", undo: nil)
        case .retryableFailure:
            state.presentToast(
                "撤销未完成，原件与合并件均已保留，可重试",
                undo: ToastUndoAction(label: "重试") {
                    MergeUndoActions.runUndo(
                        snapshot: snapshot,
                        vm: vm,
                        context: context,
                        state: state,
                        fileSaveHook: fileSaveHook,
                        onUndoSucceeded: onUndoSucceeded
                    )
                }
            )
        case .invalidState:
            state.presentToast("该合并已无法撤销（单据已变动或已恢复）", undo: nil)
        }
    }
}

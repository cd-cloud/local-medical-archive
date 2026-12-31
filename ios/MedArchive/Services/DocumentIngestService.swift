import Foundation
import SwiftData
import UIKit

/// 统一的单据入库与本机识别入口:供收件箱、首页快捷拍照、微信分享投递箱共用。
enum QuickAttachDuplicateState: Equatable, Sendable {
    case alreadyInTarget
    case sameMemberUnfiled
    case sameMemberOtherEncounter(encounterID: UUID, label: String)
    case otherMemberOrUnknown
}

/// 会话级明文 PDF 缓存（仅内存、锁保护、最多保留 4 份防内存膨胀）：
/// 用于解锁明文与库内已有单据同哈希时磁盘仍保留原加密原件的场景，使预览/分享/重跑识别在同一会话内一致读取明文。
enum UnlockedPDFSessionStore {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var items: [UUID: Data] = [:]
        var order: [UUID] = []
    }
    private static let box = Box()
    private static let capacity = 4

    static func put(_ data: Data, for id: UUID) {
        box.lock.lock(); defer { box.lock.unlock() }
        if box.items[id] == nil { box.order.append(id) }
        box.items[id] = data
        while box.order.count > capacity {
            let oldest = box.order.removeFirst()
            box.items.removeValue(forKey: oldest)
        }
    }

    static func data(for id: UUID) -> Data? {
        box.lock.lock(); defer { box.lock.unlock() }
        return box.items[id]
    }

    static func remove(for id: UUID) {
        box.lock.lock(); defer { box.lock.unlock() }
        box.items.removeValue(forKey: id)
        box.order.removeAll { $0 == id }
    }
}

@MainActor
enum DocumentIngestService {
    private static var inFlight = Set<UUID>()

    /// 快捷添加同批重复原件按四态表一次性分桶（去重且保持输入顺序）
    static func bucketQuickAttachDuplicates(
        _ docs: [MedicalDocument],
        memberID: UUID,
        encounterID: UUID
    ) -> QuickAttachDuplicateBuckets {
        var buckets = QuickAttachDuplicateBuckets()
        for doc in docs where !doc.isDeleted {
            let docID = doc.id
            switch classifyDuplicateForQuickAttach(doc, memberID: memberID, encounterID: encounterID) {
            case .alreadyInTarget:
                if !buckets.alreadyInTargetIDs.contains(docID) { buckets.alreadyInTargetIDs.append(docID) }
            case .sameMemberUnfiled:
                if !buckets.unfiledIDs.contains(docID) { buckets.unfiledIDs.append(docID) }
            case .sameMemberOtherEncounter(let encID, let label):
                if !buckets.otherEncounterItems.contains(where: { $0.documentID == docID }) {
                    buckets.otherEncounterItems.append(OtherEncounterItem(documentID: docID, encounterID: encID, label: label))
                }
            case .otherMemberOrUnknown:
                buckets.otherMemberCount += 1
            }
        }
        return buckets
    }

    /// 快捷添加场景下对重复原件的四态归类（禁止静默跨就诊移动或跨成员展示）
    static func classifyDuplicateForQuickAttach(
        _ doc: MedicalDocument,
        memberID: UUID,
        encounterID: UUID
    ) -> QuickAttachDuplicateState {
        guard let owner = doc.member, owner.id == memberID else {
            return .otherMemberOrUnknown
        }
        guard let enc = doc.encounter else { return .sameMemberUnfiled }
        if enc.id == encounterID { return .alreadyInTarget }
        let datePart = enc.encounterDate?.medicalDateString ?? "未定日期"
        let deptPart = enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let placePart = deptPart ?? enc.hospital?.nilIfEmpty ?? "就诊"
        return .sameMemberOtherEncounter(encounterID: enc.id, label: "\(datePart) · \(placePart)")
    }

    static func importAndRecognize(
        data: Data,
        name: String,
        mime: String,
        member: FamilyMember,
        memberID: UUID? = nil,
        encounter: Encounter? = nil,
        encounterID: UUID? = nil,
        inheritEncounterMetadata: Bool = true,
        store: DocumentStore = DocumentStore(),
        context: ModelContext,
        startRecognition: Bool = true,
        onStart: (() -> Void)? = nil,
        onFinish: (() -> Void)? = nil,
        onIngested: ((MedicalDocument) -> Void)? = nil,
        onDuplicate: ((MedicalDocument) -> Void)? = nil,
        onNotice: ((String) -> Void)? = nil,
        onReady: @escaping (MedicalDocument) -> Void,
        onError: @escaping (String) -> Void
    ) {
        let repo = ArchiveRepository(context: context, store: store)
        let fixedMemberID = memberID ?? member.id
        let fixedEncounterID = encounterID ?? encounter?.id
        var fallbackNotice: String?
        do {
            let doc = try Persistence.transaction(context) {
                guard let liveMember = try context.fetch(FetchDescriptor<FamilyMember>(
                    predicate: #Predicate { $0.id == fixedMemberID }
                )).first, !liveMember.isDeleted, !ArchiveRepository.isDemoMember(liveMember) else {
                    throw RepositoryError.invalidInput("所选家庭成员已失效，请重新选择成员后再导入")
                }
                let doc = try repo.ingest(data: data, originalFileName: name, mimeType: mime, member: liveMember)
                if let fixedEncounterID {
                    let liveEnc = try context.fetch(FetchDescriptor<Encounter>(
                        predicate: #Predicate { $0.id == fixedEncounterID }
                    )).first
                    if let liveEnc, !liveEnc.isDeleted, liveEnc.member?.id == fixedMemberID {
                        doc.encounter = liveEnc
                        if inheritEncounterMetadata {
                            if doc.documentDate == nil { doc.documentDate = liveEnc.encounterDate }
                            if doc.hospital == nil { doc.hospital = liveEnc.hospital }
                        }
                    } else {
                        fallbackNotice = "目标就诊已删除，文件已保存到「\(liveMember.displayName)」的待整理"
                    }
                }
                return doc
            }
            onIngested?(doc)
            if startRecognition { onStart?() }
            if let fallbackNotice { onNotice?(fallbackNotice) }
            if startRecognition {
                recognizeExisting(doc, context: context, store: store, onFinish: onFinish, onReady: onReady)
            } else {
                onFinish?()
            }
        } catch RepositoryError.duplicateDocument {
            let digest = repo.store.sha256(of: data)
            if let onDuplicate, let existing = repo.findDocumentBySHA256(digest) {
                onDuplicate(existing)
            } else {
                onError("相同内容的原件已存在，已跳过")
            }
        } catch {
            onError(error.localizedDescription)
        }
    }

    /// Resume interrupted work once; failed documents wait for an explicit retry.
    static func resumePending(
        context: ModelContext,
        store: DocumentStore = DocumentStore(),
        ocrRunner: (@Sendable (Data, String) async throws -> (text: String, engine: String, candidates: [ParsedCandidate]))? = nil
    ) {
        do {
            let documents = try context.fetch(FetchDescriptor<MedicalDocument>())
            let oldFailures = documents.filter { $0.ocrEngine == "failed" && $0.recognitionError == nil && !$0.isReady }
            if !oldFailures.isEmpty {
                try Persistence.transaction(context) {
                    for doc in oldFailures {
                        doc.isReady = false
                        doc.recognitionError = "上次识别未完成，可重新识别或查看原件后手动补录。"
                    }
                }
            }
            for doc in documents where !doc.isReady && doc.recognitionError == nil {
                recognizeExisting(doc, context: context, store: store, ocrRunner: ocrRunner)
            }
        } catch { PersistenceErrors.shared.message = error.localizedDescription }
    }

    static func isEncryptedPDF(_ doc: MedicalDocument) -> Bool {
        guard doc.mimeType == "application/pdf",
              let data = DocumentStore().data(for: doc.storedFileName) else { return false }
        return OCRService.isLockedPDF(data: data)
    }

    struct UnlockedPDFPayload {
        let data: Data
        let replacedOriginal: Bool
    }

    /// 校验密码并解锁加密 PDF：若明文哈希唯一则原子替换磁盘原件；若与库中其他单据同哈希则保留原引用并返回内存明文供查看/识别。
    static func unlockStoredPDF(
        _ doc: MedicalDocument,
        password: String,
        store: DocumentStore = DocumentStore(),
        context: ModelContext,
        unlockRunner: (@Sendable (Data, String) -> Data?)? = nil
    ) async throws -> UnlockedPDFPayload {
        let id = doc.id
        let stored = doc.storedFileName
        let unlocked = try await Task.detached(priority: .userInitiated) { () -> Data in
            guard let data = store.data(for: stored) else {
                throw RepositoryError.invalidInput("无法读取原件")
            }
            let unlocked: Data?
            if let unlockRunner {
                unlocked = unlockRunner(data, password)
            } else {
                unlocked = OCRService.unlockPDF(data: data, password: password)
            }
            guard let unlocked else {
                throw RepositoryError.invalidInput("密码不正确或无法解密，请核对后重试")
            }
            return unlocked
        }.value
        try Task.checkCancellation()
        guard !doc.isDeleted,
              let liveDoc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first else {
            throw RepositoryError.invalidInput("单据已被删除")
        }
        let repo = ArchiveRepository(context: context, store: store)
        let digest = store.sha256(of: unlocked)
        if let existing = repo.findDocumentBySHA256(digest), existing.id != liveDoc.id {
            // 明文与库内另一份单据字节完全相同：保持磁盘加密件、sha256 字段不变（备份 sha 校验与唯一约束不破），
            // 明文放进有界会话缓存供当次及同会话后续预览/重跑/分享使用。
            UnlockedPDFSessionStore.put(unlocked, for: liveDoc.id)
            return UnlockedPDFPayload(data: unlocked, replacedOriginal: false)
        }
        UnlockedPDFSessionStore.remove(for: liveDoc.id)
        let oldDigest = liveDoc.sha256
        let oldStored = liveDoc.storedFileName
        var newStoredName: String?
        do {
            let saved = try store.save(data: unlocked, originalFileName: liveDoc.originalFileName)
            newStoredName = saved.storedFileName
            try Persistence.transaction(context) {
                liveDoc.storedFileName = saved.storedFileName
                liveDoc.sha256 = saved.sha256
            }
        } catch {
            if !liveDoc.isDeleted {
                liveDoc.storedFileName = oldStored
                liveDoc.sha256 = oldDigest
            }
            if let newStoredName, !repo.referencesStoredFile(newStoredName) {
                store.delete(storedFileName: newStoredName)
            }
            throw RepositoryError.invalidInput("解锁后的文件保存失败，请检查手机剩余空间后重试")
        }
        Persistence.afterCommit(context) {
            if !ArchiveRepository(context: context, store: store).referencesStoredFile(oldStored) {
                store.delete(storedFileName: oldStored)
            }
        }
        return UnlockedPDFPayload(data: unlocked, replacedOriginal: true)
    }

    /// 输入密码解锁加密 PDF：校验通过后替换为明文 PDF 原件（若明文与库中其他单据同哈希则仅在内存中识别），再继续本机识别
    static func unlockAndRecognize(
        _ doc: MedicalDocument,
        password: String,
        store: DocumentStore = DocumentStore(),
        context: ModelContext,
        onResult: @escaping (Bool, String?) -> Void,
        onFinish: (() -> Void)? = nil,
        onReady: @escaping (MedicalDocument) -> Void
    ) {
        Task { @MainActor in
            do {
                let payload = try await unlockStoredPDF(doc, password: password, store: store, context: context)
                guard !doc.isDeleted else {
                    onResult(false, "单据已被删除")
                    return
                }
                onResult(true, nil)
                recognizeExisting(
                    doc, context: context, store: store,
                    payloadOverride: payload.replacedOriginal ? nil : payload.data,
                    onFinish: onFinish, onReady: onReady
                )
            } catch {
                onResult(false, error.localizedDescription)
            }
        }
    }

    /// 锁屏加密（NSFileProtectionComplete）期间无法读取沙盒原件：延迟识别而不是误报失败，解锁后自动续跑
    static func shouldDeferForProtectedData(payloadOverride: Data?, isProtectedDataAvailable: Bool) -> Bool {
        payloadOverride == nil && !isProtectedDataAvailable
    }

    static func recognizeExisting(
        _ doc: MedicalDocument,
        context: ModelContext,
        store: DocumentStore = DocumentStore(),
        payloadOverride: Data? = nil,
        onFinish: (() -> Void)? = nil,
        onReady: ((MedicalDocument) -> Void)? = nil,
        ocrRunner: (@Sendable (Data, String) async throws -> (text: String, engine: String, candidates: [ParsedCandidate]))? = nil
    ) {
        guard inFlight.insert(doc.id).inserted else { onFinish?(); return }
        let id = doc.id
        func deferForLock() {
            inFlight.remove(id)
            guard !doc.isDeleted else { onFinish?(); return }
            let resetPending = {
                doc.isReady = false
                doc.recognitionError = nil
                if doc.ocrEngine == "failed" { doc.ocrEngine = "none" }
            }
            if UIApplication.shared.isProtectedDataAvailable {
                _ = Persistence.update(context, resetPending)
            } else {
                resetPending()
            }
            onFinish?()
        }
        func fail(_ message: String) {
            // 启动前失败（如原件缺失）也必须释放 inFlight，否则本次会话内无法手动重试；任务内 defer 重复 remove 为安全空操作
            inFlight.remove(id)
            guard !doc.isDeleted else { onFinish?(); return }
            _ = Persistence.update(context) {
                doc.isReady = false
                doc.ocrEngine = "failed"
                doc.recognitionError = message
            }
            onFinish?()
        }
        if shouldDeferForProtectedData(
            payloadOverride: payloadOverride,
            isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
        ) {
            deferForLock()
            return
        }
        let storedFileName = doc.storedFileName
        guard !doc.isDeleted, payloadOverride != nil || FileManager.default.fileExists(atPath: store.url(for: storedFileName).path) else {
            fail("无法读取原件。请检查文件是否可用或重新导入原件后重试。")
            return
        }
        guard Persistence.update(context, {
            doc.recognitionError = nil
            doc.isReady = false
        }) else {
            fail("暂时无法开始识别（存储写入未完成），可稍后重试")
            return
        }
        let mime = doc.mimeType
        Task { @MainActor in
            let bgTask = BackgroundTaskGuard(name: "MedArchiveOCR")
            defer {
                bgTask.end()
                inFlight.remove(id)
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    // 批量导入/恢复时最多并发 2 个 OCR，防止 20 张高清图同时推理导致内存峰值 OOM
                    await OCRConcurrencyLimiter.shared.acquire()
                    defer { Task { await OCRConcurrencyLimiter.shared.release() } }
                    try Task.checkCancellation()
                    // 原件读盘也放在闸门之后，避免批量恢复时所有排队任务先把文件同时读入内存
                    let payload: Data
                    if let payloadOverride {
                        payload = payloadOverride
                    } else if let sessionPlain = UnlockedPDFSessionStore.data(for: id) {
                        payload = sessionPlain
                    } else {
                        do {
                            payload = try Data(contentsOf: store.url(for: storedFileName))
                        } catch let nsError as NSError {
                            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError {
                                throw RecognitionFailure.protectedDataUnavailable
                            }
                            throw RecognitionFailure.originalMissing
                        }
                    }
                    let text: String
                    let engine: String
                    let candidates: [ParsedCandidate]
                    if let ocrRunner {
                        let out = try await ocrRunner(payload, mime)
                        text = out.text
                        engine = out.engine
                        candidates = out.candidates
                    } else {
                        let r = try await OCRService().recognize(data: payload, mimeType: mime)
                        text = r.text
                        engine = r.engine
                        candidates = MedicalTextParser().parse(text: r.text)
                    }
                    try Task.checkCancellation()
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RecognitionFailure.noText
                    }
                    return (text, engine, candidates)
                }.value
                // 识别期间单据可能已被用户删除：检查 isDeleted 并按 id 重查，绝不把已删单据写回或触发 SwiftData 访问崩溃
                guard !doc.isDeleted,
                      let liveDoc = try context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first else {
                    onFinish?()
                    return
                }
                if !UIApplication.shared.isProtectedDataAvailable {
                    deferForLock()
                    return
                }
                try Persistence.transaction(context) {
                    liveDoc.ocrText = result.0
                    liveDoc.ocrEngine = result.1
                    liveDoc.isReady = true
                    liveDoc.recognitionError = nil
                    try ArchiveRepository(context: context).applyOCRWritebackCandidates(result.2, on: liveDoc)
                }
                onFinish?()
                onReady?(liveDoc)
            } catch RecognitionFailure.protectedDataUnavailable {
                deferForLock()
            } catch is CancellationError {
                onFinish?()
            } catch OCRServiceError.encryptedPDF {
                fail(OCRServiceError.encryptedPDF.errorDescription ?? "这份 PDF 设有打开密码，请输入密码解锁")
            } catch {
                if shouldDeferForProtectedData(
                    payloadOverride: payloadOverride,
                    isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
                ) {
                    deferForLock()
                    return
                }
                guard !doc.isDeleted else { onFinish?(); return }
                fail("识别未完成：\(error.localizedDescription)。可以重试或查看原件后手动补录。")
            }
        }
    }
}

/// 全局 OCR 并发闸门：限制同时运行的 Vision 推理数量，平摊批量导入时的内存峰值。
private actor OCRConcurrencyLimiter {
    static let shared = OCRConcurrencyLimiter(limit: 2)
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

private enum RecognitionFailure: Error, LocalizedError {
    case noText, originalMissing, protectedDataUnavailable
    var errorDescription: String? {
        switch self {
        case .noText: "未识别到文字，请使用清晰的报告照片或包含文字的 PDF"
        case .originalMissing: "无法读取原件。请检查文件是否可用或重新导入原件后重试。"
        case .protectedDataUnavailable: "手机处于锁屏加密状态，解锁后将自动继续识别"
        }
    }
}

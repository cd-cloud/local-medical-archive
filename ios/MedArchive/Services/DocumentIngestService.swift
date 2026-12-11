import Foundation
import SwiftData

/// 统一的单据入库与本机识别入口:供收件箱、首页快捷拍照、微信分享投递箱共用。
@MainActor
enum DocumentIngestService {
    private static var inFlight = Set<UUID>()

    static func importAndRecognize(
        data: Data,
        name: String,
        mime: String,
        member: FamilyMember,
        encounter: Encounter? = nil,
        context: ModelContext,
        onStart: (() -> Void)? = nil,
        onFinish: (() -> Void)? = nil,
        onIngested: ((MedicalDocument) -> Void)? = nil,
        onReady: @escaping (MedicalDocument) -> Void,
        onError: @escaping (String) -> Void
    ) {
        let repo = ArchiveRepository(context: context)
        do {
            let doc = try repo.ingest(data: data, originalFileName: name, mimeType: mime, member: member)
            if let encounter {
                doc.encounter = encounter
                if doc.documentDate == nil { doc.documentDate = encounter.encounterDate }
                if doc.hospital == nil { doc.hospital = encounter.hospital }
                try Persistence.commit(context)
            }
            onIngested?(doc)
            onStart?()
            recognizeExisting(doc, context: context, onFinish: onFinish, onReady: onReady)
        } catch RepositoryError.duplicateDocument {
            onError("相同内容的原件已存在，已跳过")
        } catch {
            onError(error.localizedDescription)
        }
    }

    /// Resume interrupted work once; failed documents wait for an explicit retry.
    static func resumePending(context: ModelContext) {
        do {
            let documents = try context.fetch(FetchDescriptor<MedicalDocument>())
            let oldFailures = documents.filter { $0.ocrEngine == "failed" && $0.recognitionError == nil }
            for doc in oldFailures {
                doc.isReady = false
                doc.recognitionError = "上次识别未完成，可重新识别或查看原件后手动补录。"
            }
            if !oldFailures.isEmpty { try Persistence.commit(context) }
            for doc in documents where !doc.isReady && doc.recognitionError == nil {
                recognizeExisting(doc, context: context)
            }
        } catch { PersistenceErrors.shared.message = error.localizedDescription }
    }

    static func isEncryptedPDF(_ doc: MedicalDocument) -> Bool {
        guard doc.mimeType == "application/pdf",
              let data = DocumentStore().data(for: doc.storedFileName) else { return false }
        return OCRService.isLockedPDF(data: data)
    }

    /// 输入密码解锁加密 PDF：校验通过后替换为明文 PDF 原件（若明文与库中其他单据同哈希则仅在内存中识别），再继续本机识别
    static func unlockAndRecognize(
        _ doc: MedicalDocument,
        password: String,
        context: ModelContext,
        onResult: @escaping (Bool, String?) -> Void,
        onReady: @escaping (MedicalDocument) -> Void
    ) {
        let id = doc.id
        let stored = doc.storedFileName
        Task { @MainActor in
            let unlocked = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let data = DocumentStore().data(for: stored) else { return nil }
                return OCRService.unlockPDF(data: data, password: password)
            }.value
            guard !doc.isDeleted,
                  let liveDoc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first else {
                onResult(false, "单据已被删除")
                return
            }
            guard let unlocked else {
                onResult(false, "密码不正确或无法解密，请核对后重试")
                return
            }
            let store = DocumentStore()
            let repo = ArchiveRepository(context: context)
            let digest = store.sha256(of: unlocked)
            if repo.findDocumentBySHA256(digest) == nil {
                let guardState = ContextChangeGuard(context)
                do {
                    let oldDigest = liveDoc.sha256
                    let oldStored = liveDoc.storedFileName
                    let saved = try store.save(data: unlocked, originalFileName: liveDoc.originalFileName)
                    liveDoc.storedFileName = saved.storedFileName
                    liveDoc.sha256 = saved.sha256
                    try Persistence.commit(context)
                    if oldDigest != saved.sha256, repo.findDocumentBySHA256(oldDigest) == nil {
                        store.delete(storedFileName: oldStored)
                    }
                    onResult(true, nil)
                    recognizeExisting(liveDoc, context: context, onReady: onReady)
                    return
                } catch {
                    guardState.undo(on: context)
                }
            }
            // 明文与另一份已有单据同哈希时保留原文件引用，直接用解密后的数据完成识别
            onResult(true, nil)
            recognizeExisting(liveDoc, context: context, payloadOverride: unlocked, onReady: onReady)
        }
    }

    static func recognizeExisting(
        _ doc: MedicalDocument,
        context: ModelContext,
        payloadOverride: Data? = nil,
        onFinish: (() -> Void)? = nil,
        onReady: ((MedicalDocument) -> Void)? = nil
    ) {
        guard inFlight.insert(doc.id).inserted else { onFinish?(); return }
        let id = doc.id
        func fail(_ message: String) {
            // 启动前失败（如原件缺失）也必须释放 inFlight，否则本次会话内无法手动重试；任务内 defer 重复 remove 为安全空操作
            inFlight.remove(id)
            guard !doc.isDeleted else { onFinish?(); return }
            doc.isReady = false
            doc.ocrEngine = "failed"
            doc.recognitionError = message
            _ = Persistence.save(context)
            onFinish?()
        }
        let storedFileName = doc.storedFileName
        guard !doc.isDeleted, payloadOverride != nil || FileManager.default.fileExists(atPath: DocumentStore().url(for: storedFileName).path) else {
            fail("无法读取原件。请检查文件是否可用或重新导入原件后重试。")
            return
        }
        doc.recognitionError = nil
        doc.isReady = false
        guard Persistence.save(context) else { inFlight.remove(id); onFinish?(); return }
        let mime = doc.mimeType
        Task { @MainActor in
            defer { inFlight.remove(id) }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    // 批量导入/恢复时最多并发 2 个 OCR，防止 20 张高清图同时推理导致内存峰值 OOM
                    await OCRConcurrencyLimiter.shared.acquire()
                    defer { Task { await OCRConcurrencyLimiter.shared.release() } }
                    try Task.checkCancellation()
                    // 原件读盘也放在闸门之后，避免批量恢复时所有排队任务先把文件同时读入内存
                    guard let payload = payloadOverride ?? DocumentStore().data(for: storedFileName) else {
                        throw RecognitionFailure.originalMissing
                    }
                    let (text, engine) = try await OCRService().recognize(data: payload, mimeType: mime)
                    try Task.checkCancellation()
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RecognitionFailure.noText
                    }
                    return (text, engine, MedicalTextParser().parse(text: text))
                }.value
                // 识别期间单据可能已被用户删除：检查 isDeleted 并按 id 重查，绝不把已删单据写回或触发 SwiftData 访问崩溃
                guard !doc.isDeleted,
                      let liveDoc = try context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first else {
                    onFinish?()
                    return
                }
                liveDoc.ocrText = result.0
                liveDoc.ocrEngine = result.1
                liveDoc.isReady = true
                liveDoc.recognitionError = nil
                try ArchiveRepository(context: context).saveCandidates(result.2, on: liveDoc)
                onFinish?()
                onReady?(liveDoc)
            } catch is CancellationError {
                onFinish?()
            } catch {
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
    case noText, originalMissing
    var errorDescription: String? {
        switch self {
        case .noText: "未识别到文字，请使用清晰的报告照片或包含文字的 PDF"
        case .originalMissing: "无法读取原件。请检查文件是否可用或重新导入原件后重试。"
        }
    }
}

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

    static func recognizeExisting(
        _ doc: MedicalDocument,
        context: ModelContext,
        onFinish: (() -> Void)? = nil,
        onReady: ((MedicalDocument) -> Void)? = nil
    ) {
        guard inFlight.insert(doc.id).inserted else { onFinish?(); return }
        let id = doc.id
        func fail(_ message: String) {
            doc.isReady = false
            doc.ocrEngine = "failed"
            doc.recognitionError = message
            _ = Persistence.save(context)
            inFlight.remove(id)
            onFinish?()
        }
        guard let payload = DocumentStore().data(for: doc.storedFileName) else {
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
                    let (text, engine) = try await OCRService().recognize(data: payload, mimeType: mime)
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RecognitionFailure.noText
                    }
                    return (text, engine, MedicalTextParser().parse(text: text))
                }.value
                // Deletion while recognition runs must never resurrect the document.
                guard doc.modelContext != nil else { onFinish?(); return }
                doc.ocrText = result.0
                doc.ocrEngine = result.1
                doc.isReady = true
                doc.recognitionError = nil
                try ArchiveRepository(context: context).saveCandidates(result.2, on: doc)
                onFinish?()
                onReady?(doc)
            } catch {
                guard doc.modelContext != nil else { onFinish?(); return }
                fail("识别未完成：\(error.localizedDescription)。可以重试或查看原件后手动补录。")
            }
        }
    }
}

private enum RecognitionFailure: Error, LocalizedError {
    case noText
    var errorDescription: String? { "未识别到文字，请使用清晰的报告照片或包含文字的 PDF" }
}

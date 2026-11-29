import Foundation
import SwiftData

/// 统一的单据入库与本机识别入口:供收件箱、首页快捷拍照、微信分享投递箱共用。
@MainActor
enum DocumentIngestService {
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
                try? context.save()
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

    static func recognizeExisting(
        _ doc: MedicalDocument,
        context: ModelContext,
        onFinish: (() -> Void)? = nil,
        onReady: ((MedicalDocument) -> Void)? = nil
    ) {
        guard let payload = DocumentStore().data(for: doc.storedFileName) else {
            onFinish?()
            return
        }
        let mime = doc.mimeType
        let repo = ArchiveRepository(context: context)
        let service = OCRService()
        let parser = MedicalTextParser()
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (String, String, [ParsedCandidate]) in
                if let (text, engine) = try? await service.recognize(data: payload, mimeType: mime) {
                    return (text, engine, parser.parse(text: text))
                }
                return ("", "failed", [])
            }.value
            await MainActor.run {
                doc.ocrText = result.0
                doc.ocrEngine = result.1
                doc.isReady = true
                repo.saveCandidates(result.2, on: doc)
                onFinish?()
                onReady?(doc)
            }
        }
    }
}

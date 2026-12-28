import Foundation
import SwiftData

enum RepositoryError: Error, LocalizedError {
    case memberRequired
    case invalidAmount(String)
    case invalidInput(String)
    case missingValue
    case duplicateDocument

    var errorDescription: String? {
        switch self {
        case .memberRequired: "请先选择一位家庭成员"
        case .invalidAmount(let raw): "金额格式不正确:\(raw)"
        case .invalidInput(let message): message
        case .missingValue: "数值与文本结果至少需要一个"
        case .duplicateDocument: "相同内容的原件已存在"
        }
    }
}

struct DuplicateTransferImpact: Sendable, Equatable {
    let fromMemberID: UUID
    let fromMemberName: String
    let toMemberID: UUID
    let toMemberName: String
    let observationCount: Int
    let medicationCount: Int
    let expenseCount: Int
    let wasLinkedToEncounter: Bool

    var confirmationMessage: String {
        var parts: [String] = []
        if observationCount > 0 { parts.append("指标 \(observationCount) 项") }
        if medicationCount > 0 { parts.append("用药 \(medicationCount) 项") }
        if expenseCount > 0 { parts.append("费用 \(expenseCount) 笔") }
        let records = parts.isEmpty ? "仅转移这份原件" : "将一并转移" + parts.joined(separator: "、")
        let encounterNote = wasLinkedToEncounter ? "；原就诊关联将解除，需要重新关联就诊" : ""
        return "从「\(fromMemberName)」移到「\(toMemberName)」：\(records)\(encounterNote)。"
    }
}

struct OrganizeDraft: Sendable {
    var encounterID: UUID? = nil
    var date: Date?
    var hospital: String?
    var department: String?
    var kind: EncounterKind = .outpatient
    var diagnosis: String?
}

/// 单据合并撤销结果：区分成功、可重试的写盘/数据库失败与不可重试的状态失效。
enum MergeUndoResult: Sendable, Equatable {
    case success
    case retryableFailure
    case invalidState
}

/// 单据合并前快照：保存目标单据原始字段与原件字节、每个被合并源单据的字段/原件字节/关联记录，
/// 以及受影响疾病标签的原 `documentIDs`。合并提交后会清理无引用原文件，故必须在合并前捕获字节。
@MainActor
final class MergeUndoSnapshot {
    struct Fields {
        let member: FamilyMember?
        let encounter: Encounter?
        let title: String
        let kindRaw: String?
        let documentDate: Date?
        let hospital: String?
        let storedFileName: String
        let originalFileName: String
        let mimeType: String
        let sha256: String
        let ocrText: String?
        let ocrEngine: String
        let isReady: Bool
        let recognitionError: String?
        let candidatesData: Data?
        let confirmedIndices: [Int]
        let rejectedIndices: [Int]

        init(_ doc: MedicalDocument) {
            member = doc.member
            encounter = doc.encounter
            title = doc.title
            kindRaw = doc.kindRaw
            documentDate = doc.documentDate
            hospital = doc.hospital
            storedFileName = doc.storedFileName
            originalFileName = doc.originalFileName
            mimeType = doc.mimeType
            sha256 = doc.sha256
            ocrText = doc.ocrText
            ocrEngine = doc.ocrEngine
            isReady = doc.isReady
            recognitionError = doc.recognitionError
            candidatesData = doc.candidatesData
            confirmedIndices = Array(doc.confirmedIndices)
            rejectedIndices = Array(doc.rejectedIndices)
        }
    }

    struct SourceSnapshot {
        let id: UUID
        let createdAt: Date
        let fields: Fields
        let fileData: Data
        let observations: [ObservationRecord]
        let expenses: [ExpenseRecord]
        let medications: [MedicationRecord]
    }

    let store: DocumentStore
    let target: MedicalDocument
    let targetID: UUID
    let targetFields: Fields
    let targetFileData: Data
    private(set) var sources: [SourceSnapshot] = []
    private(set) var mergedStoredNames: [String] = []
    var tagOriginalDocumentIDs: [UUID: [UUID]] = [:]
    var tagsByID: [UUID: ConditionTag] = [:]
    var consumed = false

    var sourceIDs: [UUID] { sources.map(\.id) }

    init?(target: MedicalDocument, store: DocumentStore) {
        guard !target.isDeleted, target.modelContext != nil,
              let targetData = store.data(for: target.storedFileName) else { return nil }
        self.store = store
        self.target = target
        self.targetID = target.id
        self.targetFields = Fields(target)
        self.targetFileData = targetData
    }

    /// 读取合并前源单据快照（纯读）；只记录尚未记录过的受影响标签原 `documentIDs`
    func captureSource(_ source: MedicalDocument, context: ModelContext) throws -> SourceSnapshot {
        guard !source.isDeleted, let fileData = store.data(for: source.storedFileName) else {
            throw RepositoryError.invalidInput("源单据原件读取失败")
        }
        let sourceID = source.id
        let obs = try context.fetch(FetchDescriptor<ObservationRecord>(predicate: #Predicate { $0.document?.id == sourceID }))
        let exp = try context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { $0.document?.id == sourceID }))
        let med = try context.fetch(FetchDescriptor<MedicationRecord>(predicate: #Predicate { $0.document?.id == sourceID }))
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.documentIDs.contains(sourceID) {
            if tagOriginalDocumentIDs[tag.id] == nil {
                tagOriginalDocumentIDs[tag.id] = Array(tag.documentIDs)
                tagsByID[tag.id] = tag
            }
        }
        return SourceSnapshot(
            id: sourceID,
            createdAt: source.createdAt,
            fields: Fields(source),
            fileData: fileData,
            observations: obs,
            expenses: exp,
            medications: med
        )
    }

    func addMergedSource(_ source: SourceSnapshot) {
        guard !sources.contains(where: { $0.id == source.id }) else { return }
        sources.append(source)
    }

    func recordMergedFile(_ storedFileName: String) {
        guard storedFileName != targetFields.storedFileName, !mergedStoredNames.contains(storedFileName) else { return }
        mergedStoredNames.append(storedFileName)
    }
}

/// 核心业务仓库：所有公开写方法均通过 `Persistence.transaction` 自保护提交，失败自动撤回本次修改；
/// 关联派生记录按单据/就诊 ID 使用 `#Predicate` 精准查询，避免随档案增长退化为全表扫描。
@MainActor
struct ArchiveRepository {
    let context: ModelContext
    let store: DocumentStore

    init(context: ModelContext, store: DocumentStore = DocumentStore()) {
        self.context = context
        self.store = store
    }

    func observations(forDocumentID id: UUID) throws -> [ObservationRecord] {
        try context.fetch(FetchDescriptor<ObservationRecord>(predicate: #Predicate { $0.document?.id == id }))
    }

    func expenses(forDocumentID id: UUID) throws -> [ExpenseRecord] {
        try context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { $0.document?.id == id }))
    }

    func medications(forDocumentID id: UUID) throws -> [MedicationRecord] {
        try context.fetch(FetchDescriptor<MedicationRecord>(predicate: #Predicate { $0.document?.id == id }))
    }

    func observations(forEncounterID id: UUID) throws -> [ObservationRecord] {
        try context.fetch(FetchDescriptor<ObservationRecord>(predicate: #Predicate { $0.encounter?.id == id }))
    }

    func expenses(forEncounterID id: UUID) throws -> [ExpenseRecord] {
        try context.fetch(FetchDescriptor<ExpenseRecord>(predicate: #Predicate { $0.encounter?.id == id }))
    }

    func medications(forEncounterID id: UUID) throws -> [MedicationRecord] {
        try context.fetch(FetchDescriptor<MedicationRecord>(predicate: #Predicate { $0.encounter?.id == id }))
    }

    // MARK: - 字典

    func ensureSeedIndicators() throws {
        try Persistence.transaction(context) {
            let existing = try context.fetch(FetchDescriptor<IndicatorDefinition>())
            let existingNames = Set(existing.map { $0.canonicalName.lowercased() })
            for seed in IndicatorCatalog.defaults {
                let key = seed.canonical.lowercased()
                if existingNames.contains(key) {
                    // 老库升级时补全已有种子指标的新增别名与单位(不覆盖用户自建指标)
                    if let current = existing.first(where: { $0.canonicalName.lowercased() == key }) {
                        let mergedAliases = Array(Set(current.aliases + seed.aliases)).sorted()
                        let mergedUnits = Array(Set(current.commonUnits + seed.units)).sorted()
                        if mergedAliases != current.aliases { current.aliases = mergedAliases }
                        if mergedUnits != current.commonUnits { current.commonUnits = mergedUnits }
                        if current.loinc == nil, let loinc = seed.loinc { current.loinc = loinc }
                    }
                    continue
                }
                // 若该标准名已被用户合并为其他指标的别名，则补全到合并目标上，不再重新创建导致曲线再次分裂
                if let mergedTarget = existing.first(where: { $0.aliases.contains(where: { $0.lowercased() == key }) }) {
                    let mergedAliases = Array(Set(mergedTarget.aliases + seed.aliases)).sorted()
                    let mergedUnits = Array(Set(mergedTarget.commonUnits + seed.units)).sorted()
                    if mergedAliases != mergedTarget.aliases { mergedTarget.aliases = mergedAliases }
                    if mergedUnits != mergedTarget.commonUnits { mergedTarget.commonUnits = mergedUnits }
                    continue
                }
                context.insert(IndicatorDefinition(
                    categoryName: seed.category, canonicalName: seed.canonical,
                    aliases: seed.aliases, commonUnits: seed.units, loinc: seed.loinc
                ))
            }
        }
    }

    func findOrCreateIndicator(name rawName: String) throws -> IndicatorDefinition {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let folded = name.lowercased()
        if let exact = all.first(where: { $0.canonicalName.lowercased() == folded }) {
            if !exact.isActive { exact.isActive = true }
            return exact
        }
        // 完整别名优先精确命中（含用户手动合并/添加的各医院特殊叫法），再按分词模糊匹配
        if let aliasExact = all.first(where: { $0.isActive && $0.aliases.contains(where: { $0.lowercased() == folded }) }) {
            return aliasExact
        }
        let tokens = name.replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
        for ind in all where ind.isActive {
            let candidates = ([ind.canonicalName] + ind.aliases).map { $0.lowercased() }
            if tokens.contains(where: { candidates.contains($0) }) {
                return ind
            }
        }
        let created = IndicatorDefinition(categoryName: "未分类", canonicalName: name)
        context.insert(created)
        return created
    }

    /// 将重复/别名指标 source 合并进 target：迁移全部检测记录，并把 source 的名称与别名收录进 target，
    /// 以后识别到其他医院写法时会自动归入同一条趋势曲线。
    @discardableResult
    func mergeIndicator(_ source: IndicatorDefinition, into target: IndicatorDefinition) throws -> Int {
        guard source.id != target.id else { return 0 }
        let sourceID = source.id
        return try Persistence.transaction(context) {
            let observations = try context.fetch(FetchDescriptor<ObservationRecord>(
                predicate: #Predicate { $0.indicator?.id == sourceID }
            ))
            for obs in observations {
                obs.indicator = target
            }
            let moved = observations.count
            let newAliases = [source.canonicalName] + source.aliases
            let existingFolded = Set((target.aliases + [target.canonicalName]).map { $0.lowercased() })
            for alias in newAliases {
                let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !existingFolded.contains(trimmed.lowercased()) else { continue }
                target.aliases.append(trimmed)
            }
            target.aliases.sort()
            target.commonUnits = Array(Set(target.commonUnits + source.commonUnits)).sorted()
            if target.loinc == nil { target.loinc = source.loinc }
            context.delete(source)
            return moved
        }
    }

    /// 给指标添加一个其他医院的叫法；若已有同名指标存在，则自动把它合并进来并返回迁移的记录数
    @discardableResult
    func addIndicatorAlias(_ rawAlias: String, to target: IndicatorDefinition) throws -> Int {
        let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else { throw RepositoryError.invalidInput("请输入其他医院使用的指标名称") }
        let folded = alias.lowercased()
        if target.canonicalName.lowercased() == folded || target.aliases.contains(where: { $0.lowercased() == folded }) {
            throw RepositoryError.invalidInput("该名称已经是「\(target.canonicalName)」的名称或别名")
        }
        let all = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        if let existing = all.first(where: { $0.id != target.id && $0.canonicalName.lowercased() == folded }) {
            return try mergeIndicator(existing, into: target)
        }
        return try Persistence.transaction(context) {
            target.aliases.append(alias)
            target.aliases.sort()
            return 0
        }
    }

    func findOrCreateCondition(name rawName: String) throws -> ConditionTag {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = try context.fetch(FetchDescriptor<ConditionTag>())
        if let existing = all.first(where: { $0.name.lowercased() == name.lowercased() }) {
            existing.isActive = true
            return existing
        }
        let tag = ConditionTag(name: name)
        context.insert(tag)
        return tag
    }

    // MARK: - 原件入库

    func findDocumentBySHA256(_ digest: String) -> MedicalDocument? {
        let descriptor = FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.sha256 == digest })
        return (try? context.fetch(descriptor))?.first
    }

    /// 按物理存储文件名做引用计数（比按 sha256 字段计数更准确：内容寻址文件名与文件一一对应）
    func referencesStoredFile(_ storedName: String) -> Bool {
        let target = storedName
        return ((try? context.fetchCount(FetchDescriptor<MedicalDocument>(
            predicate: #Predicate { $0.storedFileName == target }
        ))) ?? 0) > 0
    }

    func ingest(data: Data, originalFileName: String, mimeType: String, member: FamilyMember) throws -> MedicalDocument {
        let (storedName, digest) = try store.save(data: data, originalFileName: originalFileName)
        if findDocumentBySHA256(digest) != nil {
            throw RepositoryError.duplicateDocument
        }
        let title = (originalFileName as NSString).deletingPathExtension
        let doc = MedicalDocument(
            member: member, title: title, storedFileName: storedName,
            originalFileName: originalFileName, mimeType: mimeType, sha256: digest
        )
        do {
            return try Persistence.transaction(context) {
                context.insert(doc)
                return doc
            }
        } catch {
            if !referencesStoredFile(storedName) {
                store.delete(storedFileName: storedName)
            }
            throw error
        }
    }

    /// 删除单据：未归档（未关联就诊）的指标/费用/用药一并删除，避免失去单据来源后成为按成员过滤的孤儿记录；
    /// 已归档到就诊的记录保留，仅解除与已删单据的关联。
    func deleteDocument(_ doc: MedicalDocument) throws {
        let stored = doc.storedFileName
        let docID = doc.id
        try Persistence.transaction(context) {
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.documentIDs.contains(docID) {
                tag.documentIDs.removeAll { $0 == docID }
            }
            for obs in try observations(forDocumentID: docID) {
                if obs.encounter == nil { context.delete(obs) } else { obs.document = nil }
            }
            for exp in try expenses(forDocumentID: docID) {
                if exp.encounter == nil { context.delete(exp) } else { exp.document = nil }
            }
            for med in try medications(forDocumentID: docID) {
                if med.encounter == nil { context.delete(med) } else { med.document = nil }
            }
            context.delete(doc)
        }
        let store = self.store
        Persistence.afterCommit(context) {
            if !ArchiveRepository(context: context, store: store).referencesStoredFile(stored) {
                store.delete(storedFileName: stored)
            }
        }
    }

    /// UI 删除单据的安全变体：只清除「未确认且非用户手输」的未关联 OCR 草稿记录；
    /// 用户已确认或手动补录的指标/费用/用药一律保留（解绑 document、回填费用 member 归属避免隐形孤儿）。
    func deleteDocumentKeepingConfirmed(_ doc: MedicalDocument) throws {
        let stored = doc.storedFileName
        let docID = doc.id
        let owner = doc.member
        try Persistence.transaction(context) {
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.documentIDs.contains(docID) {
                tag.documentIDs.removeAll { $0 == docID }
            }
            for obs in try observations(forDocumentID: docID) {
                if obs.encounter == nil && !obs.isConfirmed && !ObservationValueParser.isUserAssertedProvider(obs.sourceType) {
                    context.delete(obs)
                } else {
                    obs.document = nil
                }
            }
            for exp in try expenses(forDocumentID: docID) {
                if exp.member == nil { exp.member = exp.encounter?.member ?? owner }
                if exp.encounter == nil && !exp.isConfirmed && !ObservationValueParser.isUserAssertedProvider(exp.sourceType) {
                    context.delete(exp)
                } else {
                    exp.document = nil
                }
            }
            for med in try medications(forDocumentID: docID) {
                if med.encounter == nil && !med.isConfirmed && !ObservationValueParser.isUserAssertedProvider(med.sourceType) {
                    context.delete(med)
                } else {
                    med.document = nil
                }
            }
            context.delete(doc)
        }
        let store = self.store
        Persistence.afterCommit(context) {
            if !ArchiveRepository(context: context, store: store).referencesStoredFile(stored) {
                store.delete(storedFileName: stored)
            }
        }
    }

    /// 将 source 单据并入 target（用于同一份多页报告）：原件按页合成 PDF，OCR 原文、候选与已确认的识别记录一并迁移
    func mergeDocument(_ source: MedicalDocument, into target: MedicalDocument) throws {
        guard source.id != target.id else { return }
        try validateMergeCompatibility(source: source, target: target)
        let mergedData: Data
        do {
            guard let targetData = store.data(for: target.storedFileName),
                  let sourceData = store.data(for: source.storedFileName) else {
                throw ScannedPDFAssembler.AssemblyError.invalidPayload
            }
            mergedData = try ScannedPDFAssembler.combineDocumentsThrowing([
                (targetData, target.mimeType),
                (sourceData, source.mimeType)
            ])
        } catch let error as ScannedPDFAssembler.AssemblyError {
            throw RepositoryError.invalidInput(error.localizedDescription)
        }

        let mergedFileName = Self.mergedPDFFileName(for: target)
        let (newStoredName, newDigest) = try store.save(data: mergedData, originalFileName: mergedFileName)
        if let existing = findDocumentBySHA256(newDigest), existing.id != target.id, existing.id != source.id {
            // newStoredName 是按 newDigest 内容寻址的规范文件名，已归属 existing；撞重只报错，绝不删已有单据原件
            throw RepositoryError.duplicateDocument
        }

        let oldTargetDigest = target.sha256
        let oldTargetStored = target.storedFileName
        let oldTargetMime = target.mimeType
        let oldTargetOriginalName = target.originalFileName
        let sourceStored = source.storedFileName

        do {
            try Persistence.transaction(context) {
                try applyMergedSourceInCurrentTransaction(
                    source,
                    into: target,
                    mergedStoredName: newStoredName,
                    mergedDigest: newDigest,
                    mergedFileName: mergedFileName
                )
            }
        } catch {
            if !target.isDeleted {
                target.storedFileName = oldTargetStored
                target.sha256 = oldTargetDigest
                target.mimeType = oldTargetMime
                target.originalFileName = oldTargetOriginalName
            }
            if findDocumentBySHA256(newDigest) == nil {
                store.delete(storedFileName: newStoredName)
            }
            throw error
        }

        let store = self.store
        Persistence.afterCommit(context) {
            let repo = ArchiveRepository(context: context, store: store)
            if !repo.referencesStoredFile(sourceStored) {
                store.delete(storedFileName: sourceStored)
            }
            if !repo.referencesStoredFile(oldTargetStored) {
                store.delete(storedFileName: oldTargetStored)
            }
        }
    }

    /// 全有或全无原子合并：事务外完成原件读取、关联/标签快照捕获与整份 PDF 拼页并写盘，
    /// 随后在单个 `Persistence.transaction` 内依次应用全部源合并并一次性提交；任一步失败整体回滚，
    /// 物理旧文件仅在提交成功后经引用计数检查清理，本次新写合并文件在未提交时按无引用补偿删除。
    /// - Parameters:
    ///   - beforeCaptureSourceHook: 测试注入点，准备第 `index` 个源（0 起）撤销快照前调用，抛错即零写入中止。
    ///   - beforeCommitHook: 测试注入点，事务内每应用完第 `index` 个源（0 起）后调用，抛错即整笔事务回滚。
    ///   - fileSaveHook: 测试注入点，替代合并 PDF 的 `store.save` 写盘调用。
    func mergeDocumentsAtomically(
        sources: [MedicalDocument],
        into target: MedicalDocument,
        beforeCaptureSourceHook: ((Int) throws -> Void)? = nil,
        beforeCommitHook: ((Int) throws -> Void)? = nil,
        fileSaveHook: ((Data, String) throws -> (storedFileName: String, sha256: String))? = nil
    ) throws -> (mergedStoredName: String, undoSnapshot: MergeUndoSnapshot) {
        guard !sources.isEmpty else {
            throw RepositoryError.invalidInput("至少需要一张源单据参与合并")
        }
        guard !target.isDeleted, target.modelContext != nil else {
            throw RepositoryError.invalidInput("目标单据已被删除或不存在")
        }
        var seenIDs = Set<UUID>([target.id])
        for source in sources {
            guard !source.isDeleted, source.modelContext != nil else {
                throw RepositoryError.invalidInput("所选单据已被删除或不存在")
            }
            guard source.id != target.id, seenIDs.insert(source.id).inserted else {
                throw RepositoryError.invalidInput("所选单据包含重复页或目标本身")
            }
            try validateMergeCompatibility(source: source, target: target)
        }

        var payloads: [(data: Data, mimeType: String)] = []
        do {
            guard let targetData = store.data(for: target.storedFileName), !targetData.isEmpty else {
                throw ScannedPDFAssembler.AssemblyError.invalidPayload
            }
            payloads.append((targetData, target.mimeType))
            for source in sources {
                guard let sourceData = store.data(for: source.storedFileName), !sourceData.isEmpty else {
                    throw ScannedPDFAssembler.AssemblyError.invalidPayload
                }
                payloads.append((sourceData, source.mimeType))
            }
            guard let undoSnapshot = MergeUndoSnapshot(target: target, store: store) else {
                throw RepositoryError.invalidInput("合并前撤销快照创建失败")
            }
            for (index, source) in sources.enumerated() {
                try beforeCaptureSourceHook?(index)
                let captured = try undoSnapshot.captureSource(source, context: context)
                undoSnapshot.addMergedSource(captured)
            }

            let mergedData: Data
            do {
                mergedData = try ScannedPDFAssembler.combineDocumentsThrowing(payloads)
            } catch let error as ScannedPDFAssembler.AssemblyError {
                throw RepositoryError.invalidInput(error.localizedDescription)
            }

            let mergedFileName = Self.mergedPDFFileName(for: target)
            let expectedDigest = store.sha256(of: mergedData)
            let expectedExt = (mergedFileName as NSString).pathExtension.lowercased()
            let expectedStoredName = expectedExt.isEmpty ? "\(expectedDigest).bin" : "\(expectedDigest).\(expectedExt)"
            let existedBeforeSave = FileManager.default.fileExists(atPath: store.url(for: expectedStoredName).path)

            let saved: (storedFileName: String, sha256: String)
            if let fileSaveHook {
                saved = try fileSaveHook(mergedData, mergedFileName)
            } else {
                saved = try store.save(data: mergedData, originalFileName: mergedFileName)
            }
            let newStoredName = saved.storedFileName
            let newDigest = saved.sha256

            do {
                if let existing = findDocumentBySHA256(newDigest), existing.id != target.id,
                   !sources.contains(where: { $0.id == existing.id }) {
                    throw RepositoryError.duplicateDocument
                }

                let oldTargetStored = target.storedFileName
                let sourceStoredNames = sources.map(\.storedFileName)
                try Persistence.transaction(context) {
                    for (index, source) in sources.enumerated() {
                        try applyMergedSourceInCurrentTransaction(
                            source,
                            into: target,
                            mergedStoredName: newStoredName,
                            mergedDigest: newDigest,
                            mergedFileName: mergedFileName
                        )
                        try beforeCommitHook?(index)
                    }
                    let store = self.store
                    Persistence.afterCommit(context) {
                        let repo = ArchiveRepository(context: context, store: store)
                        for name in Set([oldTargetStored] + sourceStoredNames) where !repo.referencesStoredFile(name) {
                            store.delete(storedFileName: name)
                        }
                    }
                }
            } catch {
                var isDuplicate = false
                if let repoError = error as? RepositoryError, case .duplicateDocument = repoError {
                    isDuplicate = true
                }
                if !isDuplicate && !existedBeforeSave {
                    let checkRepo = ArchiveRepository(context: context, store: store)
                    if !checkRepo.referencesStoredFile(newStoredName) {
                        store.delete(storedFileName: newStoredName)
                    }
                }
                throw error
            }

            undoSnapshot.recordMergedFile(newStoredName)
            return (newStoredName, undoSnapshot)
        } catch let error as ScannedPDFAssembler.AssemblyError {
            throw RepositoryError.invalidInput(error.localizedDescription)
        }
    }

    private func validateMergeCompatibility(source: MedicalDocument, target: MedicalDocument) throws {
        if let sm = source.member, let tm = target.member, sm.id != tm.id {
            throw RepositoryError.invalidInput("不同家庭成员的单据不能合并")
        }
        if source.encounter?.id != target.encounter?.id {
            throw RepositoryError.invalidInput("两张单据的就诊归属不同（含一张已归档、一张待整理），请先统一归属后再合并")
        }
    }

    private static func mergedPDFFileName(for target: MedicalDocument) -> String {
        let baseName = (target.originalFileName as NSString).deletingPathExtension
        return (baseName.isEmpty ? "合并单据" : baseName) + ".pdf"
    }

    /// 事务内把单个源单据的字段/候选/关联记录合并进 target 并删除源记录；调用方负责外层事务与合并文件写盘。
    private func applyMergedSourceInCurrentTransaction(
        _ source: MedicalDocument,
        into target: MedicalDocument,
        mergedStoredName: String,
        mergedDigest: String,
        mergedFileName: String
    ) throws {
        let sourceID = source.id
        let targetSnapshot = Self.decodeSnapshot(of: target)
        let sourceSnapshot = Self.decodeSnapshot(of: source)
        try targetSnapshot.applyRepairIfNeeded(to: target)
        try sourceSnapshot.applyRepairIfNeeded(to: source)
        target.storedFileName = mergedStoredName
        target.sha256 = mergedDigest
        target.mimeType = "application/pdf"
        target.originalFileName = mergedFileName

        let tText = target.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sText = source.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !sText.isEmpty {
            target.ocrText = tText.isEmpty ? sText : "\(tText)\n\n\(sText)"
        }
        if source.isReady { target.isReady = true }
        if target.ocrEngine == "none" || target.ocrEngine == "failed" { target.ocrEngine = source.ocrEngine }
        target.recognitionError = nil

        // 候选合并：相同指纹（如两页相同的医院/日期）只保留一行并继承确认/忽略状态，其余候选依序追加
        let tList = targetSnapshot.items
        let sList = sourceSnapshot.items
        var mergedList = tList
        var confirmed = target.confirmedIndices
        var rejected = target.rejectedIndices
        var seenConfirmed = Set(confirmed.compactMap { tList.indices.contains($0) ? tList[$0].fingerprint : nil })
        var seenRejected = Set(rejected.compactMap { tList.indices.contains($0) ? tList[$0].fingerprint : nil })
        var indexByFingerprint: [String: Int] = [:]
        var obsIndexByDedupKey: [String: Int] = [:]
        let singletonKinds: Set<CandidateKind> = [.date, .hospital, .documentType]
        var activeSingletonKinds = Set<CandidateKind>()
        for (i, cand) in tList.enumerated() {
            if indexByFingerprint[cand.fingerprint] == nil {
                indexByFingerprint[cand.fingerprint] = i
            }
            if let obsKey = cand.observationDedupKey, obsIndexByDedupKey[obsKey] == nil {
                obsIndexByDedupKey[obsKey] = i
            }
            if !rejected.contains(i) && singletonKinds.contains(cand.kind) {
                activeSingletonKinds.insert(cand.kind)
            }
        }

        for (idx, cand) in sList.enumerated() {
            let fp = cand.fingerprint
            let isSourceConfirmed = source.confirmedIndices.contains(idx)
            let isSourceRejected = source.rejectedIndices.contains(idx)
            if let existingIdx = indexByFingerprint[fp] {
                if isSourceConfirmed && !rejected.contains(existingIdx) {
                    if !confirmed.contains(existingIdx) { confirmed.append(existingIdx) }
                } else if isSourceRejected && !confirmed.contains(existingIdx) && !rejected.contains(existingIdx) {
                    rejected.append(existingIdx)
                }
                continue
            }
            // 重叠截图合并：同指标同结果同单位只保留一条，并把另一侧更完整的参考范围/异常标记补齐进来
            if let obsKey = cand.observationDedupKey, let existingIdx = obsIndexByDedupKey[obsKey] {
                if mergedList[existingIdx].referenceLow == nil { mergedList[existingIdx].referenceLow = cand.referenceLow }
                if mergedList[existingIdx].referenceHigh == nil { mergedList[existingIdx].referenceHigh = cand.referenceHigh }
                if mergedList[existingIdx].referenceText == nil { mergedList[existingIdx].referenceText = cand.referenceText }
                if mergedList[existingIdx].flag == nil { mergedList[existingIdx].flag = cand.flag }
                if mergedList[existingIdx].loinc == nil { mergedList[existingIdx].loinc = cand.loinc }
                let mergedFP = mergedList[existingIdx].fingerprint
                indexByFingerprint[mergedFP] = existingIdx
                if isSourceConfirmed && !rejected.contains(existingIdx) {
                    if !confirmed.contains(existingIdx) { confirmed.append(existingIdx) }
                    seenConfirmed.insert(mergedFP)
                } else if isSourceRejected && !confirmed.contains(existingIdx) && !rejected.contains(existingIdx) {
                    rejected.append(existingIdx)
                    seenRejected.insert(mergedFP)
                }
                continue
            }
            // 日期、医院、单据类型属于单据级单值字段：以第一张的有效候选为准，不并列第二行导致确认时静默覆盖
            if singletonKinds.contains(cand.kind) && activeSingletonKinds.contains(cand.kind) && !isSourceRejected {
                continue
            }
            let newIdx = mergedList.count
            mergedList.append(cand)
            indexByFingerprint[fp] = newIdx
            if let obsKey = cand.observationDedupKey { obsIndexByDedupKey[obsKey] = newIdx }
            if singletonKinds.contains(cand.kind) && !isSourceRejected {
                activeSingletonKinds.insert(cand.kind)
            }
            if isSourceConfirmed && !seenRejected.contains(fp) {
                confirmed.append(newIdx)
                seenConfirmed.insert(fp)
            } else if isSourceRejected && !seenConfirmed.contains(fp) {
                rejected.append(newIdx)
                seenRejected.insert(fp)
            }
        }
        target.candidatesData = try JSONEncoder().encode(mergedList)
        target.confirmedIndices = confirmed.sorted()
        target.rejectedIndices = rejected.sorted()

        if target.member == nil { target.member = source.member }
        if target.encounter == nil { target.encounter = source.encounter }
        if target.documentDate == nil { target.documentDate = source.documentDate }
        if target.hospital == nil { target.hospital = source.hospital }

        for obs in try observations(forDocumentID: sourceID) { obs.document = target }
        for exp in try expenses(forDocumentID: sourceID) { exp.document = target }
        for med in try medications(forDocumentID: sourceID) { med.document = target }
        let tags = try context.fetch(FetchDescriptor<ConditionTag>())
        for tag in tags where tag.documentIDs.contains(sourceID) {
            tag.documentIDs.removeAll { $0 == sourceID }
            if !tag.documentIDs.contains(target.id) { tag.documentIDs.append(target.id) }
        }

        context.delete(source)
    }

    /// 撤销单据合并：单事务恢复目标单据合并前字段与原件、按原 UUID 重建源单据并指回被迁移的指标/费用/用药与标签；
    /// 物理合并文件仅在最外层提交成功后且无其它单据引用时才删除。快照只可消费一次；目标已删或源 UUID 已存在时安全返回 false。
    @discardableResult
    func undoDocumentMerge(_ snapshot: MergeUndoSnapshot) -> Bool {
        undoDocumentMergeDetailed(snapshot) == .success
    }

    /// 带详细结果的撤销：写盘或数据库保存失败（不触发 `PersistenceErrors` 全局弹窗）时回滚数据库，
    /// 并补偿删除本次新写且无其它单据引用的物理文件（绝不误删原本已存在或被共享的文件），快照保持未消费可重试；
    /// `consumed` 仅在事务提交成功后置位。`fileSaveHook` 供测试注入写盘失败。
    func undoDocumentMergeDetailed(
        _ snapshot: MergeUndoSnapshot,
        fileSaveHook: ((Data, String) throws -> (storedFileName: String, sha256: String))? = nil
    ) -> MergeUndoResult {
        guard !snapshot.consumed, !snapshot.sources.isEmpty else { return .invalidState }
        let target = snapshot.target
        guard !target.isDeleted, let targetContext = target.modelContext else { return .invalidState }
        if targetContext.hasChanges {
            do {
                try targetContext.save()
            } catch {
                return .retryableFailure
            }
        }

        for s in snapshot.sources {
            let sid = s.id
            let existing: [MedicalDocument]
            do {
                existing = try targetContext.fetch(FetchDescriptor<MedicalDocument>(
                    predicate: #Predicate { $0.id == sid }
                ))
            } catch {
                return .retryableFailure
            }
            if existing.contains(where: { !$0.isDeleted && $0.modelContext != nil }) {
                return .invalidState
            }
        }

        let store = snapshot.store
        let filesToRestore: [(data: Data, originalFileName: String)] =
            [(snapshot.targetFileData, snapshot.targetFields.originalFileName)]
            + snapshot.sources.map { ($0.fileData, $0.fields.originalFileName) }
        let existedBefore: [Bool] = filesToRestore.map { item in
            let digest = store.sha256(of: item.data)
            let ext = (item.originalFileName as NSString).pathExtension.lowercased()
            let canonicalName = ext.isEmpty ? "\(digest).bin" : "\(digest).\(ext)"
            return FileManager.default.fileExists(atPath: store.url(for: canonicalName).path)
        }
        var newlyWrittenFiles: [String] = []
        let preUndoTargetStoredName = target.storedFileName
        let mergedCandidatesToClean = Array(Set(snapshot.mergedStoredNames + [preUndoTargetStoredName]))

        do {
            try Persistence.transaction(targetContext) {
                var savedFiles: [(storedFileName: String, sha256: String)] = []
                for (index, item) in filesToRestore.enumerated() {
                    let saved: (storedFileName: String, sha256: String)
                    if let fileSaveHook {
                        saved = try fileSaveHook(item.data, item.originalFileName)
                    } else {
                        saved = try store.save(data: item.data, originalFileName: item.originalFileName)
                    }
                    savedFiles.append((saved.storedFileName, saved.sha256))
                    if !existedBefore[index],
                       !newlyWrittenFiles.contains(saved.storedFileName),
                       FileManager.default.fileExists(atPath: store.url(for: saved.storedFileName).path) {
                        newlyWrittenFiles.append(saved.storedFileName)
                    }
                }

                let savedTarget = savedFiles[0]
                let savedSourceFiles = Array(savedFiles.dropFirst())
                let fields = snapshot.targetFields
                target.storedFileName = savedTarget.storedFileName
                target.sha256 = savedTarget.sha256
                target.mimeType = fields.mimeType
                target.originalFileName = fields.originalFileName
                target.title = fields.title
                target.kindRaw = fields.kindRaw
                target.documentDate = fields.documentDate
                target.hospital = fields.hospital
                target.ocrText = fields.ocrText
                target.ocrEngine = fields.ocrEngine
                target.isReady = fields.isReady
                target.recognitionError = fields.recognitionError
                target.candidatesData = fields.candidatesData
                target.confirmedIndices = Array(fields.confirmedIndices)
                target.rejectedIndices = Array(fields.rejectedIndices)

                for (s, file) in zip(snapshot.sources, savedSourceFiles) {
                    let f = s.fields
                    let sourceMember: FamilyMember? = {
                        if let m = f.member, !m.isDeleted, m.modelContext != nil { return m }
                        return target.member
                    }()
                    let restored = MedicalDocument(
                        member: sourceMember,
                        title: f.title,
                        storedFileName: file.storedFileName,
                        originalFileName: f.originalFileName,
                        mimeType: f.mimeType,
                        sha256: file.sha256,
                        ocrEngine: f.ocrEngine
                    )
                    restored.id = s.id
                    restored.createdAt = s.createdAt
                    restored.kindRaw = f.kindRaw
                    restored.documentDate = f.documentDate
                    restored.hospital = f.hospital
                    restored.ocrText = f.ocrText
                    restored.isReady = f.isReady
                    restored.recognitionError = f.recognitionError
                    restored.candidatesData = f.candidatesData
                    restored.confirmedIndices = Array(f.confirmedIndices)
                    restored.rejectedIndices = Array(f.rejectedIndices)
                    if let enc = f.encounter, !enc.isDeleted, enc.modelContext != nil {
                        restored.encounter = enc
                    }
                    targetContext.insert(restored)

                    for obs in s.observations where !obs.isDeleted && obs.modelContext != nil {
                        obs.document = restored
                    }
                    for exp in s.expenses where !exp.isDeleted && exp.modelContext != nil {
                        exp.document = restored
                    }
                    for med in s.medications where !med.isDeleted && med.modelContext != nil {
                        med.document = restored
                    }
                }

                for (tagID, originalIDs) in snapshot.tagOriginalDocumentIDs {
                    if let tag = snapshot.tagsByID[tagID], !tag.isDeleted, tag.modelContext != nil {
                        tag.documentIDs = Array(originalIDs)
                    }
                }

                let protectedNames = Set(savedFiles.map(\.storedFileName))
                let namesToClean = mergedCandidatesToClean.filter { !protectedNames.contains($0) }
                Persistence.afterCommit(targetContext) {
                    let repo = ArchiveRepository(context: targetContext, store: store)
                    for name in namesToClean where !repo.referencesStoredFile(name) {
                        store.delete(storedFileName: name)
                    }
                }
            }
        } catch {
            let cleanupRepo = ArchiveRepository(context: targetContext, store: store)
            for name in newlyWrittenFiles where !cleanupRepo.referencesStoredFile(name) {
                store.delete(storedFileName: name)
            }
            return .retryableFailure
        }

        snapshot.consumed = true
        return .success
    }

    /// 删除就诊：原始单据移回待整理；单据派生的指标/费用/用药保留并解除就诊关联；
    /// 无单据来源的手工补录记录随就诊一并删除，避免成为按成员过滤后永久不可见的孤儿数据。
    func deleteEncounter(_ encounter: Encounter) throws {
        let encID = encounter.id
        try Persistence.transaction(context) {
            for doc in encounter.documents { doc.encounter = nil }
            for obs in try observations(forEncounterID: encID) {
                if obs.document != nil { obs.encounter = nil } else { context.delete(obs) }
            }
            for exp in try expenses(forEncounterID: encID) {
                if exp.document != nil { exp.encounter = nil } else { context.delete(exp) }
            }
            for med in try medications(forEncounterID: encID) {
                if med.document != nil { med.encounter = nil } else { context.delete(med) }
            }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.encounterIDs.contains(encID) {
                tag.encounterIDs.removeAll { $0 == encID }
            }
            context.delete(encounter)
        }
    }

    /// UI 删除就诊的安全变体：单据回待整理、原件保留；所有关联指标/费用/用药保留记录值与确认状态，
    /// 仅解除就诊关联（费用先回填 member 归属保证在「费用与报销」页依然可见可重新关联），绝不静默删除手工数据。
    func deleteEncounterDetachingRecords(_ encounter: Encounter) throws {
        let encID = encounter.id
        let owner = encounter.member
        try Persistence.transaction(context) {
            for doc in encounter.documents { doc.encounter = nil }
            for obs in try observations(forEncounterID: encID) {
                if obs.member == nil { obs.member = owner }
                obs.encounter = nil
            }
            for exp in try expenses(forEncounterID: encID) {
                if exp.member == nil { exp.member = exp.document?.member ?? owner }
                exp.encounter = nil
            }
            for med in try medications(forEncounterID: encID) {
                if med.member == nil { med.member = owner }
                med.encounter = nil
            }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.encounterIDs.contains(encID) {
                tag.encounterIDs.removeAll { $0 == encID }
            }
            context.delete(encounter)
        }
    }

    /// 删除家庭成员并级联清理其单据、就诊、指标、费用与用药(单一原件库中仍被引用的原件保留)
    func deleteMember(_ member: FamilyMember) throws {
        let originals = member.documents.map { ($0.sha256, $0.storedFileName) }
        try Persistence.transaction(context) {
            let encIDs = Set(member.encounters.map(\.id))
            let docIDs = Set(member.documents.map(\.id))
            let allObs = try context.fetch(FetchDescriptor<ObservationRecord>())
            for obs in allObs where obs.member?.id == member.id || obs.encounter.map({ encIDs.contains($0.id) }) == true {
                context.delete(obs)
            }
            let allExp = try context.fetch(FetchDescriptor<ExpenseRecord>())
            for exp in allExp where exp.member?.id == member.id
                || exp.encounter.map({ encIDs.contains($0.id) }) == true
                || exp.document.map({ docIDs.contains($0.id) }) == true {
                context.delete(exp)
            }
            let allMeds = try context.fetch(FetchDescriptor<MedicationRecord>())
            for med in allMeds where med.member?.id == member.id
                || med.encounter.map({ encIDs.contains($0.id) }) == true
                || med.document.map({ docIDs.contains($0.id) }) == true {
                context.delete(med)
            }
            for doc in member.documents { context.delete(doc) }
            for enc in member.encounters { context.delete(enc) }
            let memberColls = try context.fetch(FetchDescriptor<CareCollection>()).filter { $0.member?.id == member.id }
            for coll in memberColls { context.delete(coll) }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags {
                tag.encounterIDs.removeAll { encIDs.contains($0) }
                tag.documentIDs.removeAll { docIDs.contains($0) }
            }
            context.delete(member)
        }
        let store = self.store
        Persistence.afterCommit(context) {
            let repo = ArchiveRepository(context: context, store: store)
            for (_, stored) in originals where !repo.referencesStoredFile(stored) {
                store.delete(storedFileName: stored)
            }
        }
    }

    /// 将单据移回收件箱,并同步剥离其派生指标与费用的就诊关联(与 Web 端行为一致)
    func detachDocumentFromEncounter(_ doc: MedicalDocument) throws {
        let docID = doc.id
        try Persistence.transaction(context) {
            doc.encounter = nil
            for obs in try observations(forDocumentID: docID) { obs.encounter = nil }
            for exp in try expenses(forDocumentID: docID) { exp.encounter = nil }
            for med in try medications(forDocumentID: docID) { med.encounter = nil }
        }
    }

    /// 合并两个属于同一成员的就诊:将 source 下所有单据、指标、费用、用药和疾病关联转移到 target 并删除 source
    func mergeEncounter(source: Encounter, into target: Encounter) throws {
        guard source.id != target.id, source.member?.id == target.member?.id else {
            throw RepositoryError.memberRequired
        }
        let sourceID = source.id
        try Persistence.transaction(context) {
            for doc in source.documents { doc.encounter = target }
            for obs in try observations(forEncounterID: sourceID) { obs.encounter = target }
            for exp in try expenses(forEncounterID: sourceID) { exp.encounter = target }
            for med in try medications(forEncounterID: sourceID) { med.encounter = target }
            if target.examItemsText?.isEmpty != false, let srcItems = source.examItemsText, !srcItems.isEmpty {
                target.examItemsText = srcItems
            }
            if target.examPairs.isEmpty, !source.examPairs.isEmpty {
                target.examPairs = source.examPairs
            }
            let tags = try context.fetch(FetchDescriptor<ConditionTag>())
            for tag in tags where tag.encounterIDs.contains(sourceID) {
                tag.encounterIDs.removeAll { $0 == sourceID }
                if !tag.encounterIDs.contains(target.id) { tag.encounterIDs.append(target.id) }
            }
            context.delete(source)
        }
    }

    /// 将单据转到另一位家庭成员名下：派生的指标/用药/费用一并转移；原已归入看病的解除原看病关联，移入新成员的待整理
    func transferImpact(for doc: MedicalDocument, to newMember: FamilyMember) throws -> DuplicateTransferImpact {
        guard let owner = doc.member else { throw RepositoryError.invalidInput("未找到原归属成员") }
        guard !Self.isDemoMember(newMember) else { throw RepositoryError.invalidInput("演示档案仅用于体验，不能移入真实单据") }
        let obs = try observations(forDocumentID: doc.id)
        let meds = try medications(forDocumentID: doc.id)
        let exps = try expenses(forDocumentID: doc.id)
        let linked = doc.encounter != nil || obs.contains { $0.encounter != nil }
            || meds.contains { $0.encounter != nil } || exps.contains { $0.encounter != nil }
        return DuplicateTransferImpact(
            fromMemberID: owner.id, fromMemberName: owner.displayName,
            toMemberID: newMember.id, toMemberName: newMember.displayName,
            observationCount: obs.count, medicationCount: meds.count, expenseCount: exps.count,
            wasLinkedToEncounter: linked
        )
    }

    func reassignDocument(_ doc: MedicalDocument, expectedFromMemberID: UUID, to newMember: FamilyMember) throws {
        let targetID = newMember.id
        guard let liveTarget = try context.fetch(FetchDescriptor<FamilyMember>(predicate: #Predicate { $0.id == targetID })).first,
              !Self.isDemoMember(liveTarget) else {
            throw RepositoryError.invalidInput("目标家庭成员不存在或不可用，已取消转移")
        }
        guard doc.member?.id == expectedFromMemberID, expectedFromMemberID != targetID else {
            throw RepositoryError.invalidInput("原归属已发生变化，已取消转移，请重新核对")
        }
        try reassignDocument(doc, to: liveTarget)
    }

    func reassignDocument(_ doc: MedicalDocument, to newMember: FamilyMember) throws {
        guard !Self.isDemoMember(newMember) else {
            throw RepositoryError.invalidInput("演示档案仅用于体验，不能移入真实单据")
        }
        guard doc.member?.id != newMember.id else { return }
        let docID = doc.id
        try Persistence.transaction(context) {
            doc.member = newMember
            doc.encounter = nil
            for obs in try observations(forDocumentID: docID) {
                obs.member = newMember
                obs.encounter = nil
            }
            for med in try medications(forDocumentID: docID) {
                med.member = newMember
                med.encounter = nil
            }
            for exp in try expenses(forDocumentID: docID) {
                exp.encounter = nil
            }
        }
    }

    /// 将整次看病（含其下单据、指标、用药、费用）转到另一位家庭成员名下
    func reassignEncounter(_ encounter: Encounter, to newMember: FamilyMember) throws {
        guard encounter.member?.id != newMember.id else { return }
        let encID = encounter.id
        try Persistence.transaction(context) {
            encounter.member = newMember
            for doc in encounter.documents { doc.member = newMember }
            for obs in try observations(forEncounterID: encID) { obs.member = newMember }
            for med in try medications(forEncounterID: encID) { med.member = newMember }
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

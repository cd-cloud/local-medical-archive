import CryptoKit
import Foundation
import Security
import SwiftData
import UIKit

@MainActor
struct BackupService {
    let context: ModelContext
    let store: DocumentStore

    init(context: ModelContext, store: DocumentStore = DocumentStore()) {
        self.context = context
        self.store = store
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static func isoString(_ date: Date?) -> String? {
        date.map { iso.string(from: $0) }
    }
    private static func dateString(_ date: Date?) -> String? {
        date?.medicalDateString
    }
    private static let isoNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let localNaiveFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()
    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = iso.date(from: trimmed) ?? isoNoFraction.date(from: trimmed) {
            return d
        }
        // 无时区偏移的本地时间戳（如桌面端/旧工具导出的 2026-11-20T08:00:00[.000]）按本机时区解析，绝不失败兜底成今天
        let withoutFraction = trimmed.replacingOccurrences(of: #"\.\d+$"#, with: "", options: .regularExpression)
        return localNaiveFormatter.date(from: withoutFraction) ?? ArchiveRepository.parseISODate(trimmed)
    }

    // MARK: - 导出

    func exportBackup(password: String) async throws -> URL {
        guard UIApplication.shared.isProtectedDataAvailable else { throw BackupError.protectedDataUnavailable }
        let bgTask = BackgroundTaskGuard(name: "MedArchiveBackupExport")
        defer { bgTask.end() }
        let now = Self.iso.string(from: Date())
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        let encounters = try context.fetch(FetchDescriptor<Encounter>())
        let documents = try context.fetch(FetchDescriptor<MedicalDocument>())
        let conditions = try context.fetch(FetchDescriptor<ConditionTag>())
        let indicators = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let observations = try context.fetch(FetchDescriptor<ObservationRecord>())
        let expenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let medications = try context.fetch(FetchDescriptor<MedicationRecord>())

        let payload = PortableBackup(
            createdAt: now, source: "ios",
            members: members.map {
                .init(id: $0.id.uuidString, displayName: $0.displayName, birthYear: $0.birthYear,
                      notes: $0.notes, createdAt: Self.iso.string(from: $0.createdAt))
            },
            encounters: encounters.compactMap { e in
                guard let mid = e.member?.id.uuidString else { return nil }
                return .init(id: e.id.uuidString, memberId: mid, encounterDate: Self.dateString(e.encounterDate),
                             hospital: e.hospital, department: e.department, encounterType: e.kindRaw,
                             diagnosisText: e.diagnosisText, summaryText: e.summaryText,
                             sourceType: e.sourceType, createdAt: Self.iso.string(from: e.createdAt),
                             collectionId: e.collection?.id.uuidString, collectionName: e.collection?.name,
                             collectionStatus: e.collection.map { $0.isDone ? "done" : "active" },
                             collectionNote: e.collection?.note, examItemsText: e.examItemsText,
                             examPairs: e.examPairs.isEmpty ? nil : e.examPairs)
            },
            documents: documents.map { d in
                // 统一走容错只读快照：即使老单据残留已下线候选类型，也导出有效候选与准确重映射的核对下标，绝不丢核对状态
                let snapshot = ArchiveRepository.decodeSnapshot(of: d)
                return .init(id: d.id.uuidString, memberId: d.member?.id.uuidString, encounterId: d.encounter?.id.uuidString,
                      title: d.title, documentType: d.kindRaw, documentDate: Self.dateString(d.documentDate),
                      hospital: d.hospital, archiveFile: "originals/\(d.storedFileName)",
                      originalFilename: d.originalFileName, mimeType: d.mimeType, sha256: d.sha256,
                      ocrText: d.ocrText, ocrEngine: d.ocrEngine, isReady: d.isReady,
                      candidates: d.candidatesData == nil ? nil : snapshot.items,
                      confirmedIndices: snapshot.confirmedIndices, rejectedIndices: snapshot.rejectedIndices,
                      createdAt: Self.iso.string(from: d.createdAt))
            },
            conditions: conditions.map {
                .init(id: $0.id.uuidString, name: $0.name, aliases: $0.aliases, isActive: $0.isActive,
                      encounterIds: $0.encounterIDs.map(\.uuidString), documentIds: $0.documentIDs.map(\.uuidString))
            },
            indicators: indicators.map {
                .init(id: $0.id.uuidString, categoryName: $0.categoryName, canonicalName: $0.canonicalName,
                      aliases: $0.aliases, commonUnits: $0.commonUnits, loinc: $0.loinc, isActive: $0.isActive)
            },
            observations: observations.compactMap { o in
                guard let mid = o.member?.id.uuidString, let iid = o.indicator?.id.uuidString else { return nil }
                return .init(id: o.id.uuidString, memberId: mid, encounterId: o.encounter?.id.uuidString,
                             indicatorId: iid, documentId: o.document?.id.uuidString,
                             observedAt: Self.iso.string(from: o.observedAt),
                             valueNumeric: o.valueNumeric, valueText: o.valueText, unit: o.unit,
                             referenceLow: o.referenceLow, referenceHigh: o.referenceHigh,
                             referenceText: o.referenceText, hospitalOrLab: o.hospitalOrLab,
                             sourceSnippet: o.sourceSnippet, sourceType: o.sourceType, isConfirmed: o.isConfirmed)
            },
            expenses: expenses.map { x in
                .init(id: x.id.uuidString, encounterId: x.encounter?.id.uuidString, documentId: x.document?.id.uuidString,
                      expenseDate: Self.dateString(x.expenseDate), totalAmountCents: x.totalCents,
                      selfPayAmountCents: x.selfPayCents, insurancePaidAmountCents: x.insurancePaidCents,
                      reimbursedAmountCents: x.reimbursedCents, reimbursementStatus: x.statusRaw,
                      notes: x.notes, sourceType: x.sourceType, isConfirmed: x.isConfirmed,
                      memberId: x.member?.id.uuidString ?? x.encounter?.member?.id.uuidString ?? x.document?.member?.id.uuidString)
            },
            medications: medications.compactMap { m in
                guard let mid = m.member?.id.uuidString else { return nil }
                return .init(id: m.id.uuidString, memberId: mid, encounterId: m.encounter?.id.uuidString,
                             documentId: m.document?.id.uuidString, drugName: m.drugName,
                             dosage: m.dosage, frequency: m.frequency, durationText: m.durationText,
                             startDate: Self.dateString(m.startDate), isActive: m.isActive,
                             notes: m.notes, sourceSnippet: m.sourceSnippet,
                             sourceType: m.sourceType, isConfirmed: m.isConfirmed)
            }
        )

        let docRefs = documents.map { (storedFileName: $0.storedFileName, sha256: $0.sha256) }
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.61"
        let stamp = CachedDateFormatters.formatBackupStamp(Date())
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("就诊档案备份-\(stamp)-\(UUID().uuidString.prefix(8)).lma-backup")
        let store = self.store
        // 元数据 JSON 编码与原件流式打包均在后台执行；原件不再全量读入内存字典，逐份分块读写落盘
        return try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let jsonData = try encoder.encode(payload)
            let manifest = BackupManifest(
                format: PortableBackup.currentFormat, createdAt: now,
                appVersion: appVersion, encrypted: !password.isEmpty, documentsCount: docRefs.count
            )
            let originals: [(name: String, fileURL: URL, sha256: String)] = docRefs.map {
                (name: "originals/\($0.storedFileName)", fileURL: store.url(for: $0.storedFileName), sha256: $0.sha256)
            }
            return try BackupArchiveCodec.encodeStreaming(
                payload: jsonData, originals: originals, outputURL: dest,
                password: password, manifest: manifest
            )
        }.value
    }

    // MARK: - 导入(幂等合并)

    /// 全新手机或当前查看成员为空档案时恢复备份，若恢复包给其它成员带入了单据则自动切到恢复单据最多的成员（并列按创建时间），避免落在只有零星附件的家人视角或面对空首页误以为恢复失败
    static func focusMemberWithRestoredDocumentsIfNeeded(context: ModelContext, state: AppState) {
        let currentID = state.selectedMemberID
        if let currentID {
            let predicate = #Predicate<MedicalDocument> { $0.member?.id == currentID }
            let count = (try? context.fetchCount(FetchDescriptor<MedicalDocument>(predicate: predicate))) ?? 0
            if count > 0 { return }
        }
        let descriptor = FetchDescriptor<FamilyMember>(sortBy: [SortDescriptor(\.createdAt)])
        let members = (try? context.fetch(descriptor)) ?? []
        let candidates = members.filter { !ArchiveRepository.isDemoMember($0) && $0.id != currentID && !$0.documents.isEmpty }
        if let target = candidates.sorted(by: { lhs, rhs in
            if lhs.documents.count != rhs.documents.count { return lhs.documents.count > rhs.documents.count }
            return lhs.createdAt < rhs.createdAt
        }).first {
            state.selectedMemberID = target.id
        }
    }

    static func needsPassword(for archiveData: Data) -> Bool {
        BackupArchiveCodec.needsPassword(archiveData)
    }

    static func legacyPrivacyWarning(for data: Data) -> String? {
        BackupArchiveCodec.legacyPrivacyWarning(for: data)
    }

    /// 跨端原件路径兼容：标准 `originals/`、旧 Android `documents/` 与旧裸文件名均可读取；
    /// 若同一原件在包内出现多份且字节不一致，立即中止导入，绝不静默选一份。
    nonisolated static func originalCandidatePaths(for archiveFile: String) throws -> [String] {
        try BackupArchiveCodec.originalCandidatePaths(for: archiveFile)
    }

    nonisolated static func resolveOriginal(archiveFile: String, in files: [String: Data]) throws -> (key: String, data: Data) {
        try BackupArchiveCodec.resolveOriginal(archiveFile: archiveFile, in: files)
    }

    @discardableResult
    func importBackup(archiveData: Data, password: String) async throws -> Int {
        try await importBackupWithReport(archiveData: archiveData, password: password).importedCount
    }

    @discardableResult
    func importBackupWithReport(
        archiveData: Data, password: String, limits: BackupArchiveLimits = .default
    ) async throws -> BackupImportReport {
        try Task.checkCancellation()
        var warnings: [String] = []
        let bgTask = BackgroundTaskGuard(name: "MedArchiveBackupImport")
        defer { bgTask.end() }
        guard UIApplication.shared.isProtectedDataAvailable else { throw BackupError.protectedDataUnavailable }
        let store = self.store
        // 密钥派生、AES-GCM 解密、ZIP 解包、JSON 解析、ID 唯一性与原件哈希校验全部在后台执行
        let (backup, session) = try await Task.detached(priority: .userInitiated) { () throws -> (PortableBackup, StreamingBackupSession) in
            try Task.checkCancellation()
            let session: StreamingBackupSession
            if ZipArchive.containsEntry(named: "data.enc", in: archiveData) {
                // 历史 v1 加密包（极少见）：走原有内存 decode 后封装成统一 session 接口
                let opened = try BackupArchiveCodec.decode(archiveData, password: password, limits: limits)
                session = try BackupArchiveCodec.sessionFromLegacyDecoded(opened, limits: limits)
            } else {
                session = try BackupArchiveCodec.openStreaming(archiveData: archiveData, password: password, limits: limits)
            }
            do {
                let decoded: PortableBackup
                do {
                    decoded = try JSONDecoder().decode(PortableBackup.self, from: session.payload)
                } catch let error as CandidateSnapshotError {
                    throw BackupError.invalidBackupData(error.localizedDescription)
                } catch {
                    throw BackupError.invalidBackupData("档案 JSON 结构损坏")
                }
                guard decoded.format == PortableBackup.currentFormat else { throw BackupError.unsupportedFormat }
                let collections: [[String]] = [
                    decoded.members.map(\.id), decoded.encounters.map(\.id), decoded.documents.map(\.id),
                    decoded.indicators.map(\.id), decoded.conditions.map(\.id), decoded.observations.map(\.id),
                    decoded.expenses.map(\.id), decoded.medications.map(\.id),
                ]
                for ids in collections {
                    let keys = ids.map { Self.deterministicUUID(for: $0) }
                    if Set(keys).count != keys.count {
                        throw BackupError.invalidBackupData("备份包内存在重复的记录 ID")
                    }
                }
                // 原件哈希逐份校验（每份切片校验完立即释放，不再持有全部原件 Data 字典）
                for dto in decoded.documents {
                    try autoreleasepool {
                        let (_, data) = try session.resolveOriginalData(archiveFile: dto.archiveFile)
                        if !dto.sha256.isEmpty && store.sha256(of: data) != dto.sha256 { throw BackupError.checksumMismatch }
                    }
                }
                return (decoded, session)
            } catch {
                session.cleanup()
                throw error
            }
        }.value
        defer { session.cleanup() }
        try Task.checkCancellation()
        try Self.validateNoCrossMemberSameHashDocuments(backup, context: context)

        for dto in backup.observations {
            guard Self.parseDate(dto.observedAt) != nil else {
                throw BackupError.invalidBackupData("指标检测时间缺失或无效")
            }
            try ObservationValueParser.validate(numeric: dto.valueNumeric, text: dto.valueText,
                                                low: dto.referenceLow, high: dto.referenceHigh)
        }
        for dto in backup.expenses {
            for amount in [dto.totalAmountCents, dto.selfPayAmountCents, dto.insurancePaidAmountCents, dto.reimbursedAmountCents].compactMap({ $0 }) {
                guard (0...MoneyParser.maximumCents).contains(amount) else { throw RepositoryError.invalidAmount("超出支持范围") }
            }
        }
        for dto in backup.medications {
            let name = dto.drugName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 120 else { throw BackupError.invalidMedicationData }
            for part in [dto.dosage, dto.frequency, dto.durationText].compactMap({ $0 }) where part.count > 100 {
                throw BackupError.invalidMedicationData
            }
            if let rawStart = dto.startDate, !rawStart.isEmpty, Self.parseDate(rawStart) == nil {
                throw BackupError.invalidMedicationData
            }
        }
        let guardState = ContextChangeGuard(context)
        var completed = false
        var importedDocumentCount = 0
        var newlyStoredFileNames = Set<String>()
        defer {
            if !completed {
                guardState.undo(on: context)
                // 回滚数据库的同时清理本次新落盘且已无引用的原件，避免导入失败残留孤儿文件
                let referenced = (try? context.fetch(FetchDescriptor<MedicalDocument>())) ?? []
                let stillUsed = Set(referenced.map(\.storedFileName))
                for name in newlyStoredFileNames where !stillUsed.contains(name) {
                    store.delete(storedFileName: name)
                }
            }
        }
        // 预取现有数据建立去重索引
        let existingMembers = try context.fetch(FetchDescriptor<FamilyMember>())
        let existingEncounters = try context.fetch(FetchDescriptor<Encounter>())
        let existingDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        let existingConditions = try context.fetch(FetchDescriptor<ConditionTag>())
        let existingIndicators = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let existingObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        let existingExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())
        let existingMeds = try context.fetch(FetchDescriptor<MedicationRecord>())

        var memberMap: [UUID: FamilyMember] = Dictionary(uniqueKeysWithValues: existingMembers.map { ($0.id, $0) })
        var memberByName: [String: [FamilyMember]] = [:]
        for m in existingMembers {
            let key = m.displayName.trimmingCharacters(in: .whitespaces).lowercased()
            if !key.isEmpty { memberByName[key, default: []].append(m) }
        }
        var encMap: [UUID: Encounter] = Dictionary(uniqueKeysWithValues: existingEncounters.map { ($0.id, $0) })
        func encContentKey(_ memberID: UUID, _ date: Date?, _ hospital: String?, _ dept: String?) -> String? {
            let h = (hospital ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let d = (dept ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let day = date?.medicalDateString ?? ""
            guard !h.isEmpty, !day.isEmpty else { return nil }
            return "\(memberID.uuidString)|\(day)|\(h.lowercased())|\(d.lowercased())"
        }
        var encByContent: [String: [Encounter]] = [:]
        for enc in existingEncounters {
            if let mid = enc.member?.id, let key = encContentKey(mid, enc.encounterDate, enc.hospital, enc.department) {
                encByContent[key, default: []].append(enc)
            }
        }
        var docMap: [UUID: MedicalDocument] = Dictionary(uniqueKeysWithValues: existingDocs.map { ($0.id, $0) })
        var docByHash: [String: MedicalDocument] = existingDocs.reduce(into: [:]) {
            if !$1.sha256.isEmpty, $0[$1.sha256] == nil { $0[$1.sha256] = $1 }
        }
        // 跨设备配对必须有可靠原件来源关联(共享 SHA-256)，绝不凭同名或同日同院同科盲合
        var localHashesByMember: [UUID: Set<String>] = [:]
        var localHashesByEnc: [UUID: Set<String>] = [:]
        for doc in existingDocs where !doc.sha256.isEmpty {
            if let mid = doc.member?.id { localHashesByMember[mid, default: []].insert(doc.sha256) }
            if let eid = doc.encounter?.id { localHashesByEnc[eid, default: []].insert(doc.sha256) }
        }
        var backupHashesByMember: [UUID: Set<String>] = [:]
        var backupHashesByEnc: [UUID: Set<String>] = [:]
        for dto in backup.documents {
            if !dto.sha256.isEmpty {
                if let mid = dto.memberId { backupHashesByMember[Self.deterministicUUID(for: mid), default: []].insert(dto.sha256) }
                if let eid = dto.encounterId { backupHashesByEnc[Self.deterministicUUID(for: eid), default: []].insert(dto.sha256) }
            }
        }
        var pairedLocalMembers = Set<UUID>()

        var indMap: [UUID: IndicatorDefinition] = Dictionary(uniqueKeysWithValues: existingIndicators.map { ($0.id, $0) })
        var condMap: [UUID: ConditionTag] = Dictionary(uniqueKeysWithValues: existingConditions.map { ($0.id, $0) })
        var obsIDs = Set(existingObs.map(\.id))
        var expIDs = Set(existingExpenses.map(\.id))
        var medIDs = Set(existingMeds.map(\.id))
        // 指纹仅用于与本地已有记录去重（含医院与参考范围）；同包内不同 ID 的独立记录各自完整保留，不用本轮新插入记录抵消下一条
        let obsFP = Set(existingObs.map {
            "\($0.member?.id.uuidString ?? "")|\($0.indicator?.id.uuidString ?? "")|\($0.valueNumeric?.cleanNumberString ?? $0.valueText ?? "")|\($0.unit ?? "")|\(Int64($0.observedAt.timeIntervalSince1970))|\($0.document?.id.uuidString ?? "")|\($0.encounter?.id.uuidString ?? "")|\($0.referenceLow?.cleanNumberString ?? "")|\($0.referenceHigh?.cleanNumberString ?? "")|\($0.referenceText ?? "")|\($0.hospitalOrLab ?? "")"
        })
        let expFP = Set(existingExpenses.map { x in
            "\(x.encounter?.id.uuidString ?? "")|\(x.document?.id.uuidString ?? "")|\(x.totalCents ?? -1)|\(x.selfPayCents ?? -1)|\(x.insurancePaidCents ?? -1)|\(x.expenseDate?.medicalDateString ?? "")"
        })
        let medFP = Set(existingMeds.map {
            "\($0.member?.id.uuidString ?? "")|\($0.drugName.trimmingCharacters(in: .whitespaces))|\($0.dosage ?? "")|\($0.frequency ?? "")|\($0.startDate?.medicalDateString ?? "")|\($0.document?.id.uuidString ?? "")|\($0.encounter?.id.uuidString ?? "")"
        })

        func uuid(_ s: String) -> UUID { Self.deterministicUUID(for: s) }

        for dto in backup.indicators {
            let id = uuid(dto.id)
            if let existing = indMap[id] ?? indMap.values.first(where: { $0.canonicalName.lowercased() == dto.canonicalName.lowercased() }) {
                indMap[id] = existing
                existing.aliases = Array(Set(existing.aliases + dto.aliases)).sorted()
            } else {
                let ind = IndicatorDefinition(
                    categoryName: dto.categoryName, canonicalName: dto.canonicalName,
                    aliases: dto.aliases, commonUnits: dto.commonUnits, loinc: dto.loinc
                )
                ind.id = id
                ind.isActive = dto.isActive
                context.insert(ind)
                indMap[id] = ind
            }
        }

        // R7 第一阶段：先为包内所有精确 ID 预留本地成员，消除备份成员顺序对配对结果的影响
        let localMemberByID = memberMap
        var pairedByBackupID: [UUID: FamilyMember] = [:]
        var unmatchedMembers: [PortableBackup.MemberDTO] = []
        for dto in backup.members {
            let id = uuid(dto.id)
            if let exact = localMemberByID[id] {
                pairedLocalMembers.insert(exact.id)
                pairedByBackupID[id] = exact
            } else {
                unmatchedMembers.append(dto)
            }
        }
        // R7 第二阶段：仅在未预留对象中匹配；多名未匹配成员争用同一本地成员时全部保持独立并提示冲突
        var candidateMatches: [UUID: [FamilyMember]] = [:]
        var claimantsByLocal: [UUID: [UUID]] = [:]
        for dto in unmatchedMembers {
            let id = uuid(dto.id)
            let nameKey = dto.displayName.trimmingCharacters(in: .whitespaces).lowercased()
            let sharedHashes = backupHashesByMember[id] ?? []
            let cands: [FamilyMember]
            if !nameKey.isEmpty, !sharedHashes.isEmpty {
                cands = (memberByName[nameKey] ?? []).filter { cand in
                    !pairedLocalMembers.contains(cand.id)
                        && (cand.birthYear == nil || dto.birthYear == nil || cand.birthYear == dto.birthYear)
                        && !(localHashesByMember[cand.id] ?? []).isDisjoint(with: sharedHashes)
                }
            } else {
                cands = []
            }
            candidateMatches[id] = cands
            for cand in cands { claimantsByLocal[cand.id, default: []].append(id) }
        }
        for dto in unmatchedMembers.sorted(by: { uuid($0.id).uuidString < uuid($1.id).uuidString }) {
            let id = uuid(dto.id)
            let allCands = candidateMatches[id] ?? []
            let uniqueCands = allCands.filter {
                !pairedLocalMembers.contains($0.id) && (claimantsByLocal[$0.id]?.count ?? 0) == 1
            }
            if uniqueCands.count == 1, let chosen = uniqueCands.first {
                pairedLocalMembers.insert(chosen.id)
                pairedByBackupID[id] = chosen
            } else if !allCands.isEmpty {
                warnings.append("同名成员「\(dto.displayName)」存在多成员共享原件冲突，已保留为独立成员，请人工核对")
            }
        }
        for dto in backup.members {
            let id = uuid(dto.id)
            if let existing = pairedByBackupID[id] {
                if existing.birthYear == nil { existing.birthYear = dto.birthYear }
                if existing.notes?.isEmpty != false { existing.notes = dto.notes }
                memberMap[id] = existing
            } else {
                let m = FamilyMember(displayName: dto.displayName, birthYear: dto.birthYear, notes: dto.notes)
                m.id = id
                m.createdAt = Self.parseDate(dto.createdAt) ?? Date()
                context.insert(m)
                memberMap[id] = m
            }
        }

        // 就诊同样先预留精确 ID（本地已有同 ID 就诊却属于其他成员时立即中止），再按共享原件唯一配对
        let localEncByID = encMap
        var pairedLocalEncs = Set<UUID>()
        var pairedEncByBackupID: [UUID: Encounter] = [:]
        var unmatchedEncs: [PortableBackup.EncounterDTO] = []
        for dto in backup.encounters {
            let id = uuid(dto.id)
            if let exact = localEncByID[id] {
                if let member = memberMap[uuid(dto.memberId)], let owner = exact.member, owner.id != member.id {
                    throw BackupError.crossMemberReference
                }
                pairedLocalEncs.insert(exact.id)
                pairedEncByBackupID[id] = exact
            } else {
                unmatchedEncs.append(dto)
            }
        }
        var encCandidateMatches: [UUID: [Encounter]] = [:]
        var encClaimants: [UUID: [UUID]] = [:]
        for dto in unmatchedEncs {
            let id = uuid(dto.id)
            guard let member = memberMap[uuid(dto.memberId)] else { continue }
            let key = encContentKey(member.id, Self.parseDate(dto.encounterDate), dto.hospital, dto.department)
            let sharedHashes = backupHashesByEnc[id] ?? []
            let cands: [Encounter]
            if let key, !sharedHashes.isEmpty {
                cands = (encByContent[key] ?? []).filter {
                    !pairedLocalEncs.contains($0.id) && !(localHashesByEnc[$0.id] ?? []).isDisjoint(with: sharedHashes)
                }
            } else {
                cands = []
            }
            encCandidateMatches[id] = cands
            for enc in cands { encClaimants[enc.id, default: []].append(id) }
        }
        for dto in unmatchedEncs.sorted(by: { uuid($0.id).uuidString < uuid($1.id).uuidString }) {
            let id = uuid(dto.id)
            let unique = (encCandidateMatches[id] ?? []).filter {
                !pairedLocalEncs.contains($0.id) && (encClaimants[$0.id]?.count ?? 0) == 1
            }
            if unique.count == 1, let chosen = unique.first {
                pairedLocalEncs.insert(chosen.id)
                pairedEncByBackupID[id] = chosen
            }
        }
        for dto in backup.encounters {
            let id = uuid(dto.id)
            guard let member = memberMap[uuid(dto.memberId)] else { continue }
            if let existing = pairedEncByBackupID[id] {
                if existing.diagnosisText?.isEmpty != false, let diag = dto.diagnosisText { existing.diagnosisText = diag }
                if existing.summaryText?.isEmpty != false, let sum = dto.summaryText { existing.summaryText = sum }
                if existing.examItemsText?.isEmpty != false, let ei = dto.examItemsText, !ei.isEmpty { existing.examItemsText = ei }
                if existing.examPairs.isEmpty, let pairs = dto.examPairs, !pairs.isEmpty { existing.examPairs = pairs }
                encMap[id] = existing
            } else {
                let enc = Encounter(
                    member: member, encounterDate: Self.parseDate(dto.encounterDate),
                    hospital: dto.hospital, department: dto.department,
                    kind: EncounterKind(rawValue: dto.encounterType) ?? .outpatient,
                    diagnosisText: dto.diagnosisText, summaryText: dto.summaryText, examItemsText: dto.examItemsText
                )
                if let pairs = dto.examPairs, !pairs.isEmpty { enc.examPairs = pairs }
                enc.id = id
                enc.sourceType = dto.sourceType
                enc.createdAt = Self.parseDate(dto.createdAt) ?? Date()
                context.insert(enc)
                encMap[id] = enc
            }
        }

        // 事项（可选字段）：同一 collectionId 必须归属同一位家人，跨成员共用同一事项 ID 视为损坏包整体回滚；
        // 老版本备份无 collectionId/collectionName 时 decodeIfPresent 为 nil 跳过绑定；本地就诊已归属事项时不抢改（非破坏合并），
        // 仅在未归属时补上，避免合并旧备份把本地整理好的就诊拉走或留下空壳事项。
        let existingCollections = try context.fetch(FetchDescriptor<CareCollection>())
        var collectionsByKey: [String: CareCollection] = [:]
        var claimedMemberByCollID: [UUID: UUID] = [:]
        for c in existingCollections where !c.isDeleted {
            collectionsByKey["\(c.id.uuidString)|\(c.member?.id.uuidString ?? "")"] = c
            if let mid = c.member?.id {
                claimedMemberByCollID[c.id] = mid
            }
        }
        for dto in backup.encounters {
            guard let rawCid = dto.collectionId, !rawCid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let cid = uuid(rawCid)
            guard let member = memberMap[uuid(dto.memberId)], let enc = encMap[uuid(dto.id)], enc.member?.id == member.id else {
                throw BackupError.crossMemberReference
            }
            if let claimed = claimedMemberByCollID[cid], claimed != member.id {
                throw BackupError.crossMemberReference
            }
            claimedMemberByCollID[cid] = member.id
            if enc.collection != nil { continue }
            let rawName = (dto.collectionName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = String((rawName.isEmpty ? "事项" : rawName).prefix(30))
            let key = "\(cid.uuidString)|\(member.id.uuidString)"
            let coll: CareCollection
            if let found = collectionsByKey[key] {
                coll = found
                if coll.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { coll.name = cleanName }
            } else {
                let created = CareCollection(member: member, name: cleanName)
                created.id = cid
                context.insert(created)
                collectionsByKey[key] = created
                coll = created
            }
            if let st = dto.collectionStatus, !st.isEmpty {
                coll.statusRaw = st == "done" ? "done" : "active"
            }
            if let rawNote = dto.collectionNote {
                let cleanNote = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanNote.isEmpty { coll.note = String(cleanNote.prefix(200)) }
            }
            enc.collection = coll
        }

        try store.ensureDirectory()
        let parser = MedicalTextParser()
        for dto in backup.documents {
            let id = uuid(dto.id)
            var isVersionConflict = false
            if let existingByID = docMap[id] {
                let incomingSHA = dto.sha256
                if existingByID.sha256.isEmpty, !incomingSHA.isEmpty,
                   let localData = store.data(for: existingByID.storedFileName) {
                    existingByID.sha256 = store.sha256(of: localData)
                }
                if incomingSHA.isEmpty || existingByID.sha256 == incomingSHA {
                    continue
                }
                // R6: 同一单据 ID 但原件摘要已变（如多端合并新页）：保留本地旧件不动，另存新版并提示冲突
                isVersionConflict = true
                warnings.append("单据《\(dto.title)》检测到版本冲突（同一单据 ID 内容摘要不同），已保留本地原件并另存新版，请核对")
            }
            if !dto.sha256.isEmpty, let sameHash = docByHash[dto.sha256] {
                if let owner = sameHash.member, let target = dto.memberId.flatMap({ memberMap[uuid($0)] }), owner.id != target.id, isVersionConflict {
                    throw BackupError.crossMemberReference
                }
                Self.linkExistingDocument(sameHash, dto: dto, id: id, memberMap: memberMap, encMap: encMap, docMap: &docMap)
                continue
            }
            let (fileKey, fileData) = try session.resolveOriginalData(archiveFile: dto.archiveFile)
            let digest = dto.sha256.isEmpty ? store.sha256(of: fileData) : dto.sha256
            if let sameHash = docByHash[digest] {
                if let owner = sameHash.member, let target = dto.memberId.flatMap({ memberMap[uuid($0)] }), owner.id != target.id, isVersionConflict {
                    throw BackupError.crossMemberReference
                }
                Self.linkExistingDocument(sameHash, dto: dto, id: id, memberMap: memberMap, encMap: encMap, docMap: &docMap)
                continue
            }
            let archiveExt = (fileKey as NSString).pathExtension
            let nameForStorage = archiveExt.isEmpty ? dto.originalFilename : "original.\(archiveExt)"
            let stored = try store.save(data: fileData, originalFileName: nameForStorage).storedFileName
            newlyStoredFileNames.insert(stored)
            let docTitle = isVersionConflict ? "\(dto.title)（新版另存）" : dto.title
            let doc = MedicalDocument(
                member: dto.memberId.flatMap { memberMap[uuid($0)] }, title: docTitle,
                storedFileName: stored, originalFileName: dto.originalFilename,
                mimeType: dto.mimeType, sha256: digest, ocrEngine: dto.ocrEngine
            )
            doc.id = isVersionConflict ? Self.deterministicUUID(for: "\(dto.id)#sha256:\(digest)") : id
            doc.encounter = dto.encounterId.flatMap { encMap[uuid($0)] }
            doc.kindRaw = dto.documentType
            doc.documentDate = Self.parseDate(dto.documentDate)
            doc.hospital = dto.hospital
            doc.ocrText = dto.ocrText
            if let cands = dto.candidates, !cands.isEmpty {
                doc.candidatesData = try? JSONEncoder().encode(cands)
                doc.isReady = dto.isReady
                doc.confirmedIndices = dto.confirmedIndices
                doc.rejectedIndices = dto.rejectedIndices
            } else if dto.candidates != nil, !dto.droppedUnsupportedCandidates {
                doc.candidatesData = try? JSONEncoder().encode([ParsedCandidate]())
                doc.isReady = dto.isReady
                doc.confirmedIndices = []
                doc.rejectedIndices = []
            } else if let text = dto.ocrText, !text.isEmpty {
                // 旧版桌面备份只带 OCR 文本时,在本地重新解析出候选供核对
                let cands = parser.parse(text: text)
                doc.candidatesData = try? JSONEncoder().encode(cands)
                doc.isReady = true
                doc.confirmedIndices = []
                doc.rejectedIndices = []
            } else {
                // 无候选也无 OCR 文本:标记为待识别,避免未核对单据被误判为「已核对」
                doc.isReady = false
                doc.confirmedIndices = []
                doc.rejectedIndices = []
            }
            doc.createdAt = Self.parseDate(dto.createdAt) ?? Date()
            context.insert(doc)
            importedDocumentCount += 1
            docMap[id] = doc
            docByHash[digest] = doc
        }

        for dto in backup.conditions {
            let id = uuid(dto.id)
            let tag = condMap[id] ?? condMap.values.first(where: { $0.name.lowercased() == dto.name.lowercased() }) ?? {
                let t = ConditionTag(name: dto.name, aliases: dto.aliases)
                t.id = id
                context.insert(t)
                return t
            }()
            condMap[id] = tag
            tag.isActive = tag.isActive || dto.isActive
            for rawEid in dto.encounterIds {
                if let enc = encMap[uuid(rawEid)], !tag.encounterIDs.contains(enc.id) {
                    tag.encounterIDs.append(enc.id)
                }
            }
            for rawDid in dto.documentIds {
                if let d = docMap[uuid(rawDid)], !tag.documentIDs.contains(d.id) {
                    tag.documentIDs.append(d.id)
                }
            }
        }

        // 写入记录前统一验证单据、指标、费用、用药与就诊的成员归属，冲突时整体回滚中止
        for dto in backup.documents {
            if let mid = dto.memberId, let member = memberMap[uuid(mid)],
               let eid = dto.encounterId, let enc = encMap[uuid(eid)],
               enc.member?.id != member.id {
                throw BackupError.crossMemberReference
            }
        }
        for dto in backup.observations {
            guard let member = memberMap[uuid(dto.memberId)] else { continue }
            if let enc = dto.encounterId.flatMap({ encMap[uuid($0)] }), enc.member?.id != member.id {
                throw BackupError.crossMemberReference
            }
            if let doc = dto.documentId.flatMap({ docMap[uuid($0)] }), let owner = doc.member, owner.id != member.id {
                throw BackupError.crossMemberReference
            }
        }
        for dto in backup.expenses {
            if let enc = dto.encounterId.flatMap({ encMap[uuid($0)] }),
               let doc = dto.documentId.flatMap({ docMap[uuid($0)] }),
               let encOwner = enc.member, let docOwner = doc.member, encOwner.id != docOwner.id {
                throw BackupError.crossMemberReference
            }
        }
        for dto in backup.medications {
            guard let member = memberMap[uuid(dto.memberId)] else { continue }
            if let enc = dto.encounterId.flatMap({ encMap[uuid($0)] }), enc.member?.id != member.id {
                throw BackupError.crossMemberReference
            }
            if let doc = dto.documentId.flatMap({ docMap[uuid($0)] }), let owner = doc.member, owner.id != member.id {
                throw BackupError.crossMemberReference
            }
        }

        var imported = 0
        for dto in backup.observations {
            let id = uuid(dto.id)
            guard !obsIDs.contains(id), let member = memberMap[uuid(dto.memberId)],
                  let ind = indMap[uuid(dto.indicatorId)],
                  let observedAt = Self.parseDate(dto.observedAt) else { continue }
            let linkedDoc = dto.documentId.flatMap { docMap[uuid($0)] }
            let linkedEnc = dto.encounterId.flatMap { encMap[uuid($0)] }
            let fp = "\(member.id.uuidString)|\(ind.id.uuidString)|\(dto.valueNumeric?.cleanNumberString ?? dto.valueText ?? "")|\(dto.unit ?? "")|\(Int64(observedAt.timeIntervalSince1970))|\(linkedDoc?.id.uuidString ?? "")|\(linkedEnc?.id.uuidString ?? "")|\(dto.referenceLow?.cleanNumberString ?? "")|\(dto.referenceHigh?.cleanNumberString ?? "")|\(dto.referenceText ?? "")|\(dto.hospitalOrLab ?? "")"
            if obsFP.contains(fp) { continue }
            obsIDs.insert(id)
            let obs = ObservationRecord(
                member: member, indicator: ind, observedAt: observedAt,
                valueNumeric: dto.valueNumeric, valueText: dto.valueText, unit: dto.unit,
                referenceLow: dto.referenceLow, referenceHigh: dto.referenceHigh,
                referenceText: dto.referenceText, hospitalOrLab: dto.hospitalOrLab,
                document: linkedDoc,
                encounter: linkedEnc,
                sourceSnippet: dto.sourceSnippet, sourceType: dto.sourceType, isConfirmed: dto.isConfirmed
            )
            obs.id = id
            context.insert(obs)
            imported += 1
        }

        for dto in backup.expenses {
            let id = uuid(dto.id)
            guard !expIDs.contains(id) else { continue }
            let enc = dto.encounterId.flatMap { encMap[uuid($0)] }
            let doc = dto.documentId.flatMap { docMap[uuid($0)] }
            let expDate = Self.parseDate(dto.expenseDate)
            let fp = "\(enc?.id.uuidString ?? "")|\(doc?.id.uuidString ?? "")|\(dto.totalAmountCents ?? -1)|\(dto.selfPayAmountCents ?? -1)|\(dto.insurancePaidAmountCents ?? -1)|\(expDate?.medicalDateString ?? "")"
            if expFP.contains(fp) { continue }
            expIDs.insert(id)
            let exp = ExpenseRecord(
                encounter: enc, expenseDate: expDate,
                totalCents: dto.totalAmountCents, selfPayCents: dto.selfPayAmountCents,
                insurancePaidCents: dto.insurancePaidAmountCents, reimbursedCents: dto.reimbursedAmountCents,
                status: ReimbursementStatus(rawValue: dto.reimbursementStatus) ?? .notRequired,
                notes: dto.notes, document: doc,
                sourceType: dto.sourceType, isConfirmed: dto.isConfirmed,
                member: dto.memberId.flatMap { memberMap[uuid($0)] }
            )
            exp.id = id
            context.insert(exp)
            imported += 1
        }

        for dto in backup.medications {
            let id = uuid(dto.id)
            guard !medIDs.contains(id), let member = memberMap[uuid(dto.memberId)] else { continue }
            let name = dto.drugName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let linkedEnc = dto.encounterId.flatMap { encMap[uuid($0)] }
            let linkedDoc = dto.documentId.flatMap { docMap[uuid($0)] }
            if let linkedEnc, linkedEnc.member?.id != member.id {
                throw BackupError.invalidMedicationData
            }
            if let linkedDoc, let docOwner = linkedDoc.member, docOwner.id != member.id {
                throw BackupError.invalidMedicationData
            }
            let start = Self.parseDate(dto.startDate)
            let fp = "\(member.id.uuidString)|\(name)|\(dto.dosage ?? "")|\(dto.frequency ?? "")|\(start?.medicalDateString ?? "")|\(linkedDoc?.id.uuidString ?? "")|\(linkedEnc?.id.uuidString ?? "")"
            if medFP.contains(fp) { continue }
            medIDs.insert(id)
            let med = MedicationRecord(
                member: member, drugName: name, dosage: dto.dosage, frequency: dto.frequency,
                durationText: dto.durationText, startDate: start, isActive: dto.isActive,
                notes: dto.notes, document: linkedDoc,
                encounter: linkedEnc,
                sourceSnippet: dto.sourceSnippet, sourceType: dto.sourceType, isConfirmed: dto.isConfirmed
            )
            med.id = id
            context.insert(med)
            imported += 1
        }

        try Task.checkCancellation()
        if let hook = Persistence.beforeSaveHookForTesting { try hook(context) }
        try context.save()
        completed = true
        return BackupImportReport(importedCount: imported, warnings: warnings, importedDocumentCount: importedDocumentCount)
    }

    /// iOS 单一原件库对 sha256 有唯一约束：若备份中某位家人的单据与本地另一位家人（或同包另一位家人）的原件内容完全相同，
    /// 继续导入会导致指标/用药原件链接被静默置空或触发唯一约束失败。必须在任何写盘/写库之前明确中止并说明原因。
    @MainActor
    static func validateNoCrossMemberSameHashDocuments(_ backup: PortableBackup, context: ModelContext) throws {
        let existingDocs = (try? context.fetch(FetchDescriptor<MedicalDocument>())) ?? []
        let localBySHA = Dictionary(existingDocs.filter { !$0.sha256.isEmpty }.map { ($0.sha256, $0) }, uniquingKeysWith: { a, _ in a })
        let backupMemberByID = Dictionary(backup.members.map { (deterministicUUID(for: $0.id), $0) }, uniquingKeysWith: { a, _ in a })
        func sameOwner(_ rawMemberID: String?, _ localOwner: FamilyMember) -> Bool {
            guard let rawMemberID else { return true }
            let mid = deterministicUUID(for: rawMemberID)
            if mid == localOwner.id { return true }
            guard let dto = backupMemberByID[mid] else { return false }
            let nameMatch = dto.displayName.trimmingCharacters(in: .whitespaces).lowercased()
                == localOwner.displayName.trimmingCharacters(in: .whitespaces).lowercased()
            let yearOK = dto.birthYear == nil || localOwner.birthYear == nil || dto.birthYear == localOwner.birthYear
            return nameMatch && yearOK
        }
        var packageOwnerBySHA: [String: UUID] = [:]
        for dto in backup.documents where !dto.sha256.isEmpty {
            if let local = localBySHA[dto.sha256], let owner = local.member, let rawMid = dto.memberId, !sameOwner(rawMid, owner) {
                throw BackupError.invalidBackupData("单据《\(dto.title)》与「\(owner.displayName)」档案中的已有原件内容相同，但归属另一位家人，已中止导入以保护双方档案；请先核对归属后再导出")
            }
            if let rawMid = dto.memberId {
                let mid = deterministicUUID(for: rawMid)
                if let prevMid = packageOwnerBySHA[dto.sha256], prevMid != mid {
                    let prevName = backupMemberByID[prevMid]?.displayName ?? "另一位家人"
                    let curName = backupMemberByID[mid]?.displayName ?? "另一位家人"
                    if prevName != curName {
                        throw BackupError.invalidBackupData("备份中「\(prevName)」与「\(curName)」存在内容完全相同的单据《\(dto.title)》，无法在单一原件库中保留各自归属，已中止导入；请先核对归属后再导出")
                    }
                } else {
                    packageOwnerBySHA[dto.sha256] = mid
                }
            }
        }
    }

    private static func linkExistingDocument(
        _ existing: MedicalDocument, dto: PortableBackup.DocumentDTO, id: UUID,
        memberMap: [UUID: FamilyMember], encMap: [UUID: Encounter], docMap: inout [UUID: MedicalDocument]
    ) {
        let targetMember = dto.memberId.flatMap { memberMap[deterministicUUID(for: $0)] }
        // 单一原件库按成员隔离：已有单据属于另一位成员时不错挂（版本冲突已在调用前拦截）
        if let owner = existing.member, let targetMember, owner.id != targetMember.id {
            return
        }
        if existing.member == nil, let targetMember {
            existing.member = targetMember
        }
        if existing.encounter == nil, let eid = dto.encounterId,
           let enc = encMap[deterministicUUID(for: eid)], enc.member?.id == existing.member?.id {
            existing.encounter = enc
        }
        docMap[id] = existing
    }

    /// 标准 UUID 直接解析；桌面端或旧版非 UUID 字符串 ID 映射为确定性 v5 UUID，保证主外键一致且重复导入幂等。
    nonisolated static func deterministicUUID(for raw: String) -> UUID {
        if let parsed = UUID(uuidString: raw) { return parsed }
        let digest = SHA256.hash(data: Data("com.cdcloud.localmedicalarchive.import:\(raw)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // Preserved for existing cross-platform fixtures.
    static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        BackupArchiveCodec.deriveKey(password: password, salt: salt)
    }
}

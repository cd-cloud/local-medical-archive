import CryptoKit
import Foundation
import Security
import SwiftData

enum BackupError: Error, LocalizedError {
    case wrongPassword
    case missingPayload
    case unsupportedFormat
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .wrongPassword: "备份密码不正确或文件已损坏"
        case .missingPayload: "备份包中缺少档案数据文件"
        case .unsupportedFormat: "不支持的备份包版本"
        case .checksumMismatch: "备份包校验和不匹配,文件可能已损坏"
        }
    }
}

@MainActor
struct BackupService {
    let context: ModelContext
    let store = DocumentStore()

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
    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return iso.date(from: raw) ?? ArchiveRepository.parseISODate(raw)
    }

    // MARK: - 导出

    func exportBackup(password: String) throws -> URL {
        let now = Self.iso.string(from: Date())
        let members = try context.fetch(FetchDescriptor<FamilyMember>())
        let encounters = try context.fetch(FetchDescriptor<Encounter>())
        let documents = try context.fetch(FetchDescriptor<MedicalDocument>())
        let conditions = try context.fetch(FetchDescriptor<ConditionTag>())
        let indicators = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let observations = try context.fetch(FetchDescriptor<ObservationRecord>())
        let todos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        let expenses = try context.fetch(FetchDescriptor<ExpenseRecord>())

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
                             sourceType: e.sourceType, createdAt: Self.iso.string(from: e.createdAt))
            },
            documents: documents.map { d in
                let cands = d.candidatesData.flatMap { try? JSONDecoder().decode([ParsedCandidate].self, from: $0) }
                return .init(id: d.id.uuidString, memberId: d.member?.id.uuidString, encounterId: d.encounter?.id.uuidString,
                      title: d.title, documentType: d.kindRaw, documentDate: Self.dateString(d.documentDate),
                      hospital: d.hospital, archiveFile: "originals/\(d.storedFileName)",
                      originalFilename: d.originalFileName, mimeType: d.mimeType, sha256: d.sha256,
                      ocrText: d.ocrText, ocrEngine: d.ocrEngine, isReady: d.isReady,
                      candidates: cands,
                      confirmedIndices: d.confirmedIndices, rejectedIndices: d.rejectedIndices,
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
            actionItems: todos.compactMap { t in
                guard let mid = t.member?.id.uuidString else { return nil }
                return .init(id: t.id.uuidString, memberId: mid, encounterId: t.encounter?.id.uuidString,
                             documentId: t.sourceDocument?.id.uuidString, actionType: t.kindRaw, title: t.title,
                             instructionsText: t.instructionsText, dueAt: Self.dateString(t.dueDate),
                             status: t.isDone ? "done" : (t.isCancelled ? "cancelled" : "pending"),
                             sourceSnippet: t.sourceSnippet, sourceType: t.sourceType)
            },
            expenses: expenses.map { x in
                .init(id: x.id.uuidString, encounterId: x.encounter?.id.uuidString, documentId: x.document?.id.uuidString,
                      expenseDate: Self.dateString(x.expenseDate), totalAmountCents: x.totalCents,
                      selfPayAmountCents: x.selfPayCents, insurancePaidAmountCents: x.insurancePaidCents,
                      reimbursedAmountCents: x.reimbursedCents, reimbursementStatus: x.statusRaw,
                      notes: x.notes, sourceType: x.sourceType, isConfirmed: x.isConfirmed)
            }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(payload)

        var entries: [(name: String, data: Data)] = []
        var saltHex: String?
        let isEncrypted = !password.isEmpty
        if isEncrypted {
            var salt = Data(count: 16)
            _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
            let key = Self.deriveKey(password: password, salt: salt)
            let sealed = try AES.GCM.seal(jsonData, using: key)
            guard let combined = sealed.combined else { throw BackupError.wrongPassword }
            entries.append(("data.enc", combined))
            saltHex = salt.map { String(format: "%02x", $0) }.joined()
        } else {
            entries.append(("data.json", jsonData))
        }

        var copiedOriginals = Set<String>()
        for doc in documents {
            if copiedOriginals.insert(doc.storedFileName).inserted,
               let fileData = store.data(for: doc.storedFileName) {
                entries.append(("originals/\(doc.storedFileName)", fileData))
            }
        }

        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.2"
        let manifest = BackupManifest(
            format: PortableBackup.currentFormat, createdAt: now, appVersion: appVersion,
            encrypted: isEncrypted, kdf: isEncrypted ? "HKDF-SHA256-128bit-info-lma-backup-v1" : nil,
            saltHex: saltHex, documentsCount: documents.count
        )
        let manifestData = try encoder.encode(manifest)
        entries.append(("manifest.json", manifestData))

        let checksumLines = entries.map { entry in
            "\(store.sha256(of: entry.data))  \(entry.name)"
        }.joined(separator: "\n") + "\n"
        entries.append(("checksums.txt", Data(checksumLines.utf8)))

        let zipData = try ZipArchive.write(entries: entries)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = fmt.string(from: Date())
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("就诊档案备份-\(stamp).lma-backup")
        try zipData.write(to: dest, options: [.atomic, .completeFileProtection])
        return dest
    }

    // MARK: - 导入(幂等合并)

    static func needsPassword(for archiveData: Data) -> Bool {
        guard let files = try? ZipArchive.read(data: archiveData),
              let manifestData = files["manifest.json"],
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestData) else {
            return false
        }
        return manifest.encrypted
    }

    @discardableResult
    func importBackup(archiveData: Data, password: String) throws -> Int {
        let files = try ZipArchive.read(data: archiveData)
        // 校验完整性
        if let checksumsRaw = files["checksums.txt"].flatMap({ String(data: $0, encoding: .utf8) }) {
            for line in checksumsRaw.split(separator: "\n") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2 else { continue }
                let rel = String(parts.last!)
                if let content = files[rel], store.sha256(of: content) != String(parts[0]) {
                    throw BackupError.checksumMismatch
                }
            }
        }

        let jsonData: Data
        if let enc = files["data.enc"] {
            guard let manifestData = files["manifest.json"],
                  let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestData),
                  let saltHex = manifest.saltHex, let salt = Data(hexString: saltHex), !password.isEmpty else {
                throw BackupError.wrongPassword
            }
            let key = Self.deriveKey(password: password, salt: salt)
            do {
                let box = try AES.GCM.SealedBox(combined: enc)
                jsonData = try AES.GCM.open(box, using: key)
            } catch {
                throw BackupError.wrongPassword
            }
        } else if let plain = files["data.json"] {
            jsonData = plain
        } else {
            throw BackupError.missingPayload
        }

        let backup = try JSONDecoder().decode(PortableBackup.self, from: jsonData)
        guard backup.format == PortableBackup.currentFormat else { throw BackupError.unsupportedFormat }

        // 预取现有数据建立去重索引
        let existingMembers = try context.fetch(FetchDescriptor<FamilyMember>())
        let existingEncounters = try context.fetch(FetchDescriptor<Encounter>())
        let existingDocs = try context.fetch(FetchDescriptor<MedicalDocument>())
        let existingConditions = try context.fetch(FetchDescriptor<ConditionTag>())
        let existingIndicators = try context.fetch(FetchDescriptor<IndicatorDefinition>())
        let existingObs = try context.fetch(FetchDescriptor<ObservationRecord>())
        let existingTodos = try context.fetch(FetchDescriptor<ActionItemRecord>())
        let existingExpenses = try context.fetch(FetchDescriptor<ExpenseRecord>())

        var memberMap: [UUID: FamilyMember] = Dictionary(uniqueKeysWithValues: existingMembers.map { ($0.id, $0) })
        var memberByName: [String: FamilyMember] = existingMembers.reduce(into: [:]) {
            $0[$1.displayName.trimmingCharacters(in: .whitespaces).lowercased()] = $1
        }
        var encMap: [UUID: Encounter] = Dictionary(uniqueKeysWithValues: existingEncounters.map { ($0.id, $0) })
        var docMap: [UUID: MedicalDocument] = Dictionary(uniqueKeysWithValues: existingDocs.map { ($0.id, $0) })
        var docByHash: [String: MedicalDocument] = existingDocs.reduce(into: [:]) {
            if $0[$1.sha256] == nil { $0[$1.sha256] = $1 }
        }
        var indMap: [UUID: IndicatorDefinition] = Dictionary(uniqueKeysWithValues: existingIndicators.map { ($0.id, $0) })
        var condMap: [UUID: ConditionTag] = Dictionary(uniqueKeysWithValues: existingConditions.map { ($0.id, $0) })
        let obsIDs = Set(existingObs.map(\.id))
        let todoIDs = Set(existingTodos.map(\.id))
        let expIDs = Set(existingExpenses.map(\.id))
        var obsFP = Set(existingObs.map {
            "\($0.member?.id.uuidString ?? "")|\($0.indicator?.id.uuidString ?? "")|\($0.valueNumeric?.cleanNumberString ?? $0.valueText ?? "")|\($0.observedAt.medicalDateString)"
        })
        var todoFP = Set(existingTodos.map {
            "\($0.member?.id.uuidString ?? "")|\($0.title.trimmingCharacters(in: .whitespaces))|\($0.dueDate?.medicalDateString ?? "")"
        })
        var expFP = Set(existingExpenses.compactMap { x -> String? in
            guard let eid = x.encounter?.id else { return nil }
            return "\(eid.uuidString)|\(x.totalCents ?? -1)|\(x.expenseDate?.medicalDateString ?? "")"
        })

        func uuid(_ s: String) -> UUID { UUID(uuidString: s) ?? UUID() }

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

        for dto in backup.members {
            let id = uuid(dto.id)
            let nameKey = dto.displayName.trimmingCharacters(in: .whitespaces).lowercased()
            if let existing = memberMap[id] ?? (nameKey.isEmpty ? nil : memberByName[nameKey]) {
                if existing.birthYear == nil { existing.birthYear = dto.birthYear }
                if existing.notes?.isEmpty != false { existing.notes = dto.notes }
                memberMap[id] = existing
            } else {
                let m = FamilyMember(displayName: dto.displayName, birthYear: dto.birthYear, notes: dto.notes)
                m.id = id
                m.createdAt = Self.parseDate(dto.createdAt) ?? Date()
                context.insert(m)
                memberMap[id] = m
                if !nameKey.isEmpty { memberByName[nameKey] = m }
            }
        }

        for dto in backup.encounters {
            let id = uuid(dto.id)
            if encMap[id] == nil, let member = memberMap[uuid(dto.memberId)] {
                let enc = Encounter(
                    member: member, encounterDate: Self.parseDate(dto.encounterDate),
                    hospital: dto.hospital, department: dto.department,
                    kind: EncounterKind(rawValue: dto.encounterType) ?? .outpatient,
                    diagnosisText: dto.diagnosisText, summaryText: dto.summaryText
                )
                enc.id = id
                enc.sourceType = dto.sourceType
                enc.createdAt = Self.parseDate(dto.createdAt) ?? Date()
                context.insert(enc)
                encMap[id] = enc
            }
        }

        try store.ensureDirectory()
        let parser = MedicalTextParser()
        for dto in backup.documents {
            let id = uuid(dto.id)
            if docMap[id] != nil { continue }
            // 单一原件库:若本地已有同哈希单据,映射到已有记录并补全归属,不重复存原件
            if let sameHash = docByHash[dto.sha256] {
                if sameHash.encounter == nil, let eid = dto.encounterId {
                    sameHash.encounter = encMap[uuid(eid)]
                }
                if sameHash.member == nil, let mid = dto.memberId {
                    sameHash.member = memberMap[uuid(mid)]
                }
                docMap[id] = sameHash
                continue
            }
            let fileKey = dto.archiveFile.hasPrefix("originals/") ? dto.archiveFile : "originals/\(dto.archiveFile)"
            guard let fileData = files[fileKey] else { continue }
            let digest = dto.sha256.isEmpty ? store.sha256(of: fileData) : dto.sha256
            let stored = (fileKey as NSString).lastPathComponent
            let dest = store.url(for: stored)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try fileData.write(to: dest, options: [.atomic, .completeFileProtection])
            }
            let doc = MedicalDocument(
                member: dto.memberId.flatMap { memberMap[uuid($0)] }, title: dto.title,
                storedFileName: stored, originalFileName: dto.originalFilename,
                mimeType: dto.mimeType, sha256: digest, ocrEngine: dto.ocrEngine
            )
            doc.id = id
            doc.encounter = dto.encounterId.flatMap { encMap[uuid($0)] }
            doc.kindRaw = dto.documentType
            doc.documentDate = Self.parseDate(dto.documentDate)
            doc.hospital = dto.hospital
            doc.ocrText = dto.ocrText
            if let cands = dto.candidates {
                doc.candidatesData = try? JSONEncoder().encode(cands)
                doc.isReady = dto.isReady
                doc.confirmedIndices = dto.confirmedIndices
                doc.rejectedIndices = dto.rejectedIndices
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

        var imported = 0
        for dto in backup.observations {
            let id = uuid(dto.id)
            guard !obsIDs.contains(id), let member = memberMap[uuid(dto.memberId)],
                  let ind = indMap[uuid(dto.indicatorId)] else { continue }
            let observedAt = Self.parseDate(dto.observedAt) ?? Date()
            let fp = "\(member.id.uuidString)|\(ind.id.uuidString)|\(dto.valueNumeric?.cleanNumberString ?? dto.valueText ?? "")|\(observedAt.medicalDateString)"
            if obsFP.contains(fp) { continue }
            obsFP.insert(fp)
            let obs = ObservationRecord(
                member: member, indicator: ind, observedAt: observedAt,
                valueNumeric: dto.valueNumeric, valueText: dto.valueText, unit: dto.unit,
                referenceLow: dto.referenceLow, referenceHigh: dto.referenceHigh,
                referenceText: dto.referenceText, hospitalOrLab: dto.hospitalOrLab,
                document: dto.documentId.flatMap { docMap[uuid($0)] },
                encounter: dto.encounterId.flatMap { encMap[uuid($0)] },
                sourceSnippet: dto.sourceSnippet, sourceType: dto.sourceType, isConfirmed: dto.isConfirmed
            )
            obs.id = id
            context.insert(obs)
            imported += 1
        }

        for dto in backup.actionItems {
            let id = uuid(dto.id)
            guard !todoIDs.contains(id), let member = memberMap[uuid(dto.memberId)] else { continue }
            let title = dto.title.trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            let due = Self.parseDate(dto.dueAt)
            let fp = "\(member.id.uuidString)|\(title)|\(due?.medicalDateString ?? "")"
            if todoFP.contains(fp) { continue }
            todoFP.insert(fp)
            let todo = ActionItemRecord(
                member: member, title: title, kind: ActionKind(rawValue: dto.actionType) ?? .other,
                dueDate: due, encounter: dto.encounterId.flatMap { encMap[uuid($0)] },
                instructionsText: dto.instructionsText,
                sourceDocument: dto.documentId.flatMap { docMap[uuid($0)] },
                sourceSnippet: dto.sourceSnippet, sourceType: dto.sourceType
            )
            todo.id = id
            todo.isDone = dto.status == "done"
            todo.isCancelled = dto.status == "cancelled"
            context.insert(todo)
            NotificationService.schedule(for: todo)
            imported += 1
        }

        for dto in backup.expenses {
            let id = uuid(dto.id)
            guard !expIDs.contains(id) else { continue }
            let enc = dto.encounterId.flatMap { encMap[uuid($0)] }
            let expDate = Self.parseDate(dto.expenseDate)
            if let enc {
                let fp = "\(enc.id.uuidString)|\(dto.totalAmountCents ?? -1)|\(expDate?.medicalDateString ?? "")"
                if expFP.contains(fp) { continue }
                expFP.insert(fp)
            }
            let exp = ExpenseRecord(
                encounter: enc, expenseDate: expDate,
                totalCents: dto.totalAmountCents, selfPayCents: dto.selfPayAmountCents,
                insurancePaidCents: dto.insurancePaidAmountCents, reimbursedCents: dto.reimbursedAmountCents,
                status: ReimbursementStatus(rawValue: dto.reimbursementStatus) ?? .notSubmitted,
                notes: dto.notes, document: dto.documentId.flatMap { docMap[uuid($0)] },
                sourceType: dto.sourceType, isConfirmed: dto.isConfirmed
            )
            exp.id = id
            context.insert(exp)
            imported += 1
        }

        try context.save()
        return imported
    }

    // MARK: - 密钥派生

    static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        // HKDF-SHA256(输入口令经 100,000 轮 SHA256 迭代拉伸,抗离线暴力破解)
        var material = SHA256.hash(data: Data(password.utf8))
        for _ in 0..<100_000 {
            material = SHA256.hash(data: Data(material) + salt)
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(material)),
            salt: salt,
            info: Data("lma-backup-v1".utf8),
            outputByteCount: 32
        )
    }
}

private extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var data = Data(capacity: hexString.count / 2)
        var idx = hexString.startIndex
        while idx < hexString.endIndex {
            let next = hexString.index(idx, offsetBy: 2)
            guard let byte = UInt8(hexString[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        self = data
    }
}

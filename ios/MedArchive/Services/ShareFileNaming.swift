import Foundation

/// 外发原件可读文件名纯逻辑：用用户可读标题（而非扫描哈希名或旧扫描名），保留真实扩展名，重名自动加序号，非法字符替换。
nonisolated enum ShareFileNaming {
    static func sanitizedBaseName(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        for ch in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"] {
            s = s.replacingOccurrences(of: ch, with: "_")
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 60 { s = String(s.prefix(60)) }
        return s.isEmpty ? "单据" : s
    }

    static func fileExtension(storedFileName: String, originalFileName: String, mimeType: String) -> String {
        if mimeType.lowercased() == "application/pdf" { return "pdf" }
        let storedExt = (storedFileName as NSString).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        if !storedExt.isEmpty { return storedExt }
        let origExt = (originalFileName as NSString).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        return origExt.isEmpty ? "jpg" : origExt
    }

    /// 按输入顺序生成互不重复（大小写不敏感）的外发文件名；同名标题依次追加 ` 2`、` 3` 序号。
    static func uniqueFileNames(titles: [String], extensions: [String]) -> [String] {
        var used = Set<String>()
        var out: [String] = []
        for (idx, title) in titles.enumerated() {
            let ext = idx < extensions.count ? extensions[idx] : ""
            var base = sanitizedBaseName(title)
            if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
                base = String(base.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
                if base.isEmpty { base = "单据" }
            }
            func makeName(_ suffix: String) -> String {
                let stem = base + suffix
                return ext.isEmpty ? stem : "\(stem).\(ext)"
            }
            var candidate = makeName("")
            var n = 2
            while used.contains(candidate.lowercased()) {
                candidate = makeName(" \(n)")
                n += 1
            }
            used.insert(candidate.lowercased())
            out.append(candidate)
        }
        return out
    }
}

extension ShareTempFileStore {
    /// 一次把多份原件写入同一个带 `.complete` 数据保护的临时目录，保留给定顺序与文件名；
    /// 任一份写入失败立即删除整个目录并抛出（绝不留下半套外发副本）。
    /// 逐份读取并写入临时目录（autoreleasepool 限制单份驻留内存，绝不把 N 份原件 Data 同时堆在数组里）；
    /// 任一份不可读、写入失败或中途取消都删除整个临时目录并列出全部不可读项，绝不留下半套外发副本或磁盘垃圾。
    static func prepareBatchFromStore(
        items: [(stored: String, displayTitle: String, fileName: String)],
        store: DocumentStore = DocumentStore(),
        isCancelled: () -> Bool = { false }
    ) -> (urls: [URL]?, dir: URL?, failures: [String], cancelled: Bool) {
        prepareBatchCore(items: items, store: store, writeData: nil, isCancelled: isCancelled)
    }

    static func prepareBatchCore(
        items: [(stored: String, displayTitle: String, fileName: String)],
        store: DocumentStore = DocumentStore(),
        writeData: ((Data, URL) throws -> Void)? = nil,
        isCancelled: () -> Bool = { false }
    ) -> (urls: [URL]?, dir: URL?, failures: [String], cancelled: Bool) {
        guard !items.isEmpty else { return (nil, nil, [], false) }
        let writeFile: (Data, URL) throws -> Void = writeData ?? { data, dest in
            try data.write(to: dest, options: [.atomic, .completeFileProtection])
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share-Multi-\(UUID().uuidString)", isDirectory: true)
        var urls: [URL] = []
        var failedLabels: [String] = []
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.complete
            ])
            for item in items {
                if isCancelled() {
                    try? FileManager.default.removeItem(at: dir)
                    return (nil, nil, [], true)
                }
                let writeResult: (url: URL?, readable: Bool) = autoreleasepool {
                    guard let data = store.data(for: item.stored), !data.isEmpty else { return (nil, false) }
                    let dest = dir.appendingPathComponent(item.fileName)
                    do {
                        try writeFile(data, dest)
                        return (dest, true)
                    } catch {
                        return (nil, false)
                    }
                }
                if writeResult.readable, let url = writeResult.url {
                    urls.append(url)
                } else {
                    failedLabels.append("\(item.displayTitle)（外发名 \(item.fileName)）")
                }
            }
            if isCancelled() {
                try? FileManager.default.removeItem(at: dir)
                return (nil, nil, [], true)
            }
            guard failedLabels.isEmpty, urls.count == items.count else {
                try? FileManager.default.removeItem(at: dir)
                let labels = failedLabels.isEmpty ? ["临时副本写入不完整，请检查手机剩余空间后重试"] : failedLabels
                return (nil, nil, labels, false)
            }
            return (urls, dir, [], false)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return (nil, nil, ["临时副本写入失败：\(error.localizedDescription)"], false)
        }
    }

    static func writeBatch(items: [(data: Data, fileName: String)]) throws -> (urls: [URL], directory: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share-Multi-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.complete
            ])
            var urls: [URL] = []
            for item in items {
                let dest = dir.appendingPathComponent(item.fileName)
                try item.data.write(to: dest, options: [.atomic, .completeFileProtection])
                urls.append(dest)
            }
            return (urls, dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }
}


/// 搜索结果分享勾选裁剪：仅在最终搜索快照稳定后移除超出当前可见结果的选择；加载中的临时空列表不动选择。
nonisolated enum ShareSelectionPruning {
    static func prune(
        selectedIDs: Set<UUID>,
        visibleIDs: [UUID],
        isSnapshotStable: Bool
    ) -> (selection: Set<UUID>, removedCount: Int) {
        guard isSnapshotStable else { return (selectedIDs, 0) }
        let next = selectedIDs.intersection(Set(visibleIDs))
        return (next, selectedIDs.count - next.count)
    }
}

struct SharePreviewSnapshotItem: Equatable, Sendable {
    let id: UUID
    let memberID: UUID?
    let encounterID: UUID?
    let storedFileName: String
    let mimeType: String
    let displayTitle: String
    let fileName: String
    let metaLine: String
}

/// 多份/单份外发前预检：冻结预览顺序与外发文件名；发送前后复查 ID、成员、归属、原件引用与展示名，绝不暗中增减。
@MainActor
enum SharePrecheck {
    static func makeSnapshot(docs: [MedicalDocument]) -> [SharePreviewSnapshotItem] {
        let titles = docs.map { DocumentDisplayNaming.title(for: $0) }
        let exts = docs.map {
            ShareFileNaming.fileExtension(storedFileName: $0.storedFileName, originalFileName: $0.originalFileName, mimeType: $0.mimeType)
        }
        let names = ShareFileNaming.uniqueFileNames(titles: titles, extensions: exts)
        return docs.indices.map { idx in
            let d = docs[idx]
            let hosp = (d.hospital?.isEmpty == false ? d.hospital : d.encounter?.hospital) ?? "医院未填"
            let day = d.documentDate?.medicalDateString ?? "日期待补"
            return SharePreviewSnapshotItem(
                id: d.id, memberID: d.member?.id, encounterID: d.encounter?.id,
                storedFileName: d.storedFileName, mimeType: d.mimeType,
                displayTitle: titles[idx], fileName: names[idx], metaLine: "\(hosp) · \(day)"
            )
        }
    }

    struct Verification: Equatable {
        let ok: Bool
        let problems: [String]
    }

    static func verify(
        snapshot: [SharePreviewSnapshotItem],
        liveDocs: [MedicalDocument]
    ) -> Verification {
        guard !snapshot.isEmpty else {
            return Verification(ok: false, problems: ["所选文件为空，请返回重新选择"])
        }
        var problems: [String] = []
        if liveDocs.count != snapshot.count {
            problems.append("文件份数与预览不一致（预览 \(snapshot.count) 份，当前 \(liveDocs.count) 份）")
        }
        let count = min(snapshot.count, liveDocs.count)
        for idx in 0..<count {
            let exp = snapshot[idx]
            let doc = liveDocs[idx]
            let label = "《\(exp.displayTitle)》"
            if doc.isDeleted || doc.modelContext == nil || doc.id != exp.id {
                problems.append("第 \(idx + 1) 份\(label)已被删除或不存在")
                continue
            }
            if doc.member?.id != exp.memberID {
                problems.append("第 \(idx + 1) 份\(label)所属家人已变化")
            }
            if doc.encounter?.id != exp.encounterID {
                problems.append("第 \(idx + 1) 份\(label)归属就诊已变化")
            }
            if doc.storedFileName != exp.storedFileName {
                problems.append("第 \(idx + 1) 份\(label)原件已变化")
            }
            if DocumentDisplayNaming.title(for: doc) != exp.displayTitle {
                problems.append("第 \(idx + 1) 份\(label)名称已修改")
            }
        }
        if Set(snapshot.map(\.memberID)).count > 1 {
            problems.append("所选文件不属于同一位家人，请分开选择发送")
        }
        return Verification(ok: problems.isEmpty, problems: problems)
    }
}

import Foundation

/// 重复原件归属信息：区分同一成员重复与跨成员冲突，绝不自动移动或关联他人原件
struct DuplicateDocumentInfo: Equatable, Sendable {
    let documentID: UUID
    let fileName: String
    let ownerID: UUID?
    let ownerName: String
    let isSameMember: Bool

    init(documentID: UUID, fileName: String, ownerID: UUID?, ownerName: String, targetMemberID: UUID?) {
        self.documentID = documentID
        self.fileName = fileName
        self.ownerID = ownerID
        self.ownerName = ownerName
        self.isSameMember = (ownerID != nil && ownerID == targetMemberID)
    }

    @MainActor
    init(existing doc: MedicalDocument, targetMemberID: UUID?, fileName: String? = nil) {
        self.init(
            documentID: doc.id,
            fileName: fileName ?? doc.originalFileName,
            ownerID: doc.member?.id,
            ownerName: doc.member?.displayName ?? "其他家人",
            targetMemberID: targetMemberID
        )
    }
}

struct ImportFailureInfo: Equatable, Sendable {
    let itemLabel: String
    let reason: String
}

enum ImportRetrySource: Equatable, Sendable {
    case photos
    case files
    case scanner
}

/// 一次导入（拍照 / 相册 / 文件 / 外部分享）的完整落盘结果：逐项区分读取失败、截图拼接、落盘失败与重复归属
struct ImportOutcomeSummary: Equatable, Sendable {
    var savedDocumentIDs: [UUID] = []
    var stitchedSourceCount: Int = 0
    var duplicates: [DuplicateDocumentInfo] = []
    var failures: [ImportFailureInfo] = []
    var retrySource: ImportRetrySource? = nil
    var retryHint: String? = nil

    var hasAnyActivity: Bool {
        !savedDocumentIDs.isEmpty || !duplicates.isEmpty || !failures.isEmpty
    }

    var crossMemberDuplicates: [DuplicateDocumentInfo] {
        duplicates.filter { !$0.isSameMember }
    }

    mutating func recordDuplicate(_ info: DuplicateDocumentInfo) {
        guard !duplicates.contains(where: { $0.documentID == info.documentID }) else { return }
        duplicates.append(info)
    }

    func headline(memberName: String) -> String {
        if !savedDocumentIDs.isEmpty {
            if savedDocumentIDs.count == 1, stitchedSourceCount > 1 {
                return "\(stitchedSourceCount) 张截图已合成 1 份，已保存到\(memberName)"
            }
            if stitchedSourceCount > 1 {
                return "已保存到\(memberName)的档案 · \(savedDocumentIDs.count) 份（含 \(stitchedSourceCount) 张拼接截图）"
            }
            return "已保存到\(memberName)的档案 · \(savedDocumentIDs.count) 份"
        }
        if !duplicates.isEmpty && !failures.isEmpty {
            return "\(duplicates.count) 份已存在 · \(failures.count) 份未能保存"
        }
        if !duplicates.isEmpty {
            return duplicates.allSatisfy(\.isSameMember) ? "这些文件已在\(memberName)的档案中" : "这些文件已在其他家人的档案中"
        }
        return "\(failures.count) 份未能保存"
    }
}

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

struct OtherEncounterItem: Equatable, Sendable {
    let documentID: UUID
    let encounterID: UUID
    let label: String
}

/// 快捷添加时同批重复原件按第 4 节四态表分桶后的结果
struct QuickAttachDuplicateBuckets: Equatable, Sendable {
    var unfiledIDs: [UUID] = []
    var alreadyInTargetIDs: [UUID] = []
    var otherEncounterItems: [OtherEncounterItem] = []
    var otherMemberCount: Int = 0

    var isEmpty: Bool {
        unfiledIDs.isEmpty && alreadyInTargetIDs.isEmpty && otherEncounterItems.isEmpty && otherMemberCount == 0
    }
}

struct QuickAttachDispositionInput: Equatable, Sendable {
    let addedCount: Int
    let unfiledDuplicateCount: Int
    let alreadyInTargetCount: Int
    let otherEncounterCount: Int
    let otherMemberCount: Int
    let failureCount: Int
    let noticeCount: Int
}

enum QuickAttachFeedbackDisposition: Equatable, Sendable {
    case bannerAndHighlight
    case toastAndHighlightExisting
    case summarySheet
}

/// 快捷添加完成后的反馈分流（纯函数，避免互斥条件写死导致分支永不触发）：
/// - 纯新增且无其它附带项：底部撤销横幅 + 定位高亮，不弹窗；
/// - 零新增且仅为已在本次就诊：轻提示 + 原地高亮已有文件，不弹窗；
/// - 其余混合/重复待处理/失败/目标变动：汇总页如实列数。
func quickAttachFeedbackDisposition(_ input: QuickAttachDispositionInput) -> QuickAttachFeedbackDisposition {
    let hasOtherSideItems = input.unfiledDuplicateCount > 0 || input.otherEncounterCount > 0
        || input.otherMemberCount > 0 || input.failureCount > 0 || input.noticeCount > 0
    if input.addedCount > 0, input.alreadyInTargetCount == 0, !hasOtherSideItems {
        return .bannerAndHighlight
    }
    if input.addedCount == 0, input.alreadyInTargetCount > 0, !hasOtherSideItems {
        return .toastAndHighlightExisting
    }
    return .summarySheet
}

/// 一次导入（拍照 / 相册 / 文件 / 外部分享）的完整落盘结果：逐项区分读取失败、截图拼接、落盘失败与重复归属
struct ImportOutcomeSummary: Equatable, Sendable {
    var savedDocumentIDs: [UUID] = []
    var stitchedSourceCount: Int = 0
    /// 拼接输出本身真正成功保存的截图来源张数（若拼接件重复或失败则为 0，避免把未存上的拼接件写成已保存）
    var savedStitchedSourceCount: Int = 0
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

    var sameMemberDuplicates: [DuplicateDocumentInfo] {
        duplicates.filter(\.isSameMember)
    }

    mutating func recordDuplicate(_ info: DuplicateDocumentInfo) {
        guard !duplicates.contains(where: { $0.documentID == info.documentID }) else { return }
        duplicates.append(info)
    }

    /// 只有整批全部新增成功、无任何失败或重复件时才为 true
    var isPureSuccess: Bool {
        !savedDocumentIDs.isEmpty && failures.isEmpty && duplicates.isEmpty
    }

    var needsAttention: Bool {
        !failures.isEmpty || !crossMemberDuplicates.isEmpty
    }

    func headline(memberName: String) -> String {
        let saved = savedDocumentIDs.count
        let failed = failures.count
        let sameDup = sameMemberDuplicates.count
        let crossDup = crossMemberDuplicates
        if saved > 0 {
            if isPureSuccess {
                if saved == 1, savedStitchedSourceCount > 1 {
                    return "\(savedStitchedSourceCount) 张截图已合成 1 份，已保存到\(memberName)"
                }
                if savedStitchedSourceCount > 1 {
                    return "已保存到\(memberName)的档案 · \(saved) 份（含 \(savedStitchedSourceCount) 张拼接截图）"
                }
                return "已保存到\(memberName)的档案 · \(saved) 份"
            }
            var parts = ["\(memberName)已保存 \(saved) 份"]
            if failed > 0 { parts.append("另 \(failed) 份未保存") }
            if !crossDup.isEmpty {
                let owners = Array(Set(crossDup.map(\.ownerName))).sorted()
                if owners.count == 1, let owner = owners.first {
                    parts.append("\(crossDup.count) 份已在\(owner)档案")
                } else {
                    parts.append("\(crossDup.count) 份已在其他家人档案")
                }
            }
            if sameDup > 0 { parts.append("\(sameDup) 份已存在") }
            return parts.joined(separator: "，")
        }
        var parts: [String] = []
        if sameDup > 0 { parts.append("\(sameDup) 份已在\(memberName)档案") }
        if !crossDup.isEmpty {
            let grouped = Dictionary(grouping: crossDup, by: \.ownerName)
            for owner in grouped.keys.sorted() {
                parts.append("\(grouped[owner]?.count ?? 0) 份已在\(owner)档案")
            }
        }
        if failed > 0 {
            parts.append(parts.isEmpty ? "\(failed) 份未能保存" : "\(failed) 份未保存")
        }
        return parts.joined(separator: " · ")
    }
}

/// 每批导入/分享独立结果快照：进入展示队列后不再依赖全局静态「最近一批」字段，防止连续分享互相覆盖
struct PendingImportBatch: Equatable, Sendable, Identifiable {
    let id: UUID
    let memberID: UUID?
    let memberName: String
    let documentIDs: [UUID]
    let outcome: ImportOutcomeSummary

    init(id: UUID = UUID(), memberID: UUID?, memberName: String, documentIDs: [UUID], outcome: ImportOutcomeSummary) {
        self.id = id
        self.memberID = memberID
        self.memberName = memberName
        self.documentIDs = documentIDs
        self.outcome = outcome
    }
}

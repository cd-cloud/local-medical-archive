import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class PersistenceErrors {
    static let shared = PersistenceErrors()
    var message: String?
}

/// 事务失败时的安全撤销保护：
/// - 若进入操作前上下文没有未保存修改，直接整体 `rollback()`；
/// - 若已有其他页面（如用户正在前台编辑的表单）的未保存修改，只删除本次操作新插入的对象，绝不全局 rollback 误杀前台输入。
@MainActor
struct ContextChangeGuard {
    private let hadUnsavedInsertsOrDeletes: Bool
    private let priorInsertedIDs: Set<PersistentIdentifier>

    init(_ context: ModelContext) {
        // iOS ≤ 26 SwiftData 的 context.hasChanges 在 save() 后可能残留 true；
        // 以 insertedModelsArray / deletedModelsArray 判断是否存在未保存的插入或删除更准确
        priorInsertedIDs = Set(context.insertedModelsArray.map(\.persistentModelID))
        hadUnsavedInsertsOrDeletes = !priorInsertedIDs.isEmpty || !context.deletedModelsArray.isEmpty
    }

    func undo(on context: ModelContext) {
        if !hadUnsavedInsertsOrDeletes {
            context.rollback()
        } else {
            for model in context.insertedModelsArray where !priorInsertedIDs.contains(model.persistentModelID) {
                context.delete(model)
            }
        }
    }
}

/// 唯一持久化写入通道（不再对外暴露裸 `commit` / `save`，从结构上杜绝“先改后存”漏回滚）：
/// - `transaction`：在保护块内完成“修改 + 保存”，任一步抛错即撤回本次修改并继续抛出（供仓库/服务层使用）；
/// - `update`：供界面动作调用，失败时撤回修改并统一弹出错误提示。
@MainActor
enum Persistence {
    @discardableResult
    static func transaction<T>(_ context: ModelContext, _ action: () throws -> T) throws -> T {
        let guardState = ContextChangeGuard(context)
        do {
            let result = try action()
            try context.save()
            return result
        } catch {
            guardState.undo(on: context)
            throw error
        }
    }

    @discardableResult
    static func update(_ context: ModelContext, _ action: () throws -> Void) -> Bool {
        do {
            try transaction(context, action)
            return true
        } catch {
            PersistenceErrors.shared.message = "操作未完成，未保存的修改已撤回。请检查输入或手机剩余空间后重试。\n\(error.localizedDescription)"
            return false
        }
    }
}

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
    private let hadPriorChanges: Bool
    private let priorInsertedIDs: Set<PersistentIdentifier>

    init(_ context: ModelContext) {
        hadPriorChanges = context.hasChanges
        priorInsertedIDs = Set(context.insertedModelsArray.map(\.persistentModelID))
    }

    func undo(on context: ModelContext) {
        if !hadPriorChanges {
            context.rollback()
        } else {
            for model in context.insertedModelsArray where !priorInsertedIDs.contains(model.persistentModelID) {
                context.delete(model)
            }
        }
    }
}

/// Roll back a failed transaction so a later autosave cannot commit a failed action.
@MainActor
enum Persistence {
    static func commit(_ context: ModelContext) throws {
        try context.save()
    }

    @discardableResult
    static func perform(_ context: ModelContext, _ action: () throws -> Void) -> Bool {
        let guardState = ContextChangeGuard(context)
        do { try action(); return true }
        catch {
            guardState.undo(on: context)
            PersistenceErrors.shared.message = "操作未完成，未保存的修改已撤回。请检查输入或手机剩余空间后重试。\n\(error.localizedDescription)"
            return false
        }
    }

    static func save(_ context: ModelContext) -> Bool {
        perform(context) { try commit(context) }
    }

    /// 将模型修改与提交放在同一个保护块内：若提交失败，能正确回到操作前状态，而不是把进入保护块前就已修改的对象误判为“前台既有修改”。
    @discardableResult
    static func update(_ context: ModelContext, _ action: () throws -> Void) -> Bool {
        perform(context) {
            try action()
            try commit(context)
        }
    }
}

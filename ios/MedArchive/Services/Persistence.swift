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
/// - 若进入事务前上下文完全干净，直接 `rollback()` 回到干净状态（不残留 `hasChanges`）；
/// - 若进入前已有未保存修改（含纯属性编辑），绝不全局 `rollback()` 误杀前台输入，只删除本次操作新插入的对象。
@MainActor
struct ContextChangeGuard {
    private let hadPriorChanges: Bool
    private let priorInsertedIDs: Set<PersistentIdentifier>

    init(_ context: ModelContext) {
        priorInsertedIDs = Set(context.insertedModelsArray.map(\.persistentModelID))
        hadPriorChanges = context.hasChanges
            || !priorInsertedIDs.isEmpty
            || !context.deletedModelsArray.isEmpty
            || !context.changedModelsArray.isEmpty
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

@MainActor
private final class PersistenceContextState {
    var depth = 0
    var pendingError: Error?
    var postCommit: [() -> Void] = []
}

/// 唯一持久化写入通道：
/// - 同一 `ModelContext` 的嵌套 `transaction` / `update` 合并为一笔事务，只有最外层调用一次 `context.save()`，杜绝内层提前提交导致外层无法撤回；
/// - 嵌套层一旦抛错即记录 `pendingError` 并继续抛出：即使内层 `Persistence.update` 吞错返回 false、或外层闭包捕获后继续执行，最外层在保存前也会拒绝提交并整体回滚，绝不部分落库；
/// - 最外层失败由 `ContextChangeGuard` 撤回修改（上下文原本干净时 `rollback()` 到 `hasChanges == false`），`update` 额外向用户展示错误提示。
@MainActor
enum Persistence {
    private static var states: [ObjectIdentifier: PersistenceContextState] = [:]
    /// 测试专用提交前故障注入钩子（默认 nil；仅最外层事务 `context.save()` 前调用一次，抛错走统一回滚路径）。
    static var beforeSaveHookForTesting: ((ModelContext) throws -> Void)?

    @discardableResult
    static func transaction<T>(_ context: ModelContext, _ action: () throws -> T) throws -> T {
        let key = ObjectIdentifier(context)
        let state: PersistenceContextState
        let isOutermost: Bool
        if let active = states[key], active.depth > 0 {
            state = active
            isOutermost = false
        } else {
            state = PersistenceContextState()
            states[key] = state
            isOutermost = true
        }
        state.depth += 1
        defer {
            state.depth -= 1
            if isOutermost { states.removeValue(forKey: key) }
        }

        if !isOutermost {
            do {
                return try action()
            } catch {
                if state.pendingError == nil { state.pendingError = error }
                throw error
            }
        }

        let guardState = ContextChangeGuard(context)
        do {
            let result = try action()
            if let pending = state.pendingError { throw pending }
            if let hook = beforeSaveHookForTesting { try hook(context) }
            try context.save()
            let committedActions = state.postCommit
            state.postCommit.removeAll()
            for committedAction in committedActions { committedAction() }
            return result
        } catch {
            state.postCommit.removeAll()
            guardState.undo(on: context)
            throw error
        }
    }

    /// 注册只应在事务真正提交后执行的副作用（如物理原件删除）：嵌套在事务内时排队到最外层 save 成功后执行；事务回滚则丢弃，不在事务内立即执行。
    static func afterCommit(_ context: ModelContext, _ work: @escaping () -> Void) {
        if let state = states[ObjectIdentifier(context)], state.depth > 0 {
            state.postCommit.append(work)
        } else {
            work()
        }
    }

    @discardableResult
    static func update(_ context: ModelContext, _ action: () throws -> Void) -> Bool {
        let isOutermost = (states[ObjectIdentifier(context)]?.depth ?? 0) == 0
        do {
            try transaction(context, action)
            return true
        } catch {
            if isOutermost {
                PersistenceErrors.shared.message = "操作未完成，未保存的修改已撤回。请检查输入或手机剩余空间后重试。\n\(error.localizedDescription)"
            }
            return false
        }
    }
}

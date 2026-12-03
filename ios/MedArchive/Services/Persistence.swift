import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class PersistenceErrors {
    static let shared = PersistenceErrors()
    var message: String?
}

/// Roll back a failed transaction so a later autosave cannot commit a failed action.
@MainActor
enum Persistence {
    static func commit(_ context: ModelContext) throws {
        do { try context.save() }
        catch {
            context.rollback()
            throw error
        }
    }

    @discardableResult
    static func perform(_ context: ModelContext, _ action: () throws -> Void) -> Bool {
        do { try action(); return true }
        catch {
            context.rollback()
            PersistenceErrors.shared.message = "操作未完成，未保存的修改已撤回。请检查输入或手机剩余空间后重试。\n\(error.localizedDescription)"
            return false
        }
    }

    static func save(_ context: ModelContext) -> Bool {
        perform(context) { try commit(context) }
    }
}

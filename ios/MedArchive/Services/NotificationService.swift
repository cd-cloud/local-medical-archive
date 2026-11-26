import Foundation
import SwiftData
import UserNotifications

/// 本地复诊/复查提醒:完全离线,不经过任何推送服务器。
@MainActor
enum NotificationService {
    private static let enabledKey = "medarchive.notifications.enabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        isEnabled = granted
        return granted
    }

    static func identifier(for todoID: UUID) -> String { "todo-\(todoID.uuidString)" }

    /// 在截止日当天上午 09:00 本地提醒
    static func schedule(for todo: ActionItemRecord) {
        let id = identifier(for: todo.id)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard isEnabled, !todo.isDone, !todo.isCancelled, let due = todo.dueDate else { return }

        var comps = Calendar.current.dateComponents([.year, .month, .day], from: due)
        comps.hour = 9
        comps.minute = 0
        guard let fireDate = Calendar.current.date(from: comps), fireDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "就诊档案 · 今日待办"
        content.body = "\(todo.member?.displayName ?? "家人")：\(todo.title)"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func cancel(for todoID: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier(for: todoID)])
    }

    /// 同步全部待办提醒(进入前台或修改待办后调用)
    static func rescheduleAll(context: ModelContext) {
        guard isEnabled else { return }
        let todos = (try? context.fetch(FetchDescriptor<ActionItemRecord>())) ?? []
        for todo in todos { schedule(for: todo) }
    }
}

import Foundation
import SwiftData
import UserNotifications

/// 本地复诊/复查提醒:完全离线,不经过任何推送服务器。
@MainActor
enum NotificationService {
    private static let enabledKey = "medarchive.notifications.enabled"
    private static let hideDetailKey = "medarchive.notifications.hideDetail"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// 默认在锁屏通知中隐藏成员姓名与病情详情,避免通知预览泄露敏感信息
    static var hideSensitiveDetail: Bool {
        get { UserDefaults.standard.object(forKey: hideDetailKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: hideDetailKey) }
    }

    static func notificationBody(member: String, title: String) -> String {
        hideSensitiveDetail ? "您有一条待办事项今日到期，点击查看" : "\(member)：\(title)"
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
        content.body = notificationBody(member: todo.member?.displayName ?? "家人", title: todo.title)
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func cancel(for todoID: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier(for: todoID)])
    }

    static func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    /// 同步全部待办提醒(进入前台或修改待办后调用)
    static func rescheduleAll(context: ModelContext) {
        guard isEnabled else { return }
        let todos = (try? context.fetch(FetchDescriptor<ActionItemRecord>())) ?? []
        for todo in todos { schedule(for: todo) }
    }

    private static var didHintDeniedThisSession = false

    /// 仅当提醒未开启且待办截止日期为今天或未来时才需要引导开启(历史单据上的过期复查不打扰)
    static func shouldPromptForReminder(dueDate: Date?, now: Date = Date()) -> Bool {
        guard let dueDate, !isEnabled else { return false }
        let cal = Calendar.current
        return cal.startOfDay(for: dueDate) >= cal.startOfDay(for: now)
    }

    /// 保存带截止日期的待办后调用:首次使用时顺势询问通知权限,避免提醒开关深藏设置导致到期不响。
    static func promptForReminderIfNeeded(dueDate: Date?, state: AppState, context: ModelContext) {
        guard shouldPromptForReminder(dueDate: dueDate) else { return }
        Task { @MainActor in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            switch status {
            case .notDetermined:
                let granted = await requestAuthorization()
                if granted {
                    rescheduleAll(context: context)
                    state.toastMessage = "已开启待办到期当天上午 9 点本地提醒"
                } else if !didHintDeniedThisSession {
                    didHintDeniedThisSession = true
                    state.toastMessage = "未开启系统通知，可在「设置与备份 → 隐私锁与提醒」中开启待办提醒"
                }
            case .denied:
                if !didHintDeniedThisSession {
                    didHintDeniedThisSession = true
                    state.toastMessage = "系统通知未开启，可在「隐私锁与提醒」中前往设置开启待办提醒"
                }
            default:
                break
            }
        }
    }
}

import UIKit

/// 为批量 OCR、备份导入/导出申请短暂后台运行时间，避免切后台或锁屏瞬间在文件/数据库写入中途被系统挂起。
@MainActor
final class BackgroundTaskGuard {
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard taskID != .invalid else { return }
        let id = taskID
        taskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}

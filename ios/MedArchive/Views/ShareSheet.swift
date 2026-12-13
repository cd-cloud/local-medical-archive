import SwiftUI
import UIKit

/// 系统分享面板：通过 completionWithItemsHandler 区分「取消 / 分享失败 / 完成分享」。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: ((Bool, Error?) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            let callback = context.coordinator.onComplete
            DispatchQueue.main.async {
                callback?(completed, error)
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        context.coordinator.onComplete = onComplete
    }

    final class Coordinator {
        var onComplete: ((Bool, Error?) -> Void)?
        init(onComplete: ((Bool, Error?) -> Void)?) {
            self.onComplete = onComplete
        }
    }
}

/// 备份分享结果状态机：只有系统确认完成且无错误时才推进「上次完成分享」时间；取消或失败保留旧时间。
enum BackupExportShareTracker {
    static func updatedTimestamp(
        previous: Double, completed: Bool, error: (any Error)?, now: Date = Date()
    ) -> Double {
        guard completed, error == nil else { return previous }
        return now.timeIntervalSince1970
    }
}

import Foundation

/// 主 App 与共享服务统一配置常量与线程安全日期格式化工具。
enum AppConfig {
    static let appGroupID = "group.com.cdcloud.localmedicalarchive"
    /// 纯手机本地加密备份与恢复（导出到「文件」/ iCloud 云盘，换新手机后导入恢复）
    static let isLocalBackupEnabled = true
    /// 电脑端互通：后续版本作为可选附加能力开启
    static let isDesktopBackupInteropEnabled = false

    static let sourceCodeURL = URL(string: "https://github.com/cd-cloud/local-medical-archive")!

    static var appVersionDisplay: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
    }
}

/// 线程安全的日期格式化缓存(用 NSLock 保护 DateFormatter,防止后台任务并发访问竞态)。
enum CachedDateFormatters {
    private static let lock = NSLock()

    private static let medicalFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let backupStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static func formatMedicalDate(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return medicalFormatter.string(from: date)
    }

    static func parseISODate(_ raw: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return isoFormatter.date(from: raw)
    }

    static func formatBackupStamp(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return backupStampFormatter.string(from: date)
    }
}

extension Date {
    var medicalDateString: String {
        CachedDateFormatters.formatMedicalDate(self)
    }
}

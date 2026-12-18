import Foundation

enum MoreDestination: Hashable {
    case conditions, expenses, checkupComparison, aiOrganize, aiSettings, settings
    case familyMembers, privacyAlerts, backupSettings, externalAIHandoffGuide
}

enum RecordsDestination: Hashable {
    case inbox, search, documents, encounter(UUID)
}

enum RecordsSubTab: String, Hashable {
    case encounters, indicators
}

enum AppTab: String, Hashable {
    case records, more
}

@MainActor
@Observable
final class AppState {
    private static let memberKey = "lma_selected_member_id"

    var selectedMemberID: UUID? {
        didSet {
            if let id = selectedMemberID {
                UserDefaults.standard.set(id.uuidString, forKey: Self.memberKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.memberKey)
            }
        }
    }
    var selectedTab: AppTab = .records
    var recordsSubTab: RecordsSubTab = .encounters
    var selectedIndicatorID: UUID?
    var recordsPath: [RecordsDestination] = []
    var morePath: [MoreDestination] = []
    var toastMessage: String?
    var showAddMember = false {
        didSet {
            if showAddMember && !guardWritableArchive() { showAddMember = false }
        }
    }
    /// 全局「+」录入弹层开关（任意页面点击底部中间 + 弹出）
    var showCaptureSheet = false {
        didSet {
            if showCaptureSheet && !guardWritableArchive() { showCaptureSheet = false }
        }
    }
    var autoReviewDocID: UUID?
    var pendingReviewBatchIDs: [UUID] = []
    /// 外部分享产生的独立批次结果队列：每批快照在投递箱入库后立即捕获，按先进先出依次展示，绝不覆盖或丢弃
    var pendingSharedBatches: [PendingImportBatch] = []
    var pendingBackupURL: URL?
    /// 系统「用其他应用打开」传入的 PDF/图片原件 URL：由统一导入协调器在解锁且非演示档时消费并复用文件导入管道
    var pendingOpenDocumentURL: URL?
    /// 文档扫描相机打开期间标记,供隐私遮罩判断是否为首次相机权限弹窗
    var isScannerActive = false
    /// 系统相册/扫描/文件选择器任一打开期间为 true，防止底栏「+」重入冲突丢失选择结果
    var isCapturePickerActive = false
    /// 本地数据库打开失败降级为内存模式：重启即丢数据，必须常驻警示并禁止新增录入
    var isInMemoryFallback = false
    /// 用户从演示档案点「建我自己的档案」：先创建正式成员，成功后再安全清理演示样本；取消则不动演示数据
    var clearDemoAfterCreatingMember = false

    @discardableResult
    func guardWritableArchive() -> Bool {
        guard !isInMemoryFallback else {
            toastMessage = "当前为临时模式，数据不会被保存，请重启 App 后再录入"
            return false
        }
        return true
    }

    func navigateToInbox() {
        selectedTab = .records
        recordsPath = [.inbox]
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.memberKey) {
            selectedMemberID = UUID(uuidString: raw)
        }
        #if DEBUG
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-InitialTab"),
           let raw = ProcessInfo.processInfo.arguments[safe: idx + 1],
           let tab = AppTab(rawValue: raw) {
            selectedTab = tab
        }
        #endif
    }

    func selectMember(from members: [FamilyMember]) {
        if let id = selectedMemberID, members.contains(where: { $0.id == id }) { return }
        selectedMemberID = members.first(where: { !ArchiveRepository.isDemoMember($0) })?.id ?? members.first?.id
    }
}

extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension Optional where Wrapped == UUID {
    /// 无选中成员时返回不可能命中的随机哨兵 UUID，避免 `#Predicate` 中 `nil == nil` 反向匹配到无归属记录
    var orUnmatchable: UUID { self ?? UUID() }
}

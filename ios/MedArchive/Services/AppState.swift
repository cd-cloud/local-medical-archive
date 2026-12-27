import Foundation

enum MoreDestination: Hashable {
    case conditions, expenses, checkupComparison, aiOrganize, aiSettings, settings
    case familyMembers, privacyAlerts, backupSettings, externalAIHandoffGuide
}

enum RecordsDestination: Hashable {
    case inbox, search, documents, encounter(UUID), collection(UUID)
}

enum RecordsSubTab: String, Hashable {
    case encounters, indicators
}

enum AppTab: String, Hashable {
    case records, more
}

enum QuickAttachEntry: Equatable {
    case scan, photos, files, savedDocuments
}

/// 就诊详情发起的一次快捷添加请求：绑定成员与就诊 ID，由统一协调器消费
struct QuickAttachRequest: Equatable {
    let id: UUID
    let memberID: UUID
    let encounterID: UUID
    let entry: QuickAttachEntry

    init(memberID: UUID, encounterID: UUID, entry: QuickAttachEntry, id: UUID = UUID()) {
        self.id = id
        self.memberID = memberID
        self.encounterID = encounterID
        self.entry = entry
    }
}

struct QuickAttachTarget: Equatable {
    let memberID: UUID
    let encounterID: UUID
    let label: String
}

struct DocumentHighlightRequest: Equatable {
    let id: UUID
    let encounterID: UUID
    let documentIDs: [UUID]

    init(encounterID: UUID, documentIDs: [UUID], id: UUID = UUID()) {
        self.id = id
        self.encounterID = encounterID
        self.documentIDs = documentIDs
    }
}

struct UndoAttachmentPrompt: Identifiable, Equatable {
    let id: UUID
    let message: String
    let receipt: AttachmentReceipt
    /// 跨多个就诊分簇归档时附带的其余撤销回执：点一次「撤销」逆序撤回全部关联，退回原件到待整理
    let extraReceipts: [AttachmentReceipt]
    let generation: UInt

    init(message: String, receipt: AttachmentReceipt, extraReceipts: [AttachmentReceipt] = [], generation: UInt, id: UUID = UUID()) {
        self.id = id
        self.message = message
        self.receipt = receipt
        self.extraReceipts = extraReceipts
        self.generation = generation
    }
}

struct ToastUndoAction: Identifiable {
    let id: UUID
    let label: String
    let perform: @MainActor () -> Void

    init(label: String = "撤销", id: UUID = UUID(), perform: @escaping @MainActor () -> Void) {
        self.id = id
        self.label = label
        self.perform = perform
    }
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
    var toastMessage: String? {
        didSet {
            toastUndoAction = nil
            if toastMessage != nil { toastSerial += 1 }
        }
    }
    private(set) var toastSerial = 0
    var toastUndoAction: ToastUndoAction?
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
    /// 外部 scheme 或微信指引「发好了回到档案」发出的接力信号：协调器收起遮挡的录入面板并弹出保存确认页
    var reviewInboxOpenToken = 0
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

    /// 就诊详情快捷添加：一次性请求由协调器消费，目标绑定到当前请求，完成/取消/切成员即清除
    var quickAttachRequest: QuickAttachRequest?
    var quickAttachTarget: QuickAttachTarget?
    /// 底栏「+」在就诊详情可见时请求打开该就诊的「添加文件」菜单
    var encounterAddFilesMenuRequest: UUID?
    /// 当前正在显示的就诊详情 ID（用于判断添加完成后是否仍在原就诊，避免强制跳回）
    var activeEncounterDetailID: UUID?
    /// 新增/定位文件滚动与高亮请求
    var documentHighlightRequest: DocumentHighlightRequest?
    /// 可撤销横幅（快捷添加完成后显示「已添加 N 份文件 · 撤销」，直到用户关闭、执行新操作或切换成员）
    var undoAttachmentPrompt: UndoAttachmentPrompt?
    /// 文件归属写入代次：每次快捷回执或外部归档/移出写入都递增，用于判定撤销回执是否已过期
    var attachmentGeneration: UInt = 0

    @discardableResult
    func guardWritableArchive() -> Bool {
        guard !isInMemoryFallback else {
            toastMessage = "当前为临时模式，数据不会被保存，请重启 App 后再录入"
            return false
        }
        return true
    }

    /// 统一弹出 toast：先赋 message 触发 didSet 清掉旧撤销，再挂本次 undo，避免新提示残留上一提示的撤销按钮
    func presentToast(_ message: String, undo: ToastUndoAction? = nil) {
        toastMessage = message
        toastUndoAction = undo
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

    /// 全局成员切换器切换就诊人：清空跨成员页面栈与指标选中态，避免停留在旧成员页面。
    /// 页面内局部筛选（如全局搜索的成员筛选）直接改 `selectedMemberID`，不走此方法以免误弹当前页。
    func switchSelectedMember(to id: UUID) {
        guard selectedMemberID != id else { return }
        selectedMemberID = id
        recordsPath = []
        morePath = []
        selectedIndicatorID = nil
    }
}

extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension UUID {
    /// 固定空成员哨兵 UUID：不用随机 UUID 以免空成员时每次 body 求值都生成新谓词参数导致 @Query 重订阅抖动
    static let unmatchableSentinel = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()
}

extension Optional where Wrapped == UUID {
    /// 无选中成员时返回不可能命中的固定哨兵 UUID，避免 `#Predicate` 中 `nil == nil` 反向匹配到无归属记录
    var orUnmatchable: UUID { self ?? UUID.unmatchableSentinel }
}

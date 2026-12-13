import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// 首个固化版本基线（v0.2.26 起）：后续模型变更请新增 SchemaV2+ 并在 MigrationPlan 中追加迁移阶段。
enum MedArchiveSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ExpenseRecord.self, MedicationRecord.self,
        ]
    }
}

enum MedArchiveMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [MedArchiveSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

@main
struct MedArchiveApp: App {
    @State private var lockService = AppLockService()
    @State private var appState = AppState()
    @State private var isLaunching = true
    @State private var isSeedReady = false
    @State private var isInMemoryFallback: Bool
    @Environment(\.scenePhase) private var scenePhase

    let container: ModelContainer

    init() {
        let (container, isFallback) = Self.makeContainer()
        self.container = container
        _isInMemoryFallback = State(initialValue: isFallback)
        let initialState = AppState()
        initialState.isInMemoryFallback = isFallback
        _appState = State(initialValue: initialState)
    }

    private var launchMinimumDuration: TimeInterval {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-LaunchOverlayDemo") { return 1.2 }
        if args.contains("-InMemoryStore") || args.contains("-DisableAppLock") { return 0 }
        #endif
        return 1.0
    }

    /// 单元测试以 MedArchive.app 为 TEST_HOST 运行：使用内存容器并跳过完整 UI 场景，
    /// 避免宿主磁盘库、锁屏窗口与后台恢复任务和并发单测互相干扰；XCUITest 独立启动 App 时不命中此分支。
    static var isUnitTestHost: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static func makeContainer() -> (ModelContainer, isFallback: Bool) {
        let schema = Schema(versionedSchema: MedArchiveSchemaV1.self)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-SimulateMemoryFallback") {
            let fallback = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
            Task { @MainActor in
                PersistenceErrors.shared.message = "本地数据库打开失败，已进入临时模式（本次修改不会被保存）。请重启 App 后重试。"
            }
            return (fallback, true)
        }
        let inMemory = isUnitTestHost || ProcessInfo.processInfo.arguments.contains("-InMemoryStore")
        #else
        let inMemory = false
        #endif
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            let container = try ModelContainer(
                for: schema, migrationPlan: MedArchiveMigrationPlan.self, configurations: [config]
            )
            if !inMemory {
                applyDatabaseFileProtection()
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                Task { @MainActor in
                    Persistence.update(container.mainContext) { try ArchiveRepository(context: container.mainContext).loadDemoIfNeeded() }
                    applyDatabaseFileProtection()
                }
            }
            #endif
            return (container, false)
        } catch {
            // 数据库损坏或迁移失败时不再 fatalError 闪退：降级为内存容器并明确告知用户本次修改不会被保存
            let fallbackSchema = Schema(versionedSchema: MedArchiveSchemaV1.self)
            let fallback = try! ModelContainer(
                for: fallbackSchema,
                configurations: [ModelConfiguration(schema: fallbackSchema, isStoredInMemoryOnly: true)]
            )
            let reason = error.localizedDescription
            Task { @MainActor in
                PersistenceErrors.shared.message = "本地数据库打开失败，已进入临时模式（本次修改不会被保存）。请重启 App 后重试。\n\(reason)"
            }
            return (fallback, true)
        }
    }

    /// 为 SwiftData 结构化数据库主文件与 WAL/SHM 启用锁屏即加密(NSFileProtectionComplete),与原件保护级别一致。
    private static func applyDatabaseFileProtection() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        for name in ["default.store", "default.store-wal", "default.store-shm"] {
            let url = appSupport.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            if Self.isUnitTestHost {
                EmptyView()
            } else {
                appSceneContent
            }
        }
    }

    private var appSceneContent: some View {
        RootTabView()
                .modelContainer(container)
                .environment(lockService)
                .environment(appState)
                .tint(AppTheme.primary)
                .task { @MainActor in
                    Persistence.update(container.mainContext) { try ArchiveRepository(context: container.mainContext).ensureSeedIndicators() }
                    Self.applyDatabaseFileProtection()
                    if !lockService.isLocked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                    #if DEBUG
                    if let jsonArg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-UITestAIPasteJSON=") }) {
                        UIPasteboard.general.string = String(jsonArg.dropFirst("-UITestAIPasteJSON=".count))
                    }
                    #endif
                    isSeedReady = true
                }
                .alert("提示", isPresented: Binding(
                    get: { PersistenceErrors.shared.message != nil },
                    set: { if !$0 { PersistenceErrors.shared.message = nil } }
                )) {
                    Button("知道了", role: .cancel) { PersistenceErrors.shared.message = nil }
                } message: { Text(PersistenceErrors.shared.message ?? "") }
                .onChange(of: lockService.isLocked) { _, locked in
                    if !locked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    if !lockService.isLocked {
                        DocumentIngestService.resumePending(context: container.mainContext)
                        processSharedInboxIfUnlocked()
                    }
                }
                .onOpenURL { url in
                    guard AppConfig.isLocalBackupEnabled else { return }
                    appState.pendingBackupURL = url
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        // 无论相机是否打开,只要离开前台即锁定,防止从扫描页切走再回来绕过面容验证
                        lockService.lock()
                    } else if newPhase == .active {
                        if !lockService.isLocked {
                            DocumentIngestService.resumePending(context: container.mainContext)
                            processSharedInboxIfUnlocked()
                        }
                    }
                }
                .background(
                    // 独立高层级 UIWindow:锁屏页与后台遮罩覆盖所有已打开的 .sheet,并进入多任务快照
                    PrivacyOverlayHost(
                        isLocked: lockService.isLocked && !isLaunching,
                        showShield: shouldShowPrivacyShield,
                        isSceneActive: scenePhase == .active,
                        lockService: lockService
                    )
                )
                .overlay {
                    if isLaunching {
                        LaunchLoadingView(
                            isReady: isSeedReady,
                            minimumDuration: launchMinimumDuration
                        ) {
                            withAnimation(.easeOut(duration: 0.3)) {
                                isLaunching = false
                            }
                        }
                        .transition(.opacity)
                    }
                }
    }

    /// 扫描页仅在系统相机权限弹窗（.notDetermined 触发的 .inactive）期间豁免遮罩；
    /// 权限已决定后，上滑进入多任务切换器（.inactive）或退后台（.background）一律盖遮罩，防止快照泄露单据。
    private var shouldShowPrivacyShield: Bool {
        if scenePhase == .background { return true }
        if scenePhase == .inactive {
            let awaitingCameraPermission = appState.isScannerActive
                && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
            return !awaitingCameraPermission
        }
        return false
    }

    /// 仅在已通过面容/密码解锁且数据库未降级为内存模式时处理微信等分享投递箱：
    /// 内存模式下重启即丢数据，绝不能读取并删除投递箱里的真实原件。
    @MainActor
    private func processSharedInboxIfUnlocked() {
        guard !lockService.isLocked, !isInMemoryFallback, UIApplication.shared.isProtectedDataAvailable else { return }
        let sharedCount = SharedInboxService.processPendingOnForeground(context: container.mainContext) { docs in
            appState.pendingReviewBatchIDs = docs.map(\.id)
            appState.selectedTab = .records
            appState.autoReviewDocID = docs[0].id
        }
        if sharedCount > 0 {
            let name = SharedInboxService.lastTargetMemberName ?? "当前成员"
            let dup = SharedInboxService.lastDuplicateCount
            let dupHint = dup > 0 ? "（另有 \(dup) 份重复原件已跳过）" : ""
            let stitched = SharedInboxService.lastStitchedScreenshotCount
            let stitchHint = stitched > 0 ? "，\(stitched) 张重叠截图已拼为长报告" : ""
            appState.toastMessage = "已接收 \(sharedCount) 份分享单据\(stitchHint)，正在归入「\(name)」\(dupHint)"
        } else if SharedInboxService.lastDuplicateCount > 0 {
            appState.toastMessage = "分享的 \(SharedInboxService.lastDuplicateCount) 份原件已存在（单一原件库），已跳过重复导入"
        }
        let failed = SharedInboxService.lastFailureCount
        let discarded = SharedInboxService.lastDiscardedCount
        if failed > 0 && discarded > 0 {
            PersistenceErrors.shared.message = "\(failed) 份分享文件未能入库（原件仍保留在投递箱，可重试）；另有 \(discarded) 份损坏或不完整的分享缓存已清理，请从原 App 重新分享。"
        } else if failed > 0 {
            PersistenceErrors.shared.message = "有 \(failed) 份分享文件未能入库，原件仍保留在投递箱。请检查手机空间后返回 App 重试。"
        } else if discarded > 0 {
            PersistenceErrors.shared.message = "有 \(discarded) 份损坏或不完整的分享缓存已自动清理，请从原 App 重新分享。"
        }
    }
}

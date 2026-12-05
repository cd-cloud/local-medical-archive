import SwiftData
import SwiftUI

@main
struct MedArchiveApp: App {
    @State private var lockService = AppLockService()
    @State private var appState = AppState()
    @State private var isLaunching = true
    @State private var isSeedReady = false
    @Environment(\.scenePhase) private var scenePhase

    private var launchMinimumDuration: TimeInterval {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-LaunchOverlayDemo") { return 1.2 }
        if args.contains("-InMemoryStore") || args.contains("-DisableAppLock") { return 0 }
        #endif
        return 1.0
    }

    let container: ModelContainer = {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self,
        ])
        #if DEBUG
        let inMemory = ProcessInfo.processInfo.arguments.contains("-InMemoryStore")
        #else
        let inMemory = false
        #endif
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            if !inMemory {
                applyDatabaseFileProtection()
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                Task { @MainActor in
                    Persistence.perform(container.mainContext) { try ArchiveRepository(context: container.mainContext).loadDemoIfNeeded() }
                    applyDatabaseFileProtection()
                }
            }
            #endif
            return container
        } catch {
            fatalError("无法初始化本地数据库: \(error)")
        }
    }()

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
            RootTabView()
                .modelContainer(container)
                .environment(lockService)
                .environment(appState)
                .tint(AppTheme.primary)
                .task { @MainActor in
                    Persistence.perform(container.mainContext) { try ArchiveRepository(context: container.mainContext).ensureSeedIndicators() }
                    Self.applyDatabaseFileProtection()
                    if !lockService.isLocked { DocumentIngestService.resumePending(context: container.mainContext) }
                    isSeedReady = true
                }
                .alert("提示", isPresented: Binding(
                    get: { PersistenceErrors.shared.message != nil },
                    set: { if !$0 { PersistenceErrors.shared.message = nil } }
                )) {
                    Button("知道了", role: .cancel) { PersistenceErrors.shared.message = nil }
                } message: { Text(PersistenceErrors.shared.message ?? "") }
                .onChange(of: lockService.isLocked) { _, locked in
                    if !locked { DocumentIngestService.resumePending(context: container.mainContext) }
                }
                .onOpenURL { url in
                    appState.pendingBackupURL = url
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        // 无论相机是否打开,只要离开前台即锁定,防止从扫描页切走再回来绕过面容验证
                        lockService.lock()
                    } else if newPhase == .active {
                        if !lockService.isLocked { DocumentIngestService.resumePending(context: container.mainContext) }
                        let sharedCount = SharedInboxService.processPendingOnForeground(context: container.mainContext) { docs in
                            appState.pendingReviewBatchIDs = docs.map(\.id)
                            appState.selectedTab = .records
                            appState.autoReviewDocID = docs[0].id
                        }
                        if sharedCount > 0 {
                            appState.lastExternalImportAt = Date()
                            let name = SharedInboxService.lastTargetMemberName ?? "当前成员"
                            let dup = SharedInboxService.lastDuplicateCount
                            let dupHint = dup > 0 ? "（另有 \(dup) 份重复原件已跳过）" : ""
                            appState.toastMessage = "已接收 \(sharedCount) 份分享单据，正在归入「\(name)」并本机识别\(dupHint)"
                        } else if SharedInboxService.lastDuplicateCount > 0 {
                            appState.toastMessage = "分享的 \(SharedInboxService.lastDuplicateCount) 份原件已存在（单一原件库），已跳过重复导入"
                        }
                        if SharedInboxService.lastFailureCount > 0 {
                            PersistenceErrors.shared.message = "有 \(SharedInboxService.lastFailureCount) 份分享文件未能入库，原件仍保留在投递箱。请检查手机空间后返回 App 重试。"
                        }
                        NotificationService.rescheduleAll(context: container.mainContext)
                    }
                }
                .overlay {
                    ZStack {
                        // 启动加载层结束后再展示锁屏页,避免 Face ID 弹窗与启动动画抢占
                        if lockService.isLocked && !isLaunching {
                            AppLockScreen()
                                .environment(lockService)
                                .transition(.opacity)
                        }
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
                        // 进入多任务/后台时隐私遮罩始终置顶(扫描相机打开期间不遮挡)
                        if scenePhase != .active && !appState.isScannerActive {
                            PrivacyShieldView()
                        }
                    }
                }
        }
    }
}

/// 纯静态后台防偷窥遮罩(无论是否开启面容锁,离开前台均遮挡病历内容)
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            AppTheme.bg.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(AppTheme.primary)
                Text("就诊档案")
                    .font(.title3.weight(.semibold))
                Text("病历隐私已保护")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
    }
}

struct AppLockScreen: View {
    @Environment(AppLockService.self) private var lockService
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            AppTheme.bg.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(AppTheme.primary)
                Text("就诊档案已锁定")
                    .font(.title2.weight(.semibold))
                Text("病历资料仅保存在本机，验证身份后继续")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                Button {
                    lockService.unlock()
                } label: {
                    Label("使用面容 / 密码解锁", systemImage: "faceid")
                        .font(.headline)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.primary)
                if let msg = lockService.errorMessage {
                    Text(msg).font(.caption).foregroundStyle(.red)
                }
            }
            .padding()
        }
        .onAppear {
            if scenePhase == .active { lockService.unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { lockService.unlock() }
        }
    }
}

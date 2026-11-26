import SwiftData
import SwiftUI

@main
struct MedArchiveApp: App {
    @State private var lockService = AppLockService()
    @Environment(\.scenePhase) private var scenePhase

    let container: ModelContainer = {
        let schema = Schema([
            FamilyMember.self, Encounter.self, MedicalDocument.self,
            ConditionTag.self, IndicatorDefinition.self, ObservationRecord.self,
            ActionItemRecord.self, ExpenseRecord.self,
        ])
        let inMemory = ProcessInfo.processInfo.arguments.contains("-InMemoryStore")
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            if ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                Task { @MainActor in
                    ArchiveRepository(context: container.mainContext).loadDemoIfNeeded()
                }
            }
            return container
        } catch {
            fatalError("无法初始化本地数据库: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .modelContainer(container)
                .environment(lockService)
                .tint(AppTheme.primary)
                .task { @MainActor in
                    ArchiveRepository(context: container.mainContext).ensureSeedIndicators()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        lockService.lock()
                    } else if newPhase == .active {
                        SharedInboxService.processPendingOnForeground(context: container.mainContext)
                        NotificationService.rescheduleAll(context: container.mainContext)
                    }
                }
                .overlay {
                    if lockService.isLocked {
                        AppLockScreen()
                            .environment(lockService)
                    }
                }
        }
    }
}

struct AppLockScreen: View {
    @Environment(AppLockService.self) private var lockService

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
        .onAppear { lockService.unlock() }
    }
}

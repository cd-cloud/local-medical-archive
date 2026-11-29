import SwiftData
import SwiftUI

enum MoreDestination: Hashable {
    case conditions, todos, expenses, search, settings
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
    var selectedTab: AppTab = .home
    var morePath: [MoreDestination] = []
    var toastMessage: String?
    var showAddMember = false
    var autoReviewDocID: UUID?
    var pendingReviewBatchIDs: [UUID] = []
    var pendingBackupURL: URL?
    var screenshotCandidates: [ScreenshotCandidate] = []
    var lastExternalImportAt: Date?

    func navigateToMore(_ dest: MoreDestination) {
        selectedTab = .more
        morePath = [dest]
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
        selectedMemberID = members.first?.id
    }
}

enum AppTab: String, Hashable {
    case home, inbox, encounters, indicators, more
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var state
    @Environment(AppLockService.self) private var lockService
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var showOnboarding = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var screenshotCheckTask: Task<Void, Never>?
    @State private var returnedFromBackground = false
    @State private var showScreenshotSenseIntro = false

    private var currentMember: FamilyMember? {
        members.first(where: { $0.id == state.selectedMemberID }) ?? members.first
    }

    var body: some View {
        @Bindable var state = state
        TabView(selection: $state.selectedTab) {
            NavigationStack { HomeView(member: currentMember, onAddMember: { state.showAddMember = true }) }
                .tabItem { Label("首页", systemImage: "house") }
                .tag(AppTab.home)

            NavigationStack { InboxView(member: currentMember) }
                .tabItem { Label("收件箱", systemImage: "tray") }
                .tag(AppTab.inbox)

            NavigationStack { EncountersView(member: currentMember) }
                .tabItem { Label("就诊", systemImage: "clock") }
                .tag(AppTab.encounters)

            NavigationStack { IndicatorsView(member: currentMember) }
                .tabItem { Label("指标", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.indicators)

            NavigationStack(path: $state.morePath) {
                MoreView(member: currentMember)
                    .navigationDestination(for: MoreDestination.self) { dest in
                        switch dest {
                        case .conditions: ConditionsView(member: currentMember)
                        case .todos: TodosView(member: currentMember)
                        case .expenses: ExpensesView(member: currentMember)
                        case .search: GlobalSearchView(member: currentMember)
                        case .settings: SettingsView()
                        }
                    }
            }
                .tabItem { Label("更多", systemImage: "ellipsis.circle") }
                .tag(AppTab.more)
        }
        .environment(state)
        .toast($state.toastMessage)
        .onAppear {
            state.selectMember(from: members)
            checkInitialOnboarding()
            handleIncomingBackupIfNeeded()
        }
        .onChange(of: members.map(\.id)) { _, _ in
            state.selectMember(from: members)
        }
        .onChange(of: state.pendingBackupURL) { _, _ in handleIncomingBackupIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                returnedFromBackground = true
            } else if phase == .active {
                let canRequest = returnedFromBackground
                detectScreenshotsIfNeeded(requestPermission: canRequest)
                if !lockService.isLocked {
                    returnedFromBackground = false
                }
            }
        }
        .onChange(of: lockService.isLocked) { _, isLocked in
            if !isLocked {
                handleIncomingBackupIfNeeded()
                let canRequest = returnedFromBackground
                detectScreenshotsIfNeeded(requestPermission: canRequest)
                returnedFromBackground = false
            }
        }
        .onChange(of: showOnboarding) { _, showing in
            if !showing { handleIncomingBackupIfNeeded() }
        }
        .sheet(isPresented: Binding(
            get: { !state.screenshotCandidates.isEmpty && !showOnboarding && !lockService.isLocked },
            set: { newValue in
                if !newValue {
                    ScreenshotSenseService.markSeen(state.screenshotCandidates.map(\.id))
                    state.screenshotCandidates = []
                }
            }
        )) {
            ScreenshotImportSheet(
                candidates: state.screenshotCandidates,
                defaultMember: currentMember,
                onDismiss: { state.screenshotCandidates = [] }
            )
            .environment(\.modelContext, context)
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingSheet(isInitial: true, onCreated: { m in
                state.selectedMemberID = m.id
                showOnboarding = false
            }, onDone: { showOnboarding = false })
            .environment(\.modelContext, context)
        }
        .sheet(isPresented: $state.showAddMember) {
            OnboardingSheet(isInitial: false, onCreated: { m in
                state.selectedMemberID = m.id
                state.showAddMember = false
            }, onDone: { state.showAddMember = false })
            .environment(\.modelContext, context)
        }
        .onChange(of: members.isEmpty, initial: true) { _, _ in
            checkInitialOnboarding()
        }
        .sheet(isPresented: $showScreenshotSenseIntro) {
            ScreenshotSenseIntroSheet(
                onEnable: {
                    ScreenshotSenseService.hasSeenIntro = true
                    showScreenshotSenseIntro = false
                    Task { @MainActor in
                        let granted = await ScreenshotSenseService.requestAccessIfNeeded()
                        if granted {
                            detectScreenshotsIfNeeded(requestPermission: false)
                        } else {
                            state.toastMessage = "未获得照片访问权限，可稍后在系统设置中开启"
                        }
                    }
                },
                onDecline: {
                    ScreenshotSenseService.hasSeenIntro = true
                    ScreenshotSenseService.isEnabled = false
                    showScreenshotSenseIntro = false
                }
            )
            .presentationDetents([.medium])
        }
        .alert("导入备份包", isPresented: $showImportPasswordAlert) {
            SecureField("备份密码", text: $importPassword)
            Button("取消", role: .cancel) { pendingImportData = nil }
            Button("解密并导入") {
                if let data = pendingImportData { importBackupData(data, password: importPassword) }
                pendingImportData = nil
            }
        } message: {
            Text("请输入导出时设置的备份密码")
        }
    }

    private func handleIncomingBackupIfNeeded() {
        guard let url = state.pendingBackupURL, !showOnboarding, !lockService.isLocked else { return }
        state.pendingBackupURL = nil
        state.lastExternalImportAt = Date()
        screenshotCheckTask?.cancel()
        state.screenshotCandidates = []
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            state.toastMessage = "无法读取备份文件"
            return
        }
        if BackupService.needsPassword(for: data) {
            pendingImportData = data
            importPassword = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                showImportPasswordAlert = true
            }
        } else {
            importBackupData(data, password: "")
        }
    }

    private func importBackupData(_ data: Data, password: String) {
        do {
            let count = try BackupService(context: context).importBackup(archiveData: data, password: password)
            state.toastMessage = "备份导入完成，新增 \(count) 条记录"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func checkInitialOnboarding() {
        if members.isEmpty && !ProcessInfo.processInfo.arguments.contains("-DemoMode") {
            showOnboarding = true
        }
    }

    /// 从微信/其他 App 切回前台(或解锁完成)时检测最近 5 分钟的新截图;
    /// 首次未授权时先展示功能说明卡片,由用户主动点「开启」后再申请系统照片权限。
    private func detectScreenshotsIfNeeded(requestPermission: Bool) {
        guard scenePhase == .active,
              !lockService.isLocked,
              !showOnboarding,
              !state.showAddMember,
              !showScreenshotSenseIntro,
              !members.isEmpty,
              state.pendingBackupURL == nil,
              pendingImportData == nil,
              state.autoReviewDocID == nil,
              state.screenshotCandidates.isEmpty else { return }
        if let lastImport = state.lastExternalImportAt, Date().timeIntervalSince(lastImport) < 5 {
            return
        }
        if requestPermission && ScreenshotSenseService.needsIntroBeforeRequest() {
            showScreenshotSenseIntro = true
            return
        }
        screenshotCheckTask?.cancel()
        screenshotCheckTask = Task { @MainActor in
            let found = await ScreenshotSenseService.fetchUnseenRecentScreenshots(
                requestPermission: false
            )
            guard !Task.isCancelled, !found.isEmpty else { return }
            guard !showOnboarding, !lockService.isLocked, state.pendingBackupURL == nil,
                  state.autoReviewDocID == nil, state.screenshotCandidates.isEmpty else { return }
            if let lastImport = state.lastExternalImportAt, Date().timeIntervalSince(lastImport) < 5 {
                return
            }
            state.screenshotCandidates = found
        }
    }
}

/// 截图感知首次开启前的说明卡片:先讲清楚用途与隐私,再触发系统照片权限弹窗
struct ScreenshotSenseIntroSheet: View {
    let onEnable: () -> Void
    let onDecline: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(.system(size: 36))
                        .foregroundStyle(AppTheme.primary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("一键导入微信报告截图")
                            .font(.headline)
                        Text("纯本机检测 · 不上传任何图片")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                .padding(.top, 8)

                Text("在微信小程序或公众号看到医院报告时，直接手机截图并切回本 App，即可自动弹出刚截取的图片，一键识别归档。")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)

                VStack(alignment: .leading, spacing: 8) {
                    Label("仅检查最近 5 分钟内新增的系统截图", systemImage: "clock")
                    Label("需要访问「照片」权限，可随时在设置中关闭", systemImage: "photo.on.rectangle")
                    Label("相机权限会在点击「拍照扫描」时申请；通知权限会在开启「待办提醒」时申请", systemImage: "bell")
                }
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)

                Spacer()

                VStack(spacing: 10) {
                    Button("开启截图感知并授权") { onEnable() }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.primary)
                        .frame(maxWidth: .infinity)
                        .controlSize(.large)
                    Button("暂不开启") { onDecline() }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
            .padding(20)
            .background(AppTheme.bg)
            .navigationTitle("截图导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDecline)
                }
            }
        }
    }
}

/// 全局成员切换菜单:可在首页、收件箱、就诊、指标、更多任一页面直接切换就诊人
struct MemberSwitcher: View {
    let current: FamilyMember?
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Environment(AppState.self) private var state

    var body: some View {
        Menu {
            ForEach(members) { m in
                Button {
                    state.selectedMemberID = m.id
                } label: {
                    if m.id == current?.id {
                        Label(m.displayName, systemImage: "checkmark")
                    } else {
                        Text(m.displayName)
                    }
                }
            }
            Divider()
            Button {
                state.showAddMember = true
            } label: {
                Label("添加家庭成员", systemImage: "person.badge.plus")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle")
                Text(current?.displayName ?? "选择成员").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppTheme.primarySoft, in: Capsule())
        }
        .accessibilityLabel("切换家庭成员")
    }
}

struct OnboardingSheet: View {
    var isInitial: Bool = true
    var onCreated: (FamilyMember) -> Void
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @State private var name = ""
    @State private var birthYear = ""
    @State private var notes = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(isInitial
                         ? "先添加一位家庭成员（自己或家人），所有病历资料都会按成员独立归档，仅保存在本机。"
                         : "为家人建立独立档案，添加后将自动切换到该成员。")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
                Section("家庭成员") {
                    TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                    TextField("出生年份（可选，如：1958）", text: $birthYear).keyboardType(.numberPad)
                    if !isInitial {
                        TextField("备注（过敏史、血型等，可选）", text: $notes)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                if isInitial {
                    Section("权限说明（用到时系统才会弹窗询问）") {
                        Label("相机：点击「拍照扫描」时申请，用于拍摄单据", systemImage: "camera")
                        Label("照片：从相册导入或开启「截图感知」时申请", systemImage: "photo")
                        Label("面容 ID：开启应用锁后，切回 App 解锁时申请", systemImage: "faceid")
                        Label("通知：在设置中开启「待办到期提醒」时申请", systemImage: "bell.badge")
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                }
                Section {
                    Button(isInitial ? "创建并开始使用" : "保存成员") { create() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    if isInitial {
                        Button("先载入虚构演示数据看看效果") {
                            ArchiveRepository(context: context).loadDemoIfNeeded()
                            onDone()
                        }
                    }
                } footer: {
                    Text("本系统仅用于个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。演示数据均为虚构。")
                }
            }
            .appListBackground()
            .navigationTitle(isInitial ? "欢迎使用就诊档案" : "添加家庭成员")
            .interactiveDismissDisabled(isInitial)
            .toolbar {
                if !isInitial {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", action: onDone)
                    }
                }
            }
        }
    }

    private func create() {
        let trimmedYear = birthYear.trimmingCharacters(in: .whitespaces)
        let currentYear = Calendar.current.component(.year, from: Date())
        var year: Int?
        if !trimmedYear.isEmpty {
            guard let parsed = Int(trimmedYear), (1900...currentYear).contains(parsed) else {
                errorMessage = "请输入有效的出生年份（1900–\(currentYear)），或留空"
                return
            }
            year = parsed
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespaces)
        let member = FamilyMember(
            displayName: name.trimmingCharacters(in: .whitespaces),
            birthYear: year,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes
        )
        context.insert(member)
        try? context.save()
        onCreated(member)
    }
}

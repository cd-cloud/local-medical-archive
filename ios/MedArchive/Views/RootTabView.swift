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
        .onChange(of: members.isEmpty, initial: true) { _, isEmpty in
            if isEmpty && !ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                showOnboarding = true
            }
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

    /// 从微信/其他 App 切回前台(或解锁完成)时检测最近 5 分钟的新截图;
    /// 若刚通过分享扩展/备份导入过文件,则不弹截图卡片以免打断自动核对流程。
    private func detectScreenshotsIfNeeded(requestPermission: Bool) {
        guard scenePhase == .active,
              !lockService.isLocked,
              !showOnboarding,
              !state.showAddMember,
              !members.isEmpty,
              state.pendingBackupURL == nil,
              pendingImportData == nil,
              state.autoReviewDocID == nil,
              state.screenshotCandidates.isEmpty else { return }
        if let lastImport = state.lastExternalImportAt, Date().timeIntervalSince(lastImport) < 5 {
            return
        }
        screenshotCheckTask?.cancel()
        screenshotCheckTask = Task { @MainActor in
            let found = await ScreenshotSenseService.fetchUnseenRecentScreenshots(
                requestPermission: requestPermission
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

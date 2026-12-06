import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

enum MoreDestination: Hashable {
    case conditions, todos, expenses, search, aiOrganize, settings
}

enum RecordsDestination: Hashable {
    case inbox, search, todos, encounter(UUID)
}

enum RecordsSubTab: String, Hashable {
    case encounters, indicators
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
    var showAddMember = false
    /// 全局「+」录入弹层开关（任意页面点击底部中间 + 弹出）
    var showCaptureSheet = false
    var autoReviewDocID: UUID?
    var pendingReviewBatchIDs: [UUID] = []
    var pendingBackupURL: URL?
    var screenshotCandidates: [ScreenshotCandidate] = []
    var lastExternalImportAt: Date?
    /// 文档扫描相机打开期间抑制 .inactive 遮罩与锁定,避免首次相机权限弹窗打断扫描器启动
    var isScannerActive = false
    /// 免 Key AI App 接力窗口打开期间抑制微信截图感知弹窗,避免从 Kimi/ChatGPT 切回时被打断
    var isExternalAIAssistActive = false

    func navigateToMore(_ dest: MoreDestination) {
        selectedTab = .more
        morePath = [dest]
    }

    func navigateToInbox() {
        selectedTab = .records
        recordsPath = [.inbox]
    }

    func navigateToRecordsTodos() {
        selectedTab = .records
        recordsPath = [.todos]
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
    case records, more
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// 极简三格根容器：底部只有「病历 | + 录入 | 我的」。
/// 任何来源导入的单据（底部 + / 微信截图感知 / 系统分享）均在此统一弹出核对 → 归档两步直达流程。
struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var state
    @Environment(AppLockService.self) private var lockService
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Query(sort: \MedicalDocument.createdAt, order: .reverse) private var allDocs: [MedicalDocument]
    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    private enum PendingCaptureAction {
        case scan, photos, pdf, visit
    }

    @State private var showOnboarding = false
    @State private var showHomeCoach = false
    @State private var homeCoachTask: Task<Void, Never>?
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var screenshotCheckTask: Task<Void, Never>?
    @State private var returnedFromBackground = false
    @State private var showScreenshotSenseIntro = false

    // 全局录入（拍照 / 相册 / PDF）与统一两步核对归档流程
    @State private var pendingCaptureAction: PendingCaptureAction?
    @State private var pendingReviewDocs: [MedicalDocument] = []
    @State private var showManualEncounter = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var reviewSession: ReviewSession?
    @State private var batchChoice: BatchChoiceRequest?
    @State private var organizeDocs: OrganizeRequest?

    private var currentMember: FamilyMember? {
        members.first(where: { $0.id == state.selectedMemberID }) ?? members.first
    }

    private var inboxBadgeCount: Int {
        guard let mid = currentMember?.id else { return 0 }
        return allDocs.filter { $0.encounter == nil && $0.member?.id == mid }.count
    }

    private var shouldShowHomeCoach: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DisableCoachMark") { return false }
        #endif
        // 空态首页已有唯一主按钮引导,不再叠加重复气泡;仅在已有就诊/单据时轻量提示
        let hasRecords = allEncounters.contains { $0.member?.id == currentMember?.id }
            || allDocs.contains { $0.member?.id == currentMember?.id }
        return showHomeCoach
            && hasRecords
            && !OnboardingGuideStore.hasSeenHomeCoach
            && !showOnboarding
            && !lockService.isLocked
            && currentMember != nil
            && state.selectedTab == .records
            && state.recordsPath.isEmpty
            && !state.showCaptureSheet
            && !state.showAddMember
            && pendingCaptureAction == nil
            && pendingReviewDocs.isEmpty
            && state.autoReviewDocID == nil
            && reviewSession == nil
            && batchChoice == nil
            && organizeDocs == nil
    }

    var body: some View {
        withReviewAndSystemSheets(
            withCaptureSheets(
                mainTabContent
            )
        )
    }

    private var showBottomBar: Bool {
        (state.selectedTab == .records && state.recordsPath.isEmpty)
            || (state.selectedTab == .more && state.morePath.isEmpty)
    }

    private var mainTabContent: some View {
        @Bindable var state = state
        return Group {
            switch state.selectedTab {
            case .records:
                NavigationStack(path: $state.recordsPath) {
                    HomeView(member: currentMember, onAddMember: { state.showAddMember = true })
                        .navigationDestination(for: RecordsDestination.self) { dest in
                            switch dest {
                            case .inbox: InboxView(member: currentMember).navigationBarHidden(false)
                            case .search: GlobalSearchView(member: currentMember).navigationBarHidden(false)
                            case .todos: TodosView(member: currentMember).navigationBarHidden(false)
                            case .encounter(let id):
                                if let enc = allEncounters.first(where: { $0.id == id }) {
                                    EncounterDetailView(encounter: enc)
                                } else {
                                    ContentUnavailableView("该看病记录已删除", systemImage: "doc.text")
                                }
                            }
                        }
                }
            case .more:
                NavigationStack(path: $state.morePath) {
                    MoreView(member: currentMember)
                        .navigationDestination(for: MoreDestination.self) { dest in
                            switch dest {
                            case .conditions: ConditionsView(member: currentMember)
                            case .todos: TodosView(member: currentMember).navigationBarHidden(false)
                            case .expenses: ExpensesView(member: currentMember)
                            case .search: GlobalSearchView(member: currentMember).navigationBarHidden(false)
                            case .aiOrganize: AIBatchOrganizeView(member: currentMember)
                            case .settings: SettingsView()
                            }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showBottomBar {
                MinimalBottomBar(
                    selectedTab: $state.selectedTab,
                    badgeCount: inboxBadgeCount,
                    onTapRecordsAgain: { state.recordsPath = [] },
                    onTapMoreAgain: { state.morePath = [] },
                    onTapPlus: {
                        if currentMember == nil {
                            state.showAddMember = true
                        } else {
                            state.showCaptureSheet = true
                        }
                    }
                )
            }
        }
        .environment(state)
        .toast($state.toastMessage)
        .overlay(alignment: .bottom) {
            if shouldShowHomeCoach, let member = currentMember {
                HomeCoachMark(
                    memberName: member.displayName,
                    onTryNow: {
                        dismissHomeCoach()
                        state.showCaptureSheet = true
                    },
                    onDismiss: dismissHomeCoach
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ResetOnboardingState") {
                OnboardingGuideStore.hasSeenHomeCoach = false
            }
            #endif
            state.selectMember(from: members)
            checkInitialOnboarding()
            maybeShowHomeCoach()
            handleIncomingBackupIfNeeded()
            consumeAutoReviewIfNeeded()
        }
        .onChange(of: members.map(\.id)) { _, _ in
            state.selectMember(from: members)
            maybeShowHomeCoach()
        }
        .onChange(of: state.pendingBackupURL) { _, _ in handleIncomingBackupIfNeeded() }
        .onChange(of: state.autoReviewDocID) { _, _ in consumeAutoReviewIfNeeded() }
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
                maybeShowHomeCoach()
                handleIncomingBackupIfNeeded()
                consumeAutoReviewIfNeeded()
                let canRequest = returnedFromBackground
                detectScreenshotsIfNeeded(requestPermission: canRequest)
                returnedFromBackground = false
            }
        }
        .onChange(of: showOnboarding) { _, showing in
            if !showing {
                maybeShowHomeCoach()
                handleIncomingBackupIfNeeded()
                consumeAutoReviewIfNeeded()
            }
        }
        .onChange(of: members.isEmpty, initial: true) { _, _ in
            checkInitialOnboarding()
        }
    }

    private func maybeShowHomeCoach() {
        homeCoachTask?.cancel()
        guard !OnboardingGuideStore.hasSeenHomeCoach, !members.isEmpty, !showOnboarding else { return }
        homeCoachTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(600))
            } catch {
                return
            }
            guard !Task.isCancelled, !OnboardingGuideStore.hasSeenHomeCoach, !showOnboarding else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                showHomeCoach = true
            }
        }
    }

    private func dismissHomeCoach() {
        homeCoachTask?.cancel()
        homeCoachTask = nil
        OnboardingGuideStore.hasSeenHomeCoach = true
        withAnimation { showHomeCoach = false }
    }

    private func withCaptureSheets<Content: View>(_ content: Content) -> some View {
        @Bindable var state = state
        return content
            .sheet(isPresented: $state.showCaptureSheet, onDismiss: {
                guard let action = pendingCaptureAction else { return }
                pendingCaptureAction = nil
                // 用户已实际选择录入方式,无需再展示「去添加」气泡
                dismissHomeCoach()
                switch action {
                case .scan:
                    if VNDocumentCameraViewController.isSupported {
                        showScanner = true
                    } else {
                        showFileImporter = true
                    }
                case .photos:
                    showPhotoPicker = true
                case .pdf:
                    showFileImporter = true
                case .visit:
                    showManualEncounter = true
                }
            }) {
                QuickCaptureSheet(
                    memberName: currentMember?.displayName ?? "",
                    onScan: {
                        pendingCaptureAction = .scan
                        state.showCaptureSheet = false
                    },
                    onPhotos: {
                        pendingCaptureAction = .photos
                        state.showCaptureSheet = false
                    },
                    onPDF: {
                        pendingCaptureAction = .pdf
                        state.showCaptureSheet = false
                    },
                    onManualVisit: {
                        pendingCaptureAction = .visit
                        state.showCaptureSheet = false
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showManualEncounter) {
                if let member = currentMember {
                    EncounterEditSheet(member: member) {
                        showManualEncounter = false
                        state.selectedTab = .records
                        state.recordsSubTab = .encounters
                        state.recordsPath = []
                    }
                }
            }
            .sheet(isPresented: $showScanner, onDismiss: {
                state.isScannerActive = false
                if !pendingReviewDocs.isEmpty {
                    let docs = pendingReviewDocs
                    pendingReviewDocs = []
                    openBatchReview(docs)
                }
            }) {
                DocumentScannerView(onFinish: { pages in
                    handleScannedPages(pages)
                }, onCancel: {
                    showScanner = false
                    state.isScannerActive = false
                })
                .onAppear { state.isScannerActive = true }
                .onDisappear { state.isScannerActive = false }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 20, matching: .images)
            .onChange(of: photoItems) { _, items in
                handlePickedPhotos(items)
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png], allowsMultipleSelection: true) { result in
                handleImportedFiles(result)
            }
    }

    private func withReviewAndSystemSheets<Content: View>(_ content: Content) -> some View {
        @Bindable var state = state
        return content
            .sheet(item: $reviewSession) { session in
                DocumentReviewSheet(
                    session: session,
                    onBatchFinished: { unfiled in
                        guard !unfiled.isEmpty else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            batchChoice = BatchChoiceRequest(docs: unfiled)
                        }
                    }
                )
            }
            .sheet(item: $batchChoice) { req in
                if let member = currentMember {
                    BatchOrganizeChoiceSheet(
                        member: member,
                        docs: req.docs,
                        onQuickCreateNew: {
                            batchChoice = nil
                            quickCreateEncounter(for: req.docs)
                        },
                        onEditBeforeCreate: {
                            batchChoice = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                organizeDocs = OrganizeRequest(docs: req.docs, autoPresented: true)
                            }
                        },
                        onMergeInto: { enc in
                            batchChoice = nil
                            assignAll(req.docs, to: enc)
                        },
                        onLeaveInInbox: {
                            batchChoice = nil
                            state.toastMessage = "已暂存到待整理，可随时继续归档"
                        }
                    )
                    .presentationDetents([.medium, .large])
                }
            }
            .sheet(item: $organizeDocs) { req in
                if let member = currentMember {
                    OrganizeSheet(
                        member: member, docs: req.docs,
                        isAutoPresented: req.autoPresented,
                        onDone: {
                            organizeDocs = nil
                            state.selectedTab = .records
                            state.recordsSubTab = .encounters
                            state.recordsPath = []
                        },
                        onCancel: { organizeDocs = nil }
                    )
                }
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

    private func handleScannedPages(_ pages: [Data]) {
        guard let member = currentMember, !pages.isEmpty else {
            showScanner = false
            state.isScannerActive = false
            return
        }
        var batch: [MedicalDocument] = []
        for (idx, data) in pages.enumerated() {
            DocumentIngestService.importAndRecognize(
                data: data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg",
                member: member, context: context,
                onIngested: { batch.append($0) },
                onReady: { _ in },
                onError: { state.toastMessage = $0 }
            )
        }
        // 等扫描器 sheet 真正关闭(onDismiss)后再拉起核对页，彻底避免双 sheet 动画撞车
        pendingReviewDocs = batch
        showScanner = false
        state.isScannerActive = false
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard let member = currentMember, !items.isEmpty else { return }
        photoItems = []
        Task { @MainActor in
            var batch: [MedicalDocument] = []
            for (idx, item) in items.enumerated() {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let data = OCRService.normalizePhotoToJPEG(raw) ?? raw
                    DocumentIngestService.importAndRecognize(
                        data: data, name: "相册照片-\(idx + 1).jpg", mime: "image/jpeg",
                        member: member, context: context,
                        onIngested: { batch.append($0) },
                        onReady: { _ in },
                        onError: { state.toastMessage = $0 }
                    )
                }
            }
            if !batch.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                openBatchReview(batch)
            }
        }
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        guard let member = currentMember, case .success(let urls) = result else { return }
        var batch: [MedicalDocument] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                let mime = url.pathExtension.lowercased() == "pdf" ? "application/pdf" : "image/jpeg"
                DocumentIngestService.importAndRecognize(
                    data: data, name: url.lastPathComponent, mime: mime,
                    member: member, context: context,
                    onIngested: { batch.append($0) },
                    onReady: { _ in },
                    onError: { state.toastMessage = $0 }
                )
            }
        }
        if !batch.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                openBatchReview(batch)
            }
        }
    }

    private func openBatchReview(_ docs: [MedicalDocument]) {
        guard !docs.isEmpty, reviewSession == nil else { return }
        reviewSession = ReviewSession(docs: docs, isBatchImport: true)
    }

    private func consumeAutoReviewIfNeeded() {
        guard !lockService.isLocked, !showOnboarding, reviewSession == nil,
              let id = state.autoReviewDocID else { return }
        let batchIDs = state.pendingReviewBatchIDs
        state.pendingReviewBatchIDs = []
        state.autoReviewDocID = nil

        let ids = batchIDs.isEmpty ? [id] : batchIDs
        let freshDocs = (try? context.fetch(FetchDescriptor<MedicalDocument>())) ?? allDocs
        let docs = ids.compactMap { targetID in freshDocs.first(where: { $0.id == targetID }) }
        guard !docs.isEmpty else { return }
        if docs[0].member?.id != currentMember?.id, let owner = docs[0].member {
            state.selectedMemberID = owner.id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            openBatchReview(docs)
        }
    }

    private func quickCreateEncounter(for docs: [MedicalDocument]) {
        guard let member = currentMember else { return }
        let date = docs.compactMap(\.documentDate).first ?? Date()
        let hospital = docs.compactMap(\.hospital).first(where: { !$0.isEmpty }) ?? ""
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member,
                draft: OrganizeDraft(date: date, hospital: hospital)
            )
            state.toastMessage = "已记为一次看病并归入时间线"
            state.selectedTab = .records
            state.recordsSubTab = .encounters
            state.recordsPath = []
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func assignAll(_ docs: [MedicalDocument], to encounter: Encounter) {
        guard let member = currentMember else { return }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member, draft: OrganizeDraft(encounterID: encounter.id)
            )
            state.toastMessage = "已并入 \(encounter.encounterDate?.medicalDateString ?? "该次") 看病记录"
            state.selectedTab = .records
            state.recordsSubTab = .encounters
            state.recordsPath = []
        } catch {
            state.toastMessage = error.localizedDescription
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
            if let warning = BackupService.legacyPrivacyWarning(for: data) {
                PersistenceErrors.shared.message = warning
            }
            state.toastMessage = "备份导入完成，新增 \(count) 条记录"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func checkInitialOnboarding() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoMode") { return }
        #endif
        if members.isEmpty {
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
              !state.isExternalAIAssistActive,
              !showScreenshotSenseIntro,
              !members.isEmpty,
              state.pendingBackupURL == nil,
              pendingImportData == nil,
              state.autoReviewDocID == nil,
              reviewSession == nil,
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
            guard !showOnboarding, !lockService.isLocked, !state.isExternalAIAssistActive,
                  state.pendingBackupURL == nil,
                  state.autoReviewDocID == nil, reviewSession == nil, state.screenshotCandidates.isEmpty else { return }
            if let lastImport = state.lastExternalImportAt, Date().timeIntervalSince(lastImport) < 5 {
                return
            }
            state.screenshotCandidates = found
        }
    }
}

/// 仿抖音极简三格底栏：左「病历」、中超大「+」、右「我的」
struct MinimalBottomBar: View {
    @Binding var selectedTab: AppTab
    let badgeCount: Int
    let onTapRecordsAgain: () -> Void
    let onTapMoreAgain: () -> Void
    let onTapPlus: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(spacing: 0) {
                Button {
                    if selectedTab == .records { onTapRecordsAgain() }
                    selectedTab = .records
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: selectedTab == .records ? "doc.text.fill" : "doc.text")
                                .font(.system(size: 20, weight: .medium))
                            if badgeCount > 0 {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 6, y: -2)
                            }
                        }
                        Text("病历")
                            .font(.caption2.weight(selectedTab == .records ? .semibold : .regular))
                    }
                    .foregroundStyle(selectedTab == .records ? AppTheme.primary : AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab_records")
                .accessibilityAddTraits(selectedTab == .records ? .isSelected : [])

                Button(action: onTapPlus) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AppTheme.primary)
                            .frame(width: 58, height: 40)
                            .shadow(color: AppTheme.primary.opacity(0.28), radius: 6, y: 3)
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加就诊或单据")
                .accessibilityIdentifier("tab_add")

                Button {
                    if selectedTab == .more { onTapMoreAgain() }
                    selectedTab = .more
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: selectedTab == .more ? "person.fill" : "person")
                            .font(.system(size: 20, weight: .medium))
                        Text("我的")
                            .font(.caption2.weight(selectedTab == .more ? .semibold : .regular))
                    }
                    .foregroundStyle(selectedTab == .more ? AppTheme.primary : AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab_more")
                .accessibilityAddTraits(selectedTab == .more ? .isSelected : [])
            }
            .padding(.horizontal, 12)
            .background(.ultraThinMaterial)
        }
    }
}

/// 点击中间「+」弹出的傻瓜式录入面板：1 个超大主按钮（拍照）+ 2 个轻量按钮（相册 / PDF）
struct QuickCaptureSheet: View {
    let memberName: String
    let onScan: () -> Void
    let onPhotos: () -> Void
    let onPDF: () -> Void
    let onManualVisit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            ZStack {
                VStack(spacing: 4) {
                    Text("添加就诊或单据")
                        .font(.headline)
                    if !memberName.isEmpty {
                        Text("将保存到「\(memberName)」的本机档案")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭添加面板")
                    .accessibilityIdentifier("close_capture_sheet")
                }
            }
            .padding(.top, 14)

            Button(action: onScan) {
                HStack(spacing: 12) {
                    Image(systemName: "doc.viewfinder.fill")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("拍照扫描单据")
                            .font(.headline)
                        Text("自动拉直去阴影，支持连拍多页")
                            .font(.caption)
                            .opacity(0.88)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                Button(action: onPhotos) {
                    Label("从相册选图", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                }
                .buttonStyle(.plain)

                Button(action: onPDF) {
                    Label("导入 PDF", systemImage: "doc.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                }
                .buttonStyle(.plain)
            }

            Button(action: onManualVisit) {
                Label("记一次看病（没有单据也能记）", systemImage: "calendar.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("add_manual_visit")

            Label("微信里的报告可直接点「转发 → 其他应用打开」导入", systemImage: "lightbulb")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
                .padding(.top, 2)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        }
        .background(AppTheme.bg)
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

/// 全局成员切换胶囊:任意页面一键切换就诊人或新增家人
struct MemberSwitcher: View {
    let current: FamilyMember?
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.subheadline)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(current?.displayName ?? "选择成员")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 52 : 132, alignment: .leading)
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(AppTheme.primarySoft, in: Capsule())
        }
        .accessibilityLabel("当前成员：\(current?.displayName ?? "未选择")，切换家庭成员")
        .accessibilityIdentifier("member_switcher")
    }
}

struct OnboardingSheet: View {
    var isInitial: Bool = true
    var onCreated: (FamilyMember) -> Void
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @State private var saved = false
    @State private var showCreateStep = false
    @State private var name = ""
    @State private var birthYear = ""
    @State private var notes = ""
    @State private var errorMessage: String?

    private let quickPresets = ["本人", "妈妈", "爸爸", "宝宝"]

    var body: some View {
        NavigationStack {
            if isInitial && !showCreateStep {
                OnboardingIntroPager {
                    withAnimation { showCreateStep = true }
                }
                .background(AppTheme.bg)
                .navigationTitle("欢迎使用就诊档案")
                .navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled(true)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("跳过") { withAnimation { showCreateStep = true } }
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("onboarding_skip")
                    }
                }
            } else if isInitial {
                initialWelcomeBody
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("上一步") { withAnimation { showCreateStep = false } }
                                .foregroundStyle(AppTheme.secondary)
                        }
                    }
            } else {
                addMemberFormBody
            }
        }
    }

    /// 首次打开 3 秒极简建档页：点一下预设称呼或填名字 → 点青绿主按钮立刻开始
    private var initialWelcomeBody: some View {
        ScrollView {
            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(AppTheme.primarySoft)
                        .frame(width: 78, height: 78)
                    Image(systemName: "heart.text.square.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(AppTheme.primary)
                }
                .padding(.top, 28)

                VStack(spacing: 8) {
                    Text("给谁建一份健康档案？")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                    Text("拍照存化验单、自动记指标与费用，全部仅存本机")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 12) {
                    TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                        .font(.body)
                        .padding(14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.6)))

                    HStack(spacing: 8) {
                        ForEach(quickPresets, id: \.self) { preset in
                            let selected = name == preset
                            Button {
                                name = preset
                            } label: {
                                Text(preset)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(selected ? .white : AppTheme.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(selected ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }

                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }

                VStack(spacing: 12) {
                    Button {
                        create()
                    } label: {
                        Text("创建并开始使用")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(
                                name.trimmingCharacters(in: .whitespaces).isEmpty
                                    ? AppTheme.primary.opacity(0.35)
                                    : AppTheme.primary,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button("先看看演示效果") {
                        guard Persistence.perform(context, { try ArchiveRepository(context: context).loadDemoIfNeeded() }) else { return }
                        onDone()
                    }
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                }

                Text("资料默认仅保存在您的手机里；主动使用外部 AI 时，您确认的内容会发送到所选服务。相机、照片与面容 ID 仅在您使用对应功能时才会询问授权。本软件不做诊断或用药建议。")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        .background(AppTheme.bg)
        .navigationTitle("欢迎使用就诊档案")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(true)
    }

    private var addMemberFormBody: some View {
        Form {
            Section {
                Text("为家人建立独立档案，添加后将自动切换到该成员。")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            }
            Section("家庭成员") {
                TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                TextField("出生年份（可选，如：1958）", text: $birthYear).keyboardType(.numberPad)
                TextField("备注（过敏史、血型等，可选）", text: $notes)
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
            Section {
                Button("保存成员") { create() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .appListBackground()
        .navigationTitle("添加家庭成员")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: onDone)
            }
        }
    }

    private func create() {
        guard !saved else { return }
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
        guard Persistence.save(context) else { return }
        saved = true
        onCreated(member)
    }
}

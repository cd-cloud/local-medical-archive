import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// 按路由 ID 单条订阅就诊记录，避免在根容器常驻全表 `Encounter` 查询
struct EncounterRouteView: View {
    let encounterID: UUID
    @Query private var matches: [Encounter]

    init(encounterID: UUID) {
        self.encounterID = encounterID
        _matches = Query(filter: #Predicate<Encounter> { $0.id == encounterID })
    }

    var body: some View {
        if let enc = matches.first {
            EncounterDetailView(encounter: enc)
        } else {
            ContentUnavailableView("该看病记录已删除", systemImage: "doc.text")
        }
    }
}

/// 统一承载「+」录入（扫描 / 相册 / PDF / 手动就诊）、批量核对归档、首启建档与备份导入弹窗，
/// 让 `RootTabView` 只保留标签路由与底栏。
struct CaptureAndReviewModifier: ViewModifier {
    let currentMember: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(AppLockService.self) private var lockService
    @Query private var members: [FamilyMember]

    private enum PendingCaptureAction {
        case scan, photos, pdf, visit
    }

    @State private var showOnboarding = false
    @State private var didCheckInitialOnboarding = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var showRestoreImporter = false

    @State private var pendingCaptureAction: PendingCaptureAction?
    @State private var showManualEncounter = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var reviewSession: ReviewSession?

    func body(content: Content) -> some View {
        @Bindable var state = state
        content
            .sheet(isPresented: $state.showCaptureSheet, onDismiss: {
                guard let action = pendingCaptureAction else { return }
                pendingCaptureAction = nil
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
            .onChange(of: showPhotoPicker || showScanner || showFileImporter) { _, active in
                state.isCapturePickerActive = active
            }
            .sheet(item: $reviewSession) { session in
                DocumentReviewSheet(session: session)
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingSheet(
                    isInitial: true,
                    hasPendingBackup: state.pendingBackupURL != nil,
                    onRestorePendingBackup: {
                        guard state.guardWritableArchive() else { return }
                        showOnboarding = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            handleIncomingBackupIfNeeded()
                        }
                    },
                    onRestoreFromFiles: {
                        guard state.guardWritableArchive() else { return }
                        showRestoreImporter = true
                    },
                    onCreated: { m in
                        state.selectedMemberID = m.id
                        showOnboarding = false
                    },
                    onDone: { showOnboarding = false }
                )
                .environment(\.modelContext, context)
            }
            .fileImporter(isPresented: $showRestoreImporter, allowedContentTypes: [
                UTType(exportedAs: "com.cdcloud.localmedicalarchive.backup"), .zip, .data
            ]) { result in
                guard case .success(let url) = result else { return }
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    state.toastMessage = "无法读取备份文件"
                    return
                }
                showOnboarding = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    beginBackupImport(data: data)
                }
            }
            .sheet(isPresented: $state.showAddMember) {
                OnboardingSheet(isInitial: false, onCreated: { m in
                    state.selectedMemberID = m.id
                    state.showAddMember = false
                }, onDone: { state.showAddMember = false })
                .environment(\.modelContext, context)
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
            .onAppear {
                checkInitialOnboarding()
                handleIncomingBackupIfNeeded()
                consumeAutoReviewIfNeeded()
            }
            .onChange(of: state.pendingBackupURL) { _, _ in handleIncomingBackupIfNeeded() }
            .onChange(of: state.autoReviewDocID) { _, _ in consumeAutoReviewIfNeeded() }
            .onChange(of: lockService.isLocked) { _, isLocked in
                if !isLocked {
                    handleIncomingBackupIfNeeded()
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: showOnboarding) { _, showing in
                if !showing {
                    handleIncomingBackupIfNeeded()
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: members.isEmpty, initial: true) { _, isEmpty in
                // 仅在冷启动且无成员时自动弹出首启引导；使用中删除最后一位成员或清空示例时，
                // 由首页空态引导用户添加，避免全屏欢迎页突然盖住当前设置页
                if isEmpty { checkInitialOnboarding() }
            }
    }

    private func handleScannedPages(_ pages: [Data]) {
        guard let member = currentMember, !pages.isEmpty else {
            showScanner = false
            state.isScannerActive = false
            return
        }
        showScanner = false
        state.isScannerActive = false
        if pages.count > 1 {
            state.toastMessage = "已扫描 \(pages.count) 张单据，正在本机识别…"
        }
        // 连拍的每张默认存为独立单据（化验单/处方/发票各自识别类型），整批连续核对后一次归入同一次看病；
        // 若确为同一份多页报告，可在核对页点「与上一张合并」合成一份 PDF。
        Task { @MainActor in
            var batch: [MedicalDocument] = []
            for (idx, rawPage) in pages.enumerated() {
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                }.value
                DocumentIngestService.importAndRecognize(
                    data: data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg",
                    member: member, context: context,
                    onIngested: { batch.append($0) },
                    onReady: { _ in },
                    onError: { state.toastMessage = $0 }
                )
            }
            if !batch.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                openBatchReview(batch)
            }
        }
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
        let descriptors = ids.map { targetID in
            FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == targetID })
        }
        let docs = descriptors.compactMap { try? context.fetch($0).first }
        guard !docs.isEmpty else { return }
        if docs[0].member?.id != currentMember?.id, let owner = docs[0].member {
            state.selectedMemberID = owner.id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            openBatchReview(docs)
        }
    }

    private func handleIncomingBackupIfNeeded() {
        guard AppConfig.isLocalBackupEnabled || AppConfig.isDesktopBackupInteropEnabled,
              let url = state.pendingBackupURL, !showOnboarding, !lockService.isLocked else { return }
        guard state.guardWritableArchive() else { return }
        state.pendingBackupURL = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            state.toastMessage = "无法读取备份文件"
            return
        }
        beginBackupImport(data: data)
    }

    private func beginBackupImport(data: Data) {
        guard state.guardWritableArchive() else { return }
        if BackupService.needsPassword(for: data) {
            pendingImportData = data
            importPassword = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                showImportPasswordAlert = true
            }
        } else {
            importBackupData(data, password: "")
        }
    }

    private func importBackupData(_ data: Data, password: String) {
        Task { @MainActor in
            do {
                let count = try await BackupService(context: context).importBackup(archiveData: data, password: password)
                if let warning = BackupService.legacyPrivacyWarning(for: data) {
                    PersistenceErrors.shared.message = warning
                }
                state.selectedTab = .records
                state.recordsSubTab = .encounters
                state.recordsPath = []
                state.toastMessage = "备份恢复完成，新增 \(count) 条记录"
            } catch {
                state.toastMessage = error.localizedDescription
            }
        }
    }

    private func checkInitialOnboarding() {
        guard !didCheckInitialOnboarding, !state.isInMemoryFallback else { return }
        didCheckInitialOnboarding = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DemoMode") { return }
        #endif
        if members.isEmpty {
            showOnboarding = true
        }
    }
}

extension View {
    func captureAndReviewCoordinator(currentMember: FamilyMember?) -> some View {
        modifier(CaptureAndReviewModifier(currentMember: currentMember))
    }
}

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

    /// 同一视图层级只保留一个 `.fileImporter`，避免多个文档选择器在真机上互相覆盖导致点击无响应
    private enum ActiveFileImporter {
        case documents, restoreBackup
    }

    private struct LoadedImportFile: Sendable {
        let name: String
        let mime: String
        let data: Data
    }

    private struct SavedConfirmation: Identifiable {
        let id = UUID()
        let memberName: String
        let docs: [MedicalDocument]
        let duplicates: Int
        let failures: Int
    }

    private static let backupContentTypes: [UTType] = [
        UTType(exportedAs: "com.cdcloud.localmedicalarchive.backup"), .zip, .data
    ]

    @State private var showOnboarding = false
    @State private var didCheckInitialOnboarding = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var activeFileImporter: ActiveFileImporter?
    @State private var lastFileImporterMode: ActiveFileImporter = .documents

    @State private var pendingCaptureAction: PendingCaptureAction?
    @State private var showManualEncounter = false
    @State private var showScanner = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var reviewSession: ReviewSession?
    @State private var savedConfirmation: SavedConfirmation?
    @State private var savedActionAfterDismiss: PendingSavedAction?
    @State private var savedViewerRequest: DocumentViewerRequest?

    private enum PendingSavedAction {
        case view([MedicalDocument])
        case review([MedicalDocument])
    }

    private var isFileImporterPresented: Binding<Bool> {
        Binding(
            get: { activeFileImporter != nil },
            set: { if !$0 { activeFileImporter = nil } }
        )
    }

    private func openFileImporter(_ mode: ActiveFileImporter) {
        lastFileImporterMode = mode
        activeFileImporter = mode
    }

    func body(content: Content) -> some View {
        @Bindable var state = state
        content
            .sheet(isPresented: $state.showCaptureSheet, onDismiss: {
                guard let action = pendingCaptureAction else { return }
                pendingCaptureAction = nil
                // 等待录入面板完全收起后再拉起扫描/相册/文件选择器，避免真机转场期间 UIKit 丢弃新弹窗
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    switch action {
                    case .scan:
                        if VNDocumentCameraViewController.isSupported {
                            showScanner = true
                        } else {
                            openFileImporter(.documents)
                        }
                    case .photos:
                        showPhotoPicker = true
                    case .pdf:
                        openFileImporter(.documents)
                    case .visit:
                        showManualEncounter = true
                    }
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
            .fileImporter(
                isPresented: isFileImporterPresented,
                allowedContentTypes: (activeFileImporter ?? lastFileImporterMode) == .restoreBackup ? Self.backupContentTypes : [.pdf, .jpeg, .png, .heic],
                allowsMultipleSelection: (activeFileImporter ?? lastFileImporterMode) != .restoreBackup
            ) { result in
                // 关闭选择器时 activeFileImporter 可能已被置空，按打开时锁定的模式路由，避免备份包误入单据导入
                if lastFileImporterMode == .restoreBackup {
                    handleRestorePickedFile(result)
                } else {
                    handleImportedFiles(result)
                }
            }
            .onChange(of: showPhotoPicker || showScanner || activeFileImporter != nil) { _, active in
                state.isCapturePickerActive = active
            }
            .sheet(item: $reviewSession) { session in
                DocumentReviewSheet(session: session)
            }
            .sheet(item: $savedConfirmation, onDismiss: {
                guard let action = savedActionAfterDismiss else { return }
                savedActionAfterDismiss = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    switch action {
                    case .view(let docs):
                        savedViewerRequest = DocumentViewerRequest(docs: docs, initialIndex: 0)
                    case .review(let docs):
                        openBatchReview(docs)
                    }
                }
            }) { info in
                SavedFilesConfirmationSheet(
                    memberName: info.memberName,
                    savedDocs: info.docs,
                    duplicateCount: info.duplicates,
                    failedCount: info.failures,
                    onDone: { savedConfirmation = nil },
                    onViewOriginals: {
                        savedActionAfterDismiss = .view(info.docs)
                        savedConfirmation = nil
                    },
                    onReview: {
                        savedActionAfterDismiss = .review(info.docs)
                        savedConfirmation = nil
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $savedViewerRequest) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        openBatchReview([target])
                    }
                }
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
                        showOnboarding = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            openFileImporter(.restoreBackup)
                        }
                    },
                    onCreated: { m in
                        state.selectedMemberID = m.id
                        showOnboarding = false
                    },
                    onDone: { showOnboarding = false }
                )
                .environment(\.modelContext, context)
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
                    consumePendingSharedInboxAfterOnboarding()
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
        // 连拍的每张默认存为独立单据（化验单/处方/发票各自识别类型）；原件先落库并立即反馈已保存，
        // 用户可放心退出，也可再进入核对归档；多页报告可在核对页点「与上一张合并」。
        Task { @MainActor in
            var batch: [MedicalDocument] = []
            var duplicates = 0
            var failures = 0
            for (idx, rawPage) in pages.enumerated() {
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                }.value
                DocumentIngestService.importAndRecognize(
                    data: data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg",
                    member: member, context: context,
                    onIngested: { batch.append($0) },
                    onDuplicate: { duplicates += 1 },
                    onReady: { _ in },
                    onError: { _ in failures += 1 }
                )
            }
            presentSavedConfirmation(
                docs: batch, duplicates: duplicates, failures: failures,
                memberName: member.displayName
            )
        }
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard let member = currentMember, !items.isEmpty else { return }
        photoItems = []
        Task { @MainActor in
            var rawPhotos: [Data] = []
            for item in items {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    rawPhotos.append(raw)
                }
            }
            let stitchResult = await Task.detached(priority: .userInitiated) {
                ScreenshotStitcher.stitchSequentialImages(rawPhotos)
            }.value
            if stitchResult.didStitch {
                state.toastMessage = "已自动拼接 \(stitchResult.mergedScreenshotCount) 张重叠截图为长报告"
            }
            var batch: [MedicalDocument] = []
            var duplicates = 0
            var failures = 0
            for (idx, raw) in stitchResult.images.enumerated() {
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(raw) ?? raw
                }.value
                let name = stitchResult.images.count == 1 && stitchResult.didStitch
                    ? "拼接长报告.jpg" : "相册照片-\(idx + 1).jpg"
                DocumentIngestService.importAndRecognize(
                    data: data, name: name, mime: "image/jpeg",
                    member: member, context: context,
                    onIngested: { batch.append($0) },
                    onDuplicate: { duplicates += 1 },
                    onReady: { _ in },
                    onError: { _ in failures += 1 }
                )
            }
            presentSavedConfirmation(
                docs: batch, duplicates: duplicates, failures: failures,
                memberName: member.displayName
            )
        }
    }

    private func handleRestorePickedFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result {
                state.toastMessage = "无法打开备份文件：\(error.localizedDescription)"
            }
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            state.toastMessage = "无法读取备份文件；若在 iCloud 云盘中，请先下载到本机"
            return
        }
        showOnboarding = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            beginBackupImport(data: data)
        }
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                state.toastMessage = "无法打开文件选择器：\(error.localizedDescription)"
            }
            return
        case .success(let urls):
            guard let member = currentMember, !urls.isEmpty else { return }
            state.toastMessage = urls.count > 1 ? "正在读取 \(urls.count) 份文件…" : "正在读取文件…"
            Task { @MainActor in
                let (loaded, stitchedCount): ([LoadedImportFile], Int) = await Task.detached(priority: .userInitiated) {
                    var pdfs: [LoadedImportFile] = []
                    var rawImages: [(name: String, ext: String, data: Data)] = []
                    for url in urls {
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        guard let raw = try? Data(contentsOf: url) else { continue }
                        let ext = url.pathExtension.lowercased()
                        if ext == "pdf" {
                            pdfs.append(LoadedImportFile(name: url.lastPathComponent, mime: "application/pdf", data: raw))
                        } else {
                            rawImages.append((url.lastPathComponent, ext, raw))
                        }
                    }
                    let stitched = ScreenshotStitcher.stitchSequentialImages(rawImages.map(\.data))
                    var images: [LoadedImportFile] = []
                    for (idx, raw) in stitched.images.enumerated() {
                        let fallbackName = rawImages.count == stitched.images.count ? rawImages[idx].name : "拼接长报告-\(idx + 1).jpg"
                        let name = stitched.didStitch && stitched.images.count == 1 ? "拼接长报告.jpg" : fallbackName
                        let jpeg = OCRService.normalizePhotoToJPEG(raw) ?? raw
                        images.append(LoadedImportFile(name: name, mime: "image/jpeg", data: jpeg))
                    }
                    return (pdfs + images, stitched.mergedScreenshotCount)
                }.value
                guard !loaded.isEmpty else {
                    state.toastMessage = "未能读取文件内容；若文件在 iCloud 云盘中，请先在「文件」App 下载到本机后重试"
                    return
                }
                if stitchedCount > 0 {
                    state.toastMessage = "已自动拼接 \(stitchedCount) 张重叠截图为长报告"
                } else if loaded.count < urls.count {
                    state.toastMessage = "有 \(urls.count - loaded.count) 份文件未能读取（可检查是否已下载到本机），其余正在识别"
                }
                var batch: [MedicalDocument] = []
                var duplicates = 0
                var failures = urls.count - loaded.count
                for file in loaded {
                    DocumentIngestService.importAndRecognize(
                        data: file.data, name: file.name, mime: file.mime,
                        member: member, context: context,
                        onIngested: { batch.append($0) },
                        onDuplicate: { duplicates += 1 },
                        onReady: { _ in },
                        onError: { _ in failures += 1 }
                    )
                }
                presentSavedConfirmation(
                    docs: batch, duplicates: duplicates, failures: failures,
                    memberName: member.displayName
                )
            }
        }
    }

    private func presentSavedConfirmation(
        docs: [MedicalDocument], duplicates: Int, failures: Int, memberName: String
    ) {
        if docs.isEmpty {
            if duplicates > 0 {
                state.toastMessage = "\(duplicates) 份相同内容原件已在档案中，未重复保存"
            } else if failures > 0 {
                state.toastMessage = "文件未能保存，请检查手机存储空间，或确认文件已下载到本机后重试"
            }
            return
        }
        let info = SavedConfirmation(
            memberName: memberName, docs: docs, duplicates: duplicates, failures: failures
        )
        // 等待系统相机/相册/文件选择器收起动画完成后再弹出保存确认页，避免真机转场期间被 UIKit 丢弃
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard reviewSession == nil, savedViewerRequest == nil, savedConfirmation == nil else { return }
            savedConfirmation = info
        }
    }

    /// 首启选择「这份资料存给谁」后，自动接续导入从微信/相册分享进来的待收文件，无需用户再选一次
    private func consumePendingSharedInboxAfterOnboarding() {
        guard !lockService.isLocked, !state.isInMemoryFallback,
              UIApplication.shared.isProtectedDataAvailable, currentMember != nil else { return }
        let imported = SharedInboxService.processPendingOnForeground(context: context) { docs in
            let name = docs.first?.member?.displayName ?? currentMember?.displayName ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                presentSavedConfirmation(
                    docs: docs, duplicates: SharedInboxService.lastDuplicateCount,
                    failures: SharedInboxService.lastFailureCount, memberName: name
                )
            }
        }
        if imported == 0 {
            consumeAutoReviewIfNeeded()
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
        guard AppConfig.isLocalBackupEnabled,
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
                let report = try await BackupService(context: context).importBackupWithReport(archiveData: data, password: password)
                var notices = report.warnings
                if let warning = BackupService.legacyPrivacyWarning(for: data) {
                    notices.append(warning)
                }
                if !notices.isEmpty {
                    PersistenceErrors.shared.message = notices.joined(separator: "\n")
                }
                state.selectedTab = .records
                state.recordsSubTab = .encounters
                state.recordsPath = []
                state.toastMessage = "备份恢复完成，新增 \(report.importedCount) 条记录"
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

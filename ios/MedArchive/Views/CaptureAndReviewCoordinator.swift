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
        let memberID: UUID?
        let memberName: String
        let docs: [MedicalDocument]
        let outcome: ImportOutcomeSummary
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
        case openDuplicate(MedicalDocument, ownerID: UUID?)
        case retry(ImportRetrySource)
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
                    case .openDuplicate(let doc, let ownerID):
                        if let ownerID { state.selectedMemberID = ownerID }
                        savedViewerRequest = DocumentViewerRequest(docs: [doc], initialIndex: 0)
                    case .retry(let source):
                        switch source {
                        case .photos: showPhotoPicker = true
                        case .files: openFileImporter(.documents)
                        case .scanner:
                            if VNDocumentCameraViewController.isSupported { showScanner = true } else { openFileImporter(.documents) }
                        }
                    }
                }
            }) { info in
                SavedFilesConfirmationSheet(
                    memberName: info.memberName,
                    savedDocs: info.docs,
                    outcome: info.outcome,
                    onDone: { savedConfirmation = nil },
                    onViewOriginals: {
                        savedActionAfterDismiss = .view(info.docs)
                        savedConfirmation = nil
                    },
                    onReview: {
                        savedActionAfterDismiss = .review(info.docs)
                        savedConfirmation = nil
                    },
                    onOpenDuplicate: { dup in
                        let docID = dup.documentID
                        guard let doc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first else {
                            state.toastMessage = "未找到已有原件"
                            return
                        }
                        savedActionAfterDismiss = .openDuplicate(doc, ownerID: dup.ownerID)
                        savedConfirmation = nil
                    },
                    onMoveDuplicate: { dup in
                        let docID = dup.documentID
                        guard let target = members.first(where: { $0.id == info.memberID }) ?? currentMember,
                              let doc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first else {
                            state.toastMessage = "未找到要调整归属的原件"
                            return
                        }
                        let ownerID = target.id
                        let ownerName = target.displayName
                        guard Persistence.update(context, {
                            try ArchiveRepository(context: context).reassignDocument(doc, to: target)
                        }) else { return }
                        state.toastMessage = "已从「\(dup.ownerName)」转到「\(ownerName)」名下"
                        savedActionAfterDismiss = .openDuplicate(doc, ownerID: ownerID)
                        savedConfirmation = nil
                    },
                    onRetry: { source in
                        savedActionAfterDismiss = .retry(source)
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
        // 连拍的每张默认存为独立单据（化验单/处方/发票各自识别类型）；原件先落库并立即反馈已保存，
        // 用户可放心退出，也可再进入核对归档；多页报告可在核对页点「与上一张合并」。
        Task { @MainActor in
            var batch: [MedicalDocument] = []
            var outcome = ImportOutcomeSummary(retrySource: .scanner)
            for (idx, rawPage) in pages.enumerated() {
                let name = "扫描单据-\(idx + 1).jpg"
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                }.value
                DocumentIngestService.importAndRecognize(
                    data: data, name: name, mime: "image/jpeg",
                    member: member, context: context,
                    onIngested: { doc in batch.append(doc); outcome.savedDocumentIDs.append(doc.id) },
                    onDuplicate: { existing in
                        outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: name))
                    },
                    onReady: { _ in },
                    onError: { outcome.failures.append(.init(itemLabel: "第 \(idx + 1) 张扫描件", reason: $0)) }
                )
            }
            presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
        }
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard let member = currentMember, !items.isEmpty else { return }
        photoItems = []
        Task { @MainActor in
            var outcome = ImportOutcomeSummary(retrySource: .photos)
            var rawPhotos: [Data] = []
            for (idx, item) in items.enumerated() {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    rawPhotos.append(raw)
                } else {
                    outcome.failures.append(.init(
                        itemLabel: "第 \(idx + 1) 张照片",
                        reason: "读取失败（若存于 iCloud 请检查网络后重选）"
                    ))
                }
            }
            let stitchResult = await Task.detached(priority: .userInitiated) {
                ScreenshotStitcher.stitchSequentialImages(rawPhotos)
            }.value
            if stitchResult.didStitch {
                outcome.stitchedSourceCount = stitchResult.mergedScreenshotCount
            }
            var batch: [MedicalDocument] = []
            for (idx, raw) in stitchResult.images.enumerated() {
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(raw) ?? raw
                }.value
                let name = stitchResult.images.count == 1 && stitchResult.didStitch
                    ? "拼接长报告.jpg" : "相册照片-\(idx + 1).jpg"
                DocumentIngestService.importAndRecognize(
                    data: data, name: name, mime: "image/jpeg",
                    member: member, context: context,
                    onIngested: { doc in batch.append(doc); outcome.savedDocumentIDs.append(doc.id) },
                    onDuplicate: { existing in
                        outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: name))
                    },
                    onReady: { _ in },
                    onError: { outcome.failures.append(.init(itemLabel: name, reason: $0)) }
                )
            }
            presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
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
            Task { @MainActor in
                let (loaded, stitchedCount, readFailures): ([LoadedImportFile], Int, [ImportFailureInfo]) = await Task.detached(priority: .userInitiated) {
                    var pdfs: [LoadedImportFile] = []
                    var rawImages: [(name: String, ext: String, data: Data)] = []
                    var failures: [ImportFailureInfo] = []
                    for url in urls {
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        guard let raw = try? Data(contentsOf: url) else {
                            failures.append(.init(
                                itemLabel: url.lastPathComponent,
                                reason: "无法读取（若在云盘请先下载到本机）"
                            ))
                            continue
                        }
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
                    return (pdfs + images, stitched.didStitch ? stitched.mergedScreenshotCount : 0, failures)
                }.value
                var batch: [MedicalDocument] = []
                var outcome = ImportOutcomeSummary(
                    stitchedSourceCount: stitchedCount,
                    failures: readFailures,
                    retrySource: .files
                )
                for file in loaded {
                    DocumentIngestService.importAndRecognize(
                        data: file.data, name: file.name, mime: file.mime,
                        member: member, context: context,
                        onIngested: { doc in batch.append(doc); outcome.savedDocumentIDs.append(doc.id) },
                        onDuplicate: { existing in
                            outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: file.name))
                        },
                        onReady: { _ in },
                        onError: { outcome.failures.append(.init(itemLabel: file.name, reason: $0)) }
                    )
                }
                presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
            }
        }
    }

    private func presentSavedConfirmation(
        docs: [MedicalDocument], outcome: ImportOutcomeSummary, member: FamilyMember?
    ) {
        guard !docs.isEmpty || outcome.hasAnyActivity else { return }
        let info = SavedConfirmation(
            memberID: member?.id,
            memberName: member?.displayName ?? "当前成员",
            docs: docs,
            outcome: outcome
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
              UIApplication.shared.isProtectedDataAvailable, let member = currentMember else { return }
        var handled = false
        SharedInboxService.processPendingOnForeground(context: context) { docs in
            handled = true
            let owner = docs.first?.member ?? member
            let outcome = SharedInboxService.currentOutcome(savedIDs: docs.map(\.id))
            if let firstOwner = docs.first?.member, firstOwner.id != member.id {
                state.selectedMemberID = firstOwner.id
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                presentSavedConfirmation(docs: docs, outcome: outcome, member: owner)
            }
        }
        if !handled {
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
        let isSharedOutcome = state.hasPendingSharedOutcome
        state.pendingReviewBatchIDs = []
        state.hasPendingSharedOutcome = false
        state.autoReviewDocID = nil

        let ids = batchIDs.isEmpty ? [id] : batchIDs
        let descriptors = ids.map { targetID in
            FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == targetID })
        }
        let docs = descriptors.compactMap { try? context.fetch($0).first }
        if docs.isEmpty && !isSharedOutcome { return }
        let owner = docs.first?.member ?? currentMember
        if let docOwner = docs.first?.member, docOwner.id != currentMember?.id {
            state.selectedMemberID = docOwner.id
        }
        if isSharedOutcome {
            let outcome = SharedInboxService.currentOutcome(savedIDs: docs.map(\.id))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                presentSavedConfirmation(docs: docs, outcome: outcome, member: owner)
            }
        } else if !docs.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                openBatchReview(docs)
            }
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

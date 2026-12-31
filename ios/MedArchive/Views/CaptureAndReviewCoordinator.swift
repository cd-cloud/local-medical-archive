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
        case scan, photos, pdf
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

    private struct ActiveConfirmation: Identifiable {
        let batch: PendingImportBatch
        let docs: [MedicalDocument]
        var id: UUID { batch.id }
    }

    private struct QuickAttachContext: Identifiable, Equatable {
        let id: UUID
        let memberID: UUID
        let encounterID: UUID
        let label: String
        let entry: QuickAttachEntry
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
    @State private var manualVisitInSheet = false
    @State private var captureSheetDetent: PresentationDetent = .medium

    private var captureContainerBinding: Binding<Bool> {
        Binding(
            get: { state.showCaptureSheet || manualVisitInSheet },
            set: { newValue in
                if !newValue {
                    manualVisitInSheet = false
                    state.showCaptureSheet = false
                }
            }
        )
    }
    @State private var showScanner = false
    @State private var showDemoImportBlockedAlert = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var reviewSession: ReviewSession?
    @State private var groupPlanSession: ActiveGroupPlan?
    @State private var confirmationQueue: [PendingImportBatch] = []
    @State private var savedConfirmation: ActiveConfirmation?
    @State private var savedActionAfterDismiss: PendingSavedAction?
    @State private var savedViewerRequest: DocumentViewerRequest?
    @State private var quickAttachContext: QuickAttachContext?
    @State private var quickAttachPickerDidDeliver = false
    @State private var isFinishingQuickAttach = false
    @State private var isRecoveringSandboxInbox = false
    @State private var lastSandboxInboxRecoverAt = Date.distantPast
    @State private var attemptedSandboxInboxKeys: Set<String> = []
    @State private var pendingBackupInboxURL: URL?
    #if DEBUG
    @State private var didConsumeGroupImportBridge = false
    @State private var didConsumeGroupRestoreBridge = false
    @State private var pendingGroupImportURLs: [URL]?
    @State private var missingHostSampleHint = false
    #endif
    @State private var showUnfiledPicker = false
    @State private var quickAttachResult: QuickAttachResultPayload?
    @State private var attachDocumentsRequest: AttachDocumentsRequest?
    @State private var quickAttachResultRetryTask: Task<Void, Never>?
    @State private var confirmationScheduleTask: Task<Void, Never>?
    @State private var autoReviewScheduleTask: Task<Void, Never>?
    @State private var demoImportBlockedAlertTask: Task<Void, Never>?
    @State private var backupPasswordAlertTask: Task<Void, Never>?
    @State private var isRestoringBackup = false
    @State private var pendingSavedActionInFlight = false

    private var hasBlockingPresentationModal: Bool {
        state.showCaptureSheet || manualVisitInSheet || state.showAddMember
            || showOnboarding || lockService.isLocked
            || showScanner || showPhotoPicker || activeFileImporter != nil || showUnfiledPicker
            || quickAttachContext != nil || isFinishingQuickAttach || pendingSavedActionInFlight
            || attachDocumentsRequest != nil
            || reviewSession != nil || groupPlanSession != nil
            || savedConfirmation != nil || savedViewerRequest != nil || quickAttachResult != nil
            || showImportPasswordAlert || showDemoImportBlockedAlert
            || isRestoringBackup || PersistenceErrors.shared.message != nil
    }

    private var isQuickAttachResultBlocked: Bool {
        state.showCaptureSheet || manualVisitInSheet || state.showAddMember
            || showOnboarding || lockService.isLocked
            || showScanner || showPhotoPicker || activeFileImporter != nil || showUnfiledPicker
            || pendingSavedActionInFlight || attachDocumentsRequest != nil
            || reviewSession != nil || groupPlanSession != nil
            || savedConfirmation != nil || savedViewerRequest != nil || quickAttachResult != nil
            || showImportPasswordAlert || showDemoImportBlockedAlert
            || isRestoringBackup || PersistenceErrors.shared.message != nil
    }

    private var isAutoReviewBlocked: Bool {
        hasBlockingPresentationModal || !confirmationQueue.isEmpty || !state.pendingSharedBatches.isEmpty
    }

    private struct ActiveGroupPlan: Identifiable {
        let id = UUID()
        let vm: DocumentReviewViewModel
        let memberID: UUID?
        /// 来源批次全部未归档单据 ID（部分勾选只整理 K 份时，完成后其余未归档份如实提示并落地待整理）
        var originBatchDocIDs: [UUID] = []
    }

    private enum PendingSavedAction {
        case view([MedicalDocument], Int)
        case review([MedicalDocument])
        case groupOrganize([MedicalDocument], [UUID])
        case attachToEncounter(memberID: UUID, documentIDs: [UUID])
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
        let s1 = applyCapturePickerModifiers(on: content)
        let s2 = applyQuickAttachResultModifiers(on: s1)
        let s3 = applySavedConfirmationModifiers(on: s2)
        let s4 = applyOnboardingAndAlertModifiers(on: s3)
        // 每组独立推断 SwiftUI 类型，保留回调注册顺序。
        let lifecycle = applyLifecycleModifiers(on: s4)
        let incoming = observeIncomingDocuments(on: lifecycle)
        let confirmations = observeConfirmationQueue(on: incoming)
        let alerts = observeDismissedAlerts(on: confirmations)
        let members = observeMemberSelection(on: alerts)
        let session = observeSessionChanges(on: members)
        return applyProgressOverlays(on: session)
    }

    private func applyCapturePickerModifiers<V: View>(on content: V) -> some View {
        @Bindable var state = state
        return content
            .sheet(isPresented: captureContainerBinding, onDismiss: {
                manualVisitInSheet = false
                captureSheetDetent = .medium
                guard let action = pendingCaptureAction else { return }
                pendingCaptureAction = nil
                // 等待录入面板完全收起后再拉起系统扫描/相册/文件选择器，避免真机转场期间 UIKit 丢弃新弹窗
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
                    }
                }
            }) {
                Group {
                    if manualVisitInSheet, let member = currentMember {
                        EncounterEditSheet(
                            member: member,
                            submitTitle: "保存就诊",
                            onCancel: {
                                manualVisitInSheet = false
                                state.showCaptureSheet = false
                            },
                            onSavedEncounter: { enc in
                                manualVisitInSheet = false
                                AttachmentActions.openEncounter(
                                    enc.id, memberID: enc.member?.id ?? member.id,
                                    state: state,
                                    dismissSheet: { state.showCaptureSheet = false },
                                    delay: 0.35
                                )
                            },
                            onDone: {
                                manualVisitInSheet = false
                                state.showCaptureSheet = false
                            }
                        )
                    } else {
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
                                manualVisitInSheet = true
                                captureSheetDetent = .large
                            }
                        )
                    }
                }
                .presentationDetents([.medium, .large], selection: $captureSheetDetent)
                .presentationDragIndicator(.visible)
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
                allowedContentTypes: (activeFileImporter ?? lastFileImporterMode) == .restoreBackup ? Self.backupContentTypes : [.pdf, .image],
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
                if !active {
                    if quickAttachContext?.entry != .savedDocuments && !quickAttachPickerDidDeliver {
                        clearQuickAttachContext()
                    }
                    quickAttachPickerDidDeliver = false
                    scheduleNextConfirmation()
                }
            }
    }

    private func applyQuickAttachResultModifiers<V: View>(on content: V) -> some View {
        return content
            .sheet(isPresented: $showUnfiledPicker, onDismiss: {
                if quickAttachContext?.entry == .savedDocuments {
                    clearQuickAttachContext()
                }
                scheduleNextConfirmation(delay: 0.35)
            }) {
                if let ctx = quickAttachContext {
                    UnfiledDocumentPicker(
                        memberID: ctx.memberID,
                        targetLabel: ctx.label,
                        onCancel: {
                            clearQuickAttachContext()
                            showUnfiledPicker = false
                        },
                        onConfirm: { ids in
                            performQuickAttachExisting(ids, context: ctx)
                        }
                    )
                }
            }
            .sheet(item: $quickAttachResult, onDismiss: {
                quickAttachResultRetryTask?.cancel()
                scheduleNextConfirmation(delay: 0.35)
            }) { payload in
                QuickAttachResultSheet(
                    payload: payload,
                    onClose: { quickAttachResult = nil },
                    onUndo: { receipt in
                        AttachmentActions.undo(receipt, context: context, state: state) != nil
                    },
                    onAttachExisting: { docID in
                        attachSingleExistingDocument(docID, to: payload)
                    },
                    onLocateDoc: { docID in
                        navigateAfterQuickSheet(encounterID: payload.targetEncounterID, memberID: payload.memberID, highlightIDs: [docID])
                    },
                    onOpenEncounter: { encID in
                        navigateAfterQuickSheet(encounterID: encID, memberID: payload.memberID, highlightIDs: [])
                    },
                    onRetry: { source in retryQuickAttach(source: source, payload: payload) }
                )
            }
            .sheet(item: $reviewSession, onDismiss: {
                scheduleNextConfirmation()
            }) { session in
                DocumentReviewSheet(session: session)
                    .interactiveDismissDisabled(true)
            }
            .sheet(item: $groupPlanSession, onDismiss: {
                scheduleNextConfirmation()
            }) { active in
                ReviewArchivePlanSheet(
                    vm: active.vm,
                    memberEncounters: memberEncountersForGroupPlan(memberID: active.memberID),
                    backButtonTitle: "暂不添加，返回",
                    toolbarBackTitle: "关闭",
                    onFinish: { result in
                        groupPlanSession = nil
                        var adjusted = result
                        let originIDs = active.originBatchDocIDs
                        if !originIDs.isEmpty,
                           let liveUnfiled = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { originIDs.contains($0.id) }))
                               .filter({ !$0.isDeleted && $0.encounter == nil }).count {
                            adjusted.keptInInboxCount = max(adjusted.keptInInboxCount, max(0, liveUnfiled - adjusted.blockedInInboxCount))
                        }
                        AttachmentActions.handleReviewCompletion(adjusted, memberID: active.memberID, state: state)
                    }
                )
            }
    }

    private func applySavedConfirmationModifiers<V: View>(on content: V) -> some View {
        return content
            .sheet(item: $savedConfirmation, onDismiss: {
                handleSavedConfirmationDismiss()
            }) { active in
                savedConfirmationContent(for: active)
            }
            .sheet(item: $savedViewerRequest, onDismiss: {
                scheduleNextConfirmation()
            }) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex, reviewIsBatchImport: true) { target in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        openBatchReview([target])
                    }
                }
            }
            .attachToEncounterFlow(request: $attachDocumentsRequest)
            .onChange(of: attachDocumentsRequest) { _, req in
                if req == nil { scheduleNextConfirmation(delay: 0.45) }
            }
    }

    private func applyOnboardingAndAlertModifiers<V: View>(on content: V) -> some View {
        @Bindable var state = state
        return content
            .sheet(isPresented: $showOnboarding) {
                OnboardingSheet(
                    isInitial: true,
                    hasPendingBackup: state.pendingBackupURL != nil,
                    pendingSharedCount: SharedInboxService.pendingItemCount(),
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
                    if state.clearDemoAfterCreatingMember {
                        state.clearDemoAfterCreatingMember = false
                        _ = Persistence.update(context, {
                            try ArchiveRepository(context: context).clearDemoData(migratingPreservedTo: m)
                        })
                    }
                    state.selectedMemberID = m.id
                    state.showAddMember = false
                }, onDone: {
                    state.clearDemoAfterCreatingMember = false
                    state.showAddMember = false
                })
                .environment(\.modelContext, context)
            }
            .alert("先建一份家人档案", isPresented: $showDemoImportBlockedAlert) {
                Button("建我自己的档案") {
                    state.clearDemoAfterCreatingMember = currentMember?.isDemo == true
                    state.showAddMember = true
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("演示档案仅用于体验，不保存真实文件。创建家人档案后再导入，微信分享来的文件也会自动接收。")
            }
            .alert("导入备份包", isPresented: $showImportPasswordAlert) {
                SecureField("备份密码", text: $importPassword)
                Button("取消", role: .cancel) { pendingImportData = nil; pendingBackupInboxURL = nil }
                Button("解密并导入") {
                    if let data = pendingImportData { importBackupData(data, password: importPassword) }
                    pendingImportData = nil
                }
            } message: {
                Text("请输入导出时设置的备份密码")
            }
    }

    private func applyLifecycleModifiers<V: View>(on content: V) -> some View {
        return content
            .onAppear {
                checkInitialOnboarding()
                handleIncomingBackupIfNeeded()
                handleIncomingOpenDocumentIfNeeded()
                recoverSandboxInboxFilesIfNeeded()
                consumeUITestGroupBridgesIfNeeded()
                drainSharedBatchesIntoQueue()
                consumeAutoReviewIfNeeded()
                consumeQuickAttachRequestIfNeeded()
            }
            .onDisappear {
                quickAttachResultRetryTask?.cancel()
                confirmationScheduleTask?.cancel()
                autoReviewScheduleTask?.cancel()
                demoImportBlockedAlertTask?.cancel()
                backupPasswordAlertTask?.cancel()
            }
    }

    private func observeIncomingDocuments<V: View>(on content: V) -> some View {
        content
            .onChange(of: state.pendingBackupURL) { _, _ in handleIncomingBackupIfNeeded() }
            .onChange(of: state.pendingOpenDocumentURL) { _, _ in handleIncomingOpenDocumentIfNeeded() }
            .onChange(of: state.autoReviewDocID) { _, _ in consumeAutoReviewIfNeeded() }
            .onChange(of: state.pendingReviewBatchIDs) { _, _ in consumeAutoReviewIfNeeded() }
            .onChange(of: state.pendingSharedBatches) { _, _ in drainSharedBatchesIntoQueue() }
    }

    private func observeConfirmationQueue<V: View>(on content: V) -> some View {
        content
            .onChange(of: state.showCaptureSheet) { _, showing in
                if !showing {
                    if !confirmationQueue.isEmpty { scheduleNextConfirmation(delay: 0.35) }
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: manualVisitInSheet) { _, inSheet in
                if !inSheet {
                    if !confirmationQueue.isEmpty { scheduleNextConfirmation(delay: 0.35) }
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: confirmationQueue.count) { _, count in
                if count > 0 {
                    scheduleNextConfirmation(delay: 0.45)
                } else {
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: state.reviewInboxOpenToken) { _, _ in
                if state.showCaptureSheet, pendingCaptureAction == nil, !manualVisitInSheet {
                    state.showCaptureSheet = false
                }
                drainSharedBatchesIntoQueue()
                scheduleNextConfirmation(delay: 0.45)
            }
    }

    private func observeDismissedAlerts<V: View>(on content: V) -> some View {
        content
            .onChange(of: showImportPasswordAlert) { _, showing in
                if !showing {
                    scheduleNextConfirmation(delay: 0.35)
                    consumeAutoReviewIfNeeded()
                    handleIncomingOpenDocumentIfNeeded()
                }
            }
            .onChange(of: showDemoImportBlockedAlert) { _, showing in
                if !showing {
                    scheduleNextConfirmation(delay: 0.35)
                    consumeAutoReviewIfNeeded()
                }
            }
            .onChange(of: PersistenceErrors.shared.message) { _, message in
                if message == nil {
                    scheduleNextConfirmation(delay: 0.35)
                    consumeAutoReviewIfNeeded()
                    handleIncomingOpenDocumentIfNeeded()
                }
            }
    }

    private func observeMemberSelection<V: View>(on content: V) -> some View {
        content
            .onChange(of: state.quickAttachRequest) { _, _ in consumeQuickAttachRequestIfNeeded() }
            .onChange(of: state.selectedMemberID) { _, newID in
                if let ctx = quickAttachContext, ctx.memberID != newID {
                    clearQuickAttachContext()
                }
                consumeUITestGroupBridgesIfNeeded()
            }
            .onChange(of: members.count) { _, _ in
                consumeUITestGroupBridgesIfNeeded()
            }
            .onChange(of: currentMember?.id) { _, _ in
                consumeUITestGroupBridgesIfNeeded()
            }
    }

    private func observeSessionChanges<V: View>(on content: V) -> some View {
        content
            .onChange(of: lockService.isLocked) { _, isLocked in
                if isLocked {
                    quickAttachResultRetryTask?.cancel()
                    confirmationScheduleTask?.cancel()
                    autoReviewScheduleTask?.cancel()
                    clearQuickAttachContext()
                } else {
                    handleIncomingBackupIfNeeded()
                    handleIncomingOpenDocumentIfNeeded()
                    recoverSandboxInboxFilesIfNeeded()
                    consumeUITestGroupBridgesIfNeeded()
                    drainSharedBatchesIntoQueue()
                    consumeAutoReviewIfNeeded()
                    scheduleNextConfirmation(delay: 0.35)
                }
            }
            .onChange(of: showOnboarding) { _, showing in
                if showing {
                    confirmationScheduleTask?.cancel()
                    autoReviewScheduleTask?.cancel()
                } else {
                    handleIncomingBackupIfNeeded()
                    handleIncomingOpenDocumentIfNeeded()
                    recoverSandboxInboxFilesIfNeeded()
                    consumeUITestGroupBridgesIfNeeded()
                    consumePendingSharedInboxAfterOnboarding()
                    drainSharedBatchesIntoQueue()
                    consumeAutoReviewIfNeeded()
                    scheduleNextConfirmation(delay: 0.45)
                }
            }
            .onChange(of: state.showAddMember) { _, showing in
                if !showing {
                    if let member = currentMember, !ArchiveRepository.isDemoMember(member) {
                        handleIncomingOpenDocumentIfNeeded()
                        recoverSandboxInboxFilesIfNeeded()
                        consumePendingSharedInboxAfterOnboarding()
                        drainSharedBatchesIntoQueue()
                    }
                    consumeAutoReviewIfNeeded()
                    scheduleNextConfirmation(delay: 0.35)
                }
            }
            .onChange(of: members.isEmpty, initial: true) { _, isEmpty in
                // 仅在冷启动且无成员时自动弹出首启引导；使用中删除最后一位成员或清空示例时，
                // 由首页空态引导用户添加，避免全屏欢迎页突然盖住当前设置页
                if isEmpty { checkInitialOnboarding() }
            }
    }

    private func applyProgressOverlays<V: View>(on content: V) -> some View {
        content
            .overlay(alignment: .top) {
                if isRestoringBackup {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在恢复备份，请稍候…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(AppTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.line, lineWidth: 1))
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("backup_restore_progress_banner")
                }
            }
            .overlay(alignment: .topLeading) {
                #if DEBUG
                if missingHostSampleHint {
                    Text("宿主测试样本未预置")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.warning)
                        .padding(.leading, 8)
                        .padding(.top, 2)
                        .accessibilityIdentifier("uitest_missing_host_sample")
                }
                #endif
            }
    }

    private func handleSavedConfirmationDismiss() {
        guard let action = savedActionAfterDismiss else {
            scheduleNextConfirmation()
            return
        }
        savedActionAfterDismiss = nil
        pendingSavedActionInFlight = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            defer { pendingSavedActionInFlight = false }
            switch action {
            case .view(let docs, let initialIndex):
                savedViewerRequest = DocumentViewerRequest(docs: docs, initialIndex: initialIndex)
            case .review(let docs):
                openBatchReview(docs)
            case .groupOrganize(let docs, let originIDs):
                let originLive = originIDs.compactMap { id in
                    try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first
                }
                openGroupPlan(docs, originDocs: originLive)
            case .attachToEncounter(let memberID, let docIDs):
                guard !docIDs.isEmpty else { return }
                attachDocumentsRequest = AttachDocumentsRequest(memberID: memberID, documentIDs: docIDs)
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
                scheduleNextConfirmation()
            }
        }
    }

    private func retryQuickAttach(source: ImportRetrySource, payload: QuickAttachResultPayload) {
        quickAttachResult = nil
        let entry: QuickAttachEntry = switch source {
        case .photos: .photos
        case .files: .files
        case .scanner: .scan
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            state.quickAttachRequest = QuickAttachRequest(memberID: payload.memberID, encounterID: payload.targetEncounterID, entry: entry)
        }
    }

    private func savedConfirmationContent(for active: ActiveConfirmation) -> some View {
        let info = active.batch
        // 纯成功也提供「核对并整理」主入口：用户拍完想核对命名并顺手归档时不再被推到「直接添加就诊 / 稍后整理」岔路
        let hasReviewable = !SavedFilesConfirmationSheet.eligibleUnfiledDocs(savedDocs: active.docs, memberID: info.memberID).isEmpty
        let onReviewAction: (([UUID]) -> Void)? = hasReviewable ? { ids in
            let ordered = ids.compactMap { id in
                active.docs.first(where: { $0.id == id && $0.encounter == nil && !$0.isDeleted })
            }
            guard !ordered.isEmpty else { return }
            savedActionAfterDismiss = .review(ordered)
            savedConfirmation = nil
        } : nil
        return SavedFilesConfirmationSheet(
            memberName: info.memberName,
            memberID: info.memberID,
            savedDocs: active.docs,
            outcome: info.outcome,
            onDone: { savedConfirmation = nil },
            onPreviewDoc: { idx in
                guard active.docs.indices.contains(idx) else { return }
                savedActionAfterDismiss = .view(active.docs, idx)
                savedConfirmation = nil
            },
            onAttachToEncounter: { ids in
                guard !ids.isEmpty else { return }
                guard let memberID = info.memberID ?? active.docs.first?.member?.id else {
                    state.toastMessage = "无法确定文件所属成员，请刷新后重试"
                    return
                }
                let targetMember = members.first(where: { $0.id == memberID }) ?? active.docs.first?.member
                guard AttachmentActions.canAttach(member: targetMember, state: state) else { return }
                savedActionAfterDismiss = .attachToEncounter(memberID: memberID, documentIDs: ids)
                savedConfirmation = nil
            },
            onGroupOrganize: { ids in
                let ordered = ids.compactMap { id in
                    active.docs.first(where: { $0.id == id && $0.encounter == nil && !$0.isDeleted })
                }
                guard !ordered.isEmpty else { return }
                let allUnfiledIDs = active.docs.filter { $0.modelContext != nil && !$0.isDeleted && $0.encounter == nil }.map(\.id)
                savedActionAfterDismiss = .groupOrganize(ordered, allUnfiledIDs)
                savedConfirmation = nil
            },
            onReview: onReviewAction,
            onOpenDuplicate: { dup in
                let docID = dup.documentID
                guard let doc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first else {
                    state.toastMessage = "未找到已有原件"
                    return
                }
                savedActionAfterDismiss = .openDuplicate(doc, ownerID: dup.ownerID)
                savedConfirmation = nil
            },
            onPrepareTransfer: { dup in
                let docID = dup.documentID
                guard let targetID = info.memberID,
                      let target = members.first(where: { $0.id == targetID }),
                      let doc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first,
                      let impact = try? ArchiveRepository(context: context).transferImpact(for: doc, to: target) else {
                    state.toastMessage = "无法核对归属信息，请确认成员仍存在后重试"
                    return nil
                }
                return impact
            },
            onConfirmTransfer: { dup in
                let docID = dup.documentID
                guard let targetID = info.memberID,
                      let expectedFrom = dup.ownerID,
                      let target = members.first(where: { $0.id == targetID }),
                      let doc = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first else {
                    state.toastMessage = "成员或单据已变化，已取消转移"
                    return
                }
                let ownerName = target.displayName
                do {
                    try Persistence.transaction(context) {
                        try ArchiveRepository(context: context).reassignDocument(doc, expectedFromMemberID: expectedFrom, to: target)
                    }
                } catch {
                    state.toastMessage = error.localizedDescription
                    return
                }
                state.toastMessage = "已从「\(dup.ownerName)」转到「\(ownerName)」名下，请重新关联就诊"
                savedActionAfterDismiss = .openDuplicate(doc, ownerID: targetID)
                savedConfirmation = nil
            },
            onRetry: { source in
                savedActionAfterDismiss = .retry(source)
                savedConfirmation = nil
            }
        )
        .presentationDragIndicator(.visible)
    }

    private func realMemberForImport() -> FamilyMember? {
        if let ctx = quickAttachContext {
            let mid = ctx.memberID
            guard let member = members.first(where: { $0.id == mid }), !ArchiveRepository.isDemoMember(member) else {
                clearQuickAttachContext()
                showScanner = false
                state.isScannerActive = false
                state.toastMessage = "目标家庭成员已失效，请重新选择成员后再添加"
                return nil
            }
            return member
        }
        guard let member = currentMember, !ArchiveRepository.isDemoMember(member) else {
            showScanner = false
            state.isScannerActive = false
            demoImportBlockedAlertTask?.cancel()
            demoImportBlockedAlertTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard !Task.isCancelled else { return }
                guard PersistenceErrors.shared.message == nil, !showImportPasswordAlert, !showDemoImportBlockedAlert,
                      !lockService.isLocked, !showOnboarding, !isRestoringBackup else { return }
                showDemoImportBlockedAlert = true
            }
            return nil
        }
        return member
    }

    private func handleScannedPages(_ pages: [Data]) {
        guard !pages.isEmpty else {
            showScanner = false
            state.isScannerActive = false
            return
        }
        if quickAttachContext != nil { quickAttachPickerDidDeliver = true; isFinishingQuickAttach = true }
        guard let member = realMemberForImport() else { isFinishingQuickAttach = false; return }
        let quickID = quickAttachContext?.id
        showScanner = false
        state.isScannerActive = false
        // 连拍的每张默认存为独立单据；快捷添加到就诊时只落库+关联，识别后台进行，不弹核对页。
        Task { @MainActor in
            if let quickID, quickAttachContext?.id != quickID { return }
            var batch: [MedicalDocument] = []
            var outcome = ImportOutcomeSummary(retrySource: .scanner)
            for (idx, rawPage) in pages.enumerated() {
                let name = "扫描单据-\(idx + 1).jpg"
                let data = await Task.detached(priority: .userInitiated) {
                    OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                }.value
                if let quickID, quickAttachContext?.id != quickID { break }
                DocumentIngestService.importAndRecognize(
                    data: data, name: name, mime: "image/jpeg",
                    member: member, memberID: member.id, context: context,
                    onIngested: { doc in batch.append(doc); outcome.savedDocumentIDs.append(doc.id) },
                    onDuplicate: { existing in
                        outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: name))
                    },
                    onReady: { _ in },
                    onError: { outcome.failures.append(.init(itemLabel: "第 \(idx + 1) 张扫描件", reason: $0)) }
                )
            }
            if let ctx = quickAttachContext, ctx.id == quickID {
                finishQuickAttachIngest(context: ctx, outcome: outcome, memberName: member.displayName)
            } else if quickID != nil {
                isFinishingQuickAttach = false
                if !batch.isEmpty { state.toastMessage = "本次关联就诊已取消，已落库的 \(batch.count) 份原件仍在「待整理文件」中" }
                scheduleNextConfirmation()
            } else {
                presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
            }
        }
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        if quickAttachContext != nil { quickAttachPickerDidDeliver = true }
        photoItems = []
        guard let member = realMemberForImport() else { return }
        let quickID = quickAttachContext?.id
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
            if let quickID, quickAttachContext?.id != quickID { return }
            let stitchResult = await Task.detached(priority: .userInitiated) {
                ScreenshotStitcher.stitchSequentialImages(rawPhotos)
            }.value
            if stitchResult.didStitch {
                outcome.stitchedSourceCount = stitchResult.mergedScreenshotCount
            }
            var batch: [MedicalDocument] = []
            var stitchedOutputsSaved = 0
            for (idx, raw) in stitchResult.images.enumerated() {
                let fallbackName = stitchResult.images.count == 1 && stitchResult.didStitch
                    ? "拼接长报告.jpg" : "相册照片-\(idx + 1).jpg"
                let prepared = await Task.detached(priority: .userInitiated) {
                    ImportImageNormalizer.prepare(data: raw, originalName: fallbackName)
                }.value
                guard let data = prepared?.data, let name = prepared?.name, let mime = prepared?.mime else {
                    outcome.failures.append(.init(itemLabel: fallbackName, reason: "照片格式暂不支持转码"))
                    continue
                }
                DocumentIngestService.importAndRecognize(
                    data: data, name: name, mime: mime,
                    member: member, memberID: member.id, context: context,
                    onIngested: { doc in
                        batch.append(doc)
                        outcome.savedDocumentIDs.append(doc.id)
                        if stitchResult.didStitch { stitchedOutputsSaved += 1 }
                    },
                    onDuplicate: { existing in
                        outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: name))
                    },
                    onReady: { _ in },
                    onError: { outcome.failures.append(.init(itemLabel: name, reason: $0)) }
                )
            }
            if stitchResult.didStitch, stitchedOutputsSaved == stitchResult.images.count {
                outcome.savedStitchedSourceCount = stitchResult.mergedScreenshotCount
            }
            if let ctx = quickAttachContext, ctx.id == quickID {
                finishQuickAttachIngest(context: ctx, outcome: outcome, memberName: member.displayName)
            } else if quickID != nil {
                isFinishingQuickAttach = false
                if !batch.isEmpty { state.toastMessage = "本次关联就诊已取消，已落库的 \(batch.count) 份原件仍在「待整理文件」中" }
                scheduleNextConfirmation()
            } else {
                presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
            }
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
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            state.toastMessage = "无法读取备份文件；若在 iCloud 云盘中，请先下载到本机"
            return
        }
        showOnboarding = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            beginBackupImport(data: data)
        }
    }

    struct PreparedImportOutput: Sendable {
        let data: Data?
        let name: String
        let mime: String
        let errorReason: String?
    }

    private struct PreparedImportBundle: Sendable {
        let outputs: [PreparedImportOutput]
        let sourceURLs: [URL]
        let isStitchedGroup: Bool
        let stitchedSourceCount: Int
    }

    nonisolated static func prepareSingleImportOutput(url: URL, overrideName: String? = nil) -> PreparedImportOutput {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize, size > ImportImageNormalizer.maxImportFileBytes {
            return PreparedImportOutput(data: nil, name: url.lastPathComponent, mime: "", errorReason: "单文件超过 128 MB，建议压缩后再导入（原文件未删除）")
        }
        guard let raw = try? Data(contentsOf: url) else {
            return PreparedImportOutput(data: nil, name: url.lastPathComponent, mime: "", errorReason: "无法读取（若在云盘请先下载到本机）")
        }
        if url.pathExtension.lowercased() == "pdf" {
            let pdfName = overrideName ?? url.lastPathComponent
            if let reason = ImportPayloadValidator.pdfFailureReason(raw) {
                return PreparedImportOutput(data: nil, name: pdfName, mime: "", errorReason: reason)
            }
            return PreparedImportOutput(data: raw, name: pdfName, mime: "application/pdf", errorReason: nil)
        }
        let name = overrideName ?? url.lastPathComponent
        guard let prepared = ImportImageNormalizer.prepare(data: raw, originalName: name) else {
            let reason = raw.count > ImportImageNormalizer.maxImportFileBytes
                ? "单文件超过 128 MB，建议压缩后再导入（原文件未删除）"
                : "无法解码该图片格式（支持 JPG/PNG/HEIC），原文件未删除可重试"
            return PreparedImportOutput(data: nil, name: name, mime: "", errorReason: reason)
        }
        return PreparedImportOutput(data: prepared.data, name: prepared.name, mime: prepared.mime, errorReason: nil)
    }

    nonisolated private static func prepareImportBundlesForGroup(_ group: [URL]) -> [PreparedImportBundle] {
        guard !group.isEmpty else { return [] }
        let nonPdfURLs = group.filter { $0.pathExtension.lowercased() != "pdf" }
        guard group.count > 1, nonPdfURLs.count > 1 else {
            return group.map { PreparedImportBundle(outputs: [prepareSingleImportOutput(url: $0)], sourceURLs: [$0], isStitchedGroup: false, stitchedSourceCount: 0) }
        }

        var loadedItems: [(url: URL, raw: Data)] = []
        var readFailureBundles: [PreparedImportBundle] = []
        for url in nonPdfURLs {
            let accessing = url.startAccessingSecurityScopedResource()
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > ImportImageNormalizer.maxImportFileBytes {
                readFailureBundles.append(PreparedImportBundle(
                    outputs: [PreparedImportOutput(data: nil, name: url.lastPathComponent, mime: "", errorReason: "单文件超过 128 MB，建议压缩后再导入（原文件未删除）")],
                    sourceURLs: [url], isStitchedGroup: false, stitchedSourceCount: 0
                ))
            } else if let raw = try? Data(contentsOf: url) {
                loadedItems.append((url, raw))
            } else {
                readFailureBundles.append(PreparedImportBundle(
                    outputs: [PreparedImportOutput(data: nil, name: url.lastPathComponent, mime: "", errorReason: "无法读取（若在云盘请先下载到本机）")],
                    sourceURLs: [url], isStitchedGroup: false, stitchedSourceCount: 0
                ))
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let stitch = ScreenshotStitcher.stitchSequentialImages(loadedItems.map(\.raw))
        var bundles: [PreparedImportBundle] = []
        if stitch.didStitch {
            var outputs: [PreparedImportOutput] = []
            for (idx, raw) in stitch.images.enumerated() {
                let name = stitch.images.count == 1 ? "拼接长报告.jpg" : "拼接长报告-\(idx + 1).jpg"
                if let prepared = ImportImageNormalizer.prepare(data: raw, originalName: name) {
                    outputs.append(PreparedImportOutput(data: prepared.data, name: prepared.name, mime: prepared.mime, errorReason: nil))
                } else {
                    outputs.append(PreparedImportOutput(data: nil, name: name, mime: "", errorReason: "拼接图编码失败，原文件未删除可重试"))
                }
            }
            bundles.append(PreparedImportBundle(
                outputs: outputs, sourceURLs: loadedItems.map(\.url),
                isStitchedGroup: true, stitchedSourceCount: stitch.mergedScreenshotCount
            ))
        } else {
            for (idx, item) in loadedItems.enumerated() where idx < stitch.images.count {
                let name = item.url.lastPathComponent
                let output: PreparedImportOutput
                if let prepared = ImportImageNormalizer.prepare(data: stitch.images[idx], originalName: name) {
                    output = PreparedImportOutput(data: prepared.data, name: prepared.name, mime: prepared.mime, errorReason: nil)
                } else {
                    output = PreparedImportOutput(data: nil, name: name, mime: "", errorReason: "图片转码失败，原文件未删除可重试")
                }
                bundles.append(PreparedImportBundle(outputs: [output], sourceURLs: [item.url], isStitchedGroup: false, stitchedSourceCount: 0))
            }
        }
        return readFailureBundles + bundles
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>, onComplete: (@MainActor () -> Void)? = nil) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                state.toastMessage = "无法打开文件选择器：\(error.localizedDescription)"
            }
            onComplete?()
            return
        case .success(let urls):
            guard !urls.isEmpty else {
                onComplete?()
                return
            }
            if quickAttachContext != nil { quickAttachPickerDidDeliver = true }
            guard let member = realMemberForImport() else {
                onComplete?()
                return
            }
            let quickID = quickAttachContext?.id
            Task { @MainActor in
                defer { onComplete?() }
                var batch: [MedicalDocument] = []
                var outcome = ImportOutcomeSummary(retrySource: .files)
                var totalStitchedSourceCount = 0

                var cursor = 0
                while cursor < urls.count {
                    if quickID != nil, quickAttachContext?.id != quickID { break }
                    var group: [URL] = []
                    if urls[cursor].pathExtension.lowercased() == "pdf" {
                        group = [urls[cursor]]
                        cursor += 1
                    } else {
                        while cursor < urls.count,
                              urls[cursor].pathExtension.lowercased() != "pdf",
                              group.count < 4 {
                            group.append(urls[cursor])
                            cursor += 1
                        }
                    }
                    let bundles = await Task.detached(priority: .userInitiated) {
                        CaptureAndReviewModifier.prepareImportBundlesForGroup(group)
                    }.value
                    for bundle in bundles {
                        if quickID != nil, quickAttachContext?.id != quickID { break }
                        var committedCount = 0
                        var dataOutputCount = 0
                        for output in bundle.outputs {
                            guard let data = output.data else {
                                outcome.failures.append(.init(itemLabel: output.name, reason: output.errorReason ?? "无法读取文件"))
                                continue
                            }
                            dataOutputCount += 1
                            DocumentIngestService.importAndRecognize(
                                data: data, name: output.name, mime: output.mime,
                                member: member, memberID: member.id, context: context,
                                onIngested: { doc in
                                    committedCount += 1
                                    batch.append(doc)
                                    outcome.savedDocumentIDs.append(doc.id)
                                },
                                onDuplicate: { existing in
                                    committedCount += 1
                                    outcome.recordDuplicate(.init(existing: existing, targetMemberID: member.id, fileName: output.name))
                                },
                                onReady: { _ in },
                                onError: { reason in
                                    outcome.failures.append(.init(itemLabel: output.name, reason: reason))
                                }
                            )
                        }
                        if dataOutputCount > 0, committedCount == dataOutputCount {
                            for src in bundle.sourceURLs {
                                OpenURLRouting.removeSandboxInboxCopy(src)
                            }
                            if bundle.isStitchedGroup {
                                totalStitchedSourceCount += bundle.stitchedSourceCount
                                outcome.stitchedSourceCount = totalStitchedSourceCount
                                outcome.savedStitchedSourceCount = totalStitchedSourceCount
                            }
                        }
                    }
                }
                if let ctx = quickAttachContext, ctx.id == quickID {
                    finishQuickAttachIngest(context: ctx, outcome: outcome, memberName: member.displayName)
                } else if quickID != nil {
                    isFinishingQuickAttach = false
                    if !batch.isEmpty { state.toastMessage = "本次关联就诊已取消，已落库的 \(batch.count) 份原件仍在「待整理文件」中" }
                    scheduleNextConfirmation()
                } else {
                    presentSavedConfirmation(docs: batch, outcome: outcome, member: member)
                }
            }
        }
    }

    /// 冷启动 / 解锁 / 建档完成后兜底恢复沙盒 Documents/Inbox 里上次未来得及入库的外部文件副本（幂等去重、绝不丢原件）
    private func recoverSandboxInboxFilesIfNeeded() {
        guard quickAttachContext == nil, !isRecoveringSandboxInbox, !isRestoringBackup,
              !state.isInMemoryFallback, !lockService.isLocked, !showOnboarding, !state.showAddMember else { return }
        guard Date().timeIntervalSince(lastSandboxInboxRecoverAt) > 3 else { return }
        guard let member = currentMember, !ArchiveRepository.isDemoMember(member), state.guardWritableArchive() else { return }
        let allURLs = OpenURLRouting.sandboxInboxDocumentURLs()
        let pendingURLs = allURLs.filter { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            return !attemptedSandboxInboxKeys.contains("\(url.lastPathComponent):\(size)")
        }
        guard !pendingURLs.isEmpty else { return }
        for url in pendingURLs {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            attemptedSandboxInboxKeys.insert("\(url.lastPathComponent):\(size)")
        }
        lastSandboxInboxRecoverAt = Date()
        isRecoveringSandboxInbox = true
        handleImportedFiles(.success(pendingURLs)) {
            isRecoveringSandboxInbox = false
        }
    }

    // MARK: - 快捷添加到一次就诊（目标绑定到单次请求，完成/取消/切成员即清除）

    private func clearQuickAttachContext() {
        quickAttachContext = nil
        quickAttachPickerDidDeliver = false
        isFinishingQuickAttach = false
        state.quickAttachTarget = nil
    }

    private func consumeQuickAttachRequestIfNeeded() {
        guard let req = state.quickAttachRequest else { return }
        state.quickAttachRequest = nil
        guard state.guardWritableArchive(), !lockService.isLocked, !showOnboarding, !state.showAddMember else {
            state.toastMessage = "请先解锁并完成当前引导后再添加文件"
            return
        }
        guard quickAttachContext == nil, !showScanner, !showPhotoPicker, activeFileImporter == nil, !showUnfiledPicker else {
            state.toastMessage = "请先完成或关闭当前文件选择"
            return
        }
        let memberID = req.memberID
        guard let member = members.first(where: { $0.id == memberID }), !ArchiveRepository.isDemoMember(member) else {
            state.toastMessage = "目标家庭成员已失效，请重新选择后再添加"
            return
        }
        let encounterID = req.encounterID
        guard let enc = try? context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == encounterID })).first,
              !enc.isDeleted, enc.member?.id == memberID else {
            clearQuickAttachContext()
            state.toastMessage = "目标就诊已删除或不存在，请刷新后重试"
            return
        }
        if state.selectedMemberID != memberID {
            state.selectedMemberID = memberID
        }
        state.undoAttachmentPrompt = nil
        let ctx = QuickAttachContext(
            id: req.id, memberID: memberID, encounterID: encounterID,
            label: EncounterFormatting.targetLabel(memberName: member.displayName, encounter: enc),
            entry: req.entry
        )
        quickAttachPickerDidDeliver = false
        quickAttachContext = ctx
        state.quickAttachTarget = QuickAttachTarget(memberID: memberID, encounterID: encounterID, label: ctx.label)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard quickAttachContext?.id == ctx.id else { return }
            switch ctx.entry {
            case .scan:
                if VNDocumentCameraViewController.isSupported { showScanner = true } else { openFileImporter(.documents) }
            case .photos:
                showPhotoPicker = true
            case .files:
                openFileImporter(.documents)
            case .savedDocuments:
                showUnfiledPicker = true
            }
        }
    }

    private func performQuickAttachExisting(_ ids: [UUID], context ctx: QuickAttachContext) {
        clearQuickAttachContext()
        showUnfiledPicker = false
        guard !ids.isEmpty else { return }
        let receipt: AttachmentReceipt
        do {
            receipt = try ArchiveRepository(context: context).attachDocuments(
                documentIDs: ids, memberID: ctx.memberID, toEncounterID: ctx.encounterID
            )
        } catch {
            state.toastMessage = error.localizedDescription
            return
        }
        guard !receipt.addedDocumentIDs.isEmpty else {
            state.toastMessage = "所选文件已在本次就诊中"
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard state.selectedMemberID == ctx.memberID else { return }
            if state.activeEncounterDetailID == ctx.encounterID {
                state.documentHighlightRequest = DocumentHighlightRequest(encounterID: ctx.encounterID, documentIDs: receipt.addedDocumentIDs)
            }
            AttachmentActions.presentUndoBanner(
                message: "已添加 \(receipt.addedDocumentIDs.count) 份文件", receipt: receipt, state: state
            )
        }
    }

    private func finishQuickAttachIngest(context ctx: QuickAttachContext, outcome: ImportOutcomeSummary, memberName: String) {
        // 请求结束立即清除目标，首页、分享与下一次扫描绝不继承
        clearQuickAttachContext()

        let targetID = ctx.encounterID
        let memberID = ctx.memberID
        let liveTarget = try? context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == targetID })).first
        let targetValid = liveTarget != nil && liveTarget?.isDeleted == false
            && liveTarget?.member?.id == memberID
            && (liveTarget?.member.map { !ArchiveRepository.isDemoMember($0) } ?? false)

        var receipt: AttachmentReceipt?
        var notices: [String] = []
        if targetValid {
            if !outcome.savedDocumentIDs.isEmpty {
                do {
                    receipt = try ArchiveRepository(context: context).attachDocuments(
                        documentIDs: outcome.savedDocumentIDs, memberID: memberID, toEncounterID: targetID
                    )
                } catch {
                    notices.append("新文件已保存在待整理，但关联就诊未完成：\(error.localizedDescription)")
                }
            }
        } else if !outcome.savedDocumentIDs.isEmpty {
            notices.append("目标就诊已删除，新文件已保存到「\(memberName)」的待整理")
        } else {
            notices.append("目标就诊已删除")
        }

        var dupDocs: [MedicalDocument] = []
        var seenDupIDs = Set<UUID>()
        for dup in outcome.duplicates {
            let docID = dup.documentID
            guard seenDupIDs.insert(docID).inserted,
                  let existing = try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == docID })).first,
                  !existing.isDeleted else { continue }
            dupDocs.append(existing)
        }
        let buckets = DocumentIngestService.bucketQuickAttachDuplicates(dupDocs, memberID: memberID, encounterID: targetID)
        let unfiledDupIDs = buckets.unfiledIDs
        let alreadyInTargetIDs = buckets.alreadyInTargetIDs
        let otherEncItems = buckets.otherEncounterItems
        let otherMemberCount = buckets.otherMemberCount

        let addedIDs = receipt?.addedDocumentIDs ?? []
        let disposition = quickAttachFeedbackDisposition(QuickAttachDispositionInput(
            addedCount: addedIDs.count,
            unfiledDuplicateCount: unfiledDupIDs.count,
            alreadyInTargetCount: alreadyInTargetIDs.count,
            otherEncounterCount: otherEncItems.count,
            otherMemberCount: otherMemberCount,
            failureCount: outcome.failures.count,
            noticeCount: notices.count
        ))

        switch disposition {
        case .bannerAndHighlight:
            if let receipt {
                AttachmentActions.presentUndoBanner(
                    message: "已添加 \(addedIDs.count) 份文件", receipt: receipt, state: state
                )
            }
            if state.activeEncounterDetailID == targetID {
                state.documentHighlightRequest = DocumentHighlightRequest(encounterID: targetID, documentIDs: addedIDs)
            }
            scheduleNextConfirmation(delay: 0.5)
            return

        case .toastAndHighlightExisting:
            state.toastMessage = alreadyInTargetIDs.count == 1 ? "这份文件已在本次就诊" : "这些文件已在本次就诊，未重复添加"
            if state.activeEncounterDetailID == targetID {
                state.documentHighlightRequest = DocumentHighlightRequest(encounterID: targetID, documentIDs: alreadyInTargetIDs)
            }
            scheduleNextConfirmation(delay: 0.5)
            return

        case .summarySheet:
            break
        }

        state.undoAttachmentPrompt = nil
        isFinishingQuickAttach = true
        let payload = QuickAttachResultPayload(
            memberID: memberID,
            targetEncounterID: targetID,
            targetLabel: ctx.label,
            receipt: receipt,
            addedDocIDs: addedIDs,
            unfiledDuplicateIDs: unfiledDupIDs,
            alreadyInTargetIDs: alreadyInTargetIDs,
            otherEncounterItems: otherEncItems,
            otherMemberCount: otherMemberCount,
            failures: outcome.failures,
            retrySource: outcome.retrySource,
            notices: notices
        )
        presentQuickAttachResultWhenReady(payload)
    }

    private func presentQuickAttachResultWhenReady(_ payload: QuickAttachResultPayload) {
        quickAttachResultRetryTask?.cancel()
        quickAttachResultRetryTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            var delayMs = 250
            while !Task.isCancelled {
                guard quickAttachResult == nil else { return }
                if lockService.isLocked || showOnboarding {
                    isFinishingQuickAttach = false
                    if let count = payload.receipt?.addedDocumentIDs.count, count > 0 {
                        state.toastMessage = "已添加 \(count) 份文件"
                    }
                    scheduleNextConfirmation(delay: 0.5)
                    return
                }
                if !isQuickAttachResultBlocked {
                    guard !Task.isCancelled, quickAttachResult == nil else { return }
                    isFinishingQuickAttach = false
                    self.quickAttachResult = payload
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(delayMs))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                delayMs = min(delayMs * 2, 1000)
            }
        }
    }

    private func attachSingleExistingDocument(_ docID: UUID, to payload: QuickAttachResultPayload) -> AttachmentReceipt? {
        do {
            let receipt = try ArchiveRepository(context: context).attachDocuments(
                documentIDs: [docID], memberID: payload.memberID, toEncounterID: payload.targetEncounterID
            )
            return receipt.addedDocumentIDs.isEmpty ? nil : receipt
        } catch {
            state.toastMessage = error.localizedDescription
            return nil
        }
    }

    private func navigateAfterQuickSheet(encounterID: UUID, memberID: UUID, highlightIDs: [UUID]) {
        quickAttachResult = nil
        state.selectedMemberID = memberID
        state.selectedTab = .records
        state.recordsSubTab = .encounters
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if state.recordsPath.last != .encounter(encounterID) {
                state.recordsPath.append(.encounter(encounterID))
            }
            if !highlightIDs.isEmpty {
                state.documentHighlightRequest = DocumentHighlightRequest(encounterID: encounterID, documentIDs: highlightIDs)
            }
        }
    }

    private func presentSavedConfirmation(
        docs: [MedicalDocument], outcome: ImportOutcomeSummary, member: FamilyMember?
    ) {
        guard !docs.isEmpty || outcome.hasAnyActivity else { return }
        let batch = PendingImportBatch(
            memberID: member?.id,
            memberName: member?.displayName ?? "当前成员",
            documentIDs: docs.map(\.id),
            outcome: outcome
        )
        confirmationQueue.append(batch)
        scheduleNextConfirmation(delay: 0.35)
    }

    private func drainSharedBatchesIntoQueue() {
        guard !state.pendingSharedBatches.isEmpty else { return }
        if state.showCaptureSheet, pendingCaptureAction == nil, !manualVisitInSheet {
            state.showCaptureSheet = false
        }
        let incoming = state.pendingSharedBatches
        state.pendingSharedBatches = []
        for batch in incoming where !confirmationQueue.contains(where: { $0.id == batch.id }) && savedConfirmation?.id != batch.id {
            confirmationQueue.append(batch)
        }
        scheduleNextConfirmation()
    }

    private func scheduleNextConfirmation(delay: TimeInterval = 0.3) {
        confirmationScheduleTask?.cancel()
        confirmationScheduleTask = Task { @MainActor in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            var attempts = 0
            while !Task.isCancelled, attempts < 8 {
                if presentNextConfirmationIfReady() {
                    break
                }
                attempts += 1
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            consumeAutoReviewIfNeeded()
        }
    }

    /// 只有当前没有任何协调器 modal、录入/选择器、根或自身 alert、恢复任务或锁屏占用时才弹出下一批；
    /// 出队与赋值 `savedConfirmation` 在同一同步块完成，守卫未过或展示中绝不丢队列批次。
    @discardableResult
    private func presentNextConfirmationIfReady() -> Bool {
        drainSharedBatchesIntoQueueWithoutScheduling()
        guard !confirmationQueue.isEmpty else { return true }
        guard !hasBlockingPresentationModal else { return false }
        let next = confirmationQueue.removeFirst()
        let docs = next.documentIDs.compactMap { id in
            try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == id })).first
        }
        if let ownerID = docs.first?.member?.id ?? next.memberID, ownerID != state.selectedMemberID {
            state.selectedMemberID = ownerID
        }
        savedConfirmation = ActiveConfirmation(batch: next, docs: docs)
        return savedConfirmation != nil
    }

    private func drainSharedBatchesIntoQueueWithoutScheduling() {
        guard !state.pendingSharedBatches.isEmpty else { return }
        let incoming = state.pendingSharedBatches
        state.pendingSharedBatches = []
        for batch in incoming where !confirmationQueue.contains(where: { $0.id == batch.id }) && savedConfirmation?.id != batch.id {
            confirmationQueue.append(batch)
        }
    }

    /// 首启选择「这份资料存给谁」后，自动接续导入从微信/相册分享进来的待收文件；
    /// 若用户选择先看演示，则绝不读取或删除投递箱原件，等建好正式档案后再接收。
    private func consumePendingSharedInboxAfterOnboarding() {
        guard !lockService.isLocked, !state.isInMemoryFallback,
              UIApplication.shared.isProtectedDataAvailable, let member = currentMember else { return }
        guard !ArchiveRepository.isDemoMember(member) else {
            if SharedInboxService.pendingItemCount() > 0 {
                state.toastMessage = "演示模式不会导入您的真实文件；点「建我自己的档案」后自动接收"
            }
            return
        }
        var handled = false
        SharedInboxService.processPendingOnForeground(context: context) { docs in
            handled = true
            let batch = SharedInboxService.currentBatch(savedDocs: docs, fallbackMember: member)
            confirmationQueue.append(batch)
            scheduleNextConfirmation(delay: 0.35)
        }
        if !handled {
            consumeAutoReviewIfNeeded()
        }
    }

    private func memberEncountersForGroupPlan(memberID: UUID?) -> [Encounter] {
        guard let memberID else { return [] }
        let mid = memberID
        let all = (try? context.fetch(FetchDescriptor<Encounter>())) ?? []
        return all.filter { !$0.isDeleted && $0.modelContext != nil && $0.member?.id == mid }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private func openGroupPlan(_ docs: [MedicalDocument], originDocs: [MedicalDocument]? = nil) {
        let live = docs.filter { $0.modelContext != nil && !$0.isDeleted && $0.encounter == nil }
        guard !live.isEmpty else {
            scheduleNextConfirmation()
            return
        }
        let vm = DocumentReviewViewModel(session: ReviewSession(docs: live, isBatchImport: true))
        vm.loadCandidates(context: context)
        let originIDs = (originDocs ?? live).filter { $0.modelContext != nil && !$0.isDeleted && $0.encounter == nil }.map(\.id)
        groupPlanSession = ActiveGroupPlan(vm: vm, memberID: live.first?.member?.id, originBatchDocIDs: originIDs)
    }

    @discardableResult
    private func openBatchReview(_ docs: [MedicalDocument]) -> Bool {
        guard !docs.isEmpty, reviewSession == nil else { return false }
        reviewSession = ReviewSession(docs: docs, isBatchImport: true)
        return reviewSession != nil
    }

    private func consumeAutoReviewIfNeeded() {
        guard state.autoReviewDocID != nil else { return }
        autoReviewScheduleTask?.cancel()
        autoReviewScheduleTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled else { return }
            presentAutoReviewIfReady()
        }
    }

    private func presentAutoReviewIfReady() {
        guard !isAutoReviewBlocked, let id = state.autoReviewDocID else { return }
        let batchIDs = state.pendingReviewBatchIDs
        let ids = batchIDs.isEmpty ? [id] : batchIDs
        let docs = ids.compactMap { targetID in
            try? context.fetch(FetchDescriptor<MedicalDocument>(predicate: #Predicate { $0.id == targetID })).first
        }
        guard !docs.isEmpty else {
            state.pendingReviewBatchIDs = []
            state.autoReviewDocID = nil
            return
        }
        if let docOwner = docs.first?.member, docOwner.id != currentMember?.id {
            state.selectedMemberID = docOwner.id
        }
        if openBatchReview(docs) {
            state.pendingReviewBatchIDs = []
            state.autoReviewDocID = nil
        }
    }

    private func handleIncomingBackupIfNeeded() {
        guard AppConfig.isLocalBackupEnabled, !isRestoringBackup,
              let url = state.pendingBackupURL, !showOnboarding, !lockService.isLocked else { return }
        guard state.guardWritableArchive() else { return }
        state.pendingBackupURL = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            state.toastMessage = "无法读取备份文件"
            return
        }
        pendingBackupInboxURL = url
        beginBackupImport(data: data)
    }

    /// 处理系统「用其他应用打开」送来的 PDF/图片：非正式成员（如演示档）时保留 URL 待用户建好正式档案后再消费
    private func handleIncomingOpenDocumentIfNeeded() {
        guard let url = state.pendingOpenDocumentURL, !isRestoringBackup,
              !lockService.isLocked, !showOnboarding, !state.showAddMember, !state.isInMemoryFallback else { return }
        guard let member = currentMember, !ArchiveRepository.isDemoMember(member) else {
            if !showDemoImportBlockedAlert, !showImportPasswordAlert, PersistenceErrors.shared.message == nil {
                showDemoImportBlockedAlert = true
            }
            return
        }
        state.pendingOpenDocumentURL = nil
        guard state.guardWritableArchive() else { return }
        handleImportedFiles(.success([url]))
    }

    private func beginBackupImport(data: Data) {
        guard state.guardWritableArchive(), !isRestoringBackup else { return }
        if BackupService.needsPassword(for: data) {
            pendingImportData = data
            importPassword = ""
            backupPasswordAlertTask?.cancel()
            backupPasswordAlertTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                var attempts = 0
                while !Task.isCancelled, attempts < 20 {
                    guard pendingImportData != nil else { return }
                    if PersistenceErrors.shared.message == nil, !showDemoImportBlockedAlert, !showImportPasswordAlert,
                       !lockService.isLocked, !showOnboarding {
                        showImportPasswordAlert = true
                        return
                    }
                    attempts += 1
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
            }
        } else {
            importBackupData(data, password: "")
        }
    }

    private func importBackupData(_ data: Data, password: String) {
        guard !isRestoringBackup, state.guardWritableArchive() else { return }
        isRestoringBackup = true
        Task { @MainActor in
            defer { isRestoringBackup = false }
            do {
                let report = try await BackupService(context: context).importBackupWithReport(archiveData: data, password: password)
                var notices = report.warnings
                if let warning = BackupService.legacyPrivacyWarning(for: data) {
                    notices.append(warning)
                }
                if let src = pendingBackupInboxURL {
                    OpenURLRouting.removeSandboxInboxCopy(src)
                    pendingBackupInboxURL = nil
                }
                DocumentIngestService.resumePending(context: context)
                BackupService.focusMemberWithRestoredDocumentsIfNeeded(context: context, state: state)
                state.selectedTab = .records
                state.recordsSubTab = .encounters
                state.recordsPath = []
                isRestoringBackup = false
                if !notices.isEmpty {
                    PersistenceErrors.shared.message = notices.joined(separator: "\n")
                }
                state.toastMessage = (report.importedDocumentCount == 0 && report.importedCount == 0)
                    ? "备份已核对：本机已有相同档案，无新增记录"
                    : "备份恢复完成：新增 \(report.importedDocumentCount) 份单据、\(report.importedCount) 条记录"
                handleIncomingBackupIfNeeded()
                handleIncomingOpenDocumentIfNeeded()
                scheduleNextConfirmation(delay: 0.6)
            } catch {
                isRestoringBackup = false
                state.toastMessage = error.localizedDescription
                scheduleNextConfirmation(delay: 0.5)
            }
        }
    }


    private func consumeUITestGroupBridgesIfNeeded() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        func valueAfter(_ flag: String) -> String? {
            if let idx = args.firstIndex(of: flag), args.indices.contains(idx + 1) { return args[idx + 1] }
            if let inline = args.first(where: { $0.hasPrefix(flag + "=") }) { return String(inline.dropFirst(flag.count + 1)) }
            return nil
        }
        guard let groupRoot = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupID) else { return }

        if !didConsumeGroupRestoreBridge, let fileName = valueAfter("-UITestRestoreFromGroupFile"),
           !showOnboarding, !lockService.isLocked, state.pendingBackupURL == nil {
            let src = groupRoot.appendingPathComponent("UITestRestoreInbox", isDirectory: true).appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: src.path) {
                missingHostSampleHint = false
                let dst = FileManager.default.temporaryDirectory.appendingPathComponent("lma-bridge-restore-\(UUID().uuidString).lma-backup")
                do {
                    try FileManager.default.copyItem(at: src, to: dst)
                    didConsumeGroupRestoreBridge = true
                    state.pendingBackupURL = dst
                    handleIncomingBackupIfNeeded()
                } catch {
                    print("[BRIDGE-RESTORE] copy failed")
                }
            } else if !didConsumeGroupRestoreBridge {
                didConsumeGroupRestoreBridge = true
                missingHostSampleHint = true
                state.toastMessage = "UITest恢复样本不存在"
            }
        }

        if !didConsumeGroupImportBridge, let relDir = valueAfter("-UITestImportFromGroupDir"),
           !showOnboarding, !lockService.isLocked, !state.showAddMember {
            if pendingGroupImportURLs == nil {
                let dirURL = groupRoot.appendingPathComponent(relDir, isDirectory: true)
                let supported: Set<String> = ["pdf", "jpg", "jpeg", "png", "heic", "heif"]
                let urls = ((try? FileManager.default.contentsOfDirectory(
                    at: dirURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                )) ?? []).filter { supported.contains($0.pathExtension.lowercased()) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                guard !urls.isEmpty else {
                    didConsumeGroupImportBridge = true
                    missingHostSampleHint = true
                    state.toastMessage = "UITest外部样本目录为空"
                    return
                }
                missingHostSampleHint = false
                pendingGroupImportURLs = urls
            }
            let realMembers = members.filter { !ArchiveRepository.isDemoMember($0) }
            if realMembers.isEmpty {
                let m = FamilyMember(displayName: "本人")
                Persistence.update(context) { context.insert(m) }
                state.selectedMemberID = m.id
            } else if let cm = currentMember, ArchiveRepository.isDemoMember(cm), let first = realMembers.first {
                state.selectedMemberID = first.id
            } else if currentMember == nil, let first = realMembers.first, state.selectedMemberID != first.id {
                state.selectedMemberID = first.id
            }
        }
        drainPendingGroupImportIfReady()
        #endif
    }

    private func drainPendingGroupImportIfReady() {
        #if DEBUG
        guard let urls = pendingGroupImportURLs, !didConsumeGroupImportBridge,
              !showOnboarding, !lockService.isLocked, let cm = currentMember,
              !ArchiveRepository.isDemoMember(cm), state.guardWritableArchive() else { return }
        didConsumeGroupImportBridge = true
        pendingGroupImportURLs = nil
        print("[BRIDGE-IMPORT] importing \(urls.count) items")
        handleImportedFiles(.success(urls))
        #endif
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

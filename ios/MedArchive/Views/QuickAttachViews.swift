import SwiftData
import SwiftUI

enum EncounterFormatting {
    static func shortDay(_ date: Date?) -> String {
        guard let date else { return "未定日期" }
        let parts = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    static func targetLabel(memberName: String, encounter: Encounter) -> String {
        targetLabel(memberName: memberName, date: encounter.encounterDate, hospital: encounter.hospital, department: encounter.department, kindLabel: encounter.kind.label)
    }

    static func targetLabel(memberName: String, date: Date?, hospital: String?, department: String?, kindLabel: String = "门诊") -> String {
        let dept = department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let parts: [String?] = [
            memberName,
            shortDay(date),
            hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "未知医院",
            dept ?? kindLabel,
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

@MainActor
enum AttachmentActions {
    static func canAttach(member: FamilyMember?, state: AppState) -> Bool {
        guard state.guardWritableArchive() else { return false }
        guard let member, !member.isDeleted else {
            state.toastMessage = "这份文件还没有归属家人，请先修改单据归属后再添加"
            return false
        }
        guard !ArchiveRepository.isDemoMember(member) else {
            state.toastMessage = "演示档案仅用于体验，请先建自己的档案再整理文件"
            return false
        }
        return true
    }

    static func presentUndoBanner(
        message: String, receipt: AttachmentReceipt, extraReceipts: [AttachmentReceipt] = [], state: AppState
    ) {
        state.attachmentGeneration &+= 1
        state.undoAttachmentPrompt = UndoAttachmentPrompt(
            message: message, receipt: receipt, extraReceipts: extraReceipts, generation: state.attachmentGeneration
        )
    }

    /// 撤销一次提示（支持跨多就诊的多回执整体撤销）：单事务逆序撤回，任一失败全部回滚；不删除原件、已确认指标与新建的空就诊
    @discardableResult
    static func undo(_ prompt: UndoAttachmentPrompt, context: ModelContext, state: AppState) -> Int {
        let receipts = [prompt.receipt] + prompt.extraReceipts
        if let selected = state.selectedMemberID, receipts.contains(where: { $0.memberID != selected }) {
            state.toastMessage = "当前查看的成员已切换，未执行撤销；可在对应文件上手动移出"
            return 0
        }
        let outcome: AttachmentUndoResult
        do {
            outcome = try Persistence.transaction(context) {
                var detached: [UUID] = []
                var skipped: [UUID] = []
                var keptCreatedEncounter = false
                var retainedTagNote = false
                let repo = ArchiveRepository(context: context)
                for r in receipts.reversed() {
                    let result = try repo.undoQuickAttachInCurrentContext(r)
                    for id in result.detachedDocumentIDs where !detached.contains(id) { detached.append(id) }
                    for id in result.skippedDocumentIDs where !skipped.contains(id) { skipped.append(id) }
                    if result.keptCreatedEncounter { keptCreatedEncounter = true }
                    if result.retainedTagNote { retainedTagNote = true }
                }
                return AttachmentUndoResult(
                    detachedDocumentIDs: detached,
                    skippedDocumentIDs: skipped.filter { id in !detached.contains(id) },
                    keptCreatedEncounter: keptCreatedEncounter, retainedTagNote: retainedTagNote
                )
            }
        } catch {
            state.toastMessage = error.localizedDescription
            return 0
        }
        var msg = outcome.detachedDocumentIDs.isEmpty
            ? "这些文件已不在原就诊，未改动现有归属"
            : "已移出 \(outcome.detachedDocumentIDs.count) 份文件，原件保留在待整理"
        if !outcome.skippedDocumentIDs.isEmpty, !outcome.detachedDocumentIDs.isEmpty { msg += "；\(outcome.skippedDocumentIDs.count) 份已变动未撤回" }
        if outcome.keptCreatedEncounter, !outcome.detachedDocumentIDs.isEmpty { msg += "；撤销不会删除新建的空就诊" }
        state.toastMessage = msg
        return outcome.detachedDocumentIDs.count
    }

    static func registerNonReceiptChange(state: AppState) {
        state.attachmentGeneration &+= 1
        state.undoAttachmentPrompt = nil
    }

    static func completeDefaultAttach(enc: Encounter, receipt: AttachmentReceipt, state: AppState) {
        if receipt.addedDocumentIDs.isEmpty {
            state.toastMessage = "所选文件已在该就诊中"
            openEncounter(enc.id, memberID: receipt.memberID, state: state, delay: 0)
        } else {
            presentUndoBanner(
                message: "已添加 \(receipt.addedDocumentIDs.count) 份文件", receipt: receipt, state: state
            )
            openEncounter(
                enc.id, highlightDocIDs: receipt.addedDocumentIDs, memberID: receipt.memberID, state: state, delay: 0
            )
        }
    }

    static func isUndoPromptCurrent(_ prompt: UndoAttachmentPrompt, state: AppState) -> Bool {
        state.undoAttachmentPrompt?.id == prompt.id && prompt.generation == state.attachmentGeneration
    }

    @discardableResult
    static func undo(_ receipt: AttachmentReceipt, context: ModelContext, state: AppState) -> AttachmentUndoResult? {
        do {
            let result = try ArchiveRepository(context: context).undoQuickAttach(
                receipt, expectedSelectedMemberID: state.selectedMemberID
            )
            var msg: String
            if result.detachedDocumentIDs.isEmpty {
                msg = "这些文件已不在原就诊，未改动现有归属"
            } else {
                msg = "已移出 \(result.detachedDocumentIDs.count) 份文件，原件保留在待整理"
            }
            if result.keptCreatedEncounter, !result.detachedDocumentIDs.isEmpty { msg += "；撤销不会删除新建的空就诊" }
            state.toastMessage = msg
            return result
        } catch {
            state.toastMessage = error.localizedDescription
            return nil
        }
    }

    /// 统一核对/分簇添加完成后的横幅、提示与落地页：横幅只陈述文件去向与留待整理数量，撤销横幅走多回执整体撤销
    static func handleReviewCompletion(_ completion: ReviewBatchCompletion, memberID: UUID?, state: AppState) {
        let leftover = completion.keptInInboxCount + completion.blockedInInboxCount
        let archivedCount = completion.archivedCount
        var subParts: [String] = []
        if completion.extraUndoReceipts.isEmpty == false {
            subParts.append("\(completion.allUndoReceipts.count) 次就诊")
        }
        if completion.hasCreatedEncounter { subParts.append("撤销不删新建空就诊") }

        if let receipt = completion.undoReceipt {
            let headline = "已添加 \(archivedCount) 份" + (leftover > 0 ? "，\(leftover) 份待整理" : "")
            let message = subParts.isEmpty ? headline : headline + "\n" + subParts.joined(separator: " · ")
            presentUndoBanner(message: message, receipt: receipt, extraReceipts: completion.extraUndoReceipts, state: state)
        } else {
            registerNonReceiptChange(state: state)
            if archivedCount > 0 {
                let tail = leftover > 0 ? "，\(leftover) 份待整理" : ""
                state.toastMessage = "已添加 \(archivedCount) 份" + tail
            } else {
                state.toastMessage = completion.toastText
            }
        }

        if leftover > 0, archivedCount > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.35))
                state.navigateToInbox()
            }
        } else if leftover == 0, let encID = completion.primaryEncounterID {
            openEncounter(
                encID, highlightDocIDs: completion.primaryEncounterDocIDs,
                memberID: memberID, state: state, dismissSheet: nil, delay: 0.35
            )
        }
    }

    static func openEncounter(
        _ encounterID: UUID,
        highlightDocIDs: [UUID] = [],
        memberID: UUID? = nil,
        state: AppState,
        dismissSheet: (() -> Void)? = nil,
        delay: TimeInterval = 0.3
    ) {
        let basePath: [RecordsDestination] = (memberID != nil && memberID != state.selectedMemberID) ? [] : state.recordsPath
        if let memberID { state.selectedMemberID = memberID }
        state.selectedTab = .records
        state.recordsSubTab = .encounters
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let pushAction = {
            let targetPath = basePath.last == .encounter(encounterID) ? basePath : basePath + [.encounter(encounterID)]
            if state.recordsPath != targetPath {
                state.recordsPath = targetPath
            }
            if !highlightDocIDs.isEmpty {
                state.documentHighlightRequest = DocumentHighlightRequest(encounterID: encounterID, documentIDs: highlightDocIDs)
            }
        }
        if let dismissSheet {
            dismissSheet()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                pushAction()
            }
        } else if delay > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                pushAction()
            }
        } else {
            pushAction()
        }
    }
}

/// 就诊详情「添加文件」菜单：顶部明确目标成员与就诊，列出拍照、相册/「文件」App、微信导入与档案未归类文件；微信指引在同一弹窗内原地切换
struct EncounterAddFilesMenuSheet: View {
    let targetLabel: String
    let onPick: (QuickAttachEntry) -> Void
    let onCancel: () -> Void

    @Environment(AppState.self) private var state
    @State private var showLibraryOptions = false
    @State private var showWeChatGuide = false

    var body: some View {
        Group {
            if showWeChatGuide {
                WeChatImportGuideSheet(
                    onPickSavedFiles: {
                        showWeChatGuide = false
                        onPick(.files)
                    },
                    onReturnFromWeChat: {
                        showWeChatGuide = false
                        onCancel()
                    },
                    onClose: { showWeChatGuide = false }
                )
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar.circle.fill")
                                    .foregroundStyle(AppTheme.primary)
                                Text(targetLabel)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("encounter_add_target_label")
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(spacing: 10) {
                                menuButton(title: "拍照扫描", subtitle: "连续拍摄纸质报告，拍完添加到本次就诊", icon: "doc.viewfinder", id: "encounter_add_scan") {
                                    onPick(.scan)
                                }

                                menuButton(title: "从相册或「文件」App 导入", subtitle: nil, icon: "photo.on.rectangle", id: "encounter_add_library") {
                                    withAnimation(.easeInOut(duration: 0.18)) { showLibraryOptions.toggle() }
                                }

                                if showLibraryOptions {
                                    HStack(spacing: 10) {
                                        Button { onPick(.photos) } label: {
                                            Label("相册", systemImage: "photo.fill")
                                                .font(.subheadline.weight(.semibold))
                                                .frame(maxWidth: .infinity, minHeight: 46)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(AppTheme.primary)
                                        .accessibilityIdentifier("encounter_add_photos")

                                        Button { onPick(.files) } label: {
                                            Label("「文件」App", systemImage: "folder.fill")
                                                .font(.subheadline.weight(.semibold))
                                                .frame(maxWidth: .infinity, minHeight: 46)
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(AppTheme.primary)
                                        .accessibilityIdentifier("encounter_add_file")
                                    }
                                    .padding(.leading, 16)
                                    .transition(.opacity)
                                }

                                menuButton(title: "从微信聊天导入", subtitle: "微信里直接分享，或从「文件」App 多选", icon: "message.fill", id: "encounter_add_wechat") {
                                    showWeChatGuide = true
                                }

                                menuButton(title: "从档案未归类文件选择", subtitle: "把还没放到就诊的原件勾选添加进来", icon: "tray.full", id: "pick_saved_documents") {
                                    onPick(.savedDocuments)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                    }
                    .background(AppTheme.bg)
                    .navigationTitle("添加文件")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消", action: onCancel)
                                .accessibilityIdentifier("close_encounter_add_menu")
                        }
                    }
                }
            }
        }
        .onChange(of: state.pendingSharedBatches.count) { _, count in
            if count > 0 {
                showWeChatGuide = false
                onCancel()
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private func menuButton(title: String, subtitle: String?, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(AppTheme.primary)
                    .frame(width: 32, height: 32)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: id == "encounter_add_library" ? (showLibraryOptions ? "chevron.up" : "chevron.down") : "chevron.right")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// 已存未归档文件选择器：只列同成员 `encounter == nil` 文件，按保存时间倒序，按 ID 多选，可预览
struct UnfiledDocumentPicker: View {
    let memberID: UUID
    let targetLabel: String
    let onCancel: () -> Void
    let onConfirm: ([UUID]) -> Void

    @Environment(\.modelContext) private var context
    @Query private var docs: [MedicalDocument]
    @State private var selectedIDs = Set<UUID>()
    @State private var previewRequest: DocumentViewerRequest?

    init(memberID: UUID, targetLabel: String, onCancel: @escaping () -> Void, onConfirm: @escaping ([UUID]) -> Void) {
        self.memberID = memberID
        self.targetLabel = targetLabel
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        let mid = memberID
        _docs = Query(
            filter: #Predicate<MedicalDocument> { $0.member?.id == mid && $0.encounter == nil },
            sort: \MedicalDocument.createdAt,
            order: .reverse
        )
    }

    private var unfiledDocs: [MedicalDocument] {
        docs.filter { $0.encounter == nil && $0.member?.id == memberID && !$0.isDeleted }
    }

    var body: some View {
        NavigationStack {
            Group {
                if unfiledDocs.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        EmptyStateView(
                            icon: "tray",
                            title: "没有待添加的文件",
                            hint: "本次成员档案里暂无可直接添加的未归档原件"
                        )
                        Button("返回", action: onCancel)
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.primary)
                            .accessibilityIdentifier("unfiled_picker_back")
                        Spacer()
                    }
                    .padding(24)
                    .background(AppTheme.bg)
                } else {
                    List {
                        Section {
                            ForEach(Array(unfiledDocs.enumerated()), id: \.element.id) { idx, doc in
                                row(doc, index: idx)
                            }
                        } header: {
                            HStack {
                                Text(targetLabel).lineLimit(2)
                                Spacer()
                                Button {
                                    if selectedIDs.count == unfiledDocs.count {
                                        selectedIDs.removeAll()
                                    } else {
                                        selectedIDs = Set(unfiledDocs.map(\.id))
                                    }
                                } label: {
                                    Text(selectedIDs.count == unfiledDocs.count ? "取消全选" : "全选")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(AppTheme.primary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("unfiled_select_all")
                            }
                        }
                    }
                    .appListBackground()
                }
            }
            .navigationTitle("选择已存文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !unfiledDocs.isEmpty {
                    Button {
                        let ordered = unfiledDocs.map(\.id).filter { selectedIDs.contains($0) }
                        onConfirm(ordered)
                    } label: {
                        Text(selectedIDs.isEmpty ? "添加到本次就诊" : "添加 \(selectedIDs.count) 份到本次就诊")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(selectedIDs.isEmpty ? AppTheme.line.opacity(0.45) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(selectedIDs.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedIDs.isEmpty)
                    .accessibilityIdentifier("unfiled_picker_confirm")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(AppTheme.surface)
                }
            }
            .sheet(item: $previewRequest) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex, showsEncounterBar: false)
            }
        }
    }

    private func row(_ doc: MedicalDocument, index: Int) -> some View {
        let selected = selectedIDs.contains(doc.id)
        let title = DocumentDisplayNaming.title(for: doc)
        let dateText = doc.documentDate?.medicalDateString ?? "报告日期待补"
        let hospitalText = doc.hospital?.nilIfEmpty ?? "未填写医院"
        let status: String = {
            if !doc.isReady && doc.recognitionError == nil { return "识别中" }
            if doc.recognitionError != nil { return "识别未完成" }
            return ArchiveRepository(context: context).isReviewComplete(doc) ? "已核对" : "待核对"
        }()
        return HStack(spacing: 10) {
            Button {
                previewRequest = DocumentViewerRequest(docs: unfiledDocs, initialIndex: index)
            } label: {
                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                    .frame(width: 44, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.line.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览 \(title)")
            .accessibilityIdentifier("unfiled_preview_\(doc.id.uuidString)")

            Button {
                if selected { selectedIDs.remove(doc.id) } else { selectedIDs.insert(doc.id) }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink).lineLimit(1)
                        Text("\(dateText) · \(hospitalText)").font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                        Text(status).font(.caption2).foregroundStyle(doc.recognitionError != nil ? AppTheme.warning : AppTheme.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("unfiled_row_\(doc.id.uuidString)")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

struct QuickAttachResultPayload: Identifiable {
    let id = UUID()
    let memberID: UUID
    let targetEncounterID: UUID
    let targetLabel: String
    var receipt: AttachmentReceipt?
    var addedDocIDs: [UUID]
    var unfiledDuplicateIDs: [UUID]
    var alreadyInTargetIDs: [UUID]
    var otherEncounterItems: [OtherEncounterItem]
    var otherMemberCount: Int
    var failures: [ImportFailureInfo]
    var retrySource: ImportRetrySource?
    var notices: [String]
}

/// 快捷添加存在重复、跨就诊冲突、失败或目标变动时的汇总页：逐项如实列出，撤销只针对本次真正新增的 ID
struct QuickAttachResultSheet: View {
    let payload: QuickAttachResultPayload
    let onClose: () -> Void
    let onUndo: (AttachmentReceipt) -> Bool
    let onAttachExisting: (UUID) -> AttachmentReceipt?
    let onLocateDoc: (UUID) -> Void
    let onOpenEncounter: (UUID) -> Void
    let onRetry: (ImportRetrySource) -> Void

    @Query private var memberDocs: [MedicalDocument]
    @State private var receipt: AttachmentReceipt?
    @State private var addedDocIDs: [UUID] = []
    @State private var unfiledDuplicateIDs: [UUID] = []

    init(
        payload: QuickAttachResultPayload,
        onClose: @escaping () -> Void,
        onUndo: @escaping (AttachmentReceipt) -> Bool,
        onAttachExisting: @escaping (UUID) -> AttachmentReceipt?,
        onLocateDoc: @escaping (UUID) -> Void,
        onOpenEncounter: @escaping (UUID) -> Void,
        onRetry: @escaping (ImportRetrySource) -> Void
    ) {
        self.payload = payload
        self.onClose = onClose
        self.onUndo = onUndo
        self.onAttachExisting = onAttachExisting
        self.onLocateDoc = onLocateDoc
        self.onOpenEncounter = onOpenEncounter
        self.onRetry = onRetry
        let mid = payload.memberID
        _memberDocs = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
    }

    private var addedCount: Int { receipt?.addedDocumentIDs.count ?? 0 }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                addedSection
                unfiledDupSection
                alreadyInTargetSection
                otherEncSection
                otherMemberSection
                failuresSection
            }
            .appListBackground()
            .navigationTitle("添加结果")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button("完成", action: onClose)
                    .font(.headline)
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(AppTheme.onPrimary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(AppTheme.surface)
                    .accessibilityIdentifier("quick_attach_done")
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
        .onAppear {
            receipt = payload.receipt
            addedDocIDs = payload.addedDocIDs
            unfiledDuplicateIDs = payload.unfiledDuplicateIDs
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        Section {
            Text(payload.targetLabel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.primary)
            if addedCount > 0 {
                Text("本次已添加 \(addedCount) 份")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
            } else if receipt == nil, payload.addedDocIDs.isEmpty {
                Text("本次没有新增文件归入该就诊")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            }
            ForEach(payload.notices, id: \.self) { notice in
                Label(
                    notice,
                    systemImage: noticeNeedsAttention(notice) ? "exclamationmark.triangle.fill" : "info.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(noticeNeedsAttention(notice) ? AppTheme.warning : AppTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func noticeNeedsAttention(_ text: String) -> Bool {
        ["失败", "未保存", "未能", "未完成", "已删除", "无法", "异常"].contains { text.contains($0) }
    }

    @ViewBuilder
    private var addedSection: some View {
        if addedCount > 0 {
            Section("本次新增（\(addedCount) 份）") {
                ForEach(addedDocIDs, id: \.self) { docID in
                    if let doc = memberDocs.first(where: { $0.id == docID }), !doc.isDeleted {
                        HStack(spacing: 10) {
                            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                .frame(width: 34, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(DocumentDisplayNaming.title(for: doc))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(2)
                                Text(doc.documentDate?.medicalDateString ?? "原件已加入本次就诊")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                        }
                    }
                }
                Button {
                    guard let current = self.receipt else { return }
                    if onUndo(current) {
                        self.receipt = nil
                        addedDocIDs = []
                        onClose()
                    }
                } label: {
                    Text("撤销本次添加（文件移回待整理，不删原件）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quick_attach_result_undo")
            }
        }
    }

    @ViewBuilder
    private var unfiledDupSection: some View {
        if !unfiledDuplicateIDs.isEmpty {
            Section("档案中已有相同内容原件（未归档）") {
                ForEach(Array(unfiledDuplicateIDs.enumerated()), id: \.element) { idx, docID in
                    unfiledDupRow(docID: docID, index: idx)
                }
            }
        }
    }

    private func unfiledDupRow(docID: UUID, index idx: Int) -> some View {
        let doc = memberDocs.first(where: { $0.id == docID && !$0.isDeleted })
        return HStack(spacing: 10) {
            if let doc {
                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                    .frame(width: 34, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 2) {
                if let doc {
                    Text(DocumentDisplayNaming.title(for: doc))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(2)
                    Text("\(doc.documentDate?.medicalDateString ?? "报告日期待补") · \(doc.hospital?.nilIfEmpty ?? "未填写医院")")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                } else {
                    Text("档案中已保存的相同原件")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                }
            }
            Spacer(minLength: 8)
            Button {
                if let newReceipt = onAttachExisting(docID) {
                    receipt = receipt.map { $0.merging(newReceipt) } ?? newReceipt
                    if !addedDocIDs.contains(docID) { addedDocIDs.append(docID) }
                    unfiledDuplicateIDs.removeAll { $0 == docID }
                }
            } label: {
                Text("添加到本次就诊")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick_attach_existing_\(idx)")
        }
    }

    @ViewBuilder
    private var alreadyInTargetSection: some View {
        if !payload.alreadyInTargetIDs.isEmpty {
            Section("已在本次就诊（\(payload.alreadyInTargetIDs.count)）") {
                ForEach(Array(payload.alreadyInTargetIDs.enumerated()), id: \.element) { idx, docID in
                    Button {
                        onLocateDoc(docID)
                    } label: {
                        HStack(spacing: 10) {
                            if let doc = memberDocs.first(where: { $0.id == docID }), !doc.isDeleted {
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 34, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(DocumentDisplayNaming.title(for: doc))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(2)
                                    Text("已在本次就诊")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                            } else {
                                Text("已在本次就诊")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.ink)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("quick_attach_locate_\(idx)")
                }
            }
        }
    }

    @ViewBuilder
    private var otherEncSection: some View {
        if !payload.otherEncounterItems.isEmpty {
            Section("已属于另一次就诊（未移动）") {
                ForEach(Array(payload.otherEncounterItems.enumerated()), id: \.element.documentID) { idx, item in
                    Button {
                        onOpenEncounter(item.encounterID)
                    } label: {
                        HStack(spacing: 10) {
                            if let doc = memberDocs.first(where: { $0.id == item.documentID }), !doc.isDeleted {
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 34, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(DocumentDisplayNaming.title(for: doc))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(2)
                                    Text("已在 \(item.label)")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                Text("已在 \(item.label)")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("quick_attach_open_enc_\(idx)")
                }
            }
        }
    }

    @ViewBuilder
    private var otherMemberSection: some View {
        if payload.otherMemberCount > 0 {
            Section {
                Text("有 \(payload.otherMemberCount) 份相同文件已在其他家人的档案中，未加入本次就诊。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }
        }
    }

    @ViewBuilder
    private var failuresSection: some View {
        if !payload.failures.isEmpty {
            Section("未保存（\(payload.failures.count)）") {
                ForEach(Array(payload.failures.enumerated()), id: \.offset) { _, failure in
                    Text("\(failure.itemLabel)：\(failure.reason)")
                        .font(.caption)
                        .foregroundStyle(AppTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let source = payload.retrySource {
                    Button {
                        onRetry(source)
                    } label: {
                        Text("重试未保存项")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("quick_attach_retry")
                }
            }
        }
    }
}

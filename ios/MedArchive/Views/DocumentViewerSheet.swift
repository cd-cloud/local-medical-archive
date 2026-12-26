import SwiftData
import SwiftUI

/// 全屏原件查看器：默认大图铺满看原件，向上轻滑原图（或点底部小胶囊）直接进入核对页；
/// 左右滑动切换同批单据，顶栏只留关闭/分享/更多菜单，不打断阅读。
struct DocumentViewerSheet: View {
    let docs: [MedicalDocument]
    let initialIndex: Int
    var showsEncounterBar: Bool = true
    var onEdit: ((MedicalDocument) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var index: Int
    @State private var shareURL: URL?
    @State private var shareTempDir: URL?
    @State private var shareTask: Task<Void, Never>?
    @State private var isPreparingShare = false

    @State private var showMetaEdit = false
    @State private var showViewerActionsSheet = false
    @State private var attachRequest: AttachDocumentsRequest?

    init(docs: [MedicalDocument], initialIndex: Int = 0, showsEncounterBar: Bool = true, onEdit: ((MedicalDocument) -> Void)? = nil) {
        self.docs = docs
        self.initialIndex = initialIndex
        self.showsEncounterBar = showsEncounterBar
        self.onEdit = onEdit
        _index = State(initialValue: min(max(0, initialIndex), max(0, docs.count - 1)))
    }

    private var currentDoc: MedicalDocument? {
        docs.indices.contains(index) ? docs[index] : docs.first
    }

    private func openReview(for doc: MedicalDocument) {
        guard let onEdit else { return }
        onEdit(doc)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $index) {
                ForEach(Array(docs.enumerated()), id: \.element.id) { idx, doc in
                    DocumentOriginalPage(
                        doc: doc,
                        onSwipeUpReview: onEdit == nil ? nil : { openReview(for: doc) }
                    )
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(AppTheme.bg)
            .overlay(alignment: .top) {
                if docs.count > 1 {
                    Text("\(index + 1) / \(docs.count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(AppTheme.line, lineWidth: 1))
                        .accessibilityLabel("第 \(index + 1) / \(docs.count) 份 · 左右滑动切换")
                        .dynamicTypeSize(...DynamicTypeSize.large)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsEncounterBar, let doc = currentDoc {
                    encounterBar(for: doc)
                }
            }
            .attachToEncounterFlow(request: $attachRequest) { enc, receipt in
                dismiss()
                if receipt.addedDocumentIDs.isEmpty {
                    state.toastMessage = "这份文件已在该就诊中"
                } else {
                    AttachmentActions.presentUndoBanner(
                        message: "已添加 \(receipt.addedDocumentIDs.count) 份文件", receipt: receipt, state: state
                    )
                }
                AttachmentActions.openEncounter(
                    enc.id, highlightDocIDs: receipt.addedDocumentIDs, memberID: receipt.memberID, state: state, delay: 0.35
                )
            }
            .modifier(ViewerReviewAccessibilityModifier(action: currentDoc.flatMap { doc in
                onEdit.map { _ in { openReview(for: doc) } }
            }))
            .navigationTitle(currentDoc.map { DocumentDisplayNaming.title(for: $0) } ?? "单据原件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("close_document_viewer")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let doc = currentDoc {
                        Button {
                            prepareShare(for: doc)
                        } label: {
                            if isPreparingShare { ProgressView().controlSize(.small) } else { Image(systemName: "square.and.arrow.up") }
                        }
                        .disabled(isPreparingShare)
                        .accessibilityLabel(isPreparingShare ? "正在准备分享" : "分享原件")
                        .accessibilityIdentifier("share_original_doc")

                        Button {
                            showViewerActionsSheet = true
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("更多操作")
                        .accessibilityIdentifier("edit_from_viewer")
                    }
                }
            }
            // SwiftUI 在触发 onDismiss 前会先将 shareURL 置为 nil，因此必须按独立的 shareTempDir 清理
            .sheet(item: $shareURL, onDismiss: {
                cleanupShareTempFile()
            }) { url in
                ShareSheet(items: [url])
            }
            .sheet(isPresented: $showViewerActionsSheet) {
                viewerActionsSheet(onEdit: onEdit)
            }
            .sheet(isPresented: $showMetaEdit) {
                if let doc = currentDoc {
                    DocumentMetaEditSheet(doc: doc) { showMetaEdit = false }
                }
            }
            .toast(Binding(get: { state.toastMessage }, set: { state.toastMessage = $0 }))
            .onDisappear {
                shareTask?.cancel()
                shareTask = nil
                isPreparingShare = false
                cleanupShareTempFile()
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private func viewerActionsSheet(onEdit: ((MedicalDocument) -> Void)?) -> OptionListSheet {
        guard let doc = currentDoc else { return OptionListSheet(title: "单据操作", items: []) }
        var items = [
            OptionListItem(id: "meta", title: "修改名称 / 日期 / 医院 / 类型", icon: "pencil",
                           dismissFirst: true, action: { self.showMetaEdit = true })
        ]
        if onEdit != nil {
            items.append(OptionListItem(id: "review", title: "核对识别内容（指标 / 费用等）", icon: "checklist",
                                        dismissFirst: true,
                                        action: {
                                            self.openReview(for: doc)
                                        }))
        }
        return OptionListSheet(title: "单据操作", items: items)
    }

    @ViewBuilder
    private func encounterBar(for doc: MedicalDocument) -> some View {
        if doc.encounter == nil {
            Button {
                guard AttachmentActions.canAttach(member: doc.member, state: state) else { return }
                attachRequest = AttachDocumentsRequest(memberID: doc.member!.id, documentIDs: [doc.id])
            } label: {
                Label("添加到就诊", systemImage: "calendar.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(AppTheme.onPrimary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("viewer_attach_encounter")
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(AppTheme.surface)
        } else if let enc = doc.encounter {
            let parts = [
                "所属就诊",
                enc.encounterDate?.medicalDateString ?? "未定日期",
                enc.hospital ?? "未知医院",
            ] + (enc.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty.map { [$0] } ?? [])
            Button {
                AttachmentActions.openEncounter(
                    enc.id, memberID: enc.member?.id, state: state,
                    dismissSheet: { dismiss() }, delay: 0.3
                )
            } label: {
                HStack(spacing: 6) {
                    Text(parts.joined(separator: " · "))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(parts.joined(separator: " · "))
            .accessibilityIdentifier("viewer_open_encounter")
            .background(AppTheme.surface)
        }
    }

    /// 复制到独立临时子目录并恢复可读原文件名，避免把 `<sha256>.jpg` 直接发给医生或微信好友；
    /// 分享面板关闭后立即删除临时明文副本；若复制期间查看器已关闭则直接丢弃并清理，不弹过期面板。
    private func prepareShare(for doc: MedicalDocument) {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        cleanupShareTempFile()
        let docID = doc.id
        let stored = doc.storedFileName
        let base = ShareFileNaming.sanitizedBaseName(DocumentDisplayNaming.title(for: doc))
        let ext = ShareFileNaming.fileExtension(storedFileName: doc.storedFileName, originalFileName: doc.originalFileName, mimeType: doc.mimeType)
        let fileName = ext.isEmpty ? base : "\(base).\(ext)"
        shareTask = Task { @MainActor in
            defer { isPreparingShare = false }
            let copied = await Task.detached(priority: .userInitiated) { () -> (fileURL: URL, directory: URL)? in
                let data = UnlockedPDFSessionStore.data(for: docID) ?? DocumentStore().data(for: stored)
                guard let data else { return nil }
                guard !Task.isCancelled else { return nil }
                return try? ShareTempFileStore.write(data: data, fileName: fileName)
            }.value
            guard !Task.isCancelled else {
                if let copied {
                    Task.detached(priority: .utility) {
                        ShareTempFileStore.remove(directory: copied.directory)
                    }
                }
                return
            }
            if let copied {
                shareTempDir = copied.directory
                shareURL = copied.fileURL
            } else {
                state.toastMessage = "原件读取失败，暂时无法分享；请确认本机存储空间后重试"
            }
        }
    }

    private func cleanupShareTempFile() {
        guard let dir = shareTempDir else { return }
        shareTempDir = nil
        Task.detached(priority: .utility) {
            ShareTempFileStore.remove(directory: dir)
        }
    }
}

/// 分享原件的临时明文副本读写与清理：目录路径独立跟踪，不依赖会被 SwiftUI 提前清空的 sheet item
nonisolated enum ShareTempFileStore {
    static func write(data: Data, fileName: String) throws -> (fileURL: URL, directory: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
        let dest = dir.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.complete
            ])
            try data.write(to: dest, options: [.atomic, .completeFileProtection])
            return (dest, dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    static func remove(directory: URL?) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// 单独修改某一张单据的日期、医院与类型，不影响同一次看病里的其他单据
struct DocumentMetaEditSheet: View {
    let doc: MedicalDocument
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var name: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var hospital: String
    @State private var kind: DocumentKind?
    @State private var ownerID: UUID?
    @State private var saved = false

    private let initialName: String
    private let initialHasDate: Bool
    private let initialDate: Date?
    private let initialHospital: String

    init(doc: MedicalDocument, onDone: @escaping () -> Void) {
        self.doc = doc
        self.onDone = onDone
        let display = DocumentDisplayNaming.title(for: doc)
        self.initialName = display
        _name = State(initialValue: display)

        // 主字段尚未回填时回退读取未拒绝候选里的日期/医院，避免打开表单看不到 OCR 已识别值、改名保存反把候选清空
        let items = doc.candidatesData.flatMap { try? JSONDecoder().decode([ParsedCandidate].self, from: $0) } ?? []
        let activeItems = items.indices.filter { !doc.rejectedIndices.contains($0) }.map { items[$0] }
        let candidateDate = activeItems.first(where: { $0.kind == .date })?.dateString.flatMap(ArchiveRepository.parseISODate)
        let resolvedDate = doc.documentDate ?? candidateDate
        let candidateHospital = activeItems.first(where: { $0.kind == .hospital })?.hospital
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let trimmedDocHospital = doc.hospital?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHospital = (trimmedDocHospital.flatMap { $0.isEmpty ? nil : $0 }) ?? candidateHospital

        self.initialHasDate = resolvedDate != nil
        self.initialDate = resolvedDate
        self.initialHospital = resolvedHospital ?? ""
        _hasDate = State(initialValue: resolvedDate != nil)
        _date = State(initialValue: resolvedDate ?? Date())
        _hospital = State(initialValue: resolvedHospital ?? "")
        _kind = State(initialValue: doc.kind)
        _ownerID = State(initialValue: doc.member?.id)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var exceedsNameLimit: Bool { trimmedName.count > 60 }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section {
                    TextField("单据名称（如：查血传染四项）", text: $name)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                        .accessibilityIdentifier("doc_meta_title_field")
                    if exceedsNameLimit {
                        Text("名称最长 60 字，当前 \(trimmedName.count) 字，请删减后保存")
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("doc_meta_limit_hint")
                    }
                    if members.count > 1 {
                        Picker("归属家庭成员", selection: $ownerID) {
                            ForEach(members.filter { !ArchiveRepository.isDemoMember($0) || $0.id == doc.member?.id }, id: \.id) { m in
                                Text(m.displayName).tag(UUID?.some(m.id))
                            }
                        }
                            .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("doc_meta_owner_picker")
                    }
                    Toggle("已知单据日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("单据日期", selection: $date, displayedComponents: .date)
                    }
                    TextField("医院或机构名称", text: $hospital)
                        .submitLabel(.done)
                        .onSubmit { dismissKeyboard() }
                    Picker("单据类型", selection: $kind) {
                        if kind == nil {
                            Text("未分类").tag(DocumentKind?.none)
                        }
                        ForEach(DocumentKind.allCases) { Text($0.label).tag(DocumentKind?.some($0)) }
                    }
                        .pickerStyle(.navigationLink)
                } footer: {
                    Text(ownerID != doc.member?.id
                         ? "转到其他成员后，这张单据及其识别出的指标、费用会一并转移，并放入该成员的「待整理」。名称留空则恢复默认名称。"
                         : "名称只改显示与搜索用标题，不改原件文件名；日期与医院仅同步仍继承原值的指标和费用。名称留空则恢复默认名称。")
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("修改单据信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !saved, !exceedsNameLimit else { return }
                        let newOwner = members.first { $0.id == ownerID }
                        let ownerChanged = newOwner != nil && newOwner?.id != doc.member?.id
                        let nameChanged = name.trimmingCharacters(in: .whitespacesAndNewlines) != initialName
                        let customName = name
                        let trimmedHospital = hospital.trimmingCharacters(in: .whitespacesAndNewlines)
                        let clearDate = !hasDate && initialHasDate
                        let clearHospital = trimmedHospital.isEmpty && trimmedHospital != initialHospital
                        let changedKind: DocumentKind? = kind != doc.kind ? kind : nil
                        let ok = Persistence.update(context) {
                            let repo = ArchiveRepository(context: context)
                            if let newOwner, ownerChanged {
                                try repo.reassignDocument(doc, to: newOwner)
                            }
                            try repo.updateDocumentMetadata(
                                doc, date: hasDate ? date : nil, hospital: hospital, kind: changedKind,
                                clearDate: clearDate, clearHospital: clearHospital
                            )
                            if nameChanged {
                                try repo.renameDocument(doc, customTitle: customName)
                            }
                        }
                        if ok {
                            saved = true
                            if ownerChanged, let newOwner {
                                state.selectedMemberID = newOwner.id
                                state.toastMessage = "已转到「\(newOwner.displayName)」的待整理单据"
                            } else {
                                state.toastMessage = "单据信息已更新"
                            }
                            onDone()
                        }
                    }
                    .disabled(saved || exceedsNameLimit)
                    .accessibilityIdentifier("save_doc_meta_button")
                }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct ViewerReviewAccessibilityModifier: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: "核对识别内容", action)
        } else {
            content
        }
    }
}

private struct DocumentOriginalPage: View {
    let doc: MedicalDocument
    var onSwipeUpReview: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var data: Data?
    @State private var loaded = false
    @State private var pdfPage = 1
    @State private var pdfPageCount = 0
    @State private var rotatedImage: UIImage?
    @State private var isRotating = false
    @State private var isLockedPDF = false
    @State private var unlockPassword = ""
    @State private var isUnlocking = false
    @State private var unlockError: String?

    private var isAccessibilityLayout: Bool {
        effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if loaded, isLockedPDF, doc.mimeType == "application/pdf" {
                    VStack(spacing: 14) {
                        Image(systemName: "lock.doc.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(AppTheme.primary)
                        Text("这份 PDF 设有打开密码")
                            .font(.headline)
                            .foregroundStyle(AppTheme.ink)
                        Text("输入打开密码，将在本机解锁并识别")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .multilineTextAlignment(.center)
                        SecureField("PDF 打开密码（如身份证后6位）", text: $unlockPassword)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("viewer_pdf_password_field")
                        if let unlockError {
                            Text(unlockError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                        }
                        Button {
                            unlockForViewing()
                        } label: {
                            HStack(spacing: 8) {
                                if isUnlocking { ProgressView().controlSize(.small) }
                                Text(isUnlocking ? "正在解锁…" : "解锁查看原件")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                        }
                        .buttonStyle(.plain)
                        .disabled(unlockPassword.isEmpty || isUnlocking)
                        .accessibilityIdentifier("viewer_unlock_pdf_button")
                    }
                    .padding(24)
                    .frame(maxWidth: 360)
                    .padding(12)
                } else if loaded {
                    DocumentPreview(
                        data: data, mimeType: doc.mimeType,
                        pagedPDF: true,
                        currentPDFPage: $pdfPage,
                        onPDFPageCount: { pdfPageCount = $0 },
                        overrideImage: rotatedImage,
                        cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-viewer",
                        longImageFitWidth: true,
                        cornerRadius: 0,
                        onSwipeUpReview: onSwipeUpReview
                    )
                } else {
                    ProgressView("正在加载原件…")
                }
            }

            if loaded, !isLockedPDF, doc.mimeType == "application/pdf", pdfPageCount > 1 {
                HStack(spacing: 14) {
                    Button {
                        if pdfPage > 1 { pdfPage -= 1 }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .dynamicTypeSize(.large)
                            .frame(
                                minWidth: isAccessibilityLayout ? 44 : 28,
                                minHeight: isAccessibilityLayout ? 44 : 28
                            )
                    }
                    .disabled(pdfPage <= 1)
                    .accessibilityLabel("上一页")

                    Text("第 \(pdfPage) / \(pdfPageCount) 页 · 左右滑翻页")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .accessibilityIdentifier("pdf_page_indicator")

                    Button {
                        if pdfPage < pdfPageCount { pdfPage += 1 }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .dynamicTypeSize(.large)
                            .frame(
                                minWidth: isAccessibilityLayout ? 44 : 28,
                                minHeight: isAccessibilityLayout ? 44 : 28
                            )
                    }
                    .disabled(pdfPage >= pdfPageCount)
                    .accessibilityLabel("下一页")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(AppTheme.line, lineWidth: 1)
                )
                .dynamicTypeSize(...DynamicTypeSize.large)
                .padding(.bottom, onSwipeUpReview != nil ? (isAccessibilityLayout ? 60 : 48) : 12)
            }

            if let onSwipeUpReview, !isLockedPDF {
                Button(action: onSwipeUpReview) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityHidden(true)
                        Text("上滑核对")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: isAccessibilityLayout ? 44 : 32)
                    .background(AppTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(AppTheme.line, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .dynamicTypeSize(...DynamicTypeSize.large)
                .accessibilityLabel("上滑核对")
                .accessibilityHint("向上轻扫原图或点按此按钮进入核对")
                .accessibilityIdentifier("viewer_swipe_up_review")
                .padding(.bottom, 10)
            }

            if loaded, !isLockedPDF, doc.mimeType.hasPrefix("image/") {
                HStack {
                    Spacer()
                    Button {
                        rotateCurrentImage()
                    } label: {
                        Image(systemName: "rotate.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                            .frame(width: isAccessibilityLayout ? 44 : 34, height: isAccessibilityLayout ? 44 : 34)
                            .background(AppTheme.surface, in: Circle())
                            .overlay(Circle().strokeBorder(AppTheme.line, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isRotating)
                    .accessibilityLabel("旋转原图")
                    .accessibilityIdentifier("rotate_original_image")
                    .padding(.trailing, 12)
                    .padding(.bottom, 9)
                }
                .allowsHitTesting(true)
            }
        }
        .task(id: "\(doc.id.uuidString)-\(doc.storedFileName)") {
            let docID = doc.id
            let stored = doc.storedFileName
            let mime = doc.mimeType
            let result = await Task.detached(priority: .userInitiated) { () -> (Data?, Bool) in
                if mime == "application/pdf", let cached = UnlockedPDFSessionStore.data(for: docID) {
                    return (cached, false)
                }
                let loaded = DocumentStore().data(for: stored)
                let locked = mime == "application/pdf" && loaded.map { OCRService.isLockedPDF(data: $0) } == true
                return (loaded, locked)
            }.value
            guard !Task.isCancelled else { return }
            data = result.0
            isLockedPDF = result.1
            unlockError = nil
            pdfPage = 1
            pdfPageCount = 0
            rotatedImage = nil
            loaded = true
        }
    }

    private func unlockForViewing() {
        guard !unlockPassword.isEmpty, !isUnlocking else { return }
        isUnlocking = true
        unlockError = nil
        let password = unlockPassword
        Task { @MainActor in
            defer { isUnlocking = false }
            do {
                let payload = try await DocumentIngestService.unlockStoredPDF(doc, password: password, context: context)
                data = payload.data
                isLockedPDF = false
                pdfPage = 1
                pdfPageCount = 0
                unlockPassword = ""
                if !doc.isReady {
                    DocumentIngestService.recognizeExisting(
                        doc, context: context,
                        payloadOverride: payload.replacedOriginal ? nil : payload.data
                    )
                }
                state.toastMessage = "PDF 已解锁"
            } catch {
                unlockError = error.localizedDescription
            }
        }
    }

    private func rotateCurrentImage() {
        guard let data, !isRotating else { return }
        isRotating = true
        let base = rotatedImage
        Task { @MainActor in
            let next = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                if let base { return base.rotatedClockwise90() }
                return DocumentPreview.decodePreviewImage(from: data, maxPixelSize: 2200)?.rotatedClockwise90()
            }.value
            if let next {
                withAnimation(.easeInOut(duration: 0.2)) { rotatedImage = next }
            }
            isRotating = false
        }
    }
}

import SwiftData
import SwiftUI

struct DocumentViewerRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    let initialIndex: Int
}

/// 统一的文件行：优先展示类型、医院、报告日期与保存时间，帮用户区分同院同日的多份相似报告
struct DocumentRowCard: View {
    let doc: MedicalDocument
    var snippet: String? = nil
    var dateNote: String? = nil
    var showReviewState: Bool = true

    private var statusText: String? {
        guard showReviewState else { return nil }
        if !doc.isReady && doc.recognitionError == nil { return "后台识别中" }
        if doc.recognitionError != nil { return "已保存 · 待补录" }
        let snapshot = ArchiveRepository.decodeSnapshot(of: doc)
        let reviewed = snapshot.items.isEmpty ? doc.isReady : snapshot.items.indices.allSatisfy {
            snapshot.confirmedIndices.contains($0) || snapshot.rejectedIndices.contains($0)
        }
        return reviewed ? nil : "已保存 · 待核对"
    }

    var body: some View {
        HStack(spacing: 12) {
            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                .frame(width: 42, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(AppTheme.line.opacity(0.5)))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(doc.kind?.label ?? "未分类")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(doc.kind == nil ? AppTheme.secondary : AppTheme.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((doc.kind == nil ? AppTheme.secondary : AppTheme.primary).opacity(0.12), in: Capsule())
                    if let statusText {
                        Text(statusText)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }

                Text(DocumentDisplayNaming.title(for: doc))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(1)

                Text(metaLine)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)

                if let dateNote, !dateNote.isEmpty {
                    Text(dateNote)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .lineLimit(1)
                }

                if let snippet, !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.primary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private var metaLine: String {
        let hospital = (doc.hospital?.isEmpty == false ? doc.hospital : doc.encounter?.hospital) ?? "未填写医院"
        let datePart: String
        if let reportDate = doc.documentDate {
            datePart = "报告 \(reportDate.medicalDateString)"
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "MM-dd HH:mm"
            datePart = "报告日期待补 · 存于 \(f.string(from: doc.createdAt))"
        }
        return "\(hospital) · \(datePart)"
    }
}

/// 「全部文件」浏览页：按保存时间浏览当前成员全部原件，点开即看，左滑删除带二次确认保护
struct MemberDocumentsView: View {
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var allDocuments: [MedicalDocument]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var reviewDoc: MedicalDocument?
    @State private var docPendingDelete: MedicalDocument?

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
    }

    private var documents: [MedicalDocument] {
        ArchiveSummary.memberDocuments(
            allDocuments, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id))
        )
        .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        List {
            if documents.isEmpty {
                ContentUnavailableView(
                    "还没有保存的文件",
                    systemImage: "tray",
                    description: Text("点底部「+」拍照或从文件导入，保存后随时可在这里找到")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(Array(documents.enumerated()), id: \.element.id) { idx, doc in
                        Button {
                            viewerRequest = DocumentViewerRequest(docs: documents, initialIndex: idx)
                        } label: {
                            DocumentRowCard(doc: doc)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                docPendingDelete = doc
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("共 \(documents.count) 份 · 按保存时间排列")
                } footer: {
                    Text("点按直接查看或分享原件；左滑删除会再次确认，避免误删。")
                        .font(.caption)
                }
            }
        }
        .appListBackground()
        .navigationTitle("\(member?.displayName ?? "")的全部文件")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $viewerRequest, onDismiss: {
            if let target = pendingViewerEditDoc {
                pendingViewerEditDoc = nil
                reviewDoc = target
            }
        }) { req in
            DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                pendingViewerEditDoc = target
            }
        }
        .sheet(item: $reviewDoc) { doc in
            DocumentReviewSheet(doc: doc)
        }
        .confirmationDialog(
            "确定删除「\(docPendingDelete?.title ?? "这份文件")」吗？",
            isPresented: Binding(get: { docPendingDelete != nil }, set: { if !$0 { docPendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除原件与识别记录", role: .destructive) {
                guard let target = docPendingDelete, state.guardWritableArchive() else { return }
                docPendingDelete = nil
                if Persistence.update(context, { try ArchiveRepository(context: context).deleteDocument(target) }) {
                    state.toastMessage = "已删除该文件"
                }
            }
            Button("取消", role: .cancel) { docPendingDelete = nil }
        } message: {
            Text("删除后不可恢复；若已导出过加密备份，仍可从备份包找回。")
        }
    }
}

/// 保存即刻确认弹窗：纯成功只给「已保存到档案 + 可点缩略图 + 添加到就诊 + 稍后整理」；
/// 多份可勾选（日期/医院冲突默认不勾），混合/失败结果逐项如实交代并保留重试与归属纠正。
struct SavedFilesConfirmationSheet: View {
    let memberName: String
    let memberID: UUID?
    let savedDocs: [MedicalDocument]
    let outcome: ImportOutcomeSummary
    let onDone: () -> Void
    let onPreviewDoc: (Int) -> Void
    let onAttachToEncounter: ([UUID]) -> Void
    let onReview: (([UUID]) -> Void)?
    let onOpenDuplicate: (DuplicateDocumentInfo) -> Void
    let onPrepareTransfer: (DuplicateDocumentInfo) -> DuplicateTransferImpact?
    let onConfirmTransfer: (DuplicateDocumentInfo) -> Void
    let onRetry: (ImportRetrySource) -> Void

    @State private var pendingTransfer: (dup: DuplicateDocumentInfo, impact: DuplicateTransferImpact)?
    @State private var selectedDocIDs: Set<UUID>

    init(
        memberName: String, memberID: UUID?, savedDocs: [MedicalDocument], outcome: ImportOutcomeSummary,
        onDone: @escaping () -> Void,
        onPreviewDoc: @escaping (Int) -> Void,
        onAttachToEncounter: @escaping ([UUID]) -> Void,
        onReview: (([UUID]) -> Void)? = nil,
        onOpenDuplicate: @escaping (DuplicateDocumentInfo) -> Void,
        onPrepareTransfer: @escaping (DuplicateDocumentInfo) -> DuplicateTransferImpact?,
        onConfirmTransfer: @escaping (DuplicateDocumentInfo) -> Void,
        onRetry: @escaping (ImportRetrySource) -> Void
    ) {
        self.memberName = memberName
        self.memberID = memberID
        self.savedDocs = savedDocs
        self.outcome = outcome
        self.onDone = onDone
        self.onPreviewDoc = onPreviewDoc
        self.onAttachToEncounter = onAttachToEncounter
        self.onReview = onReview
        self.onOpenDuplicate = onOpenDuplicate
        self.onPrepareTransfer = onPrepareTransfer
        self.onConfirmTransfer = onConfirmTransfer
        self.onRetry = onRetry
        let eligible = Self.eligibleUnfiledDocs(savedDocs: savedDocs, memberID: memberID)
        _selectedDocIDs = State(initialValue: Self.hasKnownConflict(eligible) ? [] : Set(eligible.map(\.id)))
    }

    static func eligibleUnfiledDocs(savedDocs: [MedicalDocument], memberID: UUID?) -> [MedicalDocument] {
        var seen = Set<UUID>()
        return savedDocs.filter { doc in
            guard !doc.isDeleted, doc.encounter == nil, seen.insert(doc.id).inserted else { return false }
            guard let memberID else { return doc.member != nil }
            return doc.member?.id == memberID
        }
    }

    static func hasKnownConflict(_ docs: [MedicalDocument]) -> Bool {
        let dates = Set(docs.compactMap { $0.documentDate?.medicalDateString })
        let hospitals = Set(docs.compactMap { $0.hospital?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty })
        return dates.count > 1 || hospitals.count > 1
    }

    private var eligibleDocs: [MedicalDocument] {
        Self.eligibleUnfiledDocs(savedDocs: savedDocs, memberID: memberID)
    }

    private var effectiveSelectedIDs: [UUID] {
        if eligibleDocs.count == 1 { return eligibleDocs.map(\.id) }
        let order = Dictionary(uniqueKeysWithValues: eligibleDocs.enumerated().map { ($0.element.id, $0.offset) })
        return selectedDocIDs.filter { order[$0] != nil }.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }
    }

    private var headerIcon: String {
        if outcome.needsAttention { return "exclamationmark.circle.fill" }
        if outcome.isPureSuccess { return "checkmark.circle.fill" }
        return "doc.on.doc.fill"
    }
    private var headerTint: Color {
        if outcome.needsAttention { return .orange }
        return AppTheme.primary
    }
    private var headlineText: String {
        outcome.isPureSuccess ? "已保存到\(memberName)的档案" : outcome.headline(memberName: memberName)
    }
    private var subtitle: String {
        if outcome.isPureSuccess {
            if outcome.savedStitchedSourceCount > 1 {
                return "\(outcome.savedStitchedSourceCount) 张截图已自动拼接为长报告，原件已存好"
            }
            return savedDocs.count > 1 ? "\(savedDocs.count) 份原件已存好，可点缩略图查看" : "原件已存好，可随时退出或添加到就诊"
        }
        if outcome.needsAttention {
            return savedDocs.isEmpty ? "请核对下方需要处理的项目。" : "已存好的文件已在档案中；请先处理下方未保存或归属冲突的项目。"
        }
        return "相同内容的原件全库只存一份，可直接打开已有原件。"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 14) {
                        headerBlock

                        if outcome.isPureSuccess, !savedDocs.isEmpty {
                            pureSuccessThumbnails
                        }

                        if !outcome.failures.isEmpty {
                            failuresCard
                        }

                        if !outcome.crossMemberDuplicates.isEmpty {
                            crossMemberCard
                        }

                        if !outcome.sameMemberDuplicates.isEmpty {
                            sameMemberCard
                        }

                        if eligibleDocs.count > 1 || (!outcome.isPureSuccess && !eligibleDocs.isEmpty) {
                            selectionCard
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                }

                bottomBar
            }
            .background(AppTheme.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { onDone() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("saved_confirm_close")
                }
            }
            .confirmationDialog(
                "确认调整归属？",
                isPresented: Binding(
                    get: { pendingTransfer != nil },
                    set: { if !$0 { pendingTransfer = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let pendingTransfer {
                    Button("确认移到\(pendingTransfer.impact.toMemberName)") {
                        let dup = pendingTransfer.dup
                        self.pendingTransfer = nil
                        onConfirmTransfer(dup)
                    }
                    .accessibilityIdentifier("saved_dup_move_confirm")
                }
                Button("取消", role: .cancel) { pendingTransfer = nil }
            } message: {
                if let pendingTransfer {
                    Text(pendingTransfer.impact.confirmationMessage)
                }
            }
            .onAppear {
                let valid = Set(eligibleDocs.map(\.id))
                selectedDocIDs = selectedDocIDs.intersection(valid)
                if eligibleDocs.count == 1, let only = eligibleDocs.first {
                    selectedDocIDs.insert(only.id)
                }
            }
        }
    }

    @ViewBuilder
    private var headerBlock: some View {
        if outcome.isPureSuccess {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(AppTheme.primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headlineText)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ZStack {
                Circle()
                    .fill(headerTint.opacity(0.12))
                    .frame(width: 64, height: 64)
                Image(systemName: headerIcon)
                    .font(.system(size: 34))
                    .foregroundStyle(headerTint)
            }
            .padding(.top, 10)

            VStack(spacing: 6) {
                Text(headlineText)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.ink)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
        }
    }

    private var pureSuccessThumbnails: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(savedDocs.enumerated()), id: \.element.id) { idx, doc in
                    Button {
                        onPreviewDoc(idx)
                    } label: {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 92, height: 108)
                            .overlay(alignment: .bottom) {
                                Text(DocumentDisplayNaming.title(for: doc))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(1)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity)
                                    .background(AppTheme.surface)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.line.opacity(0.5)))
                            .frame(width: 96, height: 112)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看原件：\(DocumentDisplayNaming.title(for: doc))")
                    .accessibilityIdentifier("saved_confirm_thumb_\(idx)")
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("勾选要一起添加到就诊的文件")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondary)
            ForEach(Array(eligibleDocs.enumerated()), id: \.element.id) { idx, doc in
                let docID = doc.id
                let selected = selectedDocIDs.contains(docID)
                HStack(spacing: 8) {
                    Button {
                        if selected { selectedDocIDs.remove(docID) } else { selectedDocIDs.insert(docID) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(DocumentDisplayNaming.title(for: doc))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink).lineLimit(1)
                                Text("\(doc.documentDate?.medicalDateString ?? "日期待补") · \(doc.hospital?.nilIfEmpty ?? "医院未填")")
                                    .font(.caption2).foregroundStyle(AppTheme.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved_attach_select_\(docID.uuidString)")
                    .accessibilityAddTraits(selected ? .isSelected : [])

                    if let origIdx = savedDocs.firstIndex(where: { $0.id == docID }) {
                        Button("预览") { onPreviewDoc(origIdx) }
                            .font(.caption)
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityIdentifier("saved_attach_preview_\(idx)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var bottomBar: some View {
        let selectedOrAllReviewIDs: [UUID] = {
            if effectiveSelectedIDs.isEmpty { return eligibleDocs.map(\.id) }
            return effectiveSelectedIDs
        }()
        return VStack(spacing: 8) {
            if let onReview, !eligibleDocs.isEmpty {
                Button {
                    guard !selectedOrAllReviewIDs.isEmpty else { return }
                    onReview(selectedOrAllReviewIDs)
                } label: {
                    Text(selectedOrAllReviewIDs.count > 1 ? "核对并整理（\(selectedOrAllReviewIDs.count) 份）" : "核对并整理")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(AppTheme.onPrimary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("saved_confirm_review")

                if effectiveSelectedIDs.isEmpty {
                    Text(Self.hasKnownConflict(eligibleDocs) ? "可能来自不同就诊，请勾选要一起添加的文件；核对并整理仍可逐张处理" : "请先勾选要添加到就诊的文件，或直接点上方核对并整理")
                        .font(.caption2)
                        .foregroundStyle(Self.hasKnownConflict(eligibleDocs) ? Color.orange : AppTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(Self.hasKnownConflict(eligibleDocs) ? "saved_attach_conflict_hint" : "saved_attach_selection_hint")
                }

                HStack(spacing: 10) {
                    let attachIDs = effectiveSelectedIDs
                    Button {
                        guard !attachIDs.isEmpty else { return }
                        onAttachToEncounter(attachIDs)
                    } label: {
                        Text(attachIDs.count > 1 ? "添加到就诊（\(attachIDs.count) 份）" : "添加到就诊")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .padding(.horizontal, 8)
                            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.primary.opacity(attachIDs.isEmpty ? 0.15 : 0.35)))
                            .foregroundStyle(attachIDs.isEmpty ? AppTheme.secondary : AppTheme.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(attachIDs.isEmpty)
                    .accessibilityIdentifier("saved_attach_encounter")

                    Button(outcome.isPureSuccess ? "稍后整理" : "完成", action: onDone)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.secondary)
                        .frame(minHeight: 42)
                        .padding(.horizontal, 10)
                        .accessibilityIdentifier("saved_confirm_done")
                }
            } else if !eligibleDocs.isEmpty {
                let ids = effectiveSelectedIDs
                if ids.isEmpty {
                    Text(Self.hasKnownConflict(eligibleDocs) ? "可能来自不同就诊，请勾选要一起添加的文件" : "请先勾选要添加的文件")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Self.hasKnownConflict(eligibleDocs) ? Color.orange : AppTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(Self.hasKnownConflict(eligibleDocs) ? "saved_attach_conflict_hint" : "saved_attach_selection_hint")
                }
                Button {
                    guard !ids.isEmpty else { return }
                    onAttachToEncounter(ids)
                } label: {
                    Text(ids.count > 1 ? "添加到就诊（\(ids.count) 份）" : "添加到就诊")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(ids.isEmpty ? AppTheme.line.opacity(0.45) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(ids.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                }
                .buttonStyle(.plain)
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("saved_attach_encounter")

                Button(outcome.isPureSuccess ? "稍后整理" : "完成", action: onDone)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondary)
                    .frame(minHeight: 36)
                    .accessibilityIdentifier("saved_confirm_done")
            } else {
                Button(outcome.isPureSuccess ? "稍后整理" : "完成", action: onDone)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .accessibilityIdentifier("saved_confirm_done")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }

    private var failuresCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(outcome.failures.enumerated()), id: \.offset) { _, failure in
                Label("\(failure.itemLabel)：\(failure.reason)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hint = outcome.retryHint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
            }
            if let source = outcome.retrySource {
                Button {
                    onRetry(source)
                } label: {
                    Text(source == .photos ? "重新选择照片" : (source == .scanner ? "重新扫描" : "重新选择文件"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AppTheme.primarySoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("saved_retry_failed")
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var crossMemberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(outcome.crossMemberDuplicates.enumerated()), id: \.offset) { idx, dup in
                VStack(alignment: .leading, spacing: 8) {
                    Label("这份文件已存在于「\(dup.ownerName)」的档案，本次未存到\(memberName)", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            onOpenDuplicate(dup)
                        } label: {
                            Text("查看已有原件")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(AppTheme.primarySoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved_dup_open_owner_\(idx)")

                        Menu {
                            Button {
                                if let impact = onPrepareTransfer(dup) {
                                    pendingTransfer = (dup, impact)
                                }
                            } label: {
                                Label("从「\(dup.ownerName)」移到「\(memberName)」…", systemImage: "arrow.left.arrow.right")
                            }
                            .accessibilityIdentifier("saved_dup_move_\(idx)")
                        } label: {
                            Text("纠正归属…")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(AppTheme.bg, in: Capsule())
                        }
                        .accessibilityIdentifier("saved_dup_correct_menu_\(idx)")
                    }
                }
                if idx < outcome.crossMemberDuplicates.count - 1 {
                    Divider()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var sameMemberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(outcome.sameMemberDuplicates.enumerated()), id: \.offset) { idx, dup in
                HStack {
                    Label("\(dup.fileName) 已在「\(dup.ownerName)」的档案中", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.ink)
                    Spacer()
                    Button("打开已有原件") {
                        onOpenDuplicate(dup)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.primary)
                    .accessibilityIdentifier("saved_dup_open_same_\(idx)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

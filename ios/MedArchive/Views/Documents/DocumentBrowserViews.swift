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

/// 保存即刻确认弹窗：原件落库后立即给出确定反馈，可随时完成退出；拼接、重复归属与读取/落盘失败逐项如实交代
struct SavedFilesConfirmationSheet: View {
    let memberName: String
    let savedDocs: [MedicalDocument]
    let outcome: ImportOutcomeSummary
    let onDone: () -> Void
    let onViewOriginals: () -> Void
    let onReview: () -> Void
    let onOpenDuplicate: (DuplicateDocumentInfo) -> Void
    let onPrepareTransfer: (DuplicateDocumentInfo) -> DuplicateTransferImpact?
    let onConfirmTransfer: (DuplicateDocumentInfo) -> Void
    let onRetry: (ImportRetrySource) -> Void

    @State private var pendingTransfer: (dup: DuplicateDocumentInfo, impact: DuplicateTransferImpact)?

    private var hasSaved: Bool { !savedDocs.isEmpty }
    private var headerIcon: String {
        if outcome.needsAttention { return "exclamationmark.circle.fill" }
        if outcome.isPureSuccess { return "checkmark.circle.fill" }
        return "doc.on.doc.fill"
    }
    private var headerTint: Color {
        if outcome.needsAttention { return .orange }
        if outcome.isPureSuccess { return AppTheme.primary }
        return AppTheme.primary
    }
    private var subtitle: String {
        if outcome.isPureSuccess {
            return "原件已存好，可随时退出；稍后在首页「最近保存」查看。"
        }
        if outcome.needsAttention {
            return hasSaved ? "已存好的文件已在档案中；请先处理下方未保存或归属冲突的项目。" : "请核对下方需要处理的项目。"
        }
        return "相同内容的原件全库只存一份，可直接打开已有原件。"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ScrollView {
                    VStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(headerTint.opacity(0.12))
                                .frame(width: 68, height: 68)
                            Image(systemName: headerIcon)
                                .font(.system(size: 38))
                                .foregroundStyle(headerTint)
                        }
                        .padding(.top, 8)

                        VStack(spacing: 8) {
                            Text(outcome.headline(memberName: memberName))
                                .font(.title3.weight(.bold))
                                .foregroundStyle(AppTheme.ink)
                                .multilineTextAlignment(.center)
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }

                        if !outcome.failures.isEmpty {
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

                        if !outcome.crossMemberDuplicates.isEmpty {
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

                        if !outcome.sameMemberDuplicates.isEmpty {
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
                    .padding(.horizontal, 24)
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

                VStack(spacing: 12) {
                    Button(action: onDone) {
                        Text("完成")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved_confirm_done")

                    if hasSaved {
                        HStack(spacing: 12) {
                            Button(action: onViewOriginals) {
                                Label("查看原件", systemImage: "doc.text.magnifyingglass")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.5)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("saved_confirm_view")

                            Button(action: onReview) {
                                Label("核对指标", systemImage: "checklist")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("saved_confirm_review")
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .background(AppTheme.bg)
        }
    }
}

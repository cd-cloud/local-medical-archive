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

                Text(doc.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(1)

                Text(metaLine)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)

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

/// 保存即刻确认弹窗：原件落库后立即给出确定反馈，可随时完成退出，OCR 在后台继续
struct SavedFilesConfirmationSheet: View {
    let memberName: String
    let savedDocs: [MedicalDocument]
    let duplicateCount: Int
    let failedCount: Int
    let onDone: () -> Void
    let onViewOriginals: () -> Void
    let onReview: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 12)
                ZStack {
                    Circle()
                        .fill(AppTheme.primarySoft)
                        .frame(width: 76, height: 76)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(AppTheme.primary)
                }

                VStack(spacing: 8) {
                    Text("已保存到\(memberName)的档案 · \(savedDocs.count) 份")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                        .multilineTextAlignment(.center)
                    Text("原件已存好，可随时退出；稍后在首页「最近保存」查看。")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }

                if duplicateCount > 0 || failedCount > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        if duplicateCount > 0 {
                            Label("\(duplicateCount) 份相同内容原件已存在，已自动跳过", systemImage: "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        if failedCount > 0 {
                            Label("\(failedCount) 份未能保存，请检查手机存储空间，或确认文件已下载到本机后重试", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 24)
                }

                Spacer(minLength: 4)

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
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .background(AppTheme.bg)
        }
    }
}

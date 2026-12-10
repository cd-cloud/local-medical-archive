import SwiftData
import SwiftUI

/// 已归档单据的全屏原件查看器：左右滑动切换同批单据、按原文件名一键分享给医生/家人，
/// 右上角「核对 / 编辑」按需进入结构化表单，不再让只想看原图的用户先穿过编辑页。
struct DocumentViewerSheet: View {
    let docs: [MedicalDocument]
    let initialIndex: Int
    var onEdit: ((MedicalDocument) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var shareURL: URL?
    @State private var shareTempDir: URL?
    @State private var shareTask: Task<Void, Never>?
    @State private var showMetaEdit = false

    init(docs: [MedicalDocument], initialIndex: Int = 0, onEdit: ((MedicalDocument) -> Void)? = nil) {
        self.docs = docs
        self.initialIndex = initialIndex
        self.onEdit = onEdit
        _index = State(initialValue: min(max(0, initialIndex), max(0, docs.count - 1)))
    }

    private var currentDoc: MedicalDocument? {
        docs.indices.contains(index) ? docs[index] : docs.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if docs.count > 1 {
                    Text("第 \(index + 1) / \(docs.count) 份 · 左右滑动切换")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.vertical, 6)
                }
                TabView(selection: $index) {
                    ForEach(Array(docs.enumerated()), id: \.element.id) { idx, doc in
                        DocumentOriginalPage(doc: doc)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .navigationTitle(currentDoc?.title ?? "单据原件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let doc = currentDoc {
                        Button {
                            prepareShare(for: doc)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("分享原件")
                        .accessibilityIdentifier("share_original_doc")

                        Menu {
                            Button {
                                showMetaEdit = true
                            } label: {
                                Label("修改单据日期 / 医院 / 类型", systemImage: "calendar.badge.clock")
                            }
                            if let onEdit {
                                Button {
                                    onEdit(doc)
                                    dismiss()
                                } label: {
                                    Label("核对识别内容（指标 / 费用等）", systemImage: "checklist")
                                }
                            }
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .accessibilityLabel("核对或编辑")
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
            .sheet(isPresented: $showMetaEdit) {
                if let doc = currentDoc {
                    DocumentMetaEditSheet(doc: doc) { showMetaEdit = false }
                }
            }
            .onDisappear {
                shareTask?.cancel()
                shareTask = nil
                cleanupShareTempFile()
            }
        }
    }

    /// 复制到独立临时子目录并恢复可读原文件名，避免把 `<sha256>.jpg` 直接发给医生或微信好友；
    /// 分享面板关闭后立即删除临时明文副本；若复制期间查看器已关闭则直接丢弃并清理，不弹过期面板。
    private func prepareShare(for doc: MedicalDocument) {
        shareTask?.cancel()
        cleanupShareTempFile()
        let stored = doc.storedFileName
        let ext = (stored as NSString).pathExtension
        let base = (doc.originalFileName as NSString).deletingPathExtension.isEmpty
            ? doc.title
            : (doc.originalFileName as NSString).deletingPathExtension
        let safeBase = base.replacingOccurrences(of: "/", with: "_")
        let fileName = ext.isEmpty ? safeBase : "\(safeBase).\(ext)"
        shareTask = Task { @MainActor in
            let copied = await Task.detached(priority: .userInitiated) { () -> (fileURL: URL, directory: URL)? in
                guard let data = DocumentStore().data(for: stored) else { return nil }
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
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var hospital: String
    @State private var kind: DocumentKind
    @State private var saved = false

    init(doc: MedicalDocument, onDone: @escaping () -> Void) {
        self.doc = doc
        self.onDone = onDone
        _hasDate = State(initialValue: doc.documentDate != nil)
        _date = State(initialValue: doc.documentDate ?? Date())
        _hospital = State(initialValue: doc.hospital ?? "")
        _kind = State(initialValue: doc.kind ?? .other)
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section {
                    Toggle("已知单据日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("单据日期", selection: $date, displayedComponents: .date)
                    }
                    TextField("医院或机构名称", text: $hospital)
                    Picker("单据类型", selection: $kind) {
                        ForEach(DocumentKind.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("仅修改这一张单据；从这张单据提取且未单独改过日期的指标和费用会一并同步。")
                }
            }
            .appListBackground()
            .navigationTitle("修改单据信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !saved else { return }
                        let ok = Persistence.perform(context) {
                            try ArchiveRepository(context: context).updateDocumentMetadata(
                                doc, date: hasDate ? date : nil, hospital: hospital, kind: kind
                            )
                        }
                        if ok {
                            saved = true
                            state.toastMessage = "单据信息已更新"
                            onDone()
                        }
                    }
                    .disabled(saved)
                    .accessibilityIdentifier("save_doc_meta_button")
                }
            }
            .toast($state.toastMessage)
        }
    }
}

private struct DocumentOriginalPage: View {
    let doc: MedicalDocument
    @State private var data: Data?
    @State private var loaded = false

    var body: some View {
        Group {
            if loaded {
                DocumentPreview(data: data, mimeType: doc.mimeType)
            } else {
                ProgressView("正在加载原件…")
            }
        }
        .padding(12)
        .task(id: doc.id) {
            let stored = doc.storedFileName
            let loadedData = await Task.detached(priority: .userInitiated) {
                DocumentStore().data(for: stored)
            }.value
            guard !Task.isCancelled else { return }
            data = loadedData
            loaded = true
        }
    }
}

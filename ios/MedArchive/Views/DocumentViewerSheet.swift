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

                        if let onEdit {
                            Button {
                                let target = doc
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    onEdit(target)
                                }
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .accessibilityLabel("核对或编辑")
                            .accessibilityIdentifier("edit_from_viewer")
                        }
                    }
                }
            }
            .sheet(item: $shareURL) { url in
                ShareSheet(items: [url])
            }
        }
    }

    /// 复制到临时目录并恢复可读原文件名，避免把 `<sha256>.jpg` 直接发给医生或微信好友
    private func prepareShare(for doc: MedicalDocument) {
        let stored = doc.storedFileName
        let ext = (stored as NSString).pathExtension
        let base = (doc.originalFileName as NSString).deletingPathExtension.isEmpty
            ? doc.title
            : (doc.originalFileName as NSString).deletingPathExtension
        let safeBase = base.replacingOccurrences(of: "/", with: "_")
        let fileName = ext.isEmpty ? safeBase : "\(safeBase).\(ext)"
        Task { @MainActor in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            let copied = await Task.detached(priority: .userInitiated) { () -> Bool in
                guard let data = DocumentStore().data(for: stored) else { return false }
                try? FileManager.default.removeItem(at: tmp)
                do {
                    try data.write(to: tmp, options: [.atomic, .completeFileProtection])
                    return true
                } catch {
                    return false
                }
            }.value
            if copied {
                shareURL = tmp
            }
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

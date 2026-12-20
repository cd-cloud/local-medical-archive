import SwiftData
import SwiftUI

/// 单据自定义命名/备注弹窗：只修改 `title` 显示名（随备份保留），不改动原件物理文件名；留空恢复自动默认名。
struct DocumentRenameSheet: View {
    let doc: MedicalDocument
    let onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var name: String
    @State private var saved = false
    @State private var errorText: String?
    @State private var originalData: Data?
    @State private var showFullOriginal = false

    private let initialDisplayTitle: String

    init(doc: MedicalDocument, onDone: @escaping () -> Void) {
        self.doc = doc
        self.onDone = onDone
        let display = DocumentDisplayNaming.title(for: doc)
        self.initialDisplayTitle = display
        _name = State(initialValue: display)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isUnchanged: Bool {
        trimmedName == initialDisplayTitle
    }

    private var exceedsLimit: Bool {
        trimmedName.count > 60
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Group {
                            if let originalData {
                                DocumentPreview(
                                    data: originalData, mimeType: doc.mimeType, pagedPDF: true,
                                    cacheKey: "\(doc.id.uuidString)-\(doc.storedFileName)-rename"
                                )
                            } else {
                                ZStack {
                                    AppTheme.surface
                                    ProgressView("正在加载原图…")
                                }
                            }
                        }
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityIdentifier("rename_original_preview")

                        HStack {
                            Text("对照原图起名，一眼看懂这张是什么")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                            Spacer()
                            Button {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                showFullOriginal = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption2.weight(.semibold))
                                    Text("放大看原图")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityIdentifier("rename_zoom_original")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))

                Section {
                    TextField("单据名称（如：查血传染四项）", text: $name)
                        .submitLabel(.done)
                        .onSubmit { save() }
                        .accessibilityIdentifier("document_rename_input")
                    if exceedsLimit {
                        Text("名称最长 60 字，当前 \(trimmedName.count) 字，请删减后保存")
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("document_rename_limit_hint")
                    } else if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("document_rename_error")
                    }
                } footer: {
                    Text("只改显示名称，不改原件文件，可随备份保留和搜索；留空恢复默认（最长 60 字）。")
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("重命名单据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onDone)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                        .disabled(saved || isUnchanged || exceedsLimit)
                        .accessibilityIdentifier("save_document_rename")
                }
                KeyboardBarToolbar.dismissItem()
            }
            .task(id: doc.storedFileName) {
                let fileName = doc.storedFileName
                originalData = await Task.detached(priority: .userInitiated) {
                    DocumentStore().data(for: fileName)
                }.value
            }
            .sheet(isPresented: $showFullOriginal) {
                DocumentComparePreview(doc: doc, initialTab: .image)
            }
        }
    }

    private func save() {
        guard !saved, !isUnchanged, !exceedsLimit, state.guardWritableArchive() else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let ok = Persistence.update(context) {
            try ArchiveRepository(context: context).renameDocument(doc, customTitle: trimmedName)
        }
        guard ok else {
            errorText = "名称未保存，请确认不超过 60 字后重试"
            return
        }
        saved = true
        state.toastMessage = trimmedName.isEmpty ? "已恢复默认名称" : "已命名为「\(trimmedName)」"
        onDone()
    }
}

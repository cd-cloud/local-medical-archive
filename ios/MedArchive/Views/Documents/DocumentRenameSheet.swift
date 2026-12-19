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
                    Text("名称显示在就诊文件列表、阅读器和搜索结果中，并随备份保留；不会改动原件文件名。留空保存可恢复默认名称（最长 60 字）。")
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
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button("收起键盘") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .accessibilityIdentifier("keyboard_dismiss_done")
                    }
                }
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

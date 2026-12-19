import SwiftData
import SwiftUI

/// 单据类型菜单内容：按当前就诊类型精简顶层常用项，低频类型收进「更多单据类型」子菜单，当前选中项始终可见。
struct DocumentKindMenuContent: View {
    let encounterKind: EncounterKind?
    let current: DocumentKind?
    let showCheckmark: Bool
    let onSelect: (DocumentKind) -> Void

    var body: some View {
        ForEach(DocumentKindMenuOptions.primaryKinds(encounterKind: encounterKind, current: current)) { kind in
            optionButton(kind)
        }
        let more = DocumentKindMenuOptions.moreKinds(encounterKind: encounterKind, current: current)
        if !more.isEmpty {
            Menu {
                ForEach(more) { kind in
                    optionButton(kind)
                }
            } label: {
                Label("更多单据类型", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("doc_kind_more_menu")
        }
    }

    private func optionButton(_ kind: DocumentKind) -> some View {
        Button {
            onSelect(kind)
        } label: {
            Label(kind.label, systemImage: (showCheckmark && current == kind) ? "checkmark" : kind.iconName)
        }
        .accessibilityIdentifier("doc_kind_option_\(kind.rawValue)")
    }
}

/// 单据类型小标签：点按直接弹出类型菜单修改，无需层层进入编辑页
struct DocumentKindPickerBadge: View {
    let doc: MedicalDocument
    var tint: Color = AppTheme.secondary
    var onChanged: ((DocumentKind) -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    private var isUnclassified: Bool { doc.kind == nil }

    var body: some View {
        Menu {
            DocumentKindMenuContent(
                encounterKind: doc.encounter?.kind,
                current: doc.kind,
                showCheckmark: true,
                onSelect: apply
            )
        } label: {
            HStack(spacing: 3) {
                Text(doc.kind?.label ?? "未分类")
                    .font(.caption2.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(tint.opacity(isUnclassified ? 0.45 : 0), style: StrokeStyle(lineWidth: 0.8, dash: isUnclassified ? [2, 2] : []))
            )
            .foregroundStyle(tint)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("单据类型：\(doc.kind?.label ?? "未分类")，点按修改")
        .accessibilityIdentifier("doc_kind_badge_\(doc.id.uuidString)")
    }

    private func apply(_ kind: DocumentKind) {
        guard doc.kind != kind, state.guardWritableArchive() else { return }
        if Persistence.update(context, {
            try ArchiveRepository(context: context).updateDocumentMetadata(
                doc, date: doc.documentDate, hospital: doc.hospital, kind: kind
            )
        }) {
            state.toastMessage = "已设为「\(kind.label)」"
            onChanged?(kind)
        }
    }
}

/// 点看病详情页顶部的类型汇总小标签（如「未分类 2」）后弹出：可一键全部设为某类，也可逐张修改
struct DocumentKindBatchSheet: View {
    let title: String
    let docs: [MedicalDocument]
    var tintFor: (DocumentKind?) -> Color
    var encounterKind: EncounterKind? = nil
    let onClose: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    var body: some View {
        NavigationStack {
            List {
                if docs.count > 1 {
                    Section {
                        Menu {
                            DocumentKindMenuContent(
                                encounterKind: encounterKind,
                                current: nil,
                                showCheckmark: false,
                                onSelect: applyToAll
                            )
                        } label: {
                            HStack {
                                Text("全部设为…")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.primary)
                            }
                        }
                        .accessibilityIdentifier("batch_set_doc_kind_menu")
                    }
                }

                Section("逐张选择（点右侧标签修改）") {
                    ForEach(docs, id: \.id) { doc in
                        HStack(spacing: 10) {
                            DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                .frame(width: 36, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Text(doc.title)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            DocumentKindPickerBadge(doc: doc, tint: tintFor(doc.kind))
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .appListBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onClose)
                }
            }
        }
    }

    private func applyToAll(_ kind: DocumentKind) {
        guard state.guardWritableArchive() else { return }
        let repo = ArchiveRepository(context: context)
        if Persistence.update(context, {
            for doc in docs where doc.kind != kind {
                try repo.updateDocumentMetadata(doc, date: doc.documentDate, hospital: doc.hospital, kind: kind)
            }
        }) {
            state.toastMessage = "已将 \(docs.count) 份单据设为「\(kind.label)」"
            onClose()
        }
    }
}

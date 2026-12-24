import SwiftData
import SwiftUI

/// 单据类型底部选择页：常用类型在前，「更多单据类型」在同页内展开/收起（不再弹气泡菜单与嵌套二级子菜单），当前选中项高亮打勾。
struct DocumentKindOptionSheetContent: View {
    let title: String
    let encounterKind: EncounterKind?
    let current: DocumentKind?
    let onSelect: (DocumentKind) -> Void

    @State private var showMore = false

    var body: some View {
        let primary = DocumentKindMenuOptions.primaryKinds(encounterKind: encounterKind, current: current)
        let more = DocumentKindMenuOptions.moreKinds(encounterKind: encounterKind, current: current)

        var rows = primary.map { kind in
            OptionListItem(
                id: kind.rawValue, title: kind.label,
                icon: kind.iconName,
                isSelected: current == kind,
                accessibilityID: "doc_kind_option_\(kind.rawValue)",
                action: { onSelect(kind) }
            )
        }
        if !more.isEmpty {
            rows.append(OptionListItem(
                id: "more-toggle",
                title: showMore ? "收起更多类型" : "更多单据类型",
                icon: showMore ? "chevron.up.circle" : "ellipsis.circle",
                isSelected: false,
                accessibilityID: "doc_kind_more_menu",
                closesSheet: false,
                action: { self.showMore.toggle() }
            ))
            if showMore {
                rows += more.map { kind in
                    OptionListItem(
                        id: "more-\(kind.rawValue)", title: kind.label,
                        icon: kind.iconName,
                        isSelected: current == kind,
                        accessibilityID: "doc_kind_option_\(kind.rawValue)",
                        action: { onSelect(kind) }
                    )
                }
            }
        }
        return OptionListSheet(title: title, sections: [OptionListSection(id: "kinds", header: nil, items: rows)], initialLarge: true)
    }
}

/// 单据类型小标签：点按弹出底部列表修改类型，不弹气泡菜单，无需进入编辑页
struct DocumentKindPickerBadge: View {
    let doc: MedicalDocument
    var tint: Color = AppTheme.secondary
    var onChanged: ((DocumentKind) -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var showKindSheet = false

    private var isUnclassified: Bool { doc.kind == nil }

    var body: some View {
        Button {
            showKindSheet = true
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
        .buttonStyle(.plain)
        .accessibilityLabel("单据类型：\(doc.kind?.label ?? "未分类")，点按修改")
        .accessibilityIdentifier("doc_kind_badge_\(doc.id.uuidString)")
        .sheet(isPresented: $showKindSheet) {
            DocumentKindOptionSheetContent(
                title: "单据类型",
                encounterKind: doc.encounter?.kind,
                current: doc.kind,
                onSelect: apply
            )
        }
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
    @State private var showBatchKindSheet = false

    var body: some View {
        NavigationStack {
            List {
                if docs.count > 1 {
                    Section {
                        Button {
                            showBatchKindSheet = true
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
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
            .sheet(isPresented: $showBatchKindSheet) {
                DocumentKindOptionSheetContent(
                    title: "全部设为",
                    encounterKind: encounterKind,
                    current: nil,
                    onSelect: applyToAll
                )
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

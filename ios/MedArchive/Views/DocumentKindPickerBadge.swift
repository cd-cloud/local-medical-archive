import SwiftData
import SwiftUI

/// 单据类型底部选择页：常用类型在前，「更多单据类型」在同页内展开/收起（不再弹气泡菜单与嵌套二级子菜单），当前选中项高亮打勾。
struct DocumentKindOptionSheetContent: View {
    let title: String
    let encounterKind: EncounterKind?
    let current: DocumentKind?
    let onSelect: (DocumentKind) -> Void
    var closeOverride: (() -> Void)? = nil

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
        return OptionListSheet(title: title, sections: [OptionListSection(id: "kinds", header: nil, items: rows)], initialLarge: true, closeOverride: closeOverride)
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

    private enum KindTarget: Equatable {
        case all
        case doc(UUID)
    }

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var kindTarget: KindTarget? = nil

    var body: some View {
        Group {
            if let kindTarget {
                kindSubpage(kindTarget)
            } else {
                batchList
            }
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private var batchList: some View {
        NavigationStack {
            List {
                if docs.count > 1 {
                    Section {
                        Button {
                            kindTarget = .all
                        } label: {
                            HStack {
                                Text("全部设为…")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("batch_set_doc_kind_menu")
                    }
                }

                Section("逐张选择") {
                    ForEach(docs, id: \.id) { doc in
                        Button {
                            kindTarget = .doc(doc.id)
                        } label: {
                            HStack(spacing: 10) {
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 36, height: 46)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Text(doc.title)
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                Text(doc.kind?.label ?? "未分类")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(tintFor(doc.kind))
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("batch_doc_kind_row_\(doc.id.uuidString)")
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

    private func kindSubpage(_ target: KindTarget) -> some View {
        let currentKind: DocumentKind?
        switch target {
        case .all:
            currentKind = nil
        case .doc(let id):
            currentKind = docs.first(where: { $0.id == id })?.kind ?? nil
        }
        return NavigationStack {
            KindOptionsPlainList(
                encounterKind: encounterKind,
                current: currentKind,
                onSelect: { kind in select(kind, for: target) }
            )
            .appListBackground()
            .navigationTitle(target == .all ? "全部设为" : "单据类型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { kindTarget = nil }
                }
            }
        }
    }

    private func select(_ kind: DocumentKind, for target: KindTarget) {
        switch target {
        case .all:
            applyToAll(kind)
        case .doc(let id):
            kindTarget = nil
            guard let doc = docs.first(where: { $0.id == id }), doc.modelContext != nil, doc.kind != kind,
                  state.guardWritableArchive() else { return }
            if Persistence.update(context, {
                try ArchiveRepository(context: context).updateDocumentMetadata(
                    doc, date: doc.documentDate, hospital: doc.hospital, kind: kind
                )
            }) {
                state.toastMessage = "已设为「\(kind.label)」"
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

/// 批量类型页内嵌子页专用纯列表：不带 NavigationStack / presentationDetents，绝不内层套栈。
private struct KindOptionsPlainList: View {
    let encounterKind: EncounterKind?
    let current: DocumentKind?
    let onSelect: (DocumentKind) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showMore = false

    var body: some View {
        let primary = DocumentKindMenuOptions.primaryKinds(encounterKind: encounterKind, current: current)
        let more = DocumentKindMenuOptions.moreKinds(encounterKind: encounterKind, current: current)
        return List {
            Section {
                ForEach(primary) { kind in
                    kindRow(kind)
                }
                if !more.isEmpty {
                    Button {
                        showMore.toggle()
                    } label: {
                        rowLabel(
                            title: showMore ? "收起更多类型" : "更多单据类型",
                            icon: showMore ? "chevron.up.circle" : "ellipsis.circle",
                            isSelected: false
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showMore ? "收起更多类型" : "更多单据类型")
                    .accessibilityIdentifier("doc_kind_more_menu")

                    if showMore {
                        ForEach(more) { kind in
                            kindRow(kind)
                        }
                    }
                }
            }
        }
    }

    private func kindRow(_ kind: DocumentKind) -> some View {
        Button {
            onSelect(kind)
        } label: {
            rowLabel(title: kind.label, icon: kind.iconName, isSelected: current == kind)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.label)
        .accessibilityIdentifier("doc_kind_option_\(kind.rawValue)")
    }

    private func rowLabel(title: String, icon: String?, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(isSelected ? AppTheme.primary : AppTheme.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 4 : 2)
            Spacer(minLength: 8)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.primary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

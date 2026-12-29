import SwiftData
import SwiftUI

/// 「就医事项」路由页：按 ID 查存活事项，删除后自动落到空态视图，避免读取已删除模型属性。
struct CollectionRouteView: View {
    let collectionID: UUID
    @Query private var matches: [CareCollection]

    init(collectionID: UUID) {
        self.collectionID = collectionID
        _matches = Query(filter: #Predicate<CareCollection> { $0.id == collectionID })
    }

    var body: some View {
        if let coll = matches.first, !coll.isDeleted {
            CollectionDetailView(collection: coll)
        } else {
            ContentUnavailableView("该事项已解散", systemImage: "folder", description: Text("里面的就诊与单据已保留在原位置"))
        }
    }
}

/// 首页「按事项」列表内容：进行中在前、已完成在后，各自按最近更新排序。
struct CollectionListContent: View {
    let collections: [CareCollection]

    private var ordered: [CareCollection] {
        collections.filter { !$0.isDeleted }.sorted { lhs, rhs in
            if lhs.isDone != rhs.isDone { return !lhs.isDone }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if ordered.isEmpty {
                Label("暂无就医事项", systemImage: "folder")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appCardBackground(cornerRadius: 14)
            } else {
                ForEach(ordered, id: \.id) { coll in
                    NavigationLink(value: RecordsDestination.collection(coll.id)) {
                        card(coll)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection_card_\(coll.id.uuidString)")
                }
            }
        }
    }

    private func card(_ coll: CareCollection) -> some View {
        let summary = coll.summaryInfo
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(coll.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(summary.statusLabel)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                if summary.encounterCount == 0 {
                    Text("0 次就诊")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                } else {
                    HStack(spacing: 6) {
                        Text(summary.dateRangeText)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        Text("· \(summary.encounterCount) 次就诊 · \(summary.documentCount) 份单据")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                if let note = coll.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardBackground(cornerRadius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct CollectionDetailView: View {
    let collection: CareCollection

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @State private var showEdit = false
    @State private var showLinkPicker = false
    @State private var showNewEncounter = false
    @State private var showShareFiles = false
    @State private var showDeleteAlert = false
    @State private var actionError: String?

    private var liveEncounters: [Encounter] { collection.orderedLiveEncounters }

    var body: some View {
        Group {
            if collection.isDeleted || collection.modelContext == nil {
                ContentUnavailableView("该事项已解散", systemImage: "folder")
            } else {
                detailList
            }
        }
        .background(AppTheme.bg)
        .navigationTitle(collection.isDeleted ? "就医事项" : collection.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("编辑事项") { showEdit = true }
                    .accessibilityIdentifier("collection_edit_button")
            }
        }
        .sheet(isPresented: $showEdit) {
            if let member = collection.member {
                CollectionEditSheet(member: member, existing: collection, onDone: { showEdit = false })
            }
        }
        .sheet(isPresented: $showLinkPicker) {
            CollectionLinkEncountersSheet(collection: collection, onDone: { showLinkPicker = false })
        }
        .sheet(isPresented: $showNewEncounter) {
            if let member = collection.member {
                EncounterEditSheet(
                    member: member,
                    submitTitle: "保存并加入事项",
                    defaultCollectionID: collection.id,
                    onSavedEncounter: { enc in
                        AttachmentActions.openEncounter(
                            enc.id, memberID: member.id, state: state,
                            dismissSheet: { showNewEncounter = false }, delay: 0.3
                        )
                    },
                    onDone: { showNewEncounter = false }
                )
            }
        }
        .sheet(isPresented: $showShareFiles) {
            CollectionDocumentsShareSheet(collection: collection)
        }
        .alert("解散这个事项？", isPresented: $showDeleteAlert) {
            Button("解散事项，保留资料", role: .destructive) { dissolveCollection() }
                .accessibilityIdentifier("collection_delete_confirm_button")
            Button("取消", role: .cancel) {}
        } message: {
            Text("只是把这几趟就诊从「\(collection.name)」这个文件夹里拿出来单独放，里面的 \(liveEncounters.count) 次就诊、单据和原件都会保留，不会删除任何资料。")
        }
    }

    private var detailList: some View {
        let summary = collection.summaryInfo
        let list = liveEncounters
        return List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(summary.statusLabel)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        Text(summary.encounterCount == 0 ? "0 次就诊" : "\(summary.dateRangeText) · \(summary.encounterCount) 次就诊 · \(summary.documentCount) 份单据")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let note = collection.note, !note.isEmpty {
                        Text(note)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)

                HStack(spacing: 10) {
                    Button {
                        guard state.guardWritableArchive() else { return }
                        showLinkPicker = true
                    } label: {
                        Label("关联已有就诊", systemImage: "checklist")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection_edit_encounters_button")

                    Button {
                        guard state.guardWritableArchive() else { return }
                        showNewEncounter = true
                    } label: {
                        Label("新建就诊加入", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(AppTheme.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection_new_encounter_button")
                }
            }

            Section {
                if list.isEmpty {
                    Text("还没有就诊")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                } else {
                    ForEach(list, id: \.id) { enc in
                        let docCount = enc.documents.filter { !$0.isDeleted }.count
                        HStack(spacing: 8) {
                            NavigationLink(value: RecordsDestination.encounter(enc.id)) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.ink)
                                            .lineLimit(1)
                                        Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.kind.label)")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .lineLimit(1)
                                        if let brief = encounterBriefText(enc) {
                                            Text(brief)
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Text("\(docCount) 份单据")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                        .accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("collection_encounter_row_\(enc.id.uuidString)")

                            Button {
                                removeEncounter(enc)
                            } label: {
                                Text("移出")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("collection_remove_enc_\(enc.id.uuidString)")
                        }
                    }
                }
            } header: {
                Text("事项内的就诊（按时间先后）")
            } footer: {
                Text("每次就诊的日期、医院和单据仍然各自独立，移出事项不会删除任何材料。")
            }

            if summary.documentCount > 0 {
                Section {
                    Button {
                        showShareFiles = true
                    } label: {
                        HStack(spacing: 8) {
                            Label("选择文件分享（共 \(summary.documentCount) 份）", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection_share_files_entry")
                }
            }

            Section {
                Button(collection.isDone ? "重新标为进行中" : "标为已完成") {
                    toggleDone()
                }
                .foregroundStyle(AppTheme.primary)
                .accessibilityIdentifier("collection_toggle_done_button")
            }

            Section {
                Button("解散事项（不删除就诊）", role: .destructive) {
                    showDeleteAlert = true
                }
                .accessibilityIdentifier("collection_delete_button")
            }
        }
        .appListBackground()
    }

    private func encounterBriefText(_ enc: Encounter) -> String? {
        if let items = enc.examItemsText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return items
        }
        if let diag = enc.diagnosisText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return diag.medicalDiagnosisDisplay
        }
        return nil
    }

    private func removeEncounter(_ enc: Encounter) {
        let repo = ArchiveRepository(context: context)
        do {
            try repo.removeEncounterFromCollection(enc, from: collection)
            state.toastMessage = "已移出事项，就诊与单据仍保留"
        } catch {
            actionError = error.localizedDescription
            state.toastMessage = actionError
        }
    }

    private func toggleDone() {
        let repo = ArchiveRepository(context: context)
        do {
            try repo.setCollectionDone(collection, isDone: !collection.isDone)
            state.toastMessage = collection.isDone ? "已标为已完成" : "已重新标为进行中"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func dissolveCollection() {
        let repo = ArchiveRepository(context: context)
        do {
            try repo.deleteCollection(collection)
            state.toastMessage = "已解散事项，全部就诊与单据均已保留"
            dismiss()
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

/// 新建 / 编辑事项外壳：自带 NavigationStack，供首页与事项详情单层弹窗使用。
struct CollectionEditSheet: View {
    let member: FamilyMember
    let existing: CareCollection?
    let initialName: String
    let onCreated: ((CareCollection) -> Void)?
    let onDone: () -> Void

    init(member: FamilyMember, existing: CareCollection? = nil, initialName: String = "", onCreated: ((CareCollection) -> Void)? = nil, onDone: @escaping () -> Void) {
        self.member = member
        self.existing = existing
        self.initialName = initialName
        self.onCreated = onCreated
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            CollectionEditFormContent(
                member: member,
                existing: existing,
                initialName: initialName,
                onCancel: onDone,
                onSaved: { saved in
                    if existing == nil { onCreated?(saved) }
                    onDone()
                }
            )
        }
    }
}

/// 新建 / 编辑事项可内嵌表单内容（不自带 NavigationStack）：名称必填（≤30 字）、备注可选、完成状态可切换；
/// 保存按钮在所在导航栈导航栏并支持一键收键盘，失败保留输入并展示错误。
struct CollectionEditFormContent: View {
    let member: FamilyMember
    let existing: CareCollection?
    let initialName: String
    let showsFooter: Bool
    let onCancel: () -> Void
    let onSaved: (CareCollection) -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var name: String
    @State private var note: String
    @State private var isDone: Bool
    @State private var errorText: String?

    init(
        member: FamilyMember,
        existing: CareCollection? = nil,
        initialName: String = "",
        showsFooter: Bool = true,
        onCancel: @escaping () -> Void,
        onSaved: @escaping (CareCollection) -> Void
    ) {
        self.member = member
        self.existing = existing
        self.initialName = initialName
        self.showsFooter = showsFooter
        self.onCancel = onCancel
        self.onSaved = onSaved
        _name = State(initialValue: existing?.name ?? initialName)
        _note = State(initialValue: existing?.note ?? "")
        _isDone = State(initialValue: existing?.isDone ?? false)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var exceedsLimit: Bool { trimmedName.count > ArchiveRepository.maxCollectionNameLength }
    private var canSave: Bool { !trimmedName.isEmpty && !exceedsLimit }

    var body: some View {
        Form {
            Section {
                TextField("事项名称（如：拔智齿、体检异常复查）", text: $name)
                    .submitLabel(.done)
                    .onSubmit { dismissKeyboard() }
                    .accessibilityIdentifier("collection_name_field")
                if exceedsLimit {
                    Text("名称最长 30 字，当前 \(trimmedName.count) 字，请删减后保存")
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .accessibilityIdentifier("collection_name_limit_hint")
                } else if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .accessibilityIdentifier("collection_save_error")
                }
                TextField("备注（可选，如：初诊到复查这几趟）", text: $note, axis: .vertical)
                    .lineLimit(2...4)
                    .accessibilityIdentifier("collection_note_field")
                Toggle("标为已完成", isOn: $isDone)
                    .accessibilityIdentifier("collection_is_done_toggle")
            } footer: {
                if showsFooter {
                    Text("一位家人的事项只装这位家人的就诊；每次就诊和单据各自保留，不会被合并。")
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(existing == nil ? "新建事项" : "编辑事项")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save_collection_button")
            }
            KeyboardBarToolbar.dismissItem()
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func save() {
        guard canSave, state.guardWritableArchive() else { return }
        dismissKeyboard()
        let repo = ArchiveRepository(context: context)
        do {
            if let existing {
                try repo.updateCollection(existing, name: name, note: note, isDone: isDone)
                state.toastMessage = "事项已更新"
                onSaved(existing)
            } else {
                let created = try repo.createCollection(name: name, note: note, isDone: isDone, member: member)
                state.toastMessage = "已创建事项"
                onSaved(created)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 关联已有就诊多选页：展示该成员全部就诊并预勾当前所属项；保存时原子对账本事项的集合，不碰其他事项的未勾项。
struct CollectionLinkEncountersSheet: View {
    let collection: CareCollection
    let onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allMemberEncounters: [Encounter]

    @State private var selectedIDs: Set<UUID>
    @State private var searchText = ""
    @State private var errorText: String?

    init(collection: CareCollection, onDone: @escaping () -> Void) {
        self.collection = collection
        self.onDone = onDone
        let mid: UUID = collection.member?.id ?? UUID()
        _allMemberEncounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _selectedIDs = State(initialValue: Set(collection.encounters.filter { !$0.isDeleted }.map(\.id)))
    }

    private var visibleEncounters: [Encounter] {
        let sorted = allMemberEncounters.filter { !$0.isDeleted }.sorted {
            ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt)
        }
        let tokens = searchText.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return sorted }
        return sorted.filter { enc in
            let hay = "\(enc.hospital ?? "") \(enc.department ?? "") \(enc.diagnosisText ?? "") \(enc.examItemsText ?? "") \(enc.summaryText ?? "") \(enc.kind.label) \(enc.encounterDate?.medicalDateString ?? "") \(enc.collection?.name ?? "")".lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(AppTheme.secondary)
                        TextField("按医院、科室、检查项目或日期筛选", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit { dismissKeyboard() }
                            .accessibilityIdentifier("collection_link_search")
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section {
                    if visibleEncounters.isEmpty {
                        Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "这位家人还没有就诊记录，可点「取消」后新建就诊加入" : "没有匹配的就诊，可换个关键词或清空筛选")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("collection_link_empty_hint")
                    }
                    ForEach(visibleEncounters, id: \.id) { enc in
                        let selected = selectedIDs.contains(enc.id)
                        let inOther = enc.collection != nil && enc.collection?.id != collection.id
                        Button {
                            toggle(enc.id)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.kind.label)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.ink)
                                    Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                    if inOther, let otherName = enc.collection?.name {
                                        Text("当前在「\(otherName)」事项，勾选保存后移入本事项")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.warning)
                                    }
                                    Text("\(enc.documents.filter { !$0.isDeleted }.count) 份单据")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("collection_link_row_\(enc.id.uuidString)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                } header: {
                    Text("已选 \(selectedIDs.count) 次就诊")
                        .accessibilityIdentifier("collection_link_selected_count")
                } footer: {
                    Text("保存后只有勾选的就诊属于本事项；取消勾选只会移出本事项，不会删除就诊。未勾的其他事项就诊不动。")
                }

                if let errorText {
                    Section {
                        Text(errorText).font(.caption).foregroundStyle(AppTheme.abnormal)
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("关联已有就诊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onDone)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("collection_link_save_button")
                }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
        }
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func save() {
        guard state.guardWritableArchive() else { return }
        dismissKeyboard()
        let repo = ArchiveRepository(context: context)
        do {
            let result = try repo.setCollectionMembership(collection: collection, selectedEncounterIDs: Array(selectedIDs))
            state.toastMessage = result.added + result.removed == 0 ? "事项内容未变" : "已保存事项归属（加入 \(result.added) 次，移出 \(result.removed) 次）"
            onDone()
        } catch {
            errorText = error.localizedDescription
        }
    }
}


/// 事项内跨就诊文件选择分享页：按就诊分组列出全部存活单据，默认零选中；在同一弹窗栈内切换预检内容，取消保留勾选与重试。
struct CollectionDocumentsShareSheet: View {
    let collection: CareCollection

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedIDs: Set<UUID> = []
    @State private var confirmRequest: MultiShareRequest?

    private var groups: [(enc: Encounter, docs: [MedicalDocument])] {
        guard !collection.isDeleted, collection.modelContext != nil else { return [] }
        return collection.orderedLiveEncounters.compactMap { enc in
            let docs = enc.documents.filter { !$0.isDeleted && $0.modelContext != nil }.sorted { $0.createdAt < $1.createdAt }
            return docs.isEmpty ? nil : (enc, docs)
        }
    }

    private var allDocs: [MedicalDocument] { groups.flatMap(\.docs) }
    private var selectedDocs: [MedicalDocument] { allDocs.filter { selectedIDs.contains($0.id) } }

    var body: some View {
        NavigationStack {
            Group {
                if let req = confirmRequest {
                    ShareConfirmContent(
                        request: req,
                        memberName: collection.member?.displayName ?? "当前成员",
                        onCancel: { confirmRequest = nil },
                        onShareCompleted: {
                            selectedIDs = []
                            dismiss()
                        }
                    )
                } else {
                    selectionList
                }
            }
            .testForcedDynamicTypeSizeIfNeeded()
        }
    }

    private var selectionList: some View {
        let docGroups = groups
        let docs = allDocs
        let sel = selectedDocs
        let allSelected = !docs.isEmpty && sel.count == docs.count
        return List {
            if docs.isEmpty {
                ContentUnavailableView("事项内还没有单据", systemImage: "doc", description: Text("各次就诊添加文件后可在这里跨次勾选分享"))
            } else {
                ForEach(docGroups, id: \.enc.id) { group in
                    let groupIDs = group.docs.map(\.id)
                    let groupAllSelected = groupIDs.allSatisfy { selectedIDs.contains($0) }
                    Section {
                        Button {
                            if groupAllSelected {
                                selectedIDs.subtract(groupIDs)
                            } else {
                                selectedIDs.formUnion(groupIDs)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: groupAllSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.caption)
                                Text(groupAllSelected ? "取消全选此次就诊" : "全选此次就诊（\(group.docs.count)）")
                                    .font(.caption.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(AppTheme.primary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("collection_pick_enc_\(group.enc.id.uuidString)")

                        ForEach(group.docs, id: \.id) { doc in
                            let selected = selectedIDs.contains(doc.id)
                            Button {
                                if selected { selectedIDs.remove(doc.id) } else { selectedIDs.insert(doc.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                                    DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                        .frame(width: 36, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(DocumentDisplayNaming.title(for: doc))
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(AppTheme.ink)
                                            .lineLimit(2)
                                        Text("\(doc.kind?.label ?? "未分类") · \(doc.documentDate?.medicalDateString ?? "日期待补")")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("collection_share_row_\(doc.id.uuidString)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    } header: {
                        Text("\(group.enc.encounterDate?.medicalDateString ?? "未定日期") · \(group.enc.hospital ?? "未知医院")\(group.enc.department.map { " · \($0)" } ?? "")")
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("选择文件分享")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .accessibilityIdentifier("collection_share_close")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !docs.isEmpty {
                VStack(spacing: 0) {
                    Divider().opacity(0.5)
                    Group {
                        if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                            VStack(spacing: 8) {
                                HStack(spacing: 10) {
                                    shareSelectAllButton(allSelected: allSelected, count: docs.count)
                                    Spacer(minLength: 4)
                                    shareSelectedCountLabel(count: sel.count)
                                }
                                shareConfirmButton(sel: sel, prominent: true)
                            }
                        } else {
                            HStack(spacing: 10) {
                                shareSelectAllButton(allSelected: allSelected, count: docs.count)
                                shareSelectedCountLabel(count: sel.count)
                                Spacer(minLength: 4)
                                shareConfirmButton(sel: sel, prominent: false)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.bar)
                }
            }
        }
    }

    private func shareSelectAllButton(allSelected: Bool, count: Int) -> some View {
        Button(allSelected ? "取消全选" : "全选 \(count) 份") {
            if allSelected { selectedIDs = [] } else { selectedIDs = Set(groups.flatMap(\.docs).map(\.id)) }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(AppTheme.primary)
        .buttonStyle(.plain)
        .accessibilityIdentifier("collection_share_select_all")
    }

    private func shareSelectedCountLabel(count: Int) -> some View {
        Text("已选 \(count) 份")
            .font(.caption)
            .foregroundStyle(AppTheme.secondary)
            .accessibilityIdentifier("collection_share_selected_count")
    }

    private func shareConfirmButton(sel: [MedicalDocument], prominent: Bool) -> some View {
        Button {
            guard !sel.isEmpty else { return }
            confirmRequest = MultiShareRequest(docs: sel)
        } label: {
            Text(sel.isEmpty ? "分享原件" : "分享原件（\(sel.count)）")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(sel.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                .padding(.horizontal, 14)
                .frame(maxWidth: prominent ? .infinity : nil, minHeight: prominent ? 44 : 38)
                .background(
                    sel.isEmpty ? AppTheme.line.opacity(0.4) : AppTheme.primary,
                    in: prominent ? RoundedRectangle(cornerRadius: 12, style: .continuous) : RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(sel.isEmpty)
        .accessibilityIdentifier("collection_share_confirm")
    }
}

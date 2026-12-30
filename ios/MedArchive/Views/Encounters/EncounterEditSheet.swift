import SwiftData
import SwiftUI

struct EncounterEditSheet: View {
    let member: FamilyMember
    var existing: Encounter?
    var onDone: () -> Void
    var onCancel: (() -> Void)? = nil
    var onSavedEncounter: ((Encounter) -> Void)? = nil
    var submitTitle: String? = nil
    var showsQuickExtras: Bool = true
    var defaultDate: Date? = nil
    var defaultHospital: String? = nil
    var defaultKind: EncounterKind? = nil
    var defaultHasDate: Bool? = nil
    var defaultCollectionID: UUID? = nil
    /// 在保存表单字段的同一个事务内执行额外写入（如新建并关联文件），任一步失败整批回滚
    var newEncounterTransaction: ((Encounter) throws -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query(filter: #Predicate<ExpenseRecord> { $0.isConfirmed })
    private var confirmedExpenses: [ExpenseRecord]
    @Query private var conditions: [ConditionTag]
    @Query(sort: \FamilyMember.createdAt) private var allMembers: [FamilyMember]
    @Query private var collections: [CareCollection]

    @State private var saved = false
    @State private var hasDate = true
    @State private var date = Date()
    @State private var hospital = ""
    @State private var department = ""
    @State private var kind: EncounterKind = .outpatient
    @State private var diagnosis = ""
    @State private var summary = ""
    @State private var examItems = ""
    @State private var examPairs: [ExamItemPair] = []
    @State private var collectionID: UUID?
    @State private var keyboardBar = KeyboardSuggestionBarModel()
    @State private var extras = ManualEncounterExtras()
    @State private var extrasExpanded = false
    @State private var extrasIssues = ManualEncounterExtras.ValidationIssues()
    @State private var mergingSource: Encounter?
    @State private var showMergeConfirm = false
    @State private var showMergePicker = false
    @State private var mergeQuery = ""
    @State private var didLoadInitialForm = false
    @State private var showMemberTransferSheet = false
    @State private var pendingNewOwner: FamilyMember?
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]
    @State private var examItemsHist: [String: SuggestionHistoryStat] = [:]

    init(member: FamilyMember, existing: Encounter? = nil,
         submitTitle: String? = nil, showsQuickExtras: Bool = true,
         defaultDate: Date? = nil, defaultHospital: String? = nil,
         defaultKind: EncounterKind? = nil, defaultHasDate: Bool? = nil,
         defaultCollectionID: UUID? = nil,
         onCancel: (() -> Void)? = nil,
         newEncounterTransaction: ((Encounter) throws -> Void)? = nil,
         onSavedEncounter: ((Encounter) -> Void)? = nil,
         onDone: @escaping () -> Void) {
        self.member = member
        self.existing = existing
        self.onDone = onDone
        self.onCancel = onCancel
        self.onSavedEncounter = onSavedEncounter
        self.submitTitle = submitTitle
        self.showsQuickExtras = showsQuickExtras
        self.defaultDate = defaultDate
        self.defaultHospital = defaultHospital
        self.defaultKind = defaultKind
        self.defaultHasDate = defaultHasDate
        self.defaultCollectionID = defaultCollectionID
        _collectionID = State(initialValue: existing?.collection?.id ?? defaultCollectionID)
        self.newEncounterTransaction = newEncounterTransaction
        _date = State(initialValue: defaultDate ?? Date())
        _extrasExpanded = State(initialValue: existing != nil)
        _hasDate = State(initialValue: defaultHasDate ?? true)
        _hospital = State(initialValue: defaultHospital ?? "")
        _kind = State(initialValue: defaultKind ?? .outpatient)
        let mid = member.id
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _collections = Query(filter: #Predicate<CareCollection> { $0.member?.id == mid })
    }

    private var memberExpenses: [ExpenseRecord] {
        ArchiveSummary.memberExpenses(
            confirmedExpenses, memberID: member.id, memberEncounterIDs: Set(encounters.map(\.id))
        )
    }

    private var mergeableEncounters: [Encounter] {
        guard let existing else { return [] }
        return encounters.filter { $0.id != existing.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Group {
                if showMergePicker {
                    mergePickerList
                } else {
                    editForm
                }
            }
            .toast($state.toastMessage)
            .onAppear { loadInitialFormIfNeeded() }
            .confirmationDialog(
                "确定将「\(mergingSource?.encounterDate?.medicalDateString ?? "未定日期") \(mergingSource?.hospital ?? "")」并入本次就诊吗？",
                isPresented: $showMergeConfirm,
                titleVisibility: .visible
            ) {
                Button("合并到本次就诊", role: .destructive) {
                    guard let source = mergingSource, let existing else { return }
                    guard saveFormFields(into: existing) else {
                        showMergeConfirm = false
                        return
                    }
                    mergingSource = nil
                    do {
                        try ArchiveRepository(context: context).mergeEncounter(source: source, into: existing)
                        saved = true
                        state.toastMessage = "已保存修改并合并到本次就诊"
                        onDone()
                    } catch {
                        state.toastMessage = error.localizedDescription
                    }
                }
                Button("取消", role: .cancel) { mergingSource = nil }
            }
            .sheet(isPresented: $showMemberTransferSheet) {
                let targets = allMembers.filter { $0.id != (existing?.member?.id ?? member.id) && !$0.isDeleted }
                OptionListSheet(
                    title: "转到其他家庭成员",
                    items: targets.map { m in
                        OptionListItem(id: m.id.uuidString, title: "转到「\(m.displayName)」名下", icon: "person.crop.circle",
                                       dismissFirst: true, action: { self.pendingNewOwner = m })
                    }
                )
            }
            .alert("转到其他家庭成员", isPresented: Binding(
                get: { pendingNewOwner != nil },
                set: { if !$0 { pendingNewOwner = nil } }
            )) {
                Button("取消", role: .cancel) { pendingNewOwner = nil }
                if let owner = pendingNewOwner {
                    Button("转到「\(owner.displayName)」") {
                        guard let existing, saveFormFields(into: existing) else {
                            pendingNewOwner = nil
                            return
                        }
                        let ok = Persistence.update(context) {
                            try ArchiveRepository(context: context).reassignEncounter(existing, to: owner)
                        }
                        if ok {
                            state.selectedMemberID = owner.id
                            state.selectedTab = .records
                            state.recordsSubTab = .encounters
                            state.recordsPath = []
                            saved = true
                            state.toastMessage = "已转到「\(owner.displayName)」名下"
                            onDone()
                        }
                    }
                }
            } message: {
                if let owner = pendingNewOwner {
                    Text("这次看病及其包含的单据、指标、费用和用药将一并转到「\(owner.displayName)」的档案中。")
                }
            }
        }
    }

    private var editForm: some View {
        Form {
            kindSelectionSection
            basicInfoSection
            if kind == .exam {
                examPairsSection
            }
            collectionPickerSection

            if showsQuickExtras {
                quickExtrasSection
            }

            let otherMembers = allMembers.filter { $0.id != existing?.member?.id }
            if existing != nil, !mergeableEncounters.isEmpty || !otherMembers.isEmpty {
                Section {
                    if !mergeableEncounters.isEmpty {
                        Button {
                            guard validateExtras() else { return }
                            hideKeyboard()
                            mergeQuery = ""
                            showMergePicker = true
                        } label: {
                            Label("合并其他看病到本次", systemImage: "arrow.triangle.merge")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("edit_encounter_merge")
                    }
                    if !otherMembers.isEmpty {
                        Button {
                            showMemberTransferSheet = true
                        } label: {
                            Label("转到其他家庭成员…", systemImage: "person.crop.circle.badge.arrow.right")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("reassign_encounter_member")
                    }
                } header: {
                    Text("更多管理")
                } footer: {
                    if !mergeableEncounters.isEmpty {
                        Text("合并后，所选看病的单据、指标、用药与费用会并入本次看病。")
                    }
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(existing == nil ? (submitTitle == "新建并添加" ? "新建就诊" : "添加就诊") : "编辑看病记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { if let onCancel { onCancel() } else { onDone() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(submitTitle ?? "保存", action: saveEncounter)
                    .fontWeight(.semibold)
                    .disabled(saved)
                    .accessibilityIdentifier("save_encounter_nav")
            }
            KeyboardBarToolbar.suggestionItem(model: keyboardBar)
        }
    }

    private var filteredMergeCandidates: [Encounter] {
        let q = mergeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return mergeableEncounters }
        return mergeableEncounters.filter { enc in
            (enc.encounterDate?.medicalDateString ?? "").localizedStandardContains(q)
                || EncounterFormatting.shortDay(enc.encounterDate).localizedStandardContains(q)
                || (enc.hospital ?? "").localizedStandardContains(q)
                || (enc.department ?? "").localizedStandardContains(q)
                || (enc.diagnosisText ?? "").localizedStandardContains(q)
                || (enc.summaryText ?? "").localizedStandardContains(q)
        }
    }

    private var mergePickerList: some View {
        let candidates = filteredMergeCandidates
        return List {
            if candidates.isEmpty {
                Section {
                    Text(mergeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "没有可合并的其他就诊" : "没有匹配的就诊")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
            } else {
                Section {
                    ForEach(candidates, id: \.id) { enc in
                        Button {
                            hideKeyboard()
                            mergingSource = enc
                            showMergePicker = false
                            showMergeConfirm = true
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.ink)
                                        Text(enc.kind.label)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                    }
                                    Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.secondary)
                                        .lineLimit(1)
                                    if let diag = enc.diagnosisText?.nilIfEmpty {
                                        Text(diag.medicalDiagnosisDisplay)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("encounter_picker_row_\(enc.id.uuidString)")
                    }
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $mergeQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索日期、医院、科室或诊断")
        .navigationTitle("合并哪次看病到本次？")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { showMergePicker = false }
            }
            KeyboardBarToolbar.dismissItem()
        }
    }

    private func loadInitialFormIfNeeded() {
        guard !didLoadInitialForm else { return }
        didLoadInitialForm = true
        if let existing {
            hasDate = existing.encounterDate != nil
            date = existing.encounterDate ?? Date()
            hospital = existing.hospital ?? ""
            department = existing.department ?? ""
            kind = existing.kind
            diagnosis = existing.diagnosisText ?? ""
            summary = existing.summaryText ?? ""
            examItems = existing.examItemsText ?? ""
            examPairs = kind == .exam ? existing.initialExamPairsForEditing() : []
        }
        hospitalHist = SmartSuggestionService.hospitalHistory(encounters: encounters, documents: documents, observations: observations)
        deptHist = SmartSuggestionService.departmentHistory(encounters: encounters)
        condHist = SmartSuggestionService.conditionHistory(encounters: encounters, conditions: conditions)
        var exHist: [String: SuggestionHistoryStat] = [:]
        for item in encounters {
            guard let raw = item.examItemsText, !raw.isEmpty else { continue }
            for part in raw.components(separatedBy: CharacterSet(charactersIn: "、,，;；/\n")) {
                SmartSuggestionService.record(part, into: &exHist, at: item.createdAt)
            }
        }
        examItemsHist = exHist
    }

    private var isExamGroup: Bool { kind == .exam || kind == .checkup }


    private var hospitalPlaceholder: String {
        if kind == .checkup { return "体检中心" }
        if kind == .exam { return "医院或检查机构" }
        return "医院"
    }

    private var kindSelectionSection: some View {
        Section {
            VStack(spacing: 10) {
                kindGroupPicker
                kindSubPicker
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        } header: {
            Text("类型")
        }
    }

    private var kindGroupPicker: some View {
        HStack(spacing: 4) {
            groupButton(title: "医院就医", icon: "building.2", selected: !isExamGroup, identifier: "encounter_group_hospital") {
                if isExamGroup { kind = .outpatient }
            }
            groupButton(title: "检查检验", icon: "waveform.path.ecg", selected: isExamGroup, identifier: "encounter_group_exam") {
                if !isExamGroup { kind = .exam }
            }
        }
        .padding(4)
        .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func groupButton(title: String, icon: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(selected ? AppTheme.primary : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .foregroundStyle(selected ? AppTheme.onPrimary : AppTheme.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var kindSubPicker: some View {
        if isExamGroup {
            HStack(spacing: 4) {
                subKindButton(kind: .exam, title: "医院检查检验")
                subKindButton(kind: .checkup, title: "体检中心")
            }
            .padding(4)
            .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            HStack(spacing: 4) {
                subKindButton(kind: .outpatient, title: "门诊")
                subKindButton(kind: .emergency, title: "急诊")
                subKindButton(kind: .inpatient, title: "住院")
                if kind == .other {
                    subKindButton(kind: .other, title: "其他")
                }
            }
            .padding(4)
            .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func subKindButton(kind target: EncounterKind, title: String) -> some View {
        let selected = kind == target
        return Button {
            kind = target
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(selected ? AppTheme.primarySoft : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("encounter_kind_option_\(target.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var basicInfoSection: some View {
        Section {
            HStack(spacing: 8) {
                Text("归属家人")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)
                Spacer(minLength: 8)
                Text(member.displayName)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("encounter_owner_row")
            HStack(spacing: 8) {
                Text("就诊日期")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.ink)
                Spacer(minLength: 8)
                if hasDate {
                    DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityIdentifier("encounter_date_picker")
                } else {
                    Text("日期未知")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
                Button {
                    hasDate.toggle()
                } label: {
                    Text(hasDate ? "设为未知" : "选日期")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("encounter_date_unknown_toggle")
            }
            SmartSuggestField(placeholder: hospitalPlaceholder, text: $hospital, kind: .hospital, history: hospitalHist, barModel: keyboardBar)
            if kind == .checkup {
                SmartSuggestField(placeholder: "检查项目", text: $examItems, kind: .examItem, history: examItemsHist, barModel: keyboardBar, allowsMultiple: true)
                PhraseChipsView(
                    phrases: EncounterQuickPhrases.checkupType,
                    isSelected: { examItems.trimmingCharacters(in: .whitespacesAndNewlines) == $0 },
                    onTap: { examItems = EncounterQuickPhrases.singleSelectPhrase($0, in: examItems) },
                    identifierPrefix: "checkup_type_chip"
                )
                .padding(.vertical, 2)
                SmartSuggestField(placeholder: "检查结果", text: $diagnosis, kind: .condition, history: condHist, barModel: keyboardBar, allowsMultiple: true, axis: .vertical)
                PhraseChipsView(
                    phrases: EncounterQuickPhrases.checkupResult,
                    isSelected: { diagnosis.trimmingCharacters(in: .whitespacesAndNewlines) == $0 },
                    onTap: { diagnosis = EncounterQuickPhrases.singleSelectPhrase($0, in: diagnosis) },
                    identifierPrefix: "checkup_result_chip"
                )
                .padding(.vertical, 2)
            } else if !isExamGroup {
                SmartSuggestField(placeholder: "科室", text: $department, kind: .department, history: deptHist, barModel: keyboardBar)
                SmartSuggestField(placeholder: "诊断", text: $diagnosis, kind: .condition, history: condHist, barModel: keyboardBar, allowsMultiple: true, axis: .vertical)
                PhraseChipsView(
                    phrases: EncounterQuickPhrases.carePhrases(kind: kind, department: department),
                    isSelected: { EncounterQuickPhrases.hasPhrase($0, in: diagnosis) },
                    onTap: { diagnosis = EncounterQuickPhrases.togglePhrase($0, in: diagnosis) },
                    identifierPrefix: "care_phrase_chip"
                )
                .padding(.vertical, 2)
            }
        } header: {
            Text("基础信息")
        }
    }

    private var collectionPickerSection: some View {
        Section {
            NavigationLink {
                EncounterCollectionPickerPage(
                    member: member,
                    collections: collections,
                    currentID: collectionID,
                    onSelect: { picked in collectionID = picked }
                )
            } label: {
                HStack(spacing: 8) {
                    Text("归入事项（可选）")
                    Spacer(minLength: 8)
                    Text(selectedCollectionLabel)
                        .font(.subheadline)
                        .foregroundStyle(collectionID == nil ? AppTheme.secondary : AppTheme.primary)
                        .lineLimit(1)
                }
            }
            .accessibilityIdentifier("encounter_collection_picker")
        }
    }


    private var examPairsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ForEach($examPairs) { $pair in
                    let pid = pair.id
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            SmartSuggestField(
                                placeholder: "检查项目", text: $pair.item, kind: .examItem,
                                history: examItemsHist, barModel: keyboardBar,
                                accessibilityID: "exam_pair_item_\(pid.uuidString)"
                            )
                            Button {
                                examPairs.removeAll { $0.id == pid }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("exam_pair_remove_\(pid.uuidString)")
                            .accessibilityLabel("删除这一项")
                        }
                        SmartSuggestField(
                            placeholder: "检查结果", text: $pair.result, kind: .condition,
                            history: condHist, barModel: keyboardBar,
                            accessibilityID: "exam_pair_result_\(pid.uuidString)"
                        )
                        PhraseChipsView(
                            phrases: EncounterQuickPhrases.examResult,
                            isSelected: { pair.result.trimmingCharacters(in: .whitespacesAndNewlines) == $0 },
                            onTap: { phrase in
                                if let idx = examPairs.firstIndex(where: { $0.id == pid }) {
                                    examPairs[idx].result = EncounterQuickPhrases.singleSelectPhrase(phrase, in: examPairs[idx].result)
                                }
                            },
                            identifierPrefix: "exam_result_chip_\(pid.uuidString)"
                        )
                    }
                    .padding(10)
                    .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    examPairs.append(ExamItemPair())
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                        Text("添加一项")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("exam_pair_add_button")
            }
            .padding(.vertical, 2)
        } header: {
            Text("检查项目与结果")
        }
    }

    private var selectedCollectionLabel: String {
        guard let collectionID,
              let found = collections.first(where: { $0.id == collectionID && !$0.isDeleted }) else {
            return "不归入事项"
        }
        return found.name
    }

    @ViewBuilder
    private var quickExtrasSection: some View {
        if existing == nil {
            Section {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { extrasExpanded.toggle() }
                } label: {
                    HStack {
                        Label(extrasExpanded ? "收起费用" : "展开费用（可选）", systemImage: extrasExpanded ? "minus.circle" : "plus.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                        Spacer()
                        Image(systemName: extrasExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("encounter_expand_extras")
            }
            .listRowSeparator(.hidden)
            if extrasExpanded { extrasFieldsSection }
        } else {
            extrasFieldsSection
        }
    }

    @ViewBuilder
    private var extrasFieldsSection: some View {
        Section(existing == nil ? "费用（可选）" : "补记新费用（保存后另加一笔）") {
            TextField("总费用（元，如 86.50）", text: $extras.totalYuan)
                .keyboardType(.decimalPad)
                .accessibilityIdentifier("encounter_quick_expense_total")
            if let error = extrasIssues.totalError {
                fieldError(error, identifier: "encounter_form_validation_error")
            }
            if extras.expenseAmounts != nil {
                TextField("个人自付（元，可选）", text: $extras.selfPayYuan)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("encounter_quick_expense_selfpay")
                if let error = extrasIssues.selfPayError {
                    fieldError(error, identifier: "encounter_quick_expense_selfpay_error")
                }
                TextField("医保支付（元，可选）", text: $extras.insuranceYuan)
                    .keyboardType(.decimalPad)
                if let error = extrasIssues.insuranceError {
                    fieldError(error, identifier: "encounter_quick_expense_insurance_error")
                } else if let hint = extras.expenseAmounts?.differenceHint {
                    Text(hint).font(.caption).foregroundStyle(AppTheme.secondary)
                }
            }
        }
    }

    private func fieldError(_ message: String, identifier: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(AppTheme.abnormal)
            .accessibilityIdentifier(identifier)
    }

    private func validateExtras() -> Bool {
        let issues = extras.validate()
        extrasIssues = issues
        if !issues.isEmpty {
            extrasExpanded = true
            state.toastMessage = issues.firstMessage ?? "请检查费用金额填写"
            // 数字键盘无「完成」键，校验失败时主动收起键盘，确保输入框下方的错误提示不被遮挡
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            return false
        }
        return true
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @discardableResult
    private func saveFormFields(into enc: Encounter, insertIfNew: Bool = false) -> Bool {
        guard validateExtras() else { return false }
        let previousDate = existing?.encounterDate
        let previousHospital = existing?.hospital
        let dateChanged = existing != nil &&
            (previousDate?.medicalDateString != (hasDate ? date : nil)?.medicalDateString || previousHospital != (hospital.isEmpty ? nil : hospital))
        let currentExtras = extras
        let succeeded = Persistence.update(context) {
            if insertIfNew { context.insert(enc) }
            enc.encounterDate = hasDate ? date : nil
            enc.hospital = hospital.isEmpty ? nil : hospital
            enc.department = isExamGroup ? nil : (department.isEmpty ? nil : department)
            enc.kind = kind
            if kind == .exam {
                enc.applyExamPairs(examPairs)
            } else {
                enc.examPairs = []
                enc.diagnosisText = diagnosis.isEmpty ? nil : diagnosis
                enc.examItemsText = examItems.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            }
            enc.summaryText = summary.isEmpty ? nil : summary
            if let collectionID {
                enc.collection = collections.first { $0.id == collectionID && $0.member?.id == member.id && !$0.isDeleted }
            } else {
                enc.collection = nil
            }
            let repo = ArchiveRepository(context: context)
            if dateChanged {
                try repo.propagateEncounterMetadata(enc, previousDate: previousDate, previousHospital: previousHospital)
            }
            try repo.attachManualExtras(currentExtras, to: enc, member: member)
            try newEncounterTransaction?(enc)
        }
        if !succeeded && insertIfNew, !enc.isDeleted, enc.modelContext != nil {
            for doc in enc.documents where !doc.isDeleted && doc.encounter?.id == enc.id {
                doc.encounter = nil
            }
            context.delete(enc)
        }
        if succeeded {
            extras = ManualEncounterExtras()
        }
        return succeeded
    }

    private func saveEncounter() {
        guard !saved, validateExtras() else { return }
        let enc = existing ?? Encounter(member: member)
        guard saveFormFields(into: enc, insertIfNew: existing == nil) else { return }
        saved = true
        if let onSavedEncounter {
            onSavedEncounter(enc)
        } else {
            onDone()
        }
    }
}


/// 「归入事项」推入选择页：用系统标准 push/pop 替代 .menu 气泡缩放菜单，点选即返回表单；
/// 新建事项在本页同一 NavigationStack 内原地切换表单完成（不叠 modal sheet），保存后自动选中并退回表单。
struct EncounterCollectionPickerPage: View {
    let member: FamilyMember
    let collections: [CareCollection]
    let currentID: UUID?
    let onSelect: (UUID?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var showCreate = false

    private var selectableCollections: [CareCollection] {
        let base = collections.filter { !$0.isDeleted && (!$0.isDone || $0.id == currentID) }
            .sorted { lhs, rhs in
                if lhs.isDone != rhs.isDone { return !lhs.isDone }
                return lhs.name < rhs.name
            }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { ($0.name + " " + ($0.note ?? "")).lowercased().contains(q) }
    }

    private func choose(_ id: UUID?) {
        onSelect(id)
        dismiss()
    }

    private var hasSelectableItems: Bool {
        collections.contains { !$0.isDeleted && (!$0.isDone || $0.id == currentID) }
    }

    private var pickerList: some View {
        List {
            Section {
                Button {
                    choose(nil)
                } label: {
                    HStack(spacing: 8) {
                        Text("不归入事项")
                            .foregroundStyle(AppTheme.ink)
                        Spacer(minLength: 8)
                        if currentID == nil {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("collection_picker_none")

                ForEach(selectableCollections, id: \.id) { coll in
                    Button {
                        choose(coll.id)
                    } label: {
                        HStack(spacing: 8) {
                            Text(coll.name)
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(1)
                            if coll.isDone {
                                Text("已完成")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            Spacer(minLength: 8)
                            if currentID == coll.id {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("collection_picker_row_\(coll.id.uuidString)")
                    .accessibilityAddTraits(currentID == coll.id ? .isSelected : [])
                }
            } header: {
                if !selectableCollections.isEmpty {
                    Text("可选事项")
                }
            }

            Section {
                Button {
                    showCreate = true
                } label: {
                    Label("新建事项", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("collection_picker_new_button")
            }

            if selectableCollections.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    Text("没有匹配的事项")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("归入事项")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            KeyboardBarToolbar.dismissItem()
        }
    }

    private var pickerContent: some View {
        Group {
            if hasSelectableItems {
                pickerList.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索事项名称")
            } else {
                pickerList
            }
        }
        .navigationBarHidden(false)
    }

    var body: some View {
        Group {
            if showCreate {
                CollectionEditFormContent(
                    member: member,
                    initialName: query.trimmingCharacters(in: .whitespacesAndNewlines),
                    showsFooter: false,
                    onCancel: { showCreate = false },
                    onSaved: { created in
                        showCreate = false
                        onSelect(created.id)
                        dismiss()
                    }
                )
            } else {
                pickerContent
            }
        }
    }
}

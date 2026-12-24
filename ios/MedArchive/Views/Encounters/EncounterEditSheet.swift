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
    @Query private var memberMedications: [MedicationRecord]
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
    @State private var collectionID: UUID?
    @State private var showNewCollectionSheet = false
    @State private var keyboardBar = KeyboardSuggestionBarModel()
    @State private var extras = ManualEncounterExtras()
    @State private var extrasExpanded = false
    @State private var extrasIssues = ManualEncounterExtras.ValidationIssues()
    @State private var mergingSource: Encounter?
    @State private var showMergeConfirm = false
    @State private var showMergePicker = false
    @State private var pendingNewOwner: FamilyMember?
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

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
        _memberMedications = Query(filter: #Predicate<MedicationRecord> { $0.isConfirmed && $0.member?.id == mid })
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
            Form {
                kindSelectionSection
                basicInfoSection

                if showsQuickExtras {
                    quickExtrasSection
                }

                let otherMembers = allMembers.filter { $0.id != existing?.member?.id }
                if existing != nil, !mergeableEncounters.isEmpty || !otherMembers.isEmpty {
                    Section {
                        if !mergeableEncounters.isEmpty {
                            Menu {
                                ForEach(mergeableEncounters.prefix(10), id: \.id) { other in
                                    Button("\(other.encounterDate?.medicalDateString ?? "未定") \(other.hospital ?? "未知医院")") {
                                        guard validateExtras() else { return }
                                        mergingSource = other
                                        showMergeConfirm = true
                                    }
                                }
                                if mergeableEncounters.count > 10 {
                                    Divider()
                                    Button("搜索全部 \(mergeableEncounters.count) 次看病记录…") {
                                        guard validateExtras() else { return }
                                        showMergePicker = true
                                    }
                                }
                            } label: {
                                Label("合并其他看病到本次", systemImage: "arrow.triangle.merge")
                            }
                            .accessibilityIdentifier("edit_encounter_merge")
                        }
                        if !otherMembers.isEmpty {
                            Menu {
                                ForEach(otherMembers, id: \.id) { m in
                                    Button("转到「\(m.displayName)」名下") {
                                        pendingNewOwner = m
                                    }
                                }
                            } label: {
                                Label("转到其他家庭成员…", systemImage: "person.crop.circle.badge.arrow.right")
                            }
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
            .toast($state.toastMessage)
            .onAppear {
                if let existing {
                    hasDate = existing.encounterDate != nil
                    date = existing.encounterDate ?? Date()
                    hospital = existing.hospital ?? ""
                    department = existing.department ?? ""
                    kind = existing.kind
                    diagnosis = existing.diagnosisText ?? ""
                    summary = existing.summaryText ?? ""
                }
                hospitalHist = SmartSuggestionService.hospitalHistory(encounters: encounters, documents: documents, observations: observations)
                deptHist = SmartSuggestionService.departmentHistory(encounters: encounters)
                condHist = SmartSuggestionService.conditionHistory(encounters: encounters, conditions: conditions)
            }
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
            .sheet(isPresented: $showMergePicker) {
                EncounterPickerSheet(
                    title: "合并哪次看病到本次？",
                    encounters: mergeableEncounters,
                    onPick: { enc in
                        showMergePicker = false
                        mergingSource = enc
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            showMergeConfirm = true
                        }
                    },
                    onCancel: { showMergePicker = false }
                )
            }
            .sheet(isPresented: $showNewCollectionSheet) {
                CollectionEditSheet(
                    member: member,
                    onCreated: { created in
                        collectionID = created.id
                    },
                    onDone: { showNewCollectionSheet = false }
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

    private var isExamGroup: Bool { kind == .exam || kind == .checkup }

    private var pickerCollections: [CareCollection] {
        collections.filter { (!$0.isDeleted && !$0.isDone) || ($0.id == collectionID && !$0.isDeleted) }.sorted { $0.name < $1.name }
    }

    private var hospitalPlaceholder: String {
        if kind == .checkup { return "体检中心" }
        if kind == .exam { return "医院或检查机构" }
        return "医院"
    }

    private var kindSelectionSection: some View {
        Section {
            kindGroupPicker
            kindSubPicker
        } header: {
            Text("类型")
        } footer: {
            Text(isExamGroup ? "检验、影像等报告按检查地点选择" : "去医院门诊、急诊或住院看病")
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
        .listRowSeparator(.hidden)
    }

    private func groupButton(title: String, icon: String, selected: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(selected ? .semibold : .medium))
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
            HStack(spacing: 10) {
                examKindCard(kind: .exam, title: "医院检查检验", subtitle: "医院化验、影像、病理", icon: "waveform.path.ecg", identifier: "encounter_kind_option_exam")
                examKindCard(kind: .checkup, title: "体检中心", subtitle: "体检机构综合检查", icon: "heart.text.square", identifier: "encounter_kind_option_checkup")
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 8) {
                visitKindChip(kind: .outpatient, title: "门诊")
                visitKindChip(kind: .emergency, title: "急诊")
                visitKindChip(kind: .inpatient, title: "住院")
                if kind == .other {
                    visitKindChip(kind: .other, title: "其他")
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
    }

    private func examKindCard(kind target: EncounterKind, title: String, subtitle: String, icon: String, identifier: String) -> some View {
        let selected = kind == target
        return Button {
            kind = target
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .padding(12)
            .background(selected ? AppTheme.primarySoft : AppTheme.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? AppTheme.primary : AppTheme.line.opacity(0.45), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func visitKindChip(kind target: EncounterKind, title: String) -> some View {
        let selected = kind == target
        return Button {
            kind = target
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(selected ? AppTheme.primarySoft : AppTheme.bg, in: Capsule())
                .overlay(Capsule().stroke(selected ? AppTheme.primary : AppTheme.line.opacity(0.4), lineWidth: 1))
                .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("encounter_kind_option_\(target.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var basicInfoSection: some View {
        Section {
            if existing != nil || defaultHasDate != nil {
                Toggle("已知就诊日期", isOn: $hasDate)
            }
            if hasDate {
                DatePicker("就诊日期", selection: $date, displayedComponents: .date)
            }
            SmartSuggestField(placeholder: hospitalPlaceholder, text: $hospital, kind: .hospital, history: hospitalHist, barModel: keyboardBar)
            if isExamGroup {
                SmartSuggestField(placeholder: "检查结果", text: $diagnosis, kind: .condition, history: condHist, barModel: keyboardBar)
            } else {
                SmartSuggestField(placeholder: "科室", text: $department, kind: .department, history: deptHist, barModel: keyboardBar)
                SmartSuggestField(placeholder: "诊断", text: $diagnosis, kind: .condition, history: condHist, barModel: keyboardBar)
                TextField("就诊摘要", text: $summary, axis: .vertical).lineLimit(2...5)
            }
            if pickerCollections.isEmpty {
                Button {
                    showNewCollectionSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Text("归入事项（可选）")
                            .foregroundStyle(AppTheme.ink)
                        Spacer(minLength: 8)
                        Text("新建事项")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.primary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("encounter_new_collection_button")
            } else {
                Picker("归入事项（可选）", selection: $collectionID) {
                    Text("不归入事项").tag(UUID?.none)
                    ForEach(pickerCollections, id: \.id) { coll in
                        Text(coll.name).tag(UUID?.some(coll.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("encounter_collection_picker")

                Button {
                    showNewCollectionSheet = true
                } label: {
                    Label("新建事项并归入", systemImage: "folder.badge.plus")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("encounter_new_collection_button")
            }
        } header: {
            Text("基础信息")
        } footer: {
            if submitTitle == "新建并添加" && (defaultDate != nil || defaultHospital != nil) {
                Text("已按有把握的识别结果预填，可直接修改；其余可留空")
            } else if isExamGroup {
                Text("填写检查结果或结论，均可留空")
            } else {
                Text("诊断填病名，摘要记症状或医嘱；均可留空")
            }
        }
    }

    @ViewBuilder
    private var quickExtrasSection: some View {
        if existing == nil {
            Section {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { extrasExpanded.toggle() }
                } label: {
                    HStack {
                        Label(extrasExpanded ? "收起费用和用药" : "展开费用和用药（可选）", systemImage: extrasExpanded ? "minus.circle" : "plus.circle")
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
            } footer: {
                if !extrasExpanded { Text("先记一句话即可保存；费用与用药也可稍后补充") }
            }
            if extrasExpanded { extrasFieldsSection }
        } else {
            extrasFieldsSection
        }
    }

    @ViewBuilder
    private var extrasFieldsSection: some View {
        Section {
            if let existing {
                let expCount = memberExpenses.filter { $0.encounter?.id == existing.id }.count
                let medCount = memberMedications.filter { $0.encounter?.id == existing.id }.count
                if expCount > 0 || medCount > 0 {
                    Text("已有费用 \(expCount) 笔、用药 \(medCount) 种，下方将新增记录")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            }

            TextField("总费用（元，如 86.50）", text: $extras.totalYuan)
                .keyboardType(.decimalPad)
                .accessibilityIdentifier("encounter_quick_expense_total")
            if let error = extrasIssues.totalError {
                fieldError(error, identifier: "encounter_form_validation_error")
            }
            if !extras.totalYuan.trimmingCharacters(in: .whitespaces).isEmpty {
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
                }
            }

            ForEach(Array($extras.medications.enumerated()), id: \.element.id) { idx, $med in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("药品名称（如 阿莫西林胶囊）", text: $med.name)
                            .submitLabel(.done)
                            .onSubmit { hideKeyboard() }
                            .accessibilityIdentifier("encounter_quick_med_name_\(idx)")
                        Button {
                            extras.medications.removeAll { $0.id == med.id }
                            extrasIssues.medicationErrors.removeValue(forKey: idx)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除这条用药")
                    }
                    TextField("用法用量（可选，如 每日2次 每次1粒）", text: $med.usage)
                        .font(.caption)
                        .submitLabel(.done)
                        .onSubmit { hideKeyboard() }
                    if let error = extrasIssues.medicationErrors[idx] {
                        fieldError(error, identifier: "encounter_quick_med_error_\(idx)")
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                extras.medications.append(QuickMedicationInput())
            } label: {
                Label("添加一种用药", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("encounter_quick_add_med")
        } header: {
            Text("费用与用药（可选）")
        } footer: {
            Text("可留空，保存后计入本次看病")
        }
    }

    private func fieldError(_ message: String, identifier: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.red)
            .accessibilityIdentifier(identifier)
    }

    private func validateExtras() -> Bool {
        let issues = extras.validate()
        extrasIssues = issues
        if !issues.isEmpty {
            extrasExpanded = true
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
            enc.diagnosisText = diagnosis.isEmpty ? nil : diagnosis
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

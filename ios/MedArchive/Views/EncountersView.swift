import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct DocumentViewerRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    let initialIndex: Int
}

struct EncounterDetailView: View {
    @Bindable var encounter: Encounter
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @Query private var observations: [ObservationRecord]
    @Query private var expenses: [ExpenseRecord]
    @Query private var conditions: [ConditionTag]
    @Query private var medications: [MedicationRecord]
    @Query private var allIndicators: [IndicatorDefinition]
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var showAddObs = false
    @State private var showAddMed = false
    @State private var showAddExp = false
    @State private var editingMed: MedicationRecord?
    @State private var editingExp: ExpenseRecord?
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var docToEdit: MedicalDocument?
    @State private var reviewSession: ReviewSession?

    init(encounter: Encounter) {
        self.encounter = encounter
        let eid = encounter.id
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _expenses = Query(filter: #Predicate<ExpenseRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _medications = Query(filter: #Predicate<MedicationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
    }

    private var encObs: [ObservationRecord] { observations }
    private var encExpenses: [ExpenseRecord] { expenses }
    private var encMeds: [MedicationRecord] { medications }
    private var encConditions: [ConditionTag] {
        conditions.filter { $0.encounterIDs.contains(encounter.id) }
    }

    static func abnormalFlag(for obs: ObservationRecord) -> String? {
        ObservationAbnormality.flag(
            valueNumeric: obs.valueNumeric, valueText: obs.valueText,
            referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
        )
    }

    var body: some View {
        let placeLine = [encounter.hospital, encounter.department].compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
        List {
            Section(placeLine.isEmpty ? "就诊摘要" : placeLine) {
                if let diag = encounter.diagnosisText, !diag.isEmpty {
                    Text(diag)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                }
                if let sum = encounter.summaryText, !sum.isEmpty {
                    Text(sum)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.ink)
                }
                if (encounter.diagnosisText?.isEmpty != false) && (encounter.summaryText?.isEmpty != false) && encConditions.isEmpty {
                    Text("暂无摘要，点右上角「···」编辑诊断，或点「补充」记指标、用药、费用和单据")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                if !encConditions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(encConditions) { tag in
                                NavigationLink {
                                    ConditionDetailView(tag: tag, member: encounter.member)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "cross.case.fill").font(.caption2)
                                        Text(tag.name).font(.caption.weight(.medium))
                                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.primarySoft, in: Capsule())
                                    .foregroundStyle(AppTheme.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("查看该疾病的历次看病")
                            }
                        }
                    }
                }
            }

            if !encObs.isEmpty {
                Section("检验指标(\(encObs.count))") {
                    ForEach(encObs) { obs in
                        let flag = Self.abnormalFlag(for: obs)
                        NavigationLink {
                            IndicatorsView(member: encounter.member, initialIndicatorID: obs.indicator?.id)
                                .navigationTitle(obs.indicator?.canonicalName ?? "指标趋势")
                                .navigationBarHidden(false)
                        } label: {
                            HStack(spacing: 8) {
                                Text(obs.indicator?.canonicalName ?? "指标")
                                    .font(.subheadline)
                                    .foregroundStyle(flag == nil ? AppTheme.ink : .red)
                                Spacer()
                                Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")\(flag.map { " \($0)" } ?? "")")
                                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(flag == nil ? AppTheme.ink : .red)
                            }
                        }
                    }
                }
            }

            if !encMeds.isEmpty {
                Section("用药记录(\(encMeds.count))") {
                    ForEach(encMeds) { med in
                        Button { editingMed = med } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "pills.fill").foregroundStyle(AppTheme.primary).font(.caption)
                                        Text(med.drugName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        if !med.isActive {
                                            Text("已停药").font(.caption2).foregroundStyle(.secondary)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(AppTheme.line.opacity(0.3), in: Capsule())
                                        }
                                    }
                                    let detail = [med.dosage, med.frequency, med.durationText]
                                        .compactMap { s -> String? in
                                            guard let s, !s.isEmpty else { return nil }
                                            return s
                                        }.joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !encExpenses.isEmpty {
                Section("费用汇总(\(encExpenses.count) 笔)· 点击可编辑") {
                    let total = MoneyParser.sumCents(encExpenses.map(\.totalCents))
                    let selfPay = MoneyParser.sumCents(encExpenses.map(\.selfPayCents))
                    let insurance = MoneyParser.sumCents(encExpenses.map(\.insurancePaidCents))
                    let reimbursed = MoneyParser.sumCents(encExpenses.map(\.reimbursedCents))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        VStack(alignment: .leading) {
                            Text("总费用").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(total)).font(.headline).foregroundStyle(AppTheme.primary)
                        }
                        VStack(alignment: .leading) {
                            Text("个人自付").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(selfPay)).font(.headline)
                        }
                        VStack(alignment: .leading) {
                            Text("医保支付").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(insurance)).font(.headline).foregroundStyle(.blue)
                        }
                        VStack(alignment: .leading) {
                            Text("商保/二次报销").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(reimbursed)).font(.headline).foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if encExpenses.count == 1 { editingExp = encExpenses[0] }
                    }
                    if encExpenses.count > 1 {
                        ForEach(encExpenses) { exp in
                            Button { editingExp = exp } label: {
                                HStack {
                                    Text(exp.expenseDate?.medicalDateString ?? "未定日期")
                                        .font(.caption).foregroundStyle(.secondary)
                                    BadgeView(text: exp.status.label)
                                    Spacer()
                                    Text(MoneyParser.formatYuan(exp.totalCents))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.gray)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            let sortedDocs = sortedEncounterDocuments
            Section {
                if sortedDocs.isEmpty {
                    Text("尚无单据，点右上角「+」可补拍或导入")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                } else {
                    // 只有 1 份单据时行内徽标已足够清晰，不重复显示顶部类型汇总胶囊
                    if sortedDocs.count > 1 {
                        documentTypeSummaryRow(docs: sortedDocs)
                    }

                    let categories = distinctDocumentCategories(in: sortedDocs)
                    if sortedDocs.count > 3 && categories.count > 1 {
                        ForEach(categories) { category in
                            let groupDocs = sortedDocs.filter { ($0.kind?.category ?? .other) == category }
                            Text("\(category.label)（\(groupDocs.count)）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.secondary)
                                .padding(.top, 4)
                                .listRowSeparator(.hidden)
                            ForEach(groupDocs) { doc in
                                encounterDocumentRow(doc, in: sortedDocs)
                            }
                        }
                    } else {
                        ForEach(sortedDocs) { doc in
                            encounterDocumentRow(doc, in: sortedDocs)
                        }
                    }
                }
            } header: {
                Text("原始单据(\(sortedDocs.count))")
            }
        }
        .appListBackground()
        .navigationTitle(encounter.encounterDate?.medicalDateString ?? "看病记录")
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        guard state.guardWritableArchive() else { return }
                        if VNDocumentCameraViewController.isSupported { showScanner = true }
                        else { showFileImporter = true }
                    } label: {
                        Label("补拍单据", systemImage: "doc.viewfinder")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showFileImporter = true } label: {
                        Label("导入图片 / PDF", systemImage: "doc.badge.plus")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddObs = true } label: {
                        Label("记一项指标", systemImage: "waveform.path.ecg")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddMed = true } label: {
                        Label("记一种用药", systemImage: "pills")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddExp = true } label: {
                        Label("记一笔费用", systemImage: "yensign.circle")
                    }
                } label: {
                    Label("补充", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityLabel("补充资料")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if encounter.kind == .checkup {
                        NavigationLink {
                            CheckupComparisonView(member: encounter.member, initialCurrentID: encounter.id)
                        } label: {
                            Label("与既往体检对比", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    Button { showEdit = true } label: {
                        Label("编辑就诊信息", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除这次就诊", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("就诊管理")
                .accessibilityIdentifier("encounter_manage_menu")
            }
        }
        .confirmationDialog(
            "确定删除这次就诊记录吗？关联的 \(encounter.documents.count) 份单据会回到待整理单据，原件不会删除。",
            isPresented: $showDeleteConfirm, titleVisibility: .visible
        ) {
            Button("删除就诊", role: .destructive) {
                guard Persistence.perform(context, { try ArchiveRepository(context: context).deleteEncounter(encounter) }) else { return }
                state.toastMessage = "就诊已删除，单据已回到待整理"
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showEdit) {
            if let m = encounter.member {
                EncounterEditSheet(member: m, existing: encounter) { showEdit = false }
            }
        }
        .sheet(isPresented: $showScanner, onDismiss: {
            state.isScannerActive = false
        }) {
            DocumentScannerView(onFinish: { pages in
                guard !pages.isEmpty else {
                    showScanner = false
                    state.isScannerActive = false
                    return
                }
                showScanner = false
                state.isScannerActive = false
                Task { @MainActor in
                    var batch: [MedicalDocument] = []
                    for (idx, rawPage) in pages.enumerated() {
                        let data = await Task.detached(priority: .userInitiated) {
                            OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                        }.value
                        importDirect(
                            data: data,
                            name: "补拍单据-\(idx + 1).jpg",
                            mime: "image/jpeg"
                        ) { batch.append($0) }
                    }
                    if !batch.isEmpty {
                        try? await Task.sleep(for: .milliseconds(350))
                        if reviewSession == nil {
                            reviewSession = ReviewSession(docs: batch, isBatchImport: false)
                        }
                    }
                }
            }, onCancel: {
                showScanner = false
                state.isScannerActive = false
            })
            .onAppear { state.isScannerActive = true }
            .onDisappear { state.isScannerActive = false }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var batch: [MedicalDocument] = []
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let mime = url.pathExtension.lowercased() == "pdf" ? "application/pdf" : "image/jpeg"
                    importDirect(data: data, name: url.lastPathComponent, mime: mime) { batch.append($0) }
                }
            }
            if !batch.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if reviewSession == nil {
                        reviewSession = ReviewSession(docs: batch, isBatchImport: false)
                    }
                }
            }
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(session: session)
        }
        .sheet(isPresented: $showAddObs) {
            if let m = encounter.member {
                ObservationEntrySheet(member: m, indicators: allIndicators.filter(\.isActive), encounter: encounter) {
                    showAddObs = false
                }
            }
        }
        .sheet(isPresented: $showAddExp) {
            NewExpenseSheet(encounters: [encounter]) { showAddExp = false }
        }
        .sheet(isPresented: $showAddMed) {
            if let m = encounter.member {
                MedicationEditSheet(member: m, encounter: encounter, existing: nil) { showAddMed = false }
            }
        }
        .sheet(item: $editingMed) { med in
            if let m = encounter.member {
                MedicationEditSheet(member: m, encounter: encounter, existing: med) { editingMed = nil }
            }
        }
        .sheet(item: $editingExp) { exp in
            ExpenseEditSheet(exp: exp) { editingExp = nil }
        }
        .sheet(item: $viewerRequest, onDismiss: {
            if let target = pendingViewerEditDoc {
                pendingViewerEditDoc = nil
                docToEdit = target
            }
        }) { req in
            DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                pendingViewerEditDoc = target
            }
        }
        .sheet(item: $docToEdit) { doc in
            DocumentReviewSheet(doc: doc)
        }
    }

    private var sortedEncounterDocuments: [MedicalDocument] {
        encounter.documents.sorted { a, b in
            let oa = (a.kind?.category ?? .other).sortOrder
            let ob = (b.kind?.category ?? .other).sortOrder
            if oa != ob { return oa < ob }
            return a.createdAt < b.createdAt
        }
    }

    private func distinctDocumentCategories(in docs: [MedicalDocument]) -> [DocumentCategory] {
        var seen = Set<DocumentCategory>()
        for doc in docs { seen.insert(doc.kind?.category ?? .other) }
        return seen.sorted { $0.sortOrder < $1.sortOrder }
    }

    /// 深浅色自适应的单据分类配色，保证深色模式卡片上依然清晰可读
    private func documentTint(for kind: DocumentKind?) -> Color {
        func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
            Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        }
        switch kind?.category ?? .other {
        case .labAndExam:
            return adaptive(UIColor(red: 0.10, green: 0.38, blue: 0.76, alpha: 1),
                            UIColor(red: 0.48, green: 0.75, blue: 1.00, alpha: 1))
        case .recordAndPrescription:
            return AppTheme.primary
        case .billing:
            return adaptive(UIColor(red: 0.74, green: 0.42, blue: 0.04, alpha: 1),
                            UIColor(red: 1.00, green: 0.74, blue: 0.38, alpha: 1))
        case .other:
            return AppTheme.secondary
        }
    }

    /// 单据类型一览：顶部一排小标签直观展示本次看病包含哪些类型的单据、各有几份
    private func documentTypeSummaryRow(docs: [MedicalDocument]) -> some View {
        var counts: [DocumentKind?: Int] = [:]
        for doc in docs { counts[doc.kind, default: 0] += 1 }
        let kinds = counts.keys.sorted { a, b in
            let oa = (a?.category ?? .other).sortOrder
            let ob = (b?.category ?? .other).sortOrder
            if oa != ob { return oa < ob }
            return (counts[a] ?? 0) > (counts[b] ?? 0)
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(kinds, id: \.?.rawValue) { kind in
                    let tint = documentTint(for: kind)
                    HStack(spacing: 4) {
                        Image(systemName: kind?.iconName ?? "doc")
                            .font(.caption2)
                        Text("\(kind?.label ?? "未分类") \(counts[kind] ?? 0)")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tint.opacity(0.1), in: Capsule())
                    .accessibilityIdentifier("encounter_doc_kind_chip_\(kind?.rawValue ?? "unclassified")")
                }
            }
            .padding(.vertical, 2)
        }
        .listRowSeparator(.hidden)
    }

    private func encounterDocumentRow(_ doc: MedicalDocument, in sortedDocs: [MedicalDocument]) -> some View {
        Button {
            if let idx = sortedDocs.firstIndex(where: { $0.id == doc.id }) {
                viewerRequest = DocumentViewerRequest(docs: sortedDocs, initialIndex: idx)
            }
        } label: {
            HStack(spacing: 12) {
                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                    .frame(width: 44, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        BadgeView(text: doc.kind?.label ?? "未分类", tint: documentTint(for: doc.kind))
                        Text("点击查看原图")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button("从这次看病移出") {
                guard Persistence.perform(context, { try ArchiveRepository(context: context).detachDocumentFromEncounter(doc) }) else { return }
                state.toastMessage = "已从这次看病移出，可在待整理中重新归档"
            }
            .tint(.orange)
        }
    }

    private func importDirect(data: Data, name: String, mime: String, onIngested: @escaping (MedicalDocument) -> Void) {
        guard let member = encounter.member else { return }
        DocumentIngestService.importAndRecognize(
            data: data, name: name, mime: mime, member: member, encounter: encounter, context: context,
            onStart: { state.toastMessage = "已加入本次就诊，正在本机识别…" },
            onIngested: onIngested,
            onReady: { _ in },
            onError: { state.toastMessage = $0 }
        )
    }
}

struct EncounterEditSheet: View {
    let member: FamilyMember
    var existing: Encounter?
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var memberExpenses: [ExpenseRecord]
    @Query private var memberMedications: [MedicationRecord]
    @Query private var conditions: [ConditionTag]
    @Query(sort: \FamilyMember.createdAt) private var allMembers: [FamilyMember]

    @State private var saved = false
    @State private var hasDate = true
    @State private var date = Date()
    @State private var hospital = ""
    @State private var department = ""
    @State private var kind: EncounterKind = .outpatient
    @State private var diagnosis = ""
    @State private var summary = ""
    @State private var extras = ManualEncounterExtras()
    @State private var extrasIssues = ManualEncounterExtras.ValidationIssues()
    @State private var mergingSource: Encounter?
    @State private var showMergeConfirm = false
    @State private var showMergePicker = false
    @State private var pendingNewOwner: FamilyMember?
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

    init(member: FamilyMember, existing: Encounter? = nil, onDone: @escaping () -> Void) {
        self.member = member
        self.existing = existing
        self.onDone = onDone
        let mid = member.id
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _documents = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _memberExpenses = Query(filter: #Predicate<ExpenseRecord> { $0.isConfirmed && $0.encounter?.member?.id == mid })
        _memberMedications = Query(filter: #Predicate<MedicationRecord> { $0.isConfirmed && $0.member?.id == mid })
    }

    private var activeConditions: [ConditionTag] {
        conditions.filter { $0.isActive }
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
                Section {
                    // 新建默认今天不增加开关负担;编辑已有就诊时可双向补填或清空为未定日期
                    if existing != nil {
                        Toggle("已知就诊日期", isOn: $hasDate)
                    }
                    if hasDate {
                        DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    }
                    Picker("类型", selection: $kind) {
                        ForEach(EncounterKind.allCases) { Text($0.label).tag($0) }
                    }
                    SmartSuggestField(placeholder: "医院", text: $hospital, kind: .hospital, history: hospitalHist)
                    SmartSuggestField(placeholder: "科室", text: $department, kind: .department, history: deptHist)
                    SmartSuggestField(placeholder: "诊断", text: $diagnosis, kind: .condition, history: condHist)
                    TextField("就诊摘要", text: $summary, axis: .vertical).lineLimit(2...5)
                } footer: {
                    Text("「诊断」填病名（如 感冒、高血压）；「就诊摘要」可记症状或医生叮嘱。除日期外均可留空。")
                }

                quickExtrasSection

                let otherMembers = allMembers.filter { $0.id != existing?.member?.id }
                if let existing, !activeConditions.isEmpty || !mergeableEncounters.isEmpty || !otherMembers.isEmpty {
                    Section {
                        if !activeConditions.isEmpty {
                            let linkedCount = activeConditions.filter { $0.encounterIDs.contains(existing.id) }.count
                            Menu {
                                ForEach(activeConditions) { tag in
                                    Button {
                                        toggleCondition(tag, in: existing)
                                    } label: {
                                        if tag.encounterIDs.contains(existing.id) {
                                            Label(tag.name, systemImage: "checkmark")
                                        } else {
                                            Text(tag.name)
                                        }
                                    }
                                }
                            } label: {
                                LabeledContent("关联疾病标签", value: linkedCount > 0 ? "已关联 \(linkedCount) 项" : "未关联")
                            }
                            .accessibilityIdentifier("edit_encounter_conditions")
                        }
                        if !mergeableEncounters.isEmpty {
                            Menu {
                                ForEach(mergeableEncounters.prefix(10)) { other in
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
                                ForEach(otherMembers) { m in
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
            .navigationTitle(existing == nil ? "记一次看病" : "编辑看病记录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveEncounter)
                        .fontWeight(.semibold)
                        .disabled(saved)
                        .accessibilityIdentifier("save_encounter_nav")
                }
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
                        let ok = Persistence.perform(context) {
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

    @ViewBuilder
    private var quickExtrasSection: some View {
        Section {
            if let existing {
                let expCount = memberExpenses.filter { $0.encounter?.id == existing.id }.count
                let medCount = memberMedications.filter { $0.encounter?.id == existing.id }.count
                if expCount > 0 || medCount > 0 {
                    Text("本次已记录费用 \(expCount) 笔、用药 \(medCount) 种（可在看病详情页点按修改）；下方填写将作为新记录补充。")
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
            Text("不填可留空；保存后会自动计入这次看病的费用汇总与用药记录。")
        }
    }

    private func toggleCondition(_ tag: ConditionTag, in encounter: Encounter) {
        Persistence.update(context) {
            if tag.encounterIDs.contains(encounter.id) {
                tag.encounterIDs.removeAll { $0 == encounter.id }
            } else {
                tag.encounterIDs.append(encounter.id)
            }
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
            // 数字键盘无「完成」键，校验失败时主动收起键盘，确保输入框下方的错误提示不被遮挡
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            return false
        }
        return true
    }

    @discardableResult
    private func saveFormFields(into enc: Encounter, insertIfNew: Bool = false) -> Bool {
        guard validateExtras() else { return false }
        let previousDate = existing?.encounterDate
        let previousHospital = existing?.hospital
        let dateChanged = existing != nil &&
            (previousDate?.medicalDateString != (hasDate ? date : nil)?.medicalDateString || previousHospital != (hospital.isEmpty ? nil : hospital))
        let currentExtras = extras
        let succeeded = Persistence.perform(context) {
            if insertIfNew { context.insert(enc) }
            enc.encounterDate = hasDate ? date : nil
            enc.hospital = hospital.isEmpty ? nil : hospital
            enc.department = department.isEmpty ? nil : department
            enc.kind = kind
            enc.diagnosisText = diagnosis.isEmpty ? nil : diagnosis
            enc.summaryText = summary.isEmpty ? nil : summary
            let repo = ArchiveRepository(context: context)
            if dateChanged {
                try repo.propagateEncounterMetadata(enc, previousDate: previousDate, previousHospital: previousHospital)
            }
            try repo.attachManualExtras(currentExtras, to: enc, member: member)
            try Persistence.commit(context)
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
        onDone()
    }
}

struct MedicationEditSheet: View {
    let member: FamilyMember
    var encounter: Encounter?
    var existing: MedicationRecord?
    var onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var drugName: String
    @State private var dosage: String
    @State private var frequency: String
    @State private var durationText: String
    @State private var isActive: Bool
    @State private var notes: String
    @State private var saved = false

    init(member: FamilyMember, encounter: Encounter? = nil, existing: MedicationRecord? = nil, onDone: @escaping () -> Void) {
        self.member = member
        self.encounter = encounter
        self.existing = existing
        self.onDone = onDone
        _drugName = State(initialValue: existing?.drugName ?? "")
        _dosage = State(initialValue: existing?.dosage ?? "")
        _frequency = State(initialValue: existing?.frequency ?? "")
        _durationText = State(initialValue: existing?.durationText ?? "")
        _isActive = State(initialValue: existing?.isActive ?? true)
        _notes = State(initialValue: existing?.notes ?? "")
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("药品与用法") {
                    TextField("药品名称（如 盐酸二甲双胍缓释片）", text: $drugName)
                    TextField("每次剂量（如 0.5g / 1片）", text: $dosage)
                    TextField("频次与用法（如 每日2次 口服）", text: $frequency)
                    TextField("疗程（可选，如 7天 / 长期）", text: $durationText)
                    Toggle("目前仍在服用", isOn: $isActive)
                    TextField("备注（可选，如 随餐服用）", text: $notes, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    Button(action: save) {
                        Text("保存")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(saved || drugName.trimmingCharacters(in: .whitespaces).isEmpty)
                    if existing != nil {
                        Button("删除此用药记录", role: .destructive) {
                            guard let existing, Persistence.update(context, { context.delete(existing) }) else { return }
                            state.toastMessage = "用药记录已删除"
                            onDone()
                        }
                    }
                }
            }
            .appListBackground()
            .navigationTitle(existing == nil ? "记一种用药" : "编辑用药")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saved || drugName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .toast($state.toastMessage)
        }
    }

    private func save() {
        guard !saved else { return }
        let name = drugName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let med = existing ?? MedicationRecord(
            member: member, drugName: name, startDate: encounter?.encounterDate ?? Date(), encounter: encounter
        )
        let cleanedDosage = dosage.trimmingCharacters(in: .whitespaces)
        let cleanedFreq = frequency.trimmingCharacters(in: .whitespaces)
        let cleanedDuration = durationText.trimmingCharacters(in: .whitespaces)
        let cleanedNotes = notes.trimmingCharacters(in: .whitespaces)
        guard Persistence.update(context, {
            if existing == nil { context.insert(med) }
            med.drugName = name
            med.dosage = cleanedDosage.isEmpty ? nil : cleanedDosage
            med.frequency = cleanedFreq.isEmpty ? nil : cleanedFreq
            med.durationText = cleanedDuration.isEmpty ? nil : cleanedDuration
            med.isActive = isActive
            med.notes = cleanedNotes.isEmpty ? nil : cleanedNotes
        }) else { return }
        saved = true
        state.toastMessage = existing == nil ? "已记录用药" : "用药已更新"
        onDone()
    }
}

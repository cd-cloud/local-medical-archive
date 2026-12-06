import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct EncounterDetailView: View {
    @Bindable var encounter: Encounter
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @Query private var observations: [ObservationRecord]
    @Query private var expenses: [ExpenseRecord]
    @Query private var conditions: [ConditionTag]
    @Query private var todos: [ActionItemRecord]
    @Query private var allEncounters: [Encounter]
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var showNewTodo = false
    @State private var newTodoTitle = ""
    @State private var newTodoDue = Date()
    @State private var reviewSession: ReviewSession?
    @State private var pendingReviewDocs: [MedicalDocument] = []

    private var encObs: [ObservationRecord] {
        observations.filter { $0.encounter?.id == encounter.id && $0.isConfirmed }
    }
    private var encExpenses: [ExpenseRecord] {
        expenses.filter { $0.encounter?.id == encounter.id && $0.isConfirmed }
    }
    private var encConditions: [ConditionTag] {
        conditions.filter { $0.encounterIDs.contains(encounter.id) }
    }
    private var encTodos: [ActionItemRecord] {
        todos.filter { $0.encounter?.id == encounter.id && !$0.isCancelled }
    }
    private var mergeableEncounters: [Encounter] {
        allEncounters.filter { $0.id != encounter.id && $0.member?.id == encounter.member?.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    var body: some View {
        List {
            Section("就诊摘要") {
                if let diag = encounter.diagnosisText, !diag.isEmpty {
                    LabeledContent("诊断", value: diag)
                }
                if let sum = encounter.summaryText, !sum.isEmpty {
                    Text(sum).font(.subheadline)
                }
                if (encounter.diagnosisText?.isEmpty != false) && (encounter.summaryText?.isEmpty != false) && encConditions.isEmpty {
                    Text("暂无摘要，点右上角「···」可编辑，点「+」可关联疾病或补拍单据")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                if !encConditions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(encConditions) { tag in
                                HStack(spacing: 4) {
                                    Text(tag.name).font(.caption.weight(.medium))
                                    Button {
                                        tag.encounterIDs.removeAll { $0 == encounter.id }
                                        guard Persistence.save(context) else { return }
                                        state.toastMessage = "已解除「\(tag.name)」关联"
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").font(.caption2)
                                    }
                                    .accessibilityLabel("解除\(tag.name)关联")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppTheme.primarySoft, in: Capsule())
                                .foregroundStyle(AppTheme.primary)
                            }
                        }
                    }
                }
            }

            if !encObs.isEmpty {
                Section("检验指标(\(encObs.count))") {
                    ForEach(encObs) { obs in
                        NavigationLink {
                            IndicatorsView(member: encounter.member, initialIndicatorID: obs.indicator?.id)
                                .navigationTitle(obs.indicator?.canonicalName ?? "指标趋势")
                                .navigationBarHidden(false)
                        } label: {
                            HStack {
                                Text(obs.indicator?.canonicalName ?? "指标").font(.subheadline)
                                Spacer()
                                Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")")
                                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                            }
                            }
                    }
                }
            }

            if !encExpenses.isEmpty {
                Section("费用汇总(\(encExpenses.count) 笔)") {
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
                            Text("已报销").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(reimbursed)).font(.headline).foregroundStyle(.green)
                        }
                    }
                }
            }

            Section {
                if encounter.documents.isEmpty {
                    Text("尚无单据，点右上角「+」可补拍或导入")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                ForEach(encounter.documents) { doc in
                    Button { reviewSession = ReviewSession(docs: [doc], isBatchImport: false) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(doc.title).font(.subheadline).foregroundStyle(AppTheme.ink)
                                Text(doc.kind?.label ?? "未分类").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("移回待整理") {
                            guard Persistence.perform(context, { try ArchiveRepository(context: context).detachDocumentFromEncounter(doc) }) else { return }
                            state.toastMessage = "单据及关联记录已移回待整理"
                        }
                        .tint(.orange)
                    }
                }
            } header: {
                Text("原始单据(\(encounter.documents.count))")
            }

            if !encTodos.isEmpty || showNewTodo {
                Section("关联待办(\(encTodos.count))") {
                    ForEach(encTodos) { t in
                        HStack {
                            Button {
                                t.isDone.toggle()
                                guard Persistence.save(context) else { return }
                                NotificationService.schedule(for: t)
                            } label: {
                                Image(systemName: t.isDone ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(t.isDone ? .green : AppTheme.primary)
                            }
                            .buttonStyle(.plain)
                            Text(t.title).font(.subheadline).strikethrough(t.isDone)
                            Spacer()
                            if let due = t.dueDate {
                                Text(due.medicalDateString).font(.caption)
                                    .foregroundStyle(t.isOverdue ? .red : .secondary)
                            }
                        }
                    }
                    if showNewTodo {
                        TextField("待办事项（如：复查肝功）", text: $newTodoTitle)
                        DatePicker("截止日期", selection: $newTodoDue, displayedComponents: .date)
                        HStack {
                            Button("取消") { showNewTodo = false; newTodoTitle = "" }.foregroundStyle(.secondary)
                            Spacer()
                            Button("添加") {
                                guard let member = encounter.member,
                                      !newTodoTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                let t = ActionItemRecord(
                                    member: member,
                                    title: newTodoTitle.trimmingCharacters(in: .whitespaces),
                                    dueDate: newTodoDue,
                                    encounter: encounter
                                )
                                context.insert(t)
                                guard Persistence.save(context) else { return }
                                NotificationService.schedule(for: t)
                                newTodoTitle = ""
                                showNewTodo = false
                                state.toastMessage = "已添加关联待办"
                            }
                            .disabled(newTodoTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("\(encounter.encounterDate?.medicalDateString ?? "未定") \(encounter.hospital ?? "")")
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        if VNDocumentCameraViewController.isSupported { showScanner = true }
                        else { showFileImporter = true }
                    } label: {
                        Label("补拍单据", systemImage: "doc.viewfinder")
                    }
                    Button { showFileImporter = true } label: {
                        Label("导入图片 / PDF", systemImage: "doc.badge.plus")
                    }
                    Button { showNewTodo = true } label: {
                        Label("添加复查待办", systemImage: "bell.badge.plus")
                    }
                    let availableConditions = conditions.filter { !$0.encounterIDs.contains(encounter.id) && $0.isActive }
                    if !availableConditions.isEmpty {
                        Menu("关联疾病标签") {
                            ForEach(availableConditions) { tag in
                                Button(tag.name) {
                                    tag.encounterIDs.append(encounter.id)
                                    guard Persistence.save(context) else { return }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("补充资料")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showEdit = true } label: {
                        Label("编辑就诊信息", systemImage: "pencil")
                    }
                    if !mergeableEncounters.isEmpty {
                        Menu("合并其他就诊到本次") {
                            ForEach(mergeableEncounters.prefix(10)) { other in
                                Button("\(other.encounterDate?.medicalDateString ?? "未定") \(other.hospital ?? "未知医院")") {
                                    do {
                                        try ArchiveRepository(context: context).mergeEncounter(source: other, into: encounter)
                                        state.toastMessage = "已合并到本次就诊"
                                    } catch {
                                        state.toastMessage = error.localizedDescription
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除这次就诊", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多操作")
            }
        }
        .confirmationDialog(
            "确定删除这次就诊记录吗？关联的 \(encounter.documents.count) 份单据会回到待整理单据，原件不会删除。",
            isPresented: $showDeleteConfirm, titleVisibility: .visible
        ) {
            Button("删除就诊", role: .destructive) {
                for d in encounter.documents { d.encounter = nil }
                context.delete(encounter)
                guard Persistence.save(context) else { return }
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
            if !pendingReviewDocs.isEmpty {
                let docs = pendingReviewDocs
                pendingReviewDocs = []
                reviewSession = ReviewSession(docs: docs, isBatchImport: false)
            }
        }) {
            DocumentScannerView(onFinish: { pages in
                guard !pages.isEmpty else {
                    showScanner = false
                    state.isScannerActive = false
                    return
                }
                var batch: [MedicalDocument] = []
                for (idx, data) in pages.enumerated() {
                    importDirect(data: data, name: "补拍单据-\(idx + 1).jpg", mime: "image/jpeg") { batch.append($0) }
                }
                pendingReviewDocs = batch
                showScanner = false
                state.isScannerActive = false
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
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var conditions: [ConditionTag]

    @State private var saved = false
    @State private var hasDate = true
    @State private var date = Date()
    @State private var hospital = ""
    @State private var department = ""
    @State private var kind: EncounterKind = .outpatient
    @State private var diagnosis = ""
    @State private var summary = ""
    @State private var hospitalHist: [String: SuggestionHistoryStat] = [:]
    @State private var deptHist: [String: SuggestionHistoryStat] = [:]
    @State private var condHist: [String: SuggestionHistoryStat] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Toggle("已知就诊日期", isOn: $hasDate)
                if hasDate {
                    DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                }
                Picker("类型", selection: $kind) {
                    ForEach(EncounterKind.allCases) { Text($0.label).tag($0) }
                }
                SmartSuggestField(placeholder: "医院", text: $hospital, kind: .hospital, history: hospitalHist)
                SmartSuggestField(placeholder: "科室", text: $department, kind: .department, history: deptHist)
                SmartSuggestField(placeholder: "诊断", text: $diagnosis, kind: .condition, history: condHist)
                TextField("就诊摘要", text: $summary, axis: .vertical).lineLimit(3...6)
                Button(action: saveEncounter) {
                    Text("保存")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.primary)
                .disabled(saved)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }
            .appListBackground()
            .navigationTitle(existing == nil ? "新建就诊" : "编辑就诊")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveEncounter)
                        .fontWeight(.semibold)
                        .disabled(saved)
                        .accessibilityIdentifier("save_encounter_nav")
                }
            }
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
        }
    }

    private func saveEncounter() {
        guard !saved else { return }
        let enc = existing ?? Encounter(member: member)
        if existing == nil { context.insert(enc) }
        enc.encounterDate = hasDate ? date : nil
        enc.hospital = hospital.isEmpty ? nil : hospital
        enc.department = department.isEmpty ? nil : department
        enc.kind = kind
        enc.diagnosisText = diagnosis.isEmpty ? nil : diagnosis
        enc.summaryText = summary.isEmpty ? nil : summary
        guard Persistence.save(context) else { return }
        saved = true
        onDone()
    }
}

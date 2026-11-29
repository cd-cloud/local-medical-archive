import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct EncountersView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]
    @State private var showNew = false

    private var list: [Encounter] {
        allEncounters.filter { $0.member?.id == member?.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var groupedByYear: [(year: String, items: [Encounter])] {
        let grouped = Dictionary(grouping: list) { enc -> String in
            guard let d = enc.encounterDate else { return "未定日期" }
            return "\(Calendar.current.component(.year, from: d)) 年"
        }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!) }
    }

    var body: some View {
        Group {
            if list.isEmpty {
                EmptyStateView(icon: "clock", title: "还没有就诊记录",
                               hint: "在收件箱整理单据，或直接新建一次就诊。",
                               buttonTitle: "新建就诊") { showNew = true }
                .padding()
            } else {
                List {
                    ForEach(groupedByYear, id: \.year) { section in
                        Section(section.year) {
                            ForEach(section.items) { enc in
                                NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                                            BadgeView(text: enc.kind.label)
                                            Spacer()
                                            Text("\(enc.documents.count) 份单据").font(.caption).foregroundStyle(AppTheme.secondary)
                                        }
                                        Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                            .font(.subheadline)
                                        if let diag = enc.diagnosisText, !diag.isEmpty {
                                            Text(diag).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("\(member?.displayName ?? "") 的就诊")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNew = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showNew) {
            if let member {
                EncounterEditSheet(member: member) {
                    showNew = false
                }
            }
        }
    }
}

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
    @State private var reviewDoc: MedicalDocument?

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
                if let diag = encounter.diagnosisText {
                    LabeledContent("诊断", value: diag)
                }
                if let sum = encounter.summaryText {
                    Text(sum).font(.subheadline)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("关联疾病").foregroundStyle(AppTheme.secondary)
                        Spacer()
                        Menu("+ 关联") {
                            ForEach(conditions.filter { !$0.encounterIDs.contains(encounter.id) && $0.isActive }) { tag in
                                Button(tag.name) {
                                    tag.encounterIDs.append(encounter.id)
                                    try? context.save()
                                }
                            }
                        }
                    }
                    if !encConditions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(encConditions) { tag in
                                    HStack(spacing: 4) {
                                        Text(tag.name).font(.caption.weight(.medium))
                                        Button {
                                            tag.encounterIDs.removeAll { $0 == encounter.id }
                                            try? context.save()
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
            }

            Section("检验指标(\(encObs.count))") {
                if encObs.isEmpty {
                    Text("暂无指标，可在单据识别后自动汇总").font(.caption).foregroundStyle(AppTheme.secondary)
                }
                ForEach(encObs) { obs in
                    HStack {
                        Text(obs.indicator?.canonicalName ?? "指标").font(.subheadline)
                        Spacer()
                        Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")")
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
            }

            Section("费用汇总(\(encExpenses.count) 笔)") {
                let total = encExpenses.reduce(0) { $0 + ($1.totalCents ?? 0) }
                let selfPay = encExpenses.reduce(0) { $0 + ($1.selfPayCents ?? 0) }
                let insurance = encExpenses.reduce(0) { $0 + ($1.insurancePaidCents ?? 0) }
                let reimbursed = encExpenses.reduce(0) { $0 + ($1.reimbursedCents ?? 0) }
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

            Section {
                if encounter.documents.isEmpty {
                    Text("尚无单据，点击下方可直接补拍或导入").font(.caption).foregroundStyle(AppTheme.secondary)
                }
                ForEach(encounter.documents) { doc in
                    Button { reviewDoc = doc } label: {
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
                        Button("移回收件箱") {
                            ArchiveRepository(context: context).detachDocumentFromEncounter(doc)
                            state.toastMessage = "单据及关联记录已移回收件箱"
                        }
                        .tint(.orange)
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        if VNDocumentCameraViewController.isSupported { showScanner = true }
                        else { showFileImporter = true }
                    } label: {
                        Label("补拍/扫描", systemImage: "doc.viewfinder")
                    }
                    Spacer()
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入文件", systemImage: "doc.badge.plus")
                    }
                }
                .font(.subheadline)
            } header: {
                Text("原始单据(\(encounter.documents.count)) · 左滑可移回收件箱")
            }

            Section("关联待办(\(encTodos.count))") {
                ForEach(encTodos) { t in
                    HStack {
                        Button {
                            t.isDone.toggle()
                            try? context.save()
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
                            try? context.save()
                            NotificationService.schedule(for: t)
                            newTodoTitle = ""
                            showNewTodo = false
                            state.toastMessage = "已添加关联待办"
                        }
                        .disabled(newTodoTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else {
                    Button {
                        showNewTodo = true
                    } label: {
                        Label("添加复诊/复查待办", systemImage: "plus.circle")
                    }
                    .font(.subheadline)
                }
            }

            if !mergeableEncounters.isEmpty {
                Section("归档整理") {
                    Menu("合并其他就诊到本次…") {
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
            }
        }
        .appListBackground()
        .navigationTitle("\(encounter.encounterDate?.medicalDateString ?? "未定") \(encounter.hospital ?? "")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("编辑") { showEdit = true }
            }
            ToolbarItem(placement: .destructiveAction) {
                Button("删除", role: .destructive) { showDeleteConfirm = true }
            }
        }
        .confirmationDialog(
            "确定删除这次就诊记录吗？关联的 \(encounter.documents.count) 份单据会回到收件箱，原件不会删除。",
            isPresented: $showDeleteConfirm, titleVisibility: .visible
        ) {
            Button("删除就诊", role: .destructive) {
                for d in encounter.documents { d.encounter = nil }
                context.delete(encounter)
                try? context.save()
                state.toastMessage = "就诊已删除，单据已回到收件箱"
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showEdit) {
            if let m = encounter.member {
                EncounterEditSheet(member: m, existing: encounter) { showEdit = false }
            }
        }
        .sheet(isPresented: $showScanner) {
            DocumentScannerView(onFinish: { pages in
                for (idx, data) in pages.enumerated() {
                    importDirect(data: data, name: "补拍单据-\(idx + 1).jpg", mime: "image/jpeg", autoOpen: idx == 0)
                }
            }, onCancel: {})
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for (idx, url) in urls.enumerated() {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let mime = url.pathExtension.lowercased() == "pdf" ? "application/pdf" : "image/jpeg"
                    importDirect(data: data, name: url.lastPathComponent, mime: mime, autoOpen: idx == 0)
                }
            }
        }
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
    }

    private func importDirect(data: Data, name: String, mime: String, autoOpen: Bool) {
        guard let member = encounter.member else { return }
        DocumentIngestService.importAndRecognize(
            data: data, name: name, mime: mime, member: member, encounter: encounter, context: context,
            onStart: { state.toastMessage = "已加入本次就诊，正在本机识别…" },
            onReady: { doc in
                if autoOpen && reviewDoc == nil { reviewDoc = doc }
            },
            onError: { state.toastMessage = $0 }
        )
    }
}

struct EncounterEditSheet: View {
    let member: FamilyMember
    var existing: Encounter?
    var onDone: () -> Void
    @Environment(\.modelContext) private var context

    @State private var hasDate = true
    @State private var date = Date()
    @State private var hospital = ""
    @State private var department = ""
    @State private var kind: EncounterKind = .outpatient
    @State private var diagnosis = ""
    @State private var summary = ""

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
                TextField("医院", text: $hospital)
                TextField("科室", text: $department)
                TextField("诊断", text: $diagnosis)
                TextField("就诊摘要", text: $summary, axis: .vertical).lineLimit(3...6)
                Button("保存") {
                    let enc = existing ?? Encounter(member: member)
                    if existing == nil { context.insert(enc) }
                    enc.encounterDate = hasDate ? date : nil
                    enc.hospital = hospital.isEmpty ? nil : hospital
                    enc.department = department.isEmpty ? nil : department
                    enc.kind = kind
                    enc.diagnosisText = diagnosis.isEmpty ? nil : diagnosis
                    enc.summaryText = summary.isEmpty ? nil : summary
                    try? context.save()
                    onDone()
                }
            }
            .appListBackground()
            .navigationTitle(existing == nil ? "新建就诊" : "编辑就诊")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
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
            }
        }
    }
}

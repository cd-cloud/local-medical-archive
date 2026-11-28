import SwiftData
import SwiftUI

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

    var body: some View {
        Group {
            if list.isEmpty {
                EmptyStateView(icon: "clock", title: "还没有就诊记录",
                               hint: "在收件箱整理单据，或直接新建一次就诊。",
                               buttonTitle: "新建就诊") { showNew = true }
                .padding()
            } else {
                List(list) { enc in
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
    @State private var showEdit = false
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
        todos.filter { $0.encounter?.id == encounter.id }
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
                HStack {
                    Text("疾病").foregroundStyle(AppTheme.secondary)
                    Spacer()
                    ForEach(encConditions) { tag in
                        BadgeView(text: tag.name)
                    }
                    Menu("+ 关联") {
                        ForEach(conditions.filter { !$0.encounterIDs.contains(encounter.id) && $0.isActive }) { tag in
                            Button(tag.name) {
                                tag.encounterIDs.append(encounter.id)
                                try? context.save()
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
                    VStack(alignment: .leading) { Text("总费用").font(.caption).foregroundStyle(.secondary); Text(MoneyParser.formatYuan(total)).font(.headline) }
                    VStack(alignment: .leading) { Text("个人自付").font(.caption).foregroundStyle(.secondary); Text(MoneyParser.formatYuan(selfPay)).font(.headline) }
                    VStack(alignment: .leading) { Text("医保支付").font(.caption).foregroundStyle(.secondary); Text(MoneyParser.formatYuan(insurance)).font(.headline) }
                    VStack(alignment: .leading) { Text("已报销").font(.caption).foregroundStyle(.secondary); Text(MoneyParser.formatYuan(reimbursed)).font(.headline) }
                }
            }

            Section("原始单据(\(encounter.documents.count))") {
                ForEach(encounter.documents) { doc in
                    Button { reviewDoc = doc } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(doc.title).font(.subheadline)
                                Text(doc.kind?.label ?? "未分类").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                        }
                    }
                }
            }

            if !encTodos.isEmpty {
                Section("关联待办") {
                    ForEach(encTodos) { t in
                        HStack {
                            Image(systemName: t.isDone ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(t.isDone ? .green : .secondary)
                            Text(t.title).font(.subheadline)
                            Spacer()
                            if let due = t.dueDate { Text(due.medicalDateString).font(.caption).foregroundStyle(.secondary) }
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
                Button("删除", role: .destructive) {
                    for d in encounter.documents { d.encounter = nil }
                    context.delete(encounter)
                    try? context.save()
                    state.toastMessage = "就诊已删除，单据已回到收件箱"
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $showEdit) {
            if let m = encounter.member {
                EncounterEditSheet(member: m, existing: encounter) { showEdit = false }
            }
        }
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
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
                DatePicker("就诊日期", selection: $date, displayedComponents: .date)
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

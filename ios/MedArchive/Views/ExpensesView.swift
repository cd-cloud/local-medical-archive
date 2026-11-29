import SwiftData
import SwiftUI

struct ExpensesView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @Query(sort: \ExpenseRecord.expenseDate, order: .reverse) private var allExpenses: [ExpenseRecord]
    @State private var encounterID: UUID?
    @State private var total = ""
    @State private var selfPay = ""
    @State private var insurance = ""
    @State private var reimbursed = ""
    @State private var reimbStatus: ReimbursementStatus = .notSubmitted
    @State private var editingExpense: ExpenseRecord?

    private var memberEncounters: [Encounter] { encounters.filter { $0.member?.id == member?.id } }
    private var memberDocIDs: Set<UUID> { Set(documents.filter { $0.member?.id == member?.id }.map(\.id)) }
    /// 包含归属当前成员就诊的费用,也包含尚未归入就诊但发票归属当前成员的费用
    private var items: [ExpenseRecord] {
        let encIDs = Set(memberEncounters.map(\.id))
        return allExpenses.filter { exp in
            if let enc = exp.encounter { return encIDs.contains(enc.id) }
            if let doc = exp.document { return memberDocIDs.contains(doc.id) }
            return false
        }
    }
    private var confirmedItems: [ExpenseRecord] { items.filter(\.isConfirmed) }
    private var sumTotal: Int { confirmedItems.reduce(0) { $0 + ($1.totalCents ?? 0) } }
    private var sumSelf: Int { confirmedItems.reduce(0) { $0 + ($1.selfPayCents ?? 0) } }
    private var sumIns: Int { confirmedItems.reduce(0) { $0 + ($1.insurancePaidCents ?? 0) } }
    private var sumReimb: Int { confirmedItems.reduce(0) { $0 + ($1.reimbursedCents ?? 0) } }

    var body: some View {
        List {
            Section("合计汇总") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    summaryItem("总费用", sumTotal, tint: AppTheme.primary)
                    summaryItem("个人自付", sumSelf, tint: AppTheme.ink)
                    summaryItem("医保支付", sumIns, tint: .blue)
                    summaryItem("已报销到账", sumReimb, tint: .green)
                }
            }
            Section("录入费用") {
                Picker("关联就诊", selection: $encounterID) {
                    Text("请选择就诊").tag(UUID?.none)
                    ForEach(memberEncounters) { enc in
                        Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                    }
                }
                TextField("总费用(元)", text: $total).keyboardType(.decimalPad)
                TextField("个人自付(元)", text: $selfPay).keyboardType(.decimalPad)
                TextField("医保支付(元,可选)", text: $insurance).keyboardType(.decimalPad)
                TextField("已报销(元,可选)", text: $reimbursed).keyboardType(.decimalPad)
                Picker("报销状态", selection: $reimbStatus) {
                    ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                }
                Button("保存") {
                    guard let enc = memberEncounters.first(where: { $0.id == encounterID }),
                          let cents = MoneyParser.toCents(total) else { return }
                    context.insert(ExpenseRecord(
                        encounter: enc, expenseDate: enc.encounterDate,
                        totalCents: cents, selfPayCents: MoneyParser.toCents(selfPay),
                        insurancePaidCents: MoneyParser.toCents(insurance),
                        reimbursedCents: MoneyParser.toCents(reimbursed),
                        status: reimbStatus
                    ))
                    total = ""; selfPay = ""; insurance = ""; reimbursed = ""; reimbStatus = .notSubmitted
                    try? context.save()
                    state.toastMessage = "费用已录入"
                }
                .disabled(encounterID == nil || MoneyParser.toCents(total) == nil)
            }
            Section("明细(\(items.count)) · 点击可编辑") {
                ForEach(items) { x in
                    Button { editingExpense = x } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption).foregroundStyle(.secondary)
                                    if x.encounter == nil {
                                        BadgeView(text: "待归入就诊", tint: .orange)
                                    }
                                }
                                BadgeView(text: x.status.label, tint: x.status == .reimbursed ? .green : AppTheme.primary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(MoneyParser.formatYuan(x.totalCents)).font(.headline).foregroundStyle(AppTheme.ink)
                                Text("自付 \(MoneyParser.formatYuan(x.selfPayCents)) · 医保 \(MoneyParser.formatYuan(x.insurancePaidCents))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .appListBackground()
        .navigationTitle("费用与报销")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
        }
        .sheet(item: $editingExpense) { exp in
            ExpenseEditSheet(exp: exp) { editingExpense = nil }
        }
    }

    private func summaryItem(_ label: String, _ cents: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(MoneyParser.formatYuan(cents)).font(.headline).monospacedDigit().foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ExpenseEditSheet: View {
    @Bindable var exp: ExpenseRecord
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var date: Date
    @State private var total: String
    @State private var selfPay: String
    @State private var insurance: String
    @State private var reimbursed: String
    @State private var status: ReimbursementStatus
    @State private var notes: String
    @State private var showDeleteConfirm = false

    init(exp: ExpenseRecord, onDone: @escaping () -> Void) {
        self.exp = exp
        self.onDone = onDone
        _date = State(initialValue: exp.expenseDate ?? Date())
        _total = State(initialValue: exp.totalCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
        _selfPay = State(initialValue: exp.selfPayCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
        _insurance = State(initialValue: exp.insurancePaidCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
        _reimbursed = State(initialValue: exp.reimbursedCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
        _status = State(initialValue: exp.status)
        _notes = State(initialValue: exp.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("金额（元）") {
                    DatePicker("费用日期", selection: $date, displayedComponents: .date)
                    TextField("总费用", text: $total).keyboardType(.decimalPad)
                    TextField("个人自付", text: $selfPay).keyboardType(.decimalPad)
                    TextField("医保支付", text: $insurance).keyboardType(.decimalPad)
                    TextField("已报销到账", text: $reimbursed).keyboardType(.decimalPad)
                    Picker("报销状态", selection: $status) {
                        ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("备注（可选）", text: $notes)
                }
                Section {
                    Button("保存修改") {
                        guard let cents = MoneyParser.toCents(total) else {
                            state.toastMessage = "总费用格式不正确"
                            return
                        }
                        exp.expenseDate = date
                        exp.totalCents = cents
                        exp.selfPayCents = MoneyParser.toCents(selfPay)
                        exp.insurancePaidCents = MoneyParser.toCents(insurance)
                        exp.reimbursedCents = MoneyParser.toCents(reimbursed)
                        exp.status = status
                        exp.notes = notes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : notes
                        try? context.save()
                        state.toastMessage = "费用记录已更新"
                        onDone()
                    }
                    Button("删除此费用记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .navigationTitle("编辑费用记录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
            .confirmationDialog("确定删除这条费用记录吗？此操作不可恢复。", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    context.delete(exp)
                    try? context.save()
                    state.toastMessage = "费用记录已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

import SwiftData
import SwiftUI

struct ExpensesView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query private var encounterExpenses: [ExpenseRecord]
    @Query private var documentExpenses: [ExpenseRecord]
    @State private var showNew = false
    @State private var editingExpense: ExpenseRecord?

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        // 拆成两条单链查询按 id 合并，规避 iOS 17 CoreData 对双跳可选关系 OR 生成 INNER JOIN 漏查单边为空的记录
        _encounterExpenses = Query(
            filter: #Predicate<ExpenseRecord> { $0.encounter?.member?.id == mid },
            sort: \ExpenseRecord.expenseDate, order: .reverse
        )
        _documentExpenses = Query(
            filter: #Predicate<ExpenseRecord> { $0.document?.member?.id == mid },
            sort: \ExpenseRecord.expenseDate, order: .reverse
        )
    }

    private var memberEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }
    /// 包含归属当前成员就诊的费用,也包含尚未归入就诊但发票归属当前成员的费用
    private var items: [ExpenseRecord] {
        var seen = Set<UUID>()
        return (encounterExpenses + documentExpenses)
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.expenseDate ?? .distantPast) > ($1.expenseDate ?? .distantPast) }
    }
    private var confirmedItems: [ExpenseRecord] { items.filter(\.isConfirmed) }
    private var sumTotal: Decimal { MoneyParser.sumCents(confirmedItems.map(\.totalCents)) }
    private var sumSelf: Decimal { MoneyParser.sumCents(confirmedItems.map(\.selfPayCents)) }
    private var sumIns: Decimal { MoneyParser.sumCents(confirmedItems.map(\.insurancePaidCents)) }
    private var sumReimb: Decimal { MoneyParser.sumCents(confirmedItems.map(\.reimbursedCents)) }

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

            if items.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "yensign.circle",
                        title: "暂无费用明细",
                        hint: "扫描发票或缴费凭条会自动汇总，也可点右上角「+」手动记一笔。",
                        buttonTitle: "记一笔费用",
                        action: { showNew = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            } else {
                Section("明细(\(items.count)) · 点击可编辑") {
                    ForEach(items) { x in
                        Button { editingExpense = x } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption).foregroundStyle(.secondary)
                                        if x.encounter == nil {
                                            BadgeView(text: "待放入看病记录", tint: .orange)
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
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("费用与报销")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .disabled(member == nil)
                    .accessibilityLabel("录入费用")
            }
        }
        .sheet(isPresented: $showNew) {
            NewExpenseSheet(encounters: memberEncounters) { showNew = false }
        }
        .sheet(item: $editingExpense) { exp in
            ExpenseEditSheet(exp: exp) { editingExpense = nil }
        }
    }

    private func summaryItem(_ label: String, _ cents: Decimal, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(MoneyParser.formatYuan(cents)).font(.headline).monospacedDigit().foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NewExpenseSheet: View {
    let encounters: [Encounter]
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var encounterID: UUID?
    @State private var total = ""
    @State private var selfPay = ""
    @State private var insurance = ""
    @State private var reimbursed = ""
    @State private var reimbStatus: ReimbursementStatus = .notSubmitted
    @State private var validationError: String?

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                if encounters.isEmpty {
                    Section {
                        Text("还没有看病记录，请先在病历页拍照录入或新建一次看病后再记费用。")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                    }
                } else {
                    Section("关联看病与金额") {
                        Picker("关联看病", selection: $encounterID) {
                            Text("请选择一次看病").tag(UUID?.none)
                            ForEach(encounters) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
                        TextField("总费用（元）", text: $total).keyboardType(.decimalPad)
                        TextField("个人自付（元，可选）", text: $selfPay).keyboardType(.decimalPad)
                        TextField("医保支付（元，可选）", text: $insurance).keyboardType(.decimalPad)
                        TextField("商保/二次报销（元，可选）", text: $reimbursed).keyboardType(.decimalPad)
                        Picker("报销状态", selection: $reimbStatus) {
                            ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                        }
                        if let validationError {
                            Text(validationError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .accessibilityIdentifier("new_expense_validation_error")
                        }
                    }
                    Section {
                        Button {
                            guard let enc = encounters.first(where: { $0.id == encounterID }),
                                  let cents = MoneyParser.toCents(total) else {
                                validationError = "总费用格式不正确"
                                return
                            }
                            for (label, raw) in [("个人自付", selfPay), ("医保支付", insurance), ("商保/二次报销", reimbursed)] {
                                if !raw.trimmingCharacters(in: .whitespaces).isEmpty, MoneyParser.toCents(raw) == nil {
                                    validationError = "\(label)金额格式不正确"
                                    return
                                }
                            }
                            validationError = nil
                            context.insert(ExpenseRecord(
                                encounter: enc, expenseDate: enc.encounterDate,
                                totalCents: cents, selfPayCents: MoneyParser.toCents(selfPay),
                                insurancePaidCents: MoneyParser.toCents(insurance),
                                reimbursedCents: MoneyParser.toCents(reimbursed),
                                status: reimbStatus
                            ))
                            guard Persistence.save(context) else { return }
                            state.toastMessage = "费用已录入"
                            onDone()
                        } label: {
                            Text("保存费用")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(encounterID == nil || MoneyParser.toCents(total) == nil)
                    }
                }
            }
            .appListBackground()
            .navigationTitle("录入费用")
            .navigationBarTitleDisplayMode(.inline)
            .toast($state.toastMessage)
            .onAppear {
                if encounterID == nil { encounterID = encounters.first?.id }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
            }
        }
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
    @State private var validationError: String?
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
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("金额（元）") {
                    DatePicker("费用日期", selection: $date, displayedComponents: .date)
                    TextField("总费用", text: $total).keyboardType(.decimalPad)
                    TextField("个人自付", text: $selfPay).keyboardType(.decimalPad)
                    TextField("医保支付", text: $insurance).keyboardType(.decimalPad)
                    TextField("商保/二次报销到账", text: $reimbursed).keyboardType(.decimalPad)
                    Picker("报销状态", selection: $status) {
                        ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("备注（可选）", text: $notes)
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("expense_validation_error")
                    }
                }
                Section {
                    Button("保存修改") {
                        guard let cents = MoneyParser.toCents(total) else {
                            validationError = "总费用格式不正确"
                            return
                        }
                        for (label, raw) in [("个人自付", selfPay), ("医保支付", insurance), ("商保/二次报销到账", reimbursed)] {
                            if !raw.trimmingCharacters(in: .whitespaces).isEmpty, MoneyParser.toCents(raw) == nil {
                                validationError = "\(label)金额格式不正确"
                                return
                            }
                        }
                        validationError = nil
                        exp.expenseDate = date
                        exp.totalCents = cents
                        exp.selfPayCents = MoneyParser.toCents(selfPay)
                        exp.insurancePaidCents = MoneyParser.toCents(insurance)
                        exp.reimbursedCents = MoneyParser.toCents(reimbursed)
                        exp.status = status
                        exp.notes = notes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : notes
                        guard Persistence.save(context) else { return }
                        state.toastMessage = "费用记录已更新"
                        onDone()
                    }
                    Button("删除此费用记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .navigationTitle("编辑费用记录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
            .toast($state.toastMessage)
            .confirmationDialog("确定删除这条费用记录吗？此操作不可恢复。", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    context.delete(exp)
                    guard Persistence.save(context) else { return }
                    state.toastMessage = "费用记录已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

import SwiftData
import SwiftUI

struct ExpensesView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var encounters: [Encounter]
    @Query(sort: \ExpenseRecord.expenseDate, order: .reverse)
    private var allExpenses: [ExpenseRecord]
    @State private var showNew = false
    @State private var editingExpense: ExpenseRecord?
    @State private var selectedYear: Int? = nil
    @State private var statusFilter: StatusFilter = .all
    @State private var showStatusFilterSheet = false

    private enum StatusFilter: String, CaseIterable {
        case all, pending, reimbursed, notRequired
        var label: String {
            switch self {
            case .all: "全部状态"
            case .pending: "待报销"
            case .reimbursed: "已报销"
            case .notRequired: "无需报销"
            }
        }
        func matches(_ s: ReimbursementStatus) -> Bool {
            switch self {
            case .all: true
            case .pending: s == .notSubmitted || s == .processing || s == .partial
            case .reimbursed: s == .reimbursed
            case .notRequired: s == .notRequired
            }
        }
    }

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
    }

    private var memberEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }
    /// 包含归属当前成员就诊的费用,也包含尚未归入就诊但发票归属当前成员的费用（内存过滤规避双跳可选关系谓词真机崩溃）
    private var items: [ExpenseRecord] {
        ArchiveSummary.memberExpenses(
            allExpenses, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id))
        ).sorted { ($0.expenseDate ?? .distantPast) > ($1.expenseDate ?? .distantPast) }
    }
    private var confirmedItems: [ExpenseRecord] { items.filter(\.isConfirmed) }

    private var availableYears: [Int] {
        ArchiveSummary.availableExpenseYears(confirmedItems)
    }

    private var filteredItems: [ExpenseRecord] {
        confirmedItems.filter { exp in
            if let selectedYear {
                guard let d = exp.expenseDate, Calendar(identifier: .gregorian).component(.year, from: d) == selectedYear else { return false }
            }
            return statusFilter.matches(exp.status)
        }
    }

    private var totals: ArchiveSummary.ExpenseTotals { ArchiveSummary.expenseTotals(filteredItems) }
    private var sumTotal: Decimal { totals.total }
    private var sumSelf: Decimal { totals.selfPay }
    private var sumIns: Decimal { totals.insurancePaid }
    private var sumReimb: Decimal { totals.reimbursed }

    var body: some View {
        List {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                Section {
                    MemberSwitcher(current: member)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !confirmedItems.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            yearChip(title: "全部年份", year: nil)
                            ForEach(availableYears, id: \.self) { year in
                                yearChip(title: "\(year) 年", year: year)
                            }
                            Button {
                                showStatusFilterSheet = true
                            } label: {
                                HStack(spacing: 4) {
                                    Text(statusFilter.label).font(.caption.weight(.medium))
                                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(statusFilter == .all ? AppTheme.ink : AppTheme.primary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(statusFilter == .all ? AppTheme.surface : AppTheme.primarySoft, in: Capsule())
                                .overlay(Capsule().stroke(AppTheme.line.opacity(0.4)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("expense_status_filter")
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowSeparator(.hidden)
                }
            }

            Section(selectedYear.map { "\($0) 年汇总" } ?? "合计汇总") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    summaryItem("总费用", sumTotal, tint: AppTheme.primary)
                    summaryItem("个人自付", sumSelf, tint: AppTheme.ink)
                    summaryItem("医保支付", sumIns, tint: AppTheme.info)
                    summaryItem("已报销到账", sumReimb, tint: AppTheme.positive)
                }
            }

            if confirmedItems.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "yensign.circle",
                        title: "暂无费用明细",
                        hint: "扫描发票或缴费凭条会自动汇总，也可点右上角「记费用」手动记一笔。",
                        buttonTitle: "记一笔费用",
                        action: { showNew = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            } else if filteredItems.isEmpty {
                Section {
                    Text("当前筛选条件下没有费用记录")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            } else {
                Section("明细(\(filteredItems.count)) · 点击可编辑") {
                    ForEach(filteredItems, id: \.id) { x in
                        let place = x.encounter?.hospital ?? x.document?.hospital ?? "手动记录"
                        let diag = x.encounter?.diagnosisText?.nilIfEmpty?.medicalDiagnosisDisplay
                        Button { editingExpense = x } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(place)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(1)
                                    if let diag {
                                        Text(diag)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 6) {
                                        Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption2).foregroundStyle(.secondary)
                                        BadgeView(
                                            text: x.status.label,
                                            tint: x.status == .reimbursed ? AppTheme.positive : (x.status == .notRequired ? AppTheme.secondary : AppTheme.warning)
                                        )
                                        if x.encounter == nil {
                                            BadgeView(text: "未关联就诊", tint: AppTheme.warning)
                                        }
                                    }
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(MoneyParser.formatYuan(x.totalCents)).font(.headline).foregroundStyle(AppTheme.ink)
                                    Text("自付 \(MoneyParser.formatYuan(x.selfPayCents)) · 医保 \(MoneyParser.formatYuan(x.insurancePaidCents))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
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
            if !effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNew = true } label: {
                    if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    } else {
                        Label("记费用", systemImage: "plus")
                            .font(.subheadline.weight(.medium))
                    }
                }
                .disabled(member == nil)
                .accessibilityLabel("记费用")
            }
        }
        .onChange(of: member?.id) { _, _ in
            selectedYear = nil
            statusFilter = .all
        }
        .sheet(isPresented: $showStatusFilterSheet) {
            OptionListSheet(
                title: "报销状态",
                items: StatusFilter.allCases.map { f in
                    OptionListItem(id: f.rawValue, title: f.label, isSelected: self.statusFilter == f,
                                   action: { self.statusFilter = f })
                }
            )
        }
        .sheet(isPresented: $showNew) {
            NewExpenseSheet(encounters: memberEncounters) { showNew = false }
        }
        .sheet(item: $editingExpense) { exp in
            ExpenseEditSheet(exp: exp) { editingExpense = nil }
        }
    }

    private func yearChip(title: String, year: Int?) -> some View {
        let active = selectedYear == year
        return Button {
            selectedYear = year
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(active ? AppTheme.onPrimary : AppTheme.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("expense_year_\(year.map(String.init) ?? "all")")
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
    @State private var reimbStatus: ReimbursementStatus = .notRequired
    @State private var validationError: String?

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                if encounters.isEmpty {
                    Section {
                        Text("还没有就诊记录。请先点左上角「取消」，再点底部「+」里的「记一次就诊」新建一次后再记费用。")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                    }
                } else {
                    Section("关联看病与金额") {
                        Picker("关联看病", selection: $encounterID) {
                            Text("请选择一次看病").tag(UUID?.none)
                            ForEach(encounters, id: \.id) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
                            .pickerStyle(.navigationLink)
                        TextField("总费用（元）", text: $total).keyboardType(.decimalPad)
                        TextField("个人自付（元，可选）", text: $selfPay).keyboardType(.decimalPad)
                        TextField("医保支付（元，可选）", text: $insurance).keyboardType(.decimalPad)
                        TextField("商保/二次报销（元，可选）", text: $reimbursed).keyboardType(.decimalPad)
                        Picker("报销状态", selection: $reimbStatus) {
                            ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                        }
                            .pickerStyle(.navigationLink)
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
                            guard Persistence.update(context, {
                                context.insert(ExpenseRecord(
                                    encounter: enc, expenseDate: enc.encounterDate,
                                    totalCents: cents, selfPayCents: MoneyParser.toCents(selfPay),
                                    insurancePaidCents: MoneyParser.toCents(insurance),
                                    reimbursedCents: MoneyParser.toCents(reimbursed),
                                    status: reimbStatus
                                ))
                            }) else { return }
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
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("录入费用")
            .navigationBarTitleDisplayMode(.inline)
            .toast($state.toastMessage)
            .onAppear {
                if encounterID == nil { encounterID = encounters.first?.id }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                KeyboardBarToolbar.dismissItem()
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
    @State private var selectedEncounterID: UUID?
    @Query private var memberEncounters: [Encounter]

    init(exp: ExpenseRecord, onDone: @escaping () -> Void) {
        self.exp = exp
        self.onDone = onDone
        _selectedEncounterID = State(initialValue: exp.encounter?.id)
        let mid: UUID = (exp.member?.id ?? exp.encounter?.member?.id ?? exp.document?.member?.id).orUnmatchable
        _memberEncounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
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
                        .pickerStyle(.navigationLink)
                    TextField("备注（可选）", text: $notes)
                    Picker("关联就诊", selection: $selectedEncounterID) {
                        Text("暂不关联就诊").tag(UUID?.none)
                        ForEach(memberEncounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }, id: \.id) { enc in
                            Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") \(enc.hospital ?? "未知医院")").tag(UUID?.some(enc.id))
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("expense_encounter_picker")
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
                        let cleanedNotes = notes.trimmingCharacters(in: .whitespaces)
                        guard Persistence.update(context, {
                            exp.expenseDate = date
                            exp.totalCents = cents
                            exp.selfPayCents = MoneyParser.toCents(selfPay)
                            exp.insurancePaidCents = MoneyParser.toCents(insurance)
                            exp.reimbursedCents = MoneyParser.toCents(reimbursed)
                            exp.status = status
                            exp.notes = cleanedNotes.isEmpty ? nil : cleanedNotes
                            exp.encounter = selectedEncounterID.flatMap { id in memberEncounters.first { $0.id == id } }
                            if exp.member == nil { exp.member = exp.encounter?.member ?? exp.document?.member }
                        }) else { return }
                        state.toastMessage = "费用记录已更新"
                        onDone()
                    }
                    Button("删除此费用记录", role: .destructive) { showDeleteConfirm = true }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑费用记录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
            .confirmationDialog("确定删除这条费用记录吗？此操作不可恢复。", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    guard Persistence.update(context, { context.delete(exp) }) else { return }
                    state.toastMessage = "费用记录已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

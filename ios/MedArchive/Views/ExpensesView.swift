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
            return true
        }
    }

    private var totals: ArchiveSummary.ExpenseTotals { ArchiveSummary.expenseTotals(filteredItems) }
    private var sumTotal: Decimal { totals.total }
    private var sumSelf: Decimal { totals.selfPay }
    private var sumIns: Decimal { totals.insurancePaid }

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
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowSeparator(.hidden)
                }
            }

            Section(selectedYear.map { "\($0) 年汇总" } ?? "合计汇总") {
                LazyVGrid(
                    columns: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize
                        ? [GridItem(.flexible())]
                        : Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                    spacing: 10
                ) {
                    summaryItem("总费用", sumTotal, tint: AppTheme.primary)
                    summaryItem("个人自付", sumSelf, tint: AppTheme.ink)
                    summaryItem("医保支付", sumIns, tint: AppTheme.info)
                }
            }

            if confirmedItems.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "yensign.circle",
                        title: "暂无费用明细",
                        hint: "扫描发票或缴费凭条会自动汇总到这里。",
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
                Section("明细（\(filteredItems.count)）") {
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
                                    HStack(spacing: 6) {
                                        Text(x.expenseDate?.medicalDateString ?? "未定日期")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                        if x.encounter == nil {
                                            BadgeView(text: "未关联就诊", tint: AppTheme.warning)
                                        }
                                    }
                                    if let diag {
                                        Text(diag)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(MoneyParser.formatYuan(x.totalCents))
                                        .font(.headline)
                                        .monospacedDigit()
                                        .foregroundStyle(AppTheme.ink)
                                    Text("自付 \(MoneyParser.formatYuan(x.selfPayCents)) · 医保 \(MoneyParser.formatYuan(x.insurancePaidCents))")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .multilineTextAlignment(.trailing)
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
                .padding(.vertical, 9)
                .frame(minHeight: 36)
                .contentShape(Capsule())
                .background(active ? AppTheme.primary : AppTheme.primarySoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("expense_year_\(year.map(String.init) ?? "all")")
    }

    private func summaryItem(_ label: String, _ cents: Decimal, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(AppTheme.secondary)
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
    @State private var selfPayEditedByUser = false
    @State private var lastAutoSelfPay = ""
    @State private var validationError: String?

    private var validationResult: ExpenseAmountValidationResult {
        ExpenseAmountValidator.validate(total: total, selfPay: selfPay, insurance: insurance)
    }

    private func autoFillSelfPayIfNeeded() {
        guard !selfPayEditedByUser, let totalCents = MoneyParser.toCents(total) else { return }
        let insuranceCents = MoneyParser.toCents(insurance) ?? 0
        let formatted = String(format: "%.2f", Double(max(0, totalCents - insuranceCents)) / 100)
        lastAutoSelfPay = formatted
        if selfPay != formatted {
            selfPay = formatted
        }
    }

    private func saveExpense() {
        let result = validationResult
        guard result.blockingMessage == nil, let cents = result.totalCents,
              let enc = encounters.first(where: { $0.id == encounterID }) else {
            validationError = result.blockingMessage ?? (encounterID == nil ? "请选择一次看病" : "总费用格式不正确")
            return
        }
        validationError = nil
        guard Persistence.update(context, {
            context.insert(ExpenseRecord(
                encounter: enc, expenseDate: enc.encounterDate,
                totalCents: cents, selfPayCents: result.selfPayCents,
                insurancePaidCents: result.insuranceCents,
                reimbursedCents: nil,
                status: .notRequired
            ))
        }) else { return }
        state.toastMessage = "费用已录入"
        onDone()
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                if encounters.isEmpty {
                    Section {
                        Text("请先新建一次就诊后再记费用")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                    }
                } else {
                    Section {
                        Picker("关联看病", selection: $encounterID) {
                            Text("请选择一次看病").tag(UUID?.none)
                            ForEach(encounters, id: \.id) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
                            .pickerStyle(.navigationLink)
                            .accessibilityIdentifier("expense_encounter_picker")
                        expenseAmountRow(title: "总费用", identifier: "总费用（元）", text: $total)
                        expenseAmountRow(title: "医保支付", identifier: "医保支付（元，可选）", text: $insurance)
                        expenseAmountRow(title: "个人自付", identifier: "个人自付（元，可选）", text: $selfPay)
                        if let errorMessage = validationResult.blockingMessage ?? validationError {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(AppTheme.abnormal)
                                .accessibilityIdentifier("new_expense_validation_error")
                        } else if let differenceHint = validationResult.differenceHint {
                            Text(differenceHint)
                                .font(.caption)
                                .foregroundStyle(AppTheme.warning)
                                .accessibilityIdentifier("new_expense_difference_hint")
                        }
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
            .onChange(of: total) { _, _ in
                autoFillSelfPayIfNeeded()
            }
            .onChange(of: insurance) { _, _ in
                autoFillSelfPayIfNeeded()
            }
            .onChange(of: selfPay) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                    selfPayEditedByUser = false
                } else if newValue != lastAutoSelfPay {
                    selfPayEditedByUser = true
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                if !encounters.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存费用", action: saveExpense)
                            .accessibilityIdentifier("save_new_expense_button")
                            .disabled(encounterID == nil || validationResult.blockingMessage != nil)
                    }
                }
                KeyboardBarToolbar.dismissItem()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
    @State private var notes: String
    @State private var validationError: String?
    @State private var showDeleteConfirm = false
    @State private var dateEditedByUser = false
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
        _notes = State(initialValue: exp.notes ?? "")
    }

    private var validationResult: ExpenseAmountValidationResult {
        ExpenseAmountValidator.validate(total: total, selfPay: selfPay, insurance: insurance)
    }

    private func saveChanges() {
        let result = validationResult
        guard result.blockingMessage == nil, let cents = result.totalCents else {
            validationError = result.blockingMessage ?? "总费用格式不正确"
            return
        }
        validationError = nil
        let cleanedNotes = notes.trimmingCharacters(in: .whitespaces)
        guard Persistence.update(context, {
            if dateEditedByUser { exp.expenseDate = date }
            exp.totalCents = cents
            exp.selfPayCents = result.selfPayCents
            exp.insurancePaidCents = result.insuranceCents
            exp.notes = cleanedNotes.isEmpty ? nil : cleanedNotes
            exp.encounter = selectedEncounterID.flatMap { id in memberEncounters.first { $0.id == id } }
            if exp.member == nil { exp.member = exp.encounter?.member ?? exp.document?.member }
        }) else { return }
        state.toastMessage = "费用记录已更新"
        onDone()
    }

    private func deleteExpense() {
        guard Persistence.update(context, { context.delete(exp) }) else { return }
        state.toastMessage = "费用记录已删除"
        onDone()
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section {
                    DatePicker("费用日期", selection: $date, displayedComponents: .date)
                        .onChange(of: date) { _, _ in dateEditedByUser = true }
                    expenseAmountRow(title: "总费用", identifier: "总费用", text: $total)
                    expenseAmountRow(title: "医保支付", identifier: "医保支付", text: $insurance)
                    expenseAmountRow(title: "个人自付", identifier: "个人自付", text: $selfPay)
                    TextField("备注（可选）", text: $notes)
                    Picker("关联就诊", selection: $selectedEncounterID) {
                        Text("暂不关联就诊").tag(UUID?.none)
                        ForEach(memberEncounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }, id: \.id) { enc in
                            Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") \(enc.hospital ?? "未知医院")").tag(UUID?.some(enc.id))
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("expense_encounter_picker")
                    if let errorMessage = validationResult.blockingMessage ?? validationError {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("expense_validation_error")
                    } else if let differenceHint = validationResult.differenceHint {
                        Text(differenceHint)
                            .font(.caption)
                            .foregroundStyle(AppTheme.warning)
                            .accessibilityIdentifier("edit_expense_difference_hint")
                    }
                }
                Section {
                    if showDeleteConfirm {
                        Text("确定删除这条费用记录吗？此操作不可恢复。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.abnormal)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(role: .destructive, action: deleteExpense) {
                            Text("删除")
                                .foregroundStyle(AppTheme.abnormal)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("expense_delete_confirm_button")
                        Button {
                            showDeleteConfirm = false
                        } label: {
                            Text("取消")
                                .foregroundStyle(AppTheme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("expense_delete_cancel_button")
                    } else {
                        Button(role: .destructive) { showDeleteConfirm = true } label: {
                            Text("删除此费用记录")
                                .foregroundStyle(AppTheme.abnormal)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑费用记录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存修改", action: saveChanges)
                        .disabled(validationResult.blockingMessage != nil)
                }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}


private func expenseAmountRow(title: String, identifier: String, text: Binding<String>) -> some View {
    HStack(spacing: 12) {
        Text(title)
            .foregroundStyle(AppTheme.ink)
        Spacer(minLength: 8)
        TextField("0.00", text: text)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(AppTheme.ink)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }
}

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct MoreView: View {
    let member: FamilyMember?
    var body: some View {
        List {
            Section("档案管理") {
                NavigationLink("疾病档案", destination: ConditionsView())
                NavigationLink("待办事项", destination: TodosView(member: member))
                NavigationLink("费用与报销", destination: ExpensesView(member: member))
                NavigationLink("统一搜索", destination: GlobalSearchView(member: member))
            }
            Section {
                NavigationLink("设置与隐私", destination: SettingsView())
            } footer: {
                Text("数据仅保存在本机 · 本系统不提供诊断、治疗或用药建议")
            }
        }
        .appListBackground()
        .navigationTitle("全部功能")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
        }
    }
}

struct ConditionsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ConditionTag.name) private var conditions: [ConditionTag]
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("添加疾病分类（如：高血压）", text: $newName)
                    Button("添加") {
                        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        _ = ArchiveRepository(context: context).findOrCreateCondition(name: newName)
                        newName = ""
                        try? context.save()
                    }
                }
            }
            ForEach(conditions.filter(\.isActive)) { tag in
                NavigationLink(destination: ConditionDetailView(tag: tag)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tag.name).font(.headline)
                        Text("关联 \(tag.encounterIDs.count) 次就诊 · \(tag.documentIDs.count) 份单据")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { idxSet in
                let active = conditions.filter(\.isActive)
                for i in idxSet { context.delete(active[i]) }
                try? context.save()
            }
        }
        .appListBackground()
        .navigationTitle("疾病档案")
    }
}

/// 疾病详情:查看该疾病关联的历次就诊与原始单据
struct ConditionDetailView: View {
    @Bindable var tag: ConditionTag
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @State private var reviewDoc: MedicalDocument?

    private var linkedEncounters: [Encounter] {
        encounters.filter { tag.encounterIDs.contains($0.id) }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }
    private var linkedDocs: [MedicalDocument] {
        documents.filter { tag.documentIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        List {
            Section("关联就诊(\(linkedEncounters.count))") {
                if linkedEncounters.isEmpty {
                    Text("在就诊详情页点击「+ 关联」可将就诊归入此疾病").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(linkedEncounters) { enc in
                    NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                .font(.subheadline.weight(.medium))
                            Text("\(enc.member?.displayName ?? "") \(enc.diagnosisText ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("关联单据(\(linkedDocs.count))") {
                ForEach(linkedDocs) { doc in
                    Button { reviewDoc = doc } label: {
                        HStack {
                            Text(doc.title).font(.subheadline).foregroundStyle(AppTheme.ink)
                            Spacer()
                            Text(doc.documentDate?.medicalDateString ?? "").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle(tag.name)
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
    }
}

struct TodosView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Query(sort: \ActionItemRecord.dueDate) private var allTodos: [ActionItemRecord]
    @State private var title = ""
    @State private var dueDate = Date()
    @State private var editingTodo: ActionItemRecord?

    private var items: [ActionItemRecord] {
        allTodos.filter { $0.member?.id == member?.id && !$0.isCancelled }
            .sorted { ($0.isDone ? 1 : 0) < ($1.isDone ? 1 : 0) }
    }

    var body: some View {
        List {
            Section("新建待办") {
                TextField("如：3个月后复查糖化血红蛋白", text: $title)
                DatePicker("截止日期", selection: $dueDate, displayedComponents: .date)
                Button("添加") {
                    guard let member, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    let todo = ActionItemRecord(member: member, title: title.trimmingCharacters(in: .whitespaces), dueDate: dueDate)
                    context.insert(todo)
                    title = ""
                    try? context.save()
                    NotificationService.schedule(for: todo)
                }
                .disabled(member == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section("点击可编辑，左滑可删除") {
                ForEach(items) { t in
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
                        Button { editingTodo = t } label: {
                            VStack(alignment: .leading) {
                                Text(t.title).strikethrough(t.isDone).foregroundStyle(AppTheme.ink)
                                HStack(spacing: 6) {
                                    BadgeView(text: t.kind.label, tint: AppTheme.secondary)
                                    if let due = t.dueDate {
                                        Text(t.isOverdue ? "已逾期 · \(due.medicalDateString)" : "截止 \(due.medicalDateString)")
                                            .font(.caption).foregroundStyle(t.isOverdue ? .red : .secondary)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        let todo = items[idx]
                        NotificationService.cancel(for: todo.id)
                        context.delete(todo)
                    }
                    try? context.save()
                }
            }
        }
        .appListBackground()
        .navigationTitle("待办事项")
        .sheet(item: $editingTodo) { todo in
            TodoEditSheet(todo: todo) { editingTodo = nil }
        }
    }
}

struct TodoEditSheet: View {
    @Bindable var todo: ActionItemRecord
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var title: String
    @State private var dueDate: Date
    @State private var hasDue: Bool
    @State private var kind: ActionKind
    @State private var status: String
    @State private var instructions: String

    init(todo: ActionItemRecord, onDone: @escaping () -> Void) {
        self.todo = todo
        self.onDone = onDone
        _title = State(initialValue: todo.title)
        _dueDate = State(initialValue: todo.dueDate ?? Date())
        _hasDue = State(initialValue: todo.dueDate != nil)
        _kind = State(initialValue: todo.kind)
        _status = State(initialValue: todo.isDone ? "done" : (todo.isCancelled ? "cancelled" : "pending"))
        _instructions = State(initialValue: todo.instructionsText ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("待办内容") {
                    TextField("标题", text: $title)
                    Picker("类型", selection: $kind) {
                        ForEach(ActionKind.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("状态", selection: $status) {
                        Text("待处理").tag("pending")
                        Text("已完成").tag("done")
                        Text("已取消").tag("cancelled")
                    }
                    Toggle("设置截止日期", isOn: $hasDue)
                    if hasDue {
                        DatePicker("截止日期", selection: $dueDate, displayedComponents: .date)
                    }
                    TextField("备注/医嘱说明（可选）", text: $instructions, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    Button("保存修改") {
                        let trimmed = title.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        todo.title = trimmed
                        todo.kind = kind
                        todo.dueDate = hasDue ? dueDate : nil
                        todo.isDone = status == "done"
                        todo.isCancelled = status == "cancelled"
                        todo.instructionsText = instructions.trimmingCharacters(in: .whitespaces).isEmpty ? nil : instructions
                        try? context.save()
                        NotificationService.schedule(for: todo)
                        state.toastMessage = "待办已更新"
                        onDone()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("删除此待办", role: .destructive) {
                        NotificationService.cancel(for: todo.id)
                        context.delete(todo)
                        try? context.save()
                        state.toastMessage = "待办已删除"
                        onDone()
                    }
                }
            }
            .appListBackground()
            .navigationTitle("编辑待办")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
        }
    }
}

struct ExpensesView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var encounters: [Encounter]
    @Query(sort: \ExpenseRecord.expenseDate, order: .reverse) private var allExpenses: [ExpenseRecord]
    @State private var encounterID: UUID?
    @State private var total = ""
    @State private var selfPay = ""
    @State private var insurance = ""
    @State private var reimbursed = ""
    @State private var reimbStatus: ReimbursementStatus = .notSubmitted
    @State private var editingExpense: ExpenseRecord?

    private var memberEncounters: [Encounter] { encounters.filter { $0.member?.id == member?.id } }
    private var items: [ExpenseRecord] {
        let ids = Set(memberEncounters.map(\.id))
        return allExpenses.filter { $0.encounter.map({ ids.contains($0.id) }) ?? false }
    }
    private var sumTotal: Int { items.reduce(0) { $0 + ($1.totalCents ?? 0) } }
    private var sumSelf: Int { items.reduce(0) { $0 + ($1.selfPayCents ?? 0) } }
    private var sumIns: Int { items.reduce(0) { $0 + ($1.insurancePaidCents ?? 0) } }
    private var sumReimb: Int { items.reduce(0) { $0 + ($1.reimbursedCents ?? 0) } }

    var body: some View {
        List {
            Section("合计汇总") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    summaryItem("总费用", sumTotal)
                    summaryItem("个人自付", sumSelf)
                    summaryItem("医保支付", sumIns)
                    summaryItem("已报销到账", sumReimb)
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
                                Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption).foregroundStyle(.secondary)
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
        .sheet(item: $editingExpense) { exp in
            ExpenseEditSheet(exp: exp) { editingExpense = nil }
        }
    }

    private func summaryItem(_ label: String, _ cents: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(MoneyParser.formatYuan(cents)).font(.headline).monospacedDigit()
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
                    Button("删除此费用记录", role: .destructive) {
                        context.delete(exp)
                        try? context.save()
                        state.toastMessage = "费用记录已删除"
                        onDone()
                    }
                }
            }
            .appListBackground()
            .navigationTitle("编辑费用记录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
        }
    }
}

struct GlobalSearchView: View {
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @State private var query = ""
    @State private var reviewDoc: MedicalDocument?

    private var memberEncounters: [Encounter] {
        encounters.filter { $0.member?.id == member?.id }
    }
    private var matchedEncounters: [Encounter] {
        guard !query.isEmpty else { return [] }
        return memberEncounters.filter {
            ($0.hospital ?? "").localizedStandardContains(query)
                || ($0.diagnosisText ?? "").localizedStandardContains(query)
                || ($0.summaryText ?? "").localizedStandardContains(query)
        }
    }
    private var matchedDocs: [MedicalDocument] {
        guard !query.isEmpty else { return [] }
        let encIDs = Set(memberEncounters.map(\.id))
        return documents.filter { doc in
            let belongs = doc.member?.id == member?.id || doc.encounter.map({ encIDs.contains($0.id) }) ?? false
            guard belongs else { return false }
            return doc.title.localizedStandardContains(query)
                || (doc.hospital ?? "").localizedStandardContains(query)
                || (doc.ocrText ?? "").localizedStandardContains(query)
        }
    }

    var body: some View {
        List {
            if !matchedEncounters.isEmpty {
                Section("就诊") {
                    ForEach(matchedEncounters) { enc in
                        NavigationLink(destination: EncounterDetailView(encounter: enc)) {
                            Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "") \(enc.diagnosisText ?? "")")
                        }
                    }
                }
            }
            if !matchedDocs.isEmpty {
                Section("单据全文") {
                    ForEach(matchedDocs) { doc in
                        Button { reviewDoc = doc } label: {
                            HStack {
                                Text(doc.title).foregroundStyle(AppTheme.ink)
                                Spacer()
                                Text(doc.documentDate?.medicalDateString ?? "").font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !query.isEmpty && matchedEncounters.isEmpty && matchedDocs.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .appListBackground()
        .navigationTitle("统一搜索")
        .searchable(text: $query, prompt: "医院、药名、检查项目、关键词")
        .sheet(item: $reviewDoc) { doc in DocumentReviewSheet(doc: doc) }
    }
}

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppLockService.self) private var lockService
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var name = ""
    @State private var birthYear = ""
    @State private var memberNotes = ""
    @State private var editingMember: FamilyMember?
    @State private var showClearDemoConfirm = false
    @State private var backupPassword = ""
    @State private var exportURL: URL?
    @State private var showImporter = false
    @State private var pendingImportData: Data?
    @State private var importPassword = ""
    @State private var showImportPasswordAlert = false
    @State private var notifyEnabled = NotificationService.isEnabled

    private var hasDemo: Bool { members.contains { $0.notes == "虚构演示数据" } }

    var body: some View {
        @Bindable var lock = lockService
        Form {
            Section("家庭成员（点击可编辑或删除）") {
                ForEach(members) { m in
                    Button { editingMember = m } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.displayName).foregroundStyle(AppTheme.ink)
                                    if m.id == state.selectedMemberID {
                                        BadgeView(text: "当前", tint: AppTheme.primary)
                                    }
                                }
                                if let notes = m.notes, !notes.isEmpty {
                                    Text(notes).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let y = m.birthYear { Text("\(y) 年生").font(.caption).foregroundStyle(.secondary) }
                            Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                TextField("姓名/称呼", text: $name)
                TextField("出生年份(可选,如 1958)", text: $birthYear).keyboardType(.numberPad)
                TextField("备注(过敏史、血型等,可选)", text: $memberNotes)
                Button("添加") { addMember() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section("安全与提醒") {
                Toggle("启动时使用面容 / 密码锁定", isOn: $lock.isEnabled)
                Toggle("待办到期当天上午 9 点本地提醒", isOn: Binding(
                    get: { notifyEnabled },
                    set: { newVal in
                        if newVal {
                            Task {
                                let granted = await NotificationService.requestAuthorization()
                                notifyEnabled = granted
                                if granted { NotificationService.rescheduleAll(context: context) }
                            }
                        } else {
                            NotificationService.isEnabled = false
                            notifyEnabled = false
                        }
                    }
                ))
                Text("所有原件与结构化数据仅保存在本机，锁屏时由 iOS 完整数据保护加密；提醒为纯本地通知，无统计或广告 SDK。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("备份与电脑互传") {
                SecureField("备份密码(可选,设置后使用 AES-GCM 加密)", text: $backupPassword)
                Button("导出备份包(AirDrop / 文件 / 电脑)") {
                    do {
                        exportURL = try BackupService(context: context).exportBackup(password: backupPassword)
                    } catch {
                        state.toastMessage = error.localizedDescription
                    }
                }
                Button("从备份包导入(自动去重合并)") {
                    showImporter = true
                }
                Text("备份包(.lma-backup)包含全部档案数据与原始单据，可通过 AirDrop 发送到 Mac，或保存到「文件」App 换机迁移。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("演示数据") {
                if hasDemo {
                    Button("清除虚构演示数据", role: .destructive) { showClearDemoConfirm = true }
                } else {
                    Button("载入虚构演示数据") {
                        ArchiveRepository(context: context).loadDemoIfNeeded()
                        state.toastMessage = "演示数据已载入"
                    }
                }
            }
            Section("关于") {
                LabeledContent("版本", value: "0.2.0 (iOS 独立版)")
                Text("本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。字段级医疗信息请人工核对确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .appListBackground()
        .navigationTitle("设置")
        .sheet(item: $editingMember) { m in
            MemberEditSheet(member: m) { editingMember = nil }
        }
        .sheet(item: $exportURL) { url in
            ShareSheet(items: [url])
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip, .data]) { result in
            guard case .success(let url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if BackupService.needsPassword(for: data) {
                pendingImportData = data
                importPassword = ""
                showImportPasswordAlert = true
            } else {
                performImport(data: data, password: "")
            }
        }
        .alert("请输入备份密码", isPresented: $showImportPasswordAlert) {
            SecureField("备份密码", text: $importPassword)
            Button("取消", role: .cancel) { pendingImportData = nil }
            Button("解密并导入") {
                if let data = pendingImportData { performImport(data: data, password: importPassword) }
                pendingImportData = nil
            }
        }
        .confirmationDialog("确定清除虚构演示数据吗？你自己的家庭成员与记录不受影响。",
                            isPresented: $showClearDemoConfirm, titleVisibility: .visible) {
            Button("清除演示数据", role: .destructive) {
                ArchiveRepository(context: context).clearDemoData()
                state.toastMessage = "演示数据已清除"
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func addMember() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return }
        let trimmedYear = birthYear.trimmingCharacters(in: .whitespaces)
        let currentYear = Calendar.current.component(.year, from: Date())
        var year: Int?
        if !trimmedYear.isEmpty {
            guard let parsed = Int(trimmedYear), (1900...currentYear).contains(parsed) else {
                state.toastMessage = "请输入有效的出生年份（1900–\(currentYear)），或留空"
                return
            }
            year = parsed
        }
        let notes = memberNotes.trimmingCharacters(in: .whitespaces)
        let m = FamilyMember(displayName: trimmedName, birthYear: year, notes: notes.isEmpty ? nil : notes)
        context.insert(m)
        name = ""
        birthYear = ""
        memberNotes = ""
        try? context.save()
        state.selectedMemberID = m.id
    }

    private func performImport(data: Data, password: String) {
        do {
            let count = try BackupService(context: context).importBackup(archiveData: data, password: password)
            state.toastMessage = "备份导入完成，新增 \(count) 条记录"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

struct MemberEditSheet: View {
    @Bindable var member: FamilyMember
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allMembers: [FamilyMember]
    @State private var name: String
    @State private var birthYear: String
    @State private var notes: String
    @State private var showDeleteConfirm = false

    private var recordCount: Int {
        member.documents.count + member.encounters.count + member.observations.count + member.actionItems.count
    }

    init(member: FamilyMember, onDone: @escaping () -> Void) {
        self.member = member
        self.onDone = onDone
        _name = State(initialValue: member.displayName)
        _birthYear = State(initialValue: member.birthYear.map(String.init) ?? "")
        _notes = State(initialValue: member.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("成员信息") {
                    TextField("姓名/称呼", text: $name)
                    TextField("出生年份(可选)", text: $birthYear).keyboardType(.numberPad)
                    TextField("备注(过敏史、血型等)", text: $notes, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    Button("保存修改") {
                        let trimmedName = name.trimmingCharacters(in: .whitespaces)
                        guard !trimmedName.isEmpty else { return }
                        let currentYear = Calendar.current.component(.year, from: Date())
                        let yRaw = birthYear.trimmingCharacters(in: .whitespaces)
                        if !yRaw.isEmpty {
                            guard let y = Int(yRaw), (1900...currentYear).contains(y) else {
                                state.toastMessage = "请输入有效的出生年份（1900–\(currentYear)）"
                                return
                            }
                            member.birthYear = y
                        } else {
                            member.birthYear = nil
                        }
                        member.displayName = trimmedName
                        member.notes = notes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : notes
                        try? context.save()
                        state.toastMessage = "成员信息已更新"
                        onDone()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    if allMembers.count > 1 {
                        Button("删除此成员", role: .destructive) { showDeleteConfirm = true }
                    }
                }
            }
            .appListBackground()
            .navigationTitle("编辑家庭成员")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) } }
            .confirmationDialog(
                recordCount > 0
                    ? "「\(member.displayName)」名下有 \(recordCount) 条档案/单据记录，删除成员将一并删除这些本地记录，确定继续吗？"
                    : "确定删除成员「\(member.displayName)」吗？",
                isPresented: $showDeleteConfirm, titleVisibility: .visible
            ) {
                Button("删除成员及名下记录", role: .destructive) {
                    ArchiveRepository(context: context).deleteMember(member)
                    if state.selectedMemberID == member.id {
                        state.selectedMemberID = allMembers.first(where: { $0.id != member.id })?.id
                    }
                    state.toastMessage = "成员已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

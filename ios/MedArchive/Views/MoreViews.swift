import SwiftData
import SwiftUI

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
                VStack(alignment: .leading, spacing: 4) {
                    Text(tag.name).font(.headline)
                    Text("关联 \(tag.encounterIDs.count) 次就诊 · \(tag.documentIDs.count) 份单据")
                        .font(.caption).foregroundStyle(.secondary)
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

struct TodosView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Query(sort: \ActionItemRecord.dueDate) private var allTodos: [ActionItemRecord]
    @State private var title = ""
    @State private var dueDate = Date()

    private var items: [ActionItemRecord] {
        allTodos.filter { $0.member?.id == member?.id }
    }

    var body: some View {
        List {
            Section("新建待办") {
                TextField("如：3个月后复查糖化血红蛋白", text: $title)
                DatePicker("截止日期", selection: $dueDate, displayedComponents: .date)
                Button("添加") {
                    guard let member, !title.isEmpty else { return }
                    let todo = ActionItemRecord(member: member, title: title, dueDate: dueDate)
                    context.insert(todo)
                    title = ""
                    try? context.save()
                    NotificationService.schedule(for: todo)
                }
                .disabled(member == nil || title.isEmpty)
            }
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
                    VStack(alignment: .leading) {
                        Text(t.title).strikethrough(t.isDone)
                        if let due = t.dueDate {
                            Text(t.isOverdue ? "已逾期 · \(due.medicalDateString)" : "截止 \(due.medicalDateString)")
                                .font(.caption).foregroundStyle(t.isOverdue ? .red : .secondary)
                        }
                    }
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
        .appListBackground()
        .navigationTitle("待办事项")
    }
}

struct ExpensesView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Query private var encounters: [Encounter]
    @Query(sort: \ExpenseRecord.expenseDate, order: .reverse) private var allExpenses: [ExpenseRecord]
    @State private var encounterID: UUID?
    @State private var total = ""
    @State private var selfPay = ""

    private var memberEncounters: [Encounter] { encounters.filter { $0.member?.id == member?.id } }
    private var items: [ExpenseRecord] {
        let ids = Set(memberEncounters.map(\.id))
        return allExpenses.filter { $0.encounter.map({ ids.contains($0.id) }) ?? false }
    }

    var body: some View {
        List {
            Section("录入费用") {
                Picker("关联就诊", selection: $encounterID) {
                    Text("请选择就诊").tag(UUID?.none)
                    ForEach(memberEncounters) { enc in
                        Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                    }
                }
                TextField("总费用(元)", text: $total).keyboardType(.decimalPad)
                TextField("个人自付(元)", text: $selfPay).keyboardType(.decimalPad)
                Button("保存") {
                    guard let enc = memberEncounters.first(where: { $0.id == encounterID }),
                          let cents = MoneyParser.toCents(total) else { return }
                    context.insert(ExpenseRecord(
                        encounter: enc, expenseDate: enc.encounterDate,
                        totalCents: cents, selfPayCents: MoneyParser.toCents(selfPay)
                    ))
                    total = ""; selfPay = ""
                    try? context.save()
                }
                .disabled(encounterID == nil || MoneyParser.toCents(total) == nil)
            }
            Section("明细(\(items.count))") {
                ForEach(items) { x in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(x.expenseDate?.medicalDateString ?? "未定日期").font(.caption)
                            Picker("报销状态", selection: Binding(get: { x.status }, set: { x.status = $0; try? context.save() })) {
                                ForEach(ReimbursementStatus.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(MoneyParser.formatYuan(x.totalCents)).font(.headline)
                            Text("自付 \(MoneyParser.formatYuan(x.selfPayCents))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("费用与报销")
    }
}

struct GlobalSearchView: View {
    let member: FamilyMember?
    @Query private var encounters: [Encounter]
    @Query private var documents: [MedicalDocument]
    @State private var query = ""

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
                        Text(doc.title)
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
            Section("家庭成员") {
                ForEach(members) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(m.displayName)
                            Spacer()
                            if let y = m.birthYear { Text("\(y) 年生").font(.caption).foregroundStyle(.secondary) }
                        }
                        if let notes = m.notes, !notes.isEmpty {
                            Text(notes).font(.caption).foregroundStyle(.secondary)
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
                LabeledContent("版本", value: "0.1.3 (iOS 独立版)")
                Text("本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。字段级医疗信息请人工核对确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .appListBackground()
        .navigationTitle("设置")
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
        context.insert(FamilyMember(displayName: trimmedName, birthYear: year, notes: notes.isEmpty ? nil : notes))
        name = ""
        birthYear = ""
        memberNotes = ""
        try? context.save()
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

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

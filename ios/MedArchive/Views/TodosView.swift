import SwiftData
import SwiftUI

struct TodosView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \ActionItemRecord.dueDate) private var allTodos: [ActionItemRecord]
    @State private var showNew = false
    @State private var editingTodo: ActionItemRecord?

    static func inferredKind(for title: String) -> ActionKind {
        if title.contains("报销") { return .reimbursement }
        // 主行动是复查/检查时优先归为检查,避免「复查并取报告」被误归为取资料
        if title.range(of: "复查|复诊|检查|检验|彩超|B超|CT|MRI|抽血|化验|拆线|换药", options: .regularExpression) != nil {
            return .exam
        }
        if title.contains("报告") || title.contains("资料") || title.contains("病历") || title.contains("发票") {
            return .document
        }
        return .followup
    }

    private var items: [ActionItemRecord] {
        allTodos.filter { $0.member?.id == member?.id && !$0.isCancelled }
            .sorted { ($0.isDone ? 1 : 0) < ($1.isDone ? 1 : 0) }
    }

    var body: some View {
        List {
            if items.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "bell.badge",
                        title: "暂无待办事项",
                        hint: "复查、取报告、报销等提醒都可以记在这里，点右上角「+」添加。",
                        buttonTitle: "新建待办",
                        action: { showNew = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            } else {
                Section("点圆圈打勾，点文字编辑，左滑删除") {
                    ForEach(items) { t in
                        HStack(spacing: 12) {
                            Button {
                                t.isDone.toggle()
                                guard Persistence.save(context) else { return }
                                NotificationService.schedule(for: t)
                            } label: {
                                Image(systemName: t.isDone ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(t.isDone ? .green : AppTheme.primary)
                            }
                            .buttonStyle(.plain)

                            Button { editingTodo = t } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t.title)
                                        .font(.subheadline.weight(.medium))
                                        .strikethrough(t.isDone)
                                        .foregroundStyle(t.isDone ? .secondary : AppTheme.ink)
                                    HStack(spacing: 6) {
                                        BadgeView(text: t.kind.label, tint: AppTheme.secondary)
                                        if let due = t.dueDate {
                                            Text(t.isOverdue ? "已逾期 · \(due.medicalDateString)" : "截止 \(due.medicalDateString)")
                                                .font(.caption)
                                                .monospacedDigit()
                                                .foregroundStyle(t.isOverdue ? .red : .secondary)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            let todo = items[idx]
                            NotificationService.cancel(for: todo.id)
                            context.delete(todo)
                        }
                        guard Persistence.save(context) else { return }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("待办事项")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .disabled(member == nil)
                    .accessibilityLabel("新建待办")
            }
        }
        .sheet(isPresented: $showNew) {
            if let member {
                NewTodoSheet(member: member) { showNew = false }
            }
        }
        .sheet(item: $editingTodo) { todo in
            TodoEditSheet(todo: todo) { editingTodo = nil }
        }
    }
}

private struct NewTodoSheet: View {
    let member: FamilyMember
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var title = ""
    @State private var hasDue = true
    @State private var dueDate = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("提醒内容") {
                    TextField("如：3 个月后复查糖化血红蛋白", text: $title)
                    Toggle("设置截止日期", isOn: $hasDue)
                    if hasDue {
                        DatePicker("截止日期", selection: $dueDate, displayedComponents: .date)
                    }
                }
                Section {
                    Button {
                        let trimmed = title.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        let todo = ActionItemRecord(
                            member: member,
                            title: trimmed,
                            kind: TodosView.inferredKind(for: trimmed),
                            dueDate: hasDue ? dueDate : nil
                        )
                        context.insert(todo)
                        guard Persistence.save(context) else { return }
                        NotificationService.schedule(for: todo)
                        NotificationService.promptForReminderIfNeeded(dueDate: hasDue ? dueDate : nil, state: state, context: context)
                        state.toastMessage = "待办已添加"
                        onDone()
                    } label: {
                        Text("保存待办")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .appListBackground()
            .navigationTitle("新建待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
            }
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
                        guard Persistence.save(context) else { return }
                        NotificationService.schedule(for: todo)
                        if hasDue && status == "pending" {
                            NotificationService.promptForReminderIfNeeded(dueDate: dueDate, state: state, context: context)
                        }
                        state.toastMessage = "待办已更新"
                        onDone()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("删除此待办", role: .destructive) {
                        NotificationService.cancel(for: todo.id)
                        context.delete(todo)
                        guard Persistence.save(context) else { return }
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

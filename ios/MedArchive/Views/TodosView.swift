import SwiftData
import SwiftUI

struct TodosView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Query(sort: \ActionItemRecord.dueDate) private var allTodos: [ActionItemRecord]
    @State private var title = ""
    @State private var kind: ActionKind = .followup
    @State private var hasDue = true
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
                Picker("类型", selection: $kind) {
                    ForEach(ActionKind.allCases) { Text($0.label).tag($0) }
                }
                Toggle("设置截止日期", isOn: $hasDue)
                if hasDue {
                    DatePicker("截止日期", selection: $dueDate, displayedComponents: .date)
                }
                Button("添加") {
                    guard let member, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    let todo = ActionItemRecord(
                        member: member,
                        title: title.trimmingCharacters(in: .whitespaces),
                        kind: kind,
                        dueDate: hasDue ? dueDate : nil
                    )
                    context.insert(todo)
                    title = ""
                    try? context.save()
                    NotificationService.schedule(for: todo)
                }
                .disabled(member == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section("点击可编辑，左滑可删除") {
                if items.isEmpty {
                    Text("暂无待办事项").font(.caption).foregroundStyle(.secondary)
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
        }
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

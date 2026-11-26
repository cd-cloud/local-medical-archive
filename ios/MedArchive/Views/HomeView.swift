import SwiftData
import SwiftUI

struct HomeView: View {
    let member: FamilyMember?
    var onAddMember: (() -> Void)? = nil
    @Environment(AppState.self) private var state
    @Query private var documents: [MedicalDocument]
    @Query private var encounters: [Encounter]
    @Query private var todos: [ActionItemRecord]
    @Query private var expenses: [ExpenseRecord]

    private var memberEncounters: [Encounter] {
        encounters.filter { $0.member?.id == member?.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }
    private var inboxCount: Int {
        documents.filter { $0.encounter == nil && ($0.member?.id == member?.id) }.count
    }
    private var pendingTodos: [ActionItemRecord] {
        todos.filter { $0.member?.id == member?.id && !$0.isDone && !$0.isCancelled }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }
    private var yearExpenseCents: Int {
        let year = Calendar.current.component(.year, from: Date())
        let encIDs = Set(memberEncounters.map(\.id))
        return expenses.filter {
            guard $0.isConfirmed, let enc = $0.encounter, encIDs.contains(enc.id), let d = $0.expenseDate else { return false }
            return Calendar.current.component(.year, from: d) == year
        }.reduce(0) { $0 + ($1.totalCents ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if member == nil {
                    VStack(spacing: 16) {
                        EmptyStateView(icon: "person.crop.circle.badge.plus", title: "先添加一位家庭成员",
                                       hint: "所有病历资料都挂在成员名下，仅保存在本机。")
                        if let onAddMember {
                            Button(action: onAddMember) {
                                Label("添加家庭成员", systemImage: "person.badge.plus")
                                    .font(.headline)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(member!.displayName) 的档案")
                                .font(.title2.weight(.bold))
                            Text("就诊资料总览 · 数据仅保存在本机")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        Spacer()
                        Button {
                            state.selectedTab = .inbox
                        } label: {
                            Label("扫描单据", systemImage: "doc.viewfinder")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        StatCard(title: "待整理单据", value: "\(inboxCount)",
                                 tint: inboxCount > 0 ? .orange : AppTheme.ink) { state.selectedTab = .inbox }
                        StatCard(title: "逾期待办", value: "\(pendingTodos.filter(\.isOverdue).count)",
                                 tint: pendingTodos.contains(where: \.isOverdue) ? .red : AppTheme.ink) { state.selectedTab = .more }
                        StatCard(title: "今年医疗费用", value: MoneyParser.formatYuan(yearExpenseCents),
                                 tint: AppTheme.primary) { state.selectedTab = .more }
                        StatCard(title: "累计就诊记录", value: "\(memberEncounters.count) 次") { state.selectedTab = .encounters }
                    }

                    SectionCard(title: "近期待办", actionTitle: "全部待办") {
                        if pendingTodos.isEmpty {
                            Text("暂无待办事项").font(.subheadline).foregroundStyle(AppTheme.secondary).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 12)
                        } else {
                            ForEach(pendingTodos.prefix(3)) { t in
                                HStack {
                                    BadgeView(text: t.kind.label, tint: t.isOverdue ? .red : AppTheme.secondary)
                                    Text(t.title).font(.subheadline).lineLimit(1)
                                    Spacer()
                                    if let due = t.dueDate {
                                        Text(due.medicalDateString).font(.caption).monospacedDigit()
                                            .foregroundStyle(t.isOverdue ? .red : AppTheme.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    SectionCard(title: "近期就诊", actionTitle: "时间线") {
                        if memberEncounters.isEmpty {
                            Text("还没有就诊记录，去收件箱扫描第一份单据吧").font(.subheadline).foregroundStyle(AppTheme.secondary).padding(.vertical, 12)
                        } else {
                            ForEach(memberEncounters.prefix(3)) { enc in
                                NavigationLink {
                                    EncounterDetailView(encounter: enc)
                                } label: {
                                    HStack {
                                        Text(enc.encounterDate?.medicalDateString ?? "未定日期").font(.caption).monospacedDigit().foregroundStyle(AppTheme.secondary)
                                        Text(enc.hospital ?? "未知医院").font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationBarHidden(true)
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    var actionTitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let actionTitle {
                    Text(actionTitle).font(.caption).foregroundStyle(AppTheme.primary)
                }
            }
            content
        }
        .padding(16)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.gray.opacity(0.12)))
    }
}

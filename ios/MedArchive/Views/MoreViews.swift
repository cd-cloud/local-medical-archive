import SwiftData
import SwiftUI

/// 「我的」Tab：收敛全部低频与管理工具（待办、费用、疾病标签、AI 批量整理、家人与隐私设置）
struct MoreView: View {
    let member: FamilyMember?
    @Environment(AppState.self) private var state
    @Query private var todos: [ActionItemRecord]
    @Query private var expenses: [ExpenseRecord]
    @Query private var documents: [MedicalDocument]
    @Query private var encounters: [Encounter]
    @State private var showGuide = false
    @State private var showReplayIntro = false
    @State private var pendingReplayIntro = false

    private var pendingTodoCount: Int {
        todos.filter { $0.member?.id == member?.id && !$0.isDone && !$0.isCancelled }.count
    }

    private var yearExpenseCents: Decimal {
        let year = Calendar.current.component(.year, from: Date())
        let encIDs = Set(encounters.filter { $0.member?.id == member?.id }.map(\.id))
        let docIDs = Set(documents.filter { $0.member?.id == member?.id }.map(\.id))
        let included = expenses.filter { exp in
            guard exp.isConfirmed, let d = exp.expenseDate else { return false }
            let belongs = exp.encounter.map({ encIDs.contains($0.id) })
                ?? exp.document.map({ docIDs.contains($0.id) })
                ?? false
            return belongs && Calendar.current.component(.year, from: d) == year
        }
        return MoneyParser.sumCents(included.map(\.totalCents))
    }

    var body: some View {
        List {
            if let member {
                Section {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(AppTheme.primarySoft)
                                .frame(width: 44, height: 44)
                            Text(String(member.displayName.prefix(1)))
                                .font(.headline)
                                .foregroundStyle(AppTheme.primary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(member.displayName) 的档案")
                                .font(.headline)
                            Text("资料默认保存在本机")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                        }
                        Spacer()
                        MemberSwitcher(current: member)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("健康工具") {
                NavigationLink(value: MoreDestination.todos) {
                    HStack {
                        Label("待办事项", systemImage: "bell.badge")
                        Spacer()
                        if pendingTodoCount > 0 {
                            Text("\(pendingTodoCount)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                        }
                    }
                }
                NavigationLink(value: MoreDestination.expenses) {
                    HStack {
                        Label("费用与报销", systemImage: "yensign.circle")
                        Spacer()
                        if yearExpenseCents > 0 {
                            Text(MoneyParser.formatYuan(yearExpenseCents))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.secondary)
                        }
                    }
                }
                NavigationLink(value: MoreDestination.conditions) {
                    Label("疾病档案", systemImage: "cross.case")
                }
                NavigationLink(value: MoreDestination.aiOrganize) {
                    Label("AI 批量整理旧病历", systemImage: "sparkles")
                }
            }

            Section {
                Button {
                    showGuide = true
                } label: {
                    Label("新手指引与隐私说明", systemImage: "questionmark.circle")
                }
                .foregroundStyle(AppTheme.ink)
                .accessibilityIdentifier("open_user_guide")

                NavigationLink(value: MoreDestination.settings) {
                    Label("设置与备份", systemImage: "gearshape")
                }
            } footer: {
                Text("数据仅保存在本机 · 本系统不提供诊断、治疗或用药建议")
            }
        }
        .appListBackground()
        .navigationTitle("我的")
        .sheet(isPresented: $showGuide, onDismiss: {
            // 等指南页完全关闭后再弹出重播引导,避免同帧连续 present 被 UIKit 丢弃
            if pendingReplayIntro {
                pendingReplayIntro = false
                showReplayIntro = true
            }
        }) {
            AppGuideView(onReplayWelcome: {
                pendingReplayIntro = true
                showGuide = false
            })
        }
        .sheet(isPresented: $showReplayIntro) {
            NavigationStack {
                OnboardingIntroPager(finishTitle: "完成指引") { showReplayIntro = false }
                    .background(AppTheme.bg)
                    .navigationTitle("新手指引")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showReplayIntro = false }
                        }
                    }
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

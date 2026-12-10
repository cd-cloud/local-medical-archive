import SwiftData
import SwiftUI

/// 「我的」Tab：收敛全部低频与管理工具（费用、疾病标签、家人与隐私设置）
struct MoreView: View {
    let member: FamilyMember?
    @Environment(AppState.self) private var state
    @Query private var encounterExpenses: [ExpenseRecord]
    @Query private var documentExpenses: [ExpenseRecord]
    @Query private var activeMedications: [MedicationRecord]
    @State private var showGuide = false
    @State private var showReplayIntro = false
    @State private var pendingReplayIntro = false

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _encounterExpenses = Query(filter: #Predicate<ExpenseRecord> {
            $0.isConfirmed && $0.encounter?.member?.id == mid
        })
        _documentExpenses = Query(filter: #Predicate<ExpenseRecord> {
            $0.isConfirmed && $0.document?.member?.id == mid
        })
        _activeMedications = Query(filter: #Predicate<MedicationRecord> {
            $0.isConfirmed && $0.isActive && $0.member?.id == mid
        })
    }

    private var yearExpenseCents: Decimal {
        let year = Calendar.current.component(.year, from: Date())
        var seen = Set<UUID>()
        let included = (encounterExpenses + documentExpenses).filter { exp in
            guard seen.insert(exp.id).inserted, let d = exp.expenseDate else { return false }
            return Calendar.current.component(.year, from: d) == year
        }
        return MoneyParser.sumCents(included.map(\.totalCents))
    }

    var body: some View {
        List {
            if let member {
                Section {
                    NavigationLink(value: MoreDestination.familyMembers) {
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
                                    .foregroundStyle(AppTheme.ink)
                                    .lineLimit(1)
                                Text("查看或编辑成员资料、添加家人")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("more_member_card")
                }
            }

            Section("健康工具") {
                NavigationLink(value: MoreDestination.medications) {
                    HStack {
                        Label("在服药清单", systemImage: "pills")
                        Spacer()
                        if !activeMedications.isEmpty {
                            Text("\(activeMedications.count) 种在服")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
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
                    Label("设置", systemImage: "gearshape")
                }
            } footer: {
                Text("数据仅保存在本机 · 本系统不提供诊断、治疗或用药建议")
            }
        }
        .appListBackground()
        .navigationTitle("我的")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
        }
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

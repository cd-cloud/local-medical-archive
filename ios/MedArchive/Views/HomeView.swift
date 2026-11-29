import SwiftData
import SwiftUI
import VisionKit

struct HomeView: View {
    let member: FamilyMember?
    var onAddMember: (() -> Void)? = nil
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var showScanner = false
    @State private var scanningCount = 0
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
    /// 包含归属该成员就诊的已确认费用,以及尚未归入就诊但发票原件归属该成员的已确认费用
    private var yearExpenseCents: Int {
        let year = Calendar.current.component(.year, from: Date())
        let encIDs = Set(memberEncounters.map(\.id))
        let docIDs = Set(documents.filter { $0.member?.id == member?.id }.map(\.id))
        return expenses.filter { exp in
            guard exp.isConfirmed, let d = exp.expenseDate else { return false }
            let belongs = exp.encounter.map({ encIDs.contains($0.id) })
                ?? exp.document.map({ docIDs.contains($0.id) })
                ?? false
            return belongs && Calendar.current.component(.year, from: d) == year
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(member!.displayName) 的档案")
                                .font(.title2.weight(.bold))
                            MemberSwitcher(current: member)
                        }
                        Spacer()
                        Button {
                            if VNDocumentCameraViewController.isSupported {
                                showScanner = true
                            } else {
                                state.selectedTab = .inbox
                            }
                        } label: {
                            Label(scanningCount > 0 ? "识别中…" : "扫描单据", systemImage: "doc.viewfinder")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(scanningCount > 0)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        StatCard(title: "待整理单据", value: "\(inboxCount)", icon: "tray.full",
                                 tint: inboxCount > 0 ? .orange : AppTheme.ink) { state.selectedTab = .inbox }
                        StatCard(title: "逾期待办", value: "\(pendingTodos.filter(\.isOverdue).count)", icon: "bell.badge",
                                 tint: pendingTodos.contains(where: \.isOverdue) ? .red : AppTheme.ink) {
                            state.navigateToMore(.todos)
                        }
                        StatCard(title: "今年医疗费用", value: MoneyParser.formatYuan(yearExpenseCents), icon: "yensign.circle",
                                 tint: AppTheme.primary) {
                            state.navigateToMore(.expenses)
                        }
                        StatCard(title: "累计就诊记录", value: "\(memberEncounters.count) 次", icon: "clock.arrow.circlepath") {
                            state.selectedTab = .encounters
                        }
                    }

                    SectionCard(title: "近期待办", actionTitle: "全部待办 →", onAction: { state.navigateToMore(.todos) }) {
                        if pendingTodos.isEmpty {
                            Text("暂无待办事项").font(.subheadline).foregroundStyle(AppTheme.secondary).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 12)
                        } else {
                            ForEach(pendingTodos.prefix(3)) { t in
                                Button {
                                    state.navigateToMore(.todos)
                                } label: {
                                    HStack {
                                        BadgeView(text: t.kind.label, tint: t.isOverdue ? .red : AppTheme.secondary)
                                        Text(t.title).font(.subheadline).foregroundStyle(AppTheme.ink).lineLimit(1)
                                        Spacer()
                                        if let due = t.dueDate {
                                            Text(due.medicalDateString).font(.caption).monospacedDigit()
                                                .foregroundStyle(t.isOverdue ? .red : AppTheme.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    SectionCard(title: "近期就诊", actionTitle: "时间线 →", onAction: { state.selectedTab = .encounters }) {
                        if memberEncounters.isEmpty {
                            Text("还没有就诊记录，去收件箱扫描第一份单据吧").font(.subheadline).foregroundStyle(AppTheme.secondary).padding(.vertical, 12)
                        } else {
                            ForEach(memberEncounters.prefix(3)) { enc in
                                NavigationLink {
                                    EncounterDetailView(encounter: enc)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                                                .font(.caption).monospacedDigit().foregroundStyle(AppTheme.secondary)
                                            BadgeView(text: enc.kind.label)
                                            Spacer()
                                            Text("\(enc.documents.count) 份单据").font(.caption2).foregroundStyle(AppTheme.secondary)
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                                        }
                                        Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                                            .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        if let diag = enc.diagnosisText, !diag.isEmpty {
                                            Text(diag).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                        }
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
        .sheet(isPresented: $showScanner) {
            DocumentScannerView(onFinish: { pages in
                guard let member else { return }
                var batchIDs: [UUID] = []
                for (idx, data) in pages.enumerated() {
                    DocumentIngestService.importAndRecognize(
                        data: data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg",
                        member: member, context: context,
                        onStart: { scanningCount += 1 },
                        onFinish: { scanningCount = max(0, scanningCount - 1) },
                        onIngested: { doc in batchIDs.append(doc.id) },
                        onReady: { _ in },
                        onError: { state.toastMessage = $0 }
                    )
                }
                if !batchIDs.isEmpty {
                    state.pendingReviewBatchIDs = batchIDs
                    state.selectedTab = .inbox
                    state.autoReviewDocID = batchIDs[0]
                }
            }, onCancel: {})
            .ignoresSafeArea()
        }
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let actionTitle {
                    if let onAction {
                        Button(actionTitle, action: onAction)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                    } else {
                        Text(actionTitle).font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                }
            }
            content
        }
        .padding(16)
        .appCardBackground(cornerRadius: 16)
    }
}

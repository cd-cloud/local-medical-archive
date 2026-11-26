import SwiftData
import SwiftUI

@MainActor
@Observable
final class AppState {
    var selectedMemberID: UUID?
    var selectedTab: AppTab = .home
    var toastMessage: String?

    func selectMember(from members: [FamilyMember]) {
        if let id = selectedMemberID, members.contains(where: { $0.id == id }) { return }
        selectedMemberID = members.first?.id
    }
}

enum AppTab: String, Hashable {
    case home, inbox, encounters, indicators, more
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @State private var state: AppState = {
        let s = AppState()
        #if DEBUG
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-InitialTab"),
           let raw = ProcessInfo.processInfo.arguments[safe: idx + 1],
           let tab = AppTab(rawValue: raw) {
            s.selectedTab = tab
        }
        #endif
        return s
    }()
    @State private var showOnboarding = false

    private var currentMember: FamilyMember? {
        members.first(where: { $0.id == state.selectedMemberID }) ?? members.first
    }

    var body: some View {
        TabView(selection: $state.selectedTab) {
            NavigationStack { HomeView(member: currentMember, onAddMember: { showOnboarding = true }) }
                .tabItem { Label("首页", systemImage: "house") }
                .tag(AppTab.home)

            NavigationStack { InboxView(member: currentMember) }
                .tabItem { Label("收件箱", systemImage: "tray") }
                .tag(AppTab.inbox)

            NavigationStack { EncountersView(member: currentMember) }
                .tabItem { Label("就诊", systemImage: "clock") }
                .tag(AppTab.encounters)

            NavigationStack { IndicatorsView(member: currentMember) }
                .tabItem { Label("指标", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.indicators)

            NavigationStack { MoreView(member: currentMember) }
                .tabItem { Label("更多", systemImage: "ellipsis.circle") }
                .tag(AppTab.more)
        }
        .environment(state)
        .toast($state.toastMessage)
        .onAppear { state.selectMember(from: members) }
        .onChange(of: members.map(\.id)) { _, _ in
            state.selectMember(from: members)
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingSheet {
                state.selectMember(from: members)
                showOnboarding = false
            }
            .environment(\.modelContext, context)
        }
        .onChange(of: members.isEmpty, initial: true) { _, isEmpty in
            if isEmpty && !ProcessInfo.processInfo.arguments.contains("-DemoMode") {
                showOnboarding = true
            }
        }
    }
}

struct OnboardingSheet: View {
    @Environment(\.modelContext) private var context
    var onDone: () -> Void
    @State private var name = ""
    @State private var birthYear = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("先添加一位家庭成员（自己或家人），所有病历资料都会按成员独立归档，仅保存在本机。")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                }
                Section("家庭成员") {
                    TextField("姓名或称呼（如：本人 / 妈妈）", text: $name)
                    TextField("出生年份（可选，如：1958）", text: $birthYear).keyboardType(.numberPad)
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }
                Section {
                    Button("创建并开始使用") { create() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("先载入虚构演示数据看看效果") {
                        ArchiveRepository(context: context).loadDemoIfNeeded()
                        onDone()
                    }
                } footer: {
                    Text("本系统仅用于个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。演示数据均为虚构。")
                }
            }
            .navigationTitle("欢迎使用就诊档案")
            .interactiveDismissDisabled()
        }
    }

    private func create() {
        let trimmedYear = birthYear.trimmingCharacters(in: .whitespaces)
        let currentYear = Calendar.current.component(.year, from: Date())
        var year: Int?
        if !trimmedYear.isEmpty {
            guard let parsed = Int(trimmedYear), (1900...currentYear).contains(parsed) else {
                errorMessage = "请输入有效的出生年份（1900–\(currentYear)），或留空"
                return
            }
            year = parsed
        }
        let member = FamilyMember(displayName: name.trimmingCharacters(in: .whitespaces), birthYear: year)
        context.insert(member)
        try? context.save()
        onDone()
    }
}

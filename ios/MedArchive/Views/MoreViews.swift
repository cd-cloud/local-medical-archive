import SwiftData
import SwiftUI

struct MoreView: View {
    let member: FamilyMember?
    var body: some View {
        List {
            Section("档案管理") {
                NavigationLink("疾病档案", value: MoreDestination.conditions)
                NavigationLink("待办事项", value: MoreDestination.todos)
                NavigationLink("费用与报销", value: MoreDestination.expenses)
                NavigationLink("统一搜索", value: MoreDestination.search)
            }
            Section {
                NavigationLink("设置与隐私", value: MoreDestination.settings)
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

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

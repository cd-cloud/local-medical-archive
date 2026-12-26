import SwiftData
import SwiftUI

/// 全局成员切换胶囊:任意页面一键切换就诊人或新增家人
struct MemberSwitcher: View {
    let current: FamilyMember?
    /// 仅首页/「我的」根页的全局切换传 true 清空跨成员页面栈；子页面工具栏内的就地切换保持当前页不清栈
    var resetsNavigationStack: Bool = false
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showMemberSheet = false

    private var memberSheetItems: OptionListSheet {
        let memberItems = members.map { m in
            OptionListItem(id: m.id.uuidString, title: m.displayName, icon: "person.crop.circle",
                           isSelected: m.id == current?.id,
                           action: {
                               if resetsNavigationStack {
                                   state.switchSelectedMember(to: m.id)
                               } else {
                                   state.selectedMemberID = m.id
                               }
                           })
        }
        var actionItems: [OptionListItem] = []
        if current?.isDemo == true {
            actionItems.append(OptionListItem(id: "demo-own", title: "建我自己的档案（退出演示）",
                                              icon: "person.crop.circle.badge.checkmark",
                                              dismissFirst: true,
                                              action: {
                                                  guard state.guardWritableArchive() else { return }
                                                  state.clearDemoAfterCreatingMember = true
                                                  state.showAddMember = true
                                              }))
        }
        actionItems.append(OptionListItem(id: "add-member", title: "添加家庭成员",
                                          icon: "person.badge.plus", dismissFirst: true,
                                          action: { state.showAddMember = true }))
        var sections = [OptionListSection(id: "members", header: nil, items: memberItems)]
        sections.append(OptionListSection(id: "actions", header: nil, items: actionItems))
        return OptionListSheet(title: "切换家庭成员", sections: sections)
    }

    var body: some View {
        Button {
            showMemberSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.subheadline)
                    .dynamicTypeSize(.large)
                Text(current?.displayName ?? "选择成员")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)
                    .frame(maxWidth: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 160 : 92, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .dynamicTypeSize(.large)
            }
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(AppTheme.primarySoft, in: Capsule())
        }
        .fixedSize(horizontal: !effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize, vertical: true)
        .buttonStyle(.plain)
        .accessibilityLabel("当前成员：\(current?.displayName ?? "未选择")，切换家庭成员")
        .accessibilityIdentifier("member_switcher")
        .sheet(isPresented: $showMemberSheet) {
            memberSheetItems
        }
    }
}

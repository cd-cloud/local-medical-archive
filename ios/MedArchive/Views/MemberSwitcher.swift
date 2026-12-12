import SwiftData
import SwiftUI

/// 全局成员切换胶囊:任意页面一键切换就诊人或新增家人
struct MemberSwitcher: View {
    let current: FamilyMember?
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Menu {
            ForEach(members, id: \.id) { m in
                Button {
                    state.selectedMemberID = m.id
                } label: {
                    if m.id == current?.id {
                        Label(m.displayName, systemImage: "checkmark")
                    } else {
                        Text(m.displayName)
                    }
                }
            }
            if current?.isDemo == true {
                Divider()
                Button {
                    guard state.guardWritableArchive() else { return }
                    guard Persistence.update(context, { try ArchiveRepository(context: context).clearDemoData() }) else { return }
                    state.showAddMember = true
                } label: {
                    Label("建我自己的档案（退出演示）", systemImage: "person.crop.circle.badge.checkmark")
                }
            }
            Divider()
            Button {
                state.showAddMember = true
            } label: {
                Label("添加家庭成员", systemImage: "person.badge.plus")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.subheadline)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(current?.displayName ?? "选择成员")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 52 : 132, alignment: .leading)
            .foregroundStyle(AppTheme.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(AppTheme.primarySoft, in: Capsule())
        }
        .accessibilityLabel("当前成员：\(current?.displayName ?? "未选择")，切换家庭成员")
        .accessibilityIdentifier("member_switcher")
    }
}

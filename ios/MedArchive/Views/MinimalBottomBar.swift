import SwiftUI

/// 极简三格底栏：左「病历」、中超大「+」、右「我的」
struct MinimalBottomBar: View {
    @Binding var selectedTab: AppTab
    let badgeCount: Int
    let onTapRecordsAgain: () -> Void
    let onTapMoreAgain: () -> Void
    let onTapPlus: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(spacing: 0) {
                Button {
                    if selectedTab == .records { onTapRecordsAgain() }
                    selectedTab = .records
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: selectedTab == .records ? "doc.text.fill" : "doc.text")
                                .font(.system(size: 20, weight: .medium))
                            if badgeCount > 0 {
                                Circle()
                                    .fill(AppTheme.warning)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 6, y: -2)
                            }
                        }
                        Text("病历")
                            .font(.caption2.weight(selectedTab == .records ? .semibold : .regular))
                    }
                    .foregroundStyle(selectedTab == .records ? AppTheme.primary : AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab_records")
                .accessibilityAddTraits(selectedTab == .records ? .isSelected : [])

                Button(action: onTapPlus) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AppTheme.primary)
                            .frame(width: 58, height: 40)
                            .shadow(color: AppTheme.primary.opacity(0.28), radius: 6, y: 3)
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(AppTheme.onPrimary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加就诊或单据")
                .accessibilityIdentifier("tab_add")

                Button {
                    if selectedTab == .more { onTapMoreAgain() }
                    selectedTab = .more
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: selectedTab == .more ? "person.fill" : "person")
                            .font(.system(size: 20, weight: .medium))
                        Text("我的")
                            .font(.caption2.weight(selectedTab == .more ? .semibold : .regular))
                    }
                    .foregroundStyle(selectedTab == .more ? AppTheme.primary : AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab_more")
                .accessibilityAddTraits(selectedTab == .more ? .isSelected : [])
            }
            .padding(.horizontal, 12)
            .background(AppTheme.surface)
        }
    }
}

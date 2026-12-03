import SwiftData
import SwiftUI

/// 极简聚焦主屏（「病历」Tab）：
/// 顶部像短视频 App 一样极简：左成员切换 · 中「看病 | 指标」轻切 · 右搜索；
/// 无数据时只给一个清晰引导行动；有数据时仅在有待办/待整理单据时出现动态提醒条，其余空间留给干净的病历时间线。
struct HomeView: View {
    let member: FamilyMember?
    var onAddMember: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var documents: [MedicalDocument]
    @Query private var encounters: [Encounter]
    @Query private var todos: [ActionItemRecord]
    @Query private var observations: [ObservationRecord]

    @State private var showManualEncounter = false

    private var memberEncounters: [Encounter] {
        encounters.filter { $0.member?.id == member?.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var groupedByYear: [(year: String, items: [Encounter])] {
        let grouped = Dictionary(grouping: memberEncounters) { enc -> String in
            guard let d = enc.encounterDate else { return "未定日期" }
            return "\(Calendar.current.component(.year, from: d)) 年"
        }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!) }
    }

    private var inboxCount: Int {
        documents.filter { $0.encounter == nil && ($0.member?.id == member?.id) }.count
    }

    private var pendingTodos: [ActionItemRecord] {
        todos.filter { $0.member?.id == member?.id && !$0.isDone && !$0.isCancelled }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    private func abnormalCount(for enc: Encounter) -> Int {
        observations.filter { obs in
            guard obs.encounter?.id == enc.id, obs.isConfirmed, let v = obs.valueNumeric else { return false }
            if let hi = obs.referenceHigh, v > hi { return true }
            if let lo = obs.referenceLow, v < lo { return true }
            return false
        }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader

            if member == nil {
                noMemberView
            } else if state.recordsSubTab == .indicators {
                IndicatorsView(member: member)
            } else {
                encountersFeed
            }
        }
        .background(AppTheme.bg)
        .navigationBarHidden(true)
        .sheet(isPresented: $showManualEncounter) {
            if let member {
                EncounterEditSheet(member: member) { showManualEncounter = false }
            }
        }
    }

    // MARK: - 极简顶栏：成员切换 | 看病/指标 | 搜索（大字体放不下时自动折为两行，绝不横向溢出）
    private var topHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                MemberSwitcher(current: member)
                Spacer(minLength: 4)
                recordsSubTabPicker
                Spacer(minLength: 4)
                searchButton
            }

            VStack(spacing: 8) {
                HStack {
                    MemberSwitcher(current: member)
                    Spacer()
                    searchButton
                }
                recordsSubTabPicker
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(AppTheme.bg)
    }

    @ViewBuilder
    private var recordsSubTabPicker: some View {
        if member != nil {
            HStack(spacing: 4) {
                subTabButton("看病", tab: .encounters)
                subTabButton("指标", tab: .indicators)
            }
            .fixedSize()
            .padding(3)
            .background(AppTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(AppTheme.line.opacity(0.45)))
        }
    }

    private var searchButton: some View {
        Button {
            state.recordsPath.append(.search)
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AppTheme.ink)
                .frame(width: 34, height: 34)
                .background(AppTheme.surface, in: Circle())
                .overlay(Circle().stroke(AppTheme.line.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("搜索病历")
        .disabled(member == nil)
    }

    private func subTabButton(_ title: String, tab: RecordsSubTab) -> some View {
        let active = state.recordsSubTab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                state.recordsSubTab = tab
            }
        } label: {
            Text(title)
                .font(.subheadline.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .white : AppTheme.secondary)
                .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 10 : 14)
                .padding(.vertical, 6)
                .background(active ? AppTheme.primary : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - 无成员态
    private var noMemberView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 56))
                .foregroundStyle(AppTheme.primary.opacity(0.85))
            Text("先建立一位家人的档案")
                .font(.title3.weight(.bold))
            Text("所有化验单、病历和费用都按人分开保存，全部仅存本机。")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if let onAddMember {
                Button(action: onAddMember) {
                    Text("添加家庭成员")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.primary)
                .padding(.horizontal, 36)
                .padding(.top, 6)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 看病主时间线（空态极致聚焦；有数据时只显必要动态提醒）
    private var encountersFeed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if memberEncounters.isEmpty && inboxCount == 0 && pendingTodos.isEmpty {
                    freshEmptyHero
                    Button { showManualEncounter = true } label: {
                        Label("没有单据？记一次看病", systemImage: "calendar.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("empty_manual_visit")
                } else {
                    if inboxCount > 0 {
                        Button {
                            state.navigateToInbox()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .font(.headline)
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("有 \(inboxCount) 张单据待整理")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.ink)
                                    Text("核对后归入看病记录，自动汇总指标与费用")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                            .padding(14)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.3)))
                        }
                        .buttonStyle(.plain)
                    }

                    if let nextTodo = pendingTodos.first {
                        Button {
                            state.navigateToRecordsTodos()
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) {
                                    todoLeadingIcon(nextTodo)
                                    Text(nextTodo.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    todoTrailingMeta(nextTodo, count: pendingTodos.count)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 10) {
                                        todoLeadingIcon(nextTodo)
                                        Text(nextTodo.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(AppTheme.ink)
                                            .lineLimit(2)
                                    }
                                    HStack(spacing: 8) {
                                        Spacer(minLength: 0)
                                        todoTrailingMeta(nextTodo, count: pendingTodos.count)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .appCardBackground(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                    }

                    if memberEncounters.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 32))
                                .foregroundStyle(AppTheme.primary.opacity(0.75))
                            Text("还没有看病记录")
                                .font(.subheadline.weight(.semibold))
                            Text("点上方「待整理单据」归档，或点底部「+」拍一张新单据")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .padding(.horizontal, 20)
                        .appCardBackground(cornerRadius: 16)
                    } else {
                        ForEach(groupedByYear, id: \.year) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(group.year)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .padding(.leading, 4)
                                    .padding(.top, 4)

                                ForEach(group.items) { enc in
                                    NavigationLink(value: RecordsDestination.encounter(enc.id)) {
                                        encounterCard(enc)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    Button {
                        showManualEncounter = true
                    } label: {
                        Label("没带单据？手动记一次看病", systemImage: "square.and.pencil")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
    }

    /// 新用户空档案时的极简聚焦首屏：只讲清「这是干嘛的」和「下一步点这里」
    private var freshEmptyHero: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(AppTheme.primarySoft)
                    .frame(width: 84, height: 84)
                Image(systemName: "doc.viewfinder")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(AppTheme.primary)
            }
            .padding(.top, 36)

            VStack(spacing: 8) {
                Text("把化验单和病历，整理成\n\(member?.displayName ?? "你")的健康时间线")
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(AppTheme.ink)
                Text("全部仅存本机 · 不上传云端")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
            }

            Button {
                state.showCaptureSheet = true
            } label: {
                Label("拍第一张单据 / 传报告", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Text("支持拍照扫描、相册选图、导入 PDF，也可从微信直接转发")
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private func encounterCard(_ enc: Encounter) -> some View {
        let abnormal = abnormalCount(for: enc)
        return VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        encounterDateText(enc)
                        Spacer(minLength: 4)
                        encounterHeaderDocCount(enc)
                    }
                    HStack(spacing: 8) {
                        BadgeView(text: enc.kind.label)
                        if abnormal > 0 {
                            BadgeView(text: "\(abnormal) 项异常", tint: .red)
                        }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        encounterDateText(enc)
                        BadgeView(text: enc.kind.label)
                        if abnormal > 0 {
                            BadgeView(text: "\(abnormal) 项异常", tint: .red)
                        }
                        Spacer(minLength: 4)
                        encounterHeaderDocCount(enc)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            encounterDateText(enc)
                            Spacer(minLength: 4)
                            encounterHeaderDocCount(enc)
                        }
                        HStack(spacing: 8) {
                            BadgeView(text: enc.kind.label)
                            if abnormal > 0 {
                                BadgeView(text: "\(abnormal) 项异常", tint: .red)
                            }
                        }
                    }
                }
            }

            Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.ink)

            if let diag = enc.diagnosisText, !diag.isEmpty {
                Text(diag)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)
            } else if let sum = enc.summaryText, !sum.isEmpty {
                Text(sum)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .appCardBackground(cornerRadius: 16)
    }

    @ViewBuilder
    private func encounterDateText(_ enc: Encounter) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(AppTheme.secondary)
                .lineLimit(2)
        } else {
            Text(enc.encounterDate?.medicalDateString ?? "未定日期")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(AppTheme.secondary)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func encounterHeaderDocCount(_ enc: Encounter) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: 6) {
                Text("\(enc.documents.count) 份单据")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        } else {
            HStack(spacing: 8) {
                Text("\(enc.documents.count) 份单据")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func todoLeadingIcon(_ todo: ActionItemRecord) -> some View {
        Image(systemName: todo.isOverdue ? "bell.badge.fill" : "bell.fill")
            .font(.subheadline)
            .foregroundStyle(todo.isOverdue ? .red : AppTheme.primary)
    }

    @ViewBuilder
    private func todoTrailingMeta(_ todo: ActionItemRecord, count: Int) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: 6) {
                if let due = todo.dueDate {
                    Text(due.medicalDateString)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(todo.isOverdue ? .red : AppTheme.secondary)
                        .lineLimit(1)
                }
                if count > 1 {
                    BadgeView(text: "共\(count)项", tint: todo.isOverdue ? .red : AppTheme.primary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
            }
        } else {
            HStack(spacing: 8) {
                if let due = todo.dueDate {
                    Text(due.medicalDateString)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(todo.isOverdue ? .red : AppTheme.secondary)
                        .fixedSize()
                }
                if count > 1 {
                    BadgeView(text: "共\(count)项", tint: todo.isOverdue ? .red : AppTheme.primary)
                        .fixedSize()
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondary)
            }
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

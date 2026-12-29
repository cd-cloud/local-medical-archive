import SwiftData
import SwiftUI

nonisolated enum HomeReminderPolicy {
    static func shouldShowInboxReminder(inboxCount: Int, dismissedAtCount: Int?) -> Bool {
        guard inboxCount > 0 else { return false }
        guard let dismissedAtCount else { return true }
        return inboxCount > dismissedAtCount
    }
}

/// 极简聚焦主屏（「病历」Tab）：
/// 顶部像短视频 App 一样极简：左成员切换 · 中「看病 | 指标」轻切 · 右搜索；
/// 无数据时只给一个清晰引导行动；有数据时仅在有待整理单据时出现动态提醒条，其余空间留给干净的病历时间线。
struct HomeView: View {
    let member: FamilyMember?
    var onAddMember: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(filter: #Predicate<MedicalDocument> { $0.encounter == nil })
    private var inboxDocs: [MedicalDocument]
    @Query private var allDocuments: [MedicalDocument]
    @Query private var encounters: [Encounter]
    @Query private var observations: [ObservationRecord]
    @Query private var memberCollections: [CareCollection]

    private enum BrowseMode { case byVisit, byCollection }
    @State private var browseMode: BrowseMode = .byVisit
    @State private var feedViewportHeight: CGFloat = 600
    @State private var showNewCollection = false
    @State private var dismissedInboxCount: Int?

    private var browseModeBinding: Binding<BrowseMode> {
        Binding(
            get: { browseMode },
            set: { newValue in
                guard newValue != browseMode else { return }
                var transaction = Transaction()
                transaction.animation = nil
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    browseMode = newValue
                }
            }
        )
    }
    @State private var showManualEncounter = false
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var reviewDoc: MedicalDocument?

    init(member: FamilyMember?, onAddMember: (() -> Void)? = nil) {
        self.member = member
        self.onAddMember = onAddMember
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _memberCollections = Query(filter: #Predicate<CareCollection> { $0.member?.id == mid })
    }

    private var memberEncounters: [Encounter] {
        encounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var groupedByYear: [(year: String, items: [Encounter])] {
        let grouped = Dictionary(grouping: memberEncounters) { enc -> String in
            guard let d = enc.encounterDate else { return "未定日期" }
            return "\(Calendar.current.component(.year, from: d)) 年"
        }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!) }
    }

    private var inboxCount: Int {
        inboxDocs.reduce(0) { $1.member?.id == member?.id ? $0 + 1 : $0 }
    }

    private var recentDocuments: [MedicalDocument] {
        ArchiveSummary.memberDocuments(
            allDocuments, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id))
        )
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// 单遍统计各就诊异常指标数（统一收口至 `ArchiveSummary`）
    private var abnormalCountsByEncounter: [UUID: Int] {
        ArchiveSummary.abnormalCountsByEncounter(observations)
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            if member != nil && state.recordsSubTab == .encounters {
                searchCapsule
            }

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
        .sheet(isPresented: $showNewCollection) {
            if let member {
                CollectionEditSheet(member: member, existing: nil, onDone: { showNewCollection = false })
            }
        }
        .sheet(isPresented: $showManualEncounter) {
            if let member {
                EncounterEditSheet(
                    member: member,
                    submitTitle: "保存就诊",
                    onCancel: { showManualEncounter = false },
                    onSavedEncounter: { enc in
                        AttachmentActions.openEncounter(
                            enc.id, memberID: enc.member?.id ?? member.id,
                            state: state, dismissSheet: { showManualEncounter = false }, delay: 0.3
                        )
                    },
                    onDone: { showManualEncounter = false }
                )
            }
        }
        .sheet(item: $viewerRequest, onDismiss: {
            if let target = pendingViewerEditDoc {
                pendingViewerEditDoc = nil
                reviewDoc = target
            }
        }) { req in
            DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                pendingViewerEditDoc = target
            }
        }
        .sheet(item: $reviewDoc) { doc in
            DocumentReviewSheet(doc: doc)
        }
    }

    private var searchCapsule: some View {
        Button {
            state.recordsPath.append(.search)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondary)
                Text("找报告、病历、发票")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityIdentifier("home_search_capsule")
    }

    // MARK: - 极简顶栏：成员切换 | 看病/指标 | 搜索（大字体放不下时自动折为两行，绝不横向溢出）
    private var topHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                MemberSwitcher(current: member, resetsNavigationStack: true)
                Spacer(minLength: 4)
                recordsSubTabPicker
                if state.recordsSubTab == .indicators {
                    Spacer(minLength: 4)
                    searchButton
                }
            }

            VStack(spacing: 8) {
                HStack {
                    MemberSwitcher(current: member, resetsNavigationStack: true)
                    Spacer()
                    if state.recordsSubTab == .indicators {
                        searchButton
                    }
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
                .foregroundStyle(active ? AppTheme.onPrimary : AppTheme.secondary)
                .padding(.horizontal, effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 10 : 14)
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
        let abnormalCounts = abnormalCountsByEncounter
        let recentDocs = recentDocuments
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if member?.isDemo == true {
                    Button {
                        guard state.guardWritableArchive() else { return }
                        state.clearDemoAfterCreatingMember = true
                        state.showAddMember = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.caption)
                                .foregroundStyle(AppTheme.primary)
                            Text("正在浏览演示档案")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                            Spacer()
                            Text("建我自己的档案 ›")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.line.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("exit_demo_create_own")
                }

                if memberEncounters.isEmpty && recentDocs.isEmpty {
                    VStack(spacing: 16) {
                        Button {
                            guard state.guardWritableArchive() else { return }
                            state.showCaptureSheet = true
                        } label: {
                            Label("拍第一张单据或传报告", systemImage: "plus.circle.fill")
                                .font(.title3.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(AppTheme.primary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(AppTheme.onPrimary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("拍第一张单据或传报告")

                        Button {
                            guard state.guardWritableArchive() else { return }
                            showManualEncounter = true
                        } label: {
                            Label("手动记一次就诊", systemImage: "square.and.pencil")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(AppTheme.primary)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .stroke(AppTheme.primary.opacity(0.35), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("empty_manual_visit")
                    }
                    .containerRelativeFrame(.vertical, alignment: .center)
                } else {
                    if HomeReminderPolicy.shouldShowInboxReminder(inboxCount: inboxCount, dismissedAtCount: dismissedInboxCount) {
                        HStack(spacing: 0) {
                            Button {
                                state.navigateToInbox()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.primary)
                                        .accessibilityHidden(true)
                                    Text("有 \(inboxCount) 份文件待整理")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(2)
                                    Spacer(minLength: 6)
                                    Text("去整理 ›")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(AppTheme.primary)
                                        .lineLimit(1)
                                }
                                .padding(.leading, 12)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home_inbox_banner")

                            Button {
                                dismissedInboxCount = inboxCount
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(width: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 34,
                                           height: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 44 : 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭待整理提醒")
                            .accessibilityIdentifier("home_inbox_banner_dismiss")
                            .padding(.trailing, 4)
                        }
                        .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if inboxCount > 0 {
                        HStack {
                            Spacer(minLength: 0)
                            NavigationLink(destination: MemberDocumentsView(member: member, unfiledOnly: true).navigationBarHidden(false)) {
                                Text("未归类文件（\(inboxCount)） ›")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                            }
                            .accessibilityIdentifier("home_unfiled_files_link")
                        }
                    }

                    Picker("浏览方式", selection: browseModeBinding) {
                        Text("按次").tag(BrowseMode.byVisit)
                        Text("按事项").tag(BrowseMode.byCollection)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("home_browse_mode_picker")

                    Group {
                        if browseMode == .byCollection {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("事项（\(memberCollections.filter { !$0.isDeleted }.count)）")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(AppTheme.secondary)
                                        .padding(.leading, 4)
                                    Spacer(minLength: 8)
                                    Button {
                                        guard state.guardWritableArchive() else { return }
                                        showNewCollection = true
                                    } label: {
                                        Label("新建事项", systemImage: "plus")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.primary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(AppTheme.primarySoft, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("home_new_collection_button")
                                }
                                CollectionListContent(collections: memberCollections)
                            }
                            .transition(.identity)
                        } else if memberEncounters.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .foregroundStyle(AppTheme.secondary)
                                Text("暂未归入就诊")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .appCardBackground(cornerRadius: 14)
                            .transition(.identity)
                        } else {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(groupedByYear, id: \.year) { group in
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(group.year)
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(AppTheme.secondary)
                                            .padding(.leading, 4)
                                            .padding(.top, 4)

                                        ForEach(group.items, id: \.id) { enc in
                                            NavigationLink(value: RecordsDestination.encounter(enc.id)) {
                                                encounterCard(enc, abnormalCount: abnormalCounts[enc.id] ?? 0)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("home_encounter_card_\(enc.id.uuidString)")
                                        }
                                    }
                                }
                            }
                            .transition(.identity)
                        }
                    }
                    .animation(nil, value: browseMode)
                    .frame(maxWidth: .infinity, minHeight: max(280, feedViewportHeight), alignment: .top)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { feedViewportHeight = $0 })
    }

    private func encounterCard(_ enc: Encounter, abnormalCount abnormal: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        encounterDateText(enc)
                        Spacer(minLength: 4)
                        encounterHeaderDocCount(enc)
                    }
                    HStack(spacing: 8) {
                        Text(enc.kind.label)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        if abnormal > 0 {
                            BadgeView(text: "\(abnormal) 项异常", tint: AppTheme.abnormal)
                        }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        encounterDateText(enc)
                        Text(enc.kind.label)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        if abnormal > 0 {
                            BadgeView(text: "\(abnormal) 项异常", tint: AppTheme.abnormal)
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
                            Text(enc.kind.label)
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                            if abnormal > 0 {
                                BadgeView(text: "\(abnormal) 项异常", tint: AppTheme.abnormal)
                            }
                        }
                    }
                }
            }

            Text("\(enc.hospital ?? "未知医院")\(enc.department.map { " · \($0)" } ?? "")")
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.ink)

            if let rawItems = enc.examItemsText, !rawItems.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let items = rawItems.trimmingCharacters(in: .whitespacesAndNewlines)
                let diag = (enc.diagnosisText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                Text(diag.isEmpty ? items : "\(items) · \(diag.medicalDiagnosisDisplay)")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(2)
            } else if let diag = enc.diagnosisText, !diag.isEmpty {
                Text(diag.medicalDiagnosisDisplay)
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
        if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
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
        if enc.documents.isEmpty {
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        } else if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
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

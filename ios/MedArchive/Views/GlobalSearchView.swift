import SwiftData
import SwiftUI

/// 统一查找入口：成员范围与时间/医院/类型筛选合并在同一行横向 chips；切换成员保留搜索词与筛选；支持多词组合筛选及无关键词浏览。
struct GlobalSearchView: View {
    @Query(sort: \FamilyMember.createdAt) private var allMembers: [FamilyMember]
    @Environment(AppState.self) private var state
    @State private var activeMemberID: UUID?
    @State private var showMemberScopeSheet = false
    @State private var query: String
    @State private var filter = GlobalSearchEngine.DocumentFilter()
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var reviewDoc: MedicalDocument?
    @State private var editingObs: ObservationRecord?
    @State private var editingExp: ExpenseRecord?
    @State private var editingMed: MedicationRecord?
    @State private var editRefreshToken = 0

    init(member: FamilyMember?) {
        _activeMemberID = State(initialValue: member?.id)
        _query = State(initialValue: "")
    }

    private var realMembers: [FamilyMember] { allMembers.filter { !$0.isDemo } }
    private var currentMember: FamilyMember? {
        allMembers.first { $0.id == activeMemberID } ?? allMembers.first { $0.id == state.selectedMemberID }
    }

    var body: some View {
        VStack(spacing: 0) {
            GlobalSearchFilterBar(
                memberID: currentMember?.id,
                memberTitle: currentMember?.displayName ?? "未选择成员",
                filter: $filter,
                onSelectMemberScope: { showMemberScopeSheet = true }
            )
            .id(currentMember?.id)
            GlobalSearchMemberResults(
                member: currentMember,
                allMembers: realMembers,
                query: $query,
                filter: $filter,
                editRefreshToken: editRefreshToken,
                onSwitchMember: { selectMember($0) },
                onOpenDocuments: { docs, idx in
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    viewerRequest = DocumentViewerRequest(docs: docs, initialIndex: idx)
                },
                onEditObservation: { editingObs = $0 },
                onEditExpense: { editingExp = $0 },
                onEditMedication: { editingMed = $0 }
            )
            .id(currentMember?.id)
        }
        .background(AppTheme.bg)
        .navigationTitle("查找文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "找报告、病历、发票（如：3月 市一医院 血常规）"
        )
        .sheet(isPresented: $showMemberScopeSheet) {
            OptionListSheet(
                title: "选择查找成员",
                items: realMembers.map { m in
                    OptionListItem(id: m.id.uuidString, title: m.displayName, icon: nil,
                                   isSelected: m.id == currentMember?.id, action: { selectMember(m) })
                }
            )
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
        .sheet(item: $reviewDoc, onDismiss: { editRefreshToken += 1 }) { doc in DocumentReviewSheet(doc: doc) }
        .sheet(item: $editingObs, onDismiss: { editRefreshToken += 1 }) { obs in ObservationEditSheet(obs: obs) { editingObs = nil } }
        .sheet(item: $editingExp, onDismiss: { editRefreshToken += 1 }) { exp in ExpenseEditSheet(exp: exp) { editingExp = nil } }
        .sheet(item: $editingMed, onDismiss: { editRefreshToken += 1 }) { med in
            if let m = med.member {
                MedicationEditSheet(member: m, encounter: med.encounter, existing: med) { editingMed = nil }
            }
        }
    }

    private func selectMember(_ m: FamilyMember) {
        viewerRequest = nil
        pendingViewerEditDoc = nil
        reviewDoc = nil
        editingObs = nil
        editingExp = nil
        editingMed = nil
        showMemberScopeSheet = false
        activeMemberID = m.id
    }
}

/// 成员范围与三个轻量筛选（时间 / 医院 / 类型）同一行 chips；无结果时可在空态卡片单独清除关键词或筛选
private struct GlobalSearchFilterBar: View {
    let memberID: UUID?
    let memberTitle: String
    @Binding var filter: GlobalSearchEngine.DocumentFilter
    let onSelectMemberScope: () -> Void

    @Query private var encounters: [Encounter]
    @Query private var allDocuments: [MedicalDocument]

    init(
        memberID: UUID?,
        memberTitle: String,
        filter: Binding<GlobalSearchEngine.DocumentFilter>,
        onSelectMemberScope: @escaping () -> Void
    ) {
        self.memberID = memberID
        self.memberTitle = memberTitle
        _filter = filter
        self.onSelectMemberScope = onSelectMemberScope
        let mid: UUID = memberID.orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
    }

    private var documents: [MedicalDocument] {
        ArchiveSummary.memberDocuments(allDocuments, memberID: memberID, memberEncounterIDs: Set(encounters.map(\.id)))
    }

    @State private var activeFilterSheet: FilterSheetKind?

    private enum FilterSheetKind: String, Identifiable {
        case time, hospital, kind
        var id: String { rawValue }
    }

    private var availableHospitals: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for doc in documents {
            let h = ReviewArchivePlanner.hospitalName(for: doc) ?? (doc.encounter?.hospital?.isEmpty == false ? doc.encounter?.hospital : nil)
            if let h, !h.isEmpty, seen.insert(h).inserted { result.append(h) }
        }
        return result.sorted()
    }

    private var availableMonths: [String] {
        let cal = Calendar.current
        var months = Set<String>()
        for doc in documents {
            for d in [doc.createdAt, doc.documentDate, doc.encounter?.encounterDate].compactMap({ $0 }) {
                months.insert(String(format: "%04d-%02d", cal.component(.year, from: d), cal.component(.month, from: d)))
            }
        }
        return Array(months.sorted(by: >).prefix(12))
    }

    private static func monthDisplayTitle(_ ym: String) -> String {
        guard ym.count == 7, let year = Int(ym.prefix(4)), let mon = Int(ym.suffix(2)), (1...12).contains(mon) else { return ym }
        return "\(year)年\(mon)月"
    }

    private var timeLabel: String {
        if let ym = filter.yearMonth { return Self.monthDisplayTitle(ym) }
        if let days = filter.recentDays { return "近\(days)天保存" }
        return "时间"
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button(action: onSelectMemberScope) {
                    filterChipLabel(title: memberTitle, active: false, icon: "person.crop.circle")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_member_scope")

                Button {
                    activeFilterSheet = .time
                } label: {
                    filterChipLabel(title: timeLabel, active: filter.yearMonth != nil || filter.recentDays != nil)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_filter_time")

                Button {
                    activeFilterSheet = .hospital
                } label: {
                    filterChipLabel(title: filter.hospital ?? "医院", active: filter.hospital != nil)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_filter_hospital")

                Button {
                    activeFilterSheet = .kind
                } label: {
                    let label = filter.kindRaw.flatMap(DocumentKind.init(rawValue:))?.label ?? "类型"
                    filterChipLabel(title: label, active: filter.kindRaw != nil)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_filter_kind")

                if !filter.isEmpty {
                    Button {
                        filter = GlobalSearchEngine.DocumentFilter()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                            Text("清除筛选")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(AppTheme.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.primary.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search_clear_filters_inline")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .sheet(item: $activeFilterSheet) { which in
            filterSheet(for: which)
        }
    }

    private func filterSheet(for which: FilterSheetKind) -> OptionListSheet {
        switch which {
        case .time:
            let quickItems: [OptionListItem] = [
                OptionListItem(id: "all", title: "全部时间", icon: "calendar",
                               isSelected: filter.yearMonth == nil && filter.recentDays == nil,
                               action: { self.filter.yearMonth = nil; self.filter.recentDays = nil }),
                OptionListItem(id: "d30", title: "近30天保存", icon: "clock",
                               isSelected: filter.recentDays == 30,
                               action: { self.filter.yearMonth = nil; self.filter.recentDays = 30 }),
                OptionListItem(id: "d90", title: "近90天保存", icon: "clock",
                               isSelected: filter.recentDays == 90,
                               action: { self.filter.yearMonth = nil; self.filter.recentDays = 90 }),
            ]
            var currentExtra = quickItems
            if let ym = filter.yearMonth, !availableMonths.contains(ym) {
                currentExtra.append(OptionListItem(
                    id: "current-ym-\(ym)", title: Self.monthDisplayTitle(ym),
                    icon: "calendar", subtitle: "当前筛选（该成员暂无对应月份）", isSelected: true,
                    action: { self.filter.recentDays = nil; self.filter.yearMonth = ym }
                ))
            }
            let monthItems = availableMonths.map { ym in
                OptionListItem(id: "m-\(ym)", title: Self.monthDisplayTitle(ym), icon: "calendar",
                               isSelected: filter.yearMonth == ym,
                               action: { self.filter.recentDays = nil; self.filter.yearMonth = ym })
            }
            var sections: [OptionListSection] = [OptionListSection(id: "quick", header: nil, items: currentExtra)]
            if !monthItems.isEmpty {
                sections.append(OptionListSection(id: "months", header: "报告、就诊或保存月份", items: monthItems))
            }
            return OptionListSheet(title: "按时间查找", sections: sections)

        case .hospital:
            var items = [OptionListItem(id: "all", title: "全部医院", icon: "building.2",
                                        isSelected: filter.hospital == nil,
                                        action: { self.filter.hospital = nil })]
            if let h = filter.hospital, !availableHospitals.contains(h) {
                items.append(OptionListItem(id: "current-h-\(h)", title: h, icon: "building.2", subtitle: "当前筛选（该成员暂无对应单据）",
                                           isSelected: true, action: { self.filter.hospital = h }))
            }
            items += availableHospitals.map { h in
                OptionListItem(id: h, title: h, icon: "building.2",
                               isSelected: filter.hospital == h,
                               action: { self.filter.hospital = h })
            }
            return OptionListSheet(title: "按医院查找", items: items, showsSearch: true, searchPrompt: "搜索医院")

        case .kind:
            var items = [OptionListItem(id: "all", title: "全部类型", icon: "square.grid.2x2",
                                        isSelected: filter.kindRaw == nil,
                                        action: { self.filter.kindRaw = nil })]
            items += DocumentKind.allCases.map { kind in
                OptionListItem(id: kind.rawValue, title: kind.label, icon: kind.iconName,
                               isSelected: filter.kindRaw == kind.rawValue,
                               action: { self.filter.kindRaw = kind.rawValue })
            }
            return OptionListSheet(title: "按类型查找", items: items)
        }
    }

    private func filterChipLabel(title: String, active: Bool, icon: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
            }
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(active ? AppTheme.primary : AppTheme.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(active ? AppTheme.primarySoft : AppTheme.surface, in: Capsule())
        .overlay(Capsule().stroke(active ? AppTheme.primary.opacity(0.35) : AppTheme.line.opacity(0.45)))
        .contentShape(Capsule())
    }
}

/// 按成员隔离的搜索与浏览结果视图：成员切换时仅重建查询作用域，搜索词与筛选条件由父视图保留
private struct GlobalSearchMemberResults: View {
    @Environment(AppState.self) private var state
    let member: FamilyMember?
    let allMembers: [FamilyMember]
    @Binding var query: String
    @Binding var filter: GlobalSearchEngine.DocumentFilter
    let onSwitchMember: (FamilyMember) -> Void
    let onOpenDocuments: ([MedicalDocument], Int) -> Void
    let onEditObservation: (ObservationRecord) -> Void
    let onEditExpense: (ExpenseRecord) -> Void
    let onEditMedication: (MedicationRecord) -> Void

    @Query private var encounters: [Encounter]
    @Query private var allDocuments: [MedicalDocument]
    @Query private var observations: [ObservationRecord]
    @Query private var allExpenses: [ExpenseRecord]
    @Query private var medications: [MedicationRecord]
    @Query private var allConditions: [ConditionTag]
    @State private var searchResult = GlobalSearchResult()
    @State private var cachedSnapshot: GlobalSearchSnapshot?
    @State private var cachedSnapshotSignature = 0
    @State private var isSearching = false
    @State private var completedKey = ""
    let editRefreshToken: Int
    @State private var isSelectingShare = false
    @State private var shareSelectedIDs = Set<UUID>()
    @State private var multiShareRequest: MultiShareRequest?

    private func filenameMatchNote(for doc: MedicalDocument) -> String? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let original = doc.originalFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let title = DocumentDisplayNaming.title(for: doc)
        guard original.localizedCaseInsensitiveContains(q), !title.localizedCaseInsensitiveContains(q) else { return nil }
        return "文件名：\(original)"
    }

    init(
        member: FamilyMember?,
        allMembers: [FamilyMember],
        query: Binding<String>,
        filter: Binding<GlobalSearchEngine.DocumentFilter>,
        editRefreshToken: Int,
        onSwitchMember: @escaping (FamilyMember) -> Void,
        onOpenDocuments: @escaping ([MedicalDocument], Int) -> Void,
        onEditObservation: @escaping (ObservationRecord) -> Void,
        onEditExpense: @escaping (ExpenseRecord) -> Void,
        onEditMedication: @escaping (MedicationRecord) -> Void
    ) {
        self.member = member
        self.allMembers = allMembers
        _query = query
        _filter = filter
        self.editRefreshToken = editRefreshToken
        self.onSwitchMember = onSwitchMember
        self.onOpenDocuments = onOpenDocuments
        self.onEditObservation = onEditObservation
        self.onEditExpense = onEditExpense
        self.onEditMedication = onEditMedication
        let mid: UUID = (member?.id).orUnmatchable
        _encounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _medications = Query(filter: #Predicate<MedicationRecord> { $0.member?.id == mid && $0.isConfirmed })
    }

    private var documents: [MedicalDocument] {
        ArchiveSummary.memberDocuments(allDocuments, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id)))
    }

    private var expenses: [ExpenseRecord] {
        ArchiveSummary.memberExpenses(allExpenses, memberID: member?.id, memberEncounterIDs: Set(encounters.map(\.id)))
    }

    private struct SearchTrigger: Hashable {
        let query: String
        let filter: GlobalSearchEngine.DocumentFilter
        let dataSignature: Int
        let editRefreshToken: Int
    }

    private var dataSignature: Int {
        var hasher = Hasher()
        for enc in encounters {
            hasher.combine(enc.id)
            hasher.combine(enc.hospital)
            hasher.combine(enc.department)
            hasher.combine(enc.diagnosisText)
            hasher.combine(enc.summaryText)
            hasher.combine(enc.examItemsText)
            hasher.combine(enc.encounterDate)
        }
        for doc in documents {
            hasher.combine(doc.id)
            hasher.combine(doc.title)
            hasher.combine(doc.hospital)
            hasher.combine(doc.originalFileName)
            hasher.combine(doc.ocrText)
            hasher.combine(doc.kindRaw)
            hasher.combine(doc.documentDate)
            hasher.combine(doc.createdAt)
            hasher.combine(doc.encounter?.id)
            hasher.combine(doc.encounter?.encounterDate)
            hasher.combine(doc.encounter?.hospital)
            hasher.combine(doc.encounter?.department)
            hasher.combine(doc.encounter?.collection?.name)
        }
        for obs in observations {
            hasher.combine(obs.id)
            hasher.combine(obs.indicator?.id)
            hasher.combine(obs.indicator?.canonicalName)
            hasher.combine(obs.valueText)
            hasher.combine(obs.valueNumeric)
            hasher.combine(obs.unit)
            hasher.combine(obs.observedAt)
            hasher.combine(obs.document?.id)
        }
        for med in medications {
            hasher.combine(med.id)
            hasher.combine(med.drugName)
            hasher.combine(med.dosage)
            hasher.combine(med.frequency)
            hasher.combine(med.notes)
            hasher.combine(med.isActive)
        }
        for exp in expenses {
            hasher.combine(exp.id)
            hasher.combine(exp.totalCents)
            hasher.combine(exp.statusRaw)
            hasher.combine(exp.notes)
            hasher.combine(exp.expenseDate)
            hasher.combine(exp.encounter?.id)
        }
        for tag in allConditions {
            hasher.combine(tag.id)
            hasher.combine(tag.name)
            hasher.combine(tag.isActive)
            hasher.combine(tag.encounterIDs)
        }
        for m in allMembers {
            hasher.combine(m.id)
            hasher.combine(m.displayName)
            hasher.combine(m.notes)
            hasher.combine(m.birthYear)
        }
        return hasher.finalize()
    }

    private static func isoDay(_ date: Date?) -> String? { date?.medicalDateString }
    private static func savedStamp(_ date: Date) -> String {
        return FormattersCache.date(key: "search_saved_stamp") { f in
            f.dateFormat = "yyyy-MM-dd HH:mm"
            f.timeZone = .current
        }.string(from: date)
    }

    private func makeSnapshot() -> GlobalSearchSnapshot {
        var conditionNamesByEncounter: [UUID: [String]] = [:]
        for tag in allConditions where tag.isActive {
            for encID in tag.encounterIDs {
                conditionNamesByEncounter[encID, default: []].append(tag.name)
            }
        }
        let encByID = Dictionary(encounters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return GlobalSearchSnapshot(
            encounters: encounters.map {
                .init(id: $0.id, hospital: $0.hospital, department: $0.department,
                      diagnosisText: $0.diagnosisText, summaryText: $0.summaryText,
                      conditionNames: (conditionNamesByEncounter[$0.id] ?? []).joined(separator: " "),
                      encounterDate: Self.isoDay($0.encounterDate), collectionName: $0.collection?.name,
                      examItemsText: $0.examItemsText)
            },
            documents: documents.map {
                .init(id: $0.id, title: $0.title, hospital: $0.hospital, ocrText: $0.ocrText,
                      documentDate: Self.isoDay($0.documentDate), createdAt: Self.savedStamp($0.createdAt),
                      kindRaw: $0.kindRaw, kindLabel: $0.kind?.label ?? "未分类",
                      encounterDate: Self.isoDay($0.encounter?.encounterDate),
                      encounterHospital: $0.encounter?.hospital,
                      originalFileName: $0.originalFileName,
                      encounterDepartment: $0.encounter?.department, collectionName: $0.encounter?.collection?.name)
            },
            observations: observations.map {
                .init(id: $0.id, indicatorName: $0.indicator?.canonicalName ?? "",
                      aliasText: ($0.indicator?.aliases ?? []).joined(separator: " "),
                      valueText: $0.valueText, hospitalOrLab: $0.hospitalOrLab,
                      observedAt: Self.isoDay($0.observedAt), documentID: $0.document?.id)
            },
            medications: medications.map {
                .init(id: $0.id, drugName: $0.drugName, dosage: $0.dosage, frequency: $0.frequency, notes: $0.notes)
            },
            expenses: expenses.map {
                .init(id: $0.id, notes: $0.notes, statusLabel: $0.status.label,
                      formattedTotal: MoneyParser.formatYuan($0.totalCents), encounterHospital: encByID[$0.encounter?.id ?? UUID()]?.hospital)
            },
            members: allMembers.map {
                .init(id: $0.id, displayName: $0.displayName, notes: $0.notes, birthYear: $0.birthYear)
            }
        )
    }

    var body: some View {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBrowseMode = trimmedQuery.isEmpty && filter.isEmpty
        let encByID = Dictionary(encounters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let docByID = Dictionary(documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let obsByID = Dictionary(observations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let medByID = Dictionary(medications.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let expByID = Dictionary(expenses.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let memberByID = Dictionary(allMembers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        let browseDocs: [MedicalDocument] = isBrowseMode ? documents.sorted { $0.createdAt > $1.createdAt } : []
        let matchedDocs = searchResult.documentIDs.compactMap { docByID[$0] }
        let matchedEncounters = searchResult.encounterIDs.compactMap { encByID[$0] }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
        let matchedObs = searchResult.observationIDs.compactMap { obsByID[$0] }
            .sorted { $0.observedAt > $1.observedAt }
        let matchedMeds = searchResult.medicationIDs.compactMap { medByID[$0] }
            .sorted { ($0.startDate ?? $0.createdAt) > ($1.startDate ?? $1.createdAt) }
        let matchedExps = searchResult.expenseIDs.compactMap { expByID[$0] }
            .sorted { ($0.expenseDate ?? .distantPast) > ($1.expenseDate ?? .distantPast) }
        let matchedMembers = searchResult.memberIDs.compactMap { memberByID[$0] }
        let currentKey = "\(trimmedQuery)|\(filter.yearMonth ?? "")|\(filter.hospital ?? "")|\(filter.kindRaw ?? "")|\(filter.recentDays ?? 0)|\(dataSignature)|\(editRefreshToken)"
        let shareSnapshotStable = !isBrowseMode && !isSearching && completedKey == currentKey

        List {
            if isBrowseMode {
                if browseDocs.isEmpty {
                    ContentUnavailableView(
                        "还没有保存的文件",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("保存后可按医院、月份、类型或正文关键词查找，无需记住文件名")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section("最近保存") {
                        ForEach(Array(browseDocs.enumerated()), id: \.element.id) { idx, doc in
                            Button { onOpenDocuments(browseDocs, idx) } label: {
                                DocumentRowCard(doc: doc)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if !isBrowseMode && completedKey != currentKey {
                Section {
                    VStack(spacing: 16) {
                        ForEach(0..<5, id: \.self) { _ in
                            searchSkeletonRow
                        }
                    }
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("正在查找…")
                    .accessibilityIdentifier("search_loading_skeleton")
                }
            } else if searchResult.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("没有找到匹配的文件")
                            .font(.headline)
                            .foregroundStyle(AppTheme.ink)
                        Text(documents.contains { !$0.isReady } ? "部分文件还在后台识别文字，可先用医院或月份筛选找原件；也可调整上方筛选或换个写法。" : "当前只查「\(member?.displayName ?? "未选择成员")」，可调整上方筛选或换个写法（如「3月 血常规」）。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                        HStack(spacing: 12) {
                            if !trimmedQuery.isEmpty {
                                Button("清除关键词") { query = "" }
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(AppTheme.primarySoft, in: Capsule())
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("search_clear_keyword_empty")
                            }
                            if !filter.isEmpty {
                                Button("清除筛选") {
                                    var fresh = GlobalSearchEngine.DocumentFilter()
                                    fresh.referenceDate = Date()
                                    filter = fresh
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(AppTheme.primarySoft, in: Capsule())
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("search_clear_filter_empty")
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
            } else {
                if !matchedDocs.isEmpty {
                    let liveShareIDs = shareSelectedIDs.intersection(Set(matchedDocs.map(\.id)))
                    Section {
                        ForEach(Array(matchedDocs.enumerated()), id: \.element.id) { idx, doc in
                            if isSelectingShare {
                                let selected = liveShareIDs.contains(doc.id)
                                Button {
                                    if shareSelectedIDs.contains(doc.id) { shareSelectedIDs.remove(doc.id) } else { shareSelectedIDs.insert(doc.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(selected ? AppTheme.primary : AppTheme.secondary)
                                        DocumentRowCard(
                                            doc: doc,
                                            snippet: searchResult.documentSnippets[doc.id],
                                            dateNote: searchResult.documentCrossDateNotes[doc.id] ?? searchResult.documentDateNotes[doc.id],
                                            reasonNote: searchResult.documentReasonNotes[doc.id],
                                            showsChevron: false,
                                            filenameNote: filenameMatchNote(for: doc)
                                        )
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("search_share_row_\(doc.id.uuidString)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            } else {
                                Button { onOpenDocuments(matchedDocs, idx) } label: {
                                    DocumentRowCard(
                                        doc: doc,
                                        snippet: searchResult.documentSnippets[doc.id],
                                        dateNote: searchResult.documentCrossDateNotes[doc.id] ?? searchResult.documentDateNotes[doc.id],
                                        reasonNote: searchResult.documentReasonNotes[doc.id],
                                        filenameNote: filenameMatchNote(for: doc)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        HStack {
                            Text("相关文件（\(matchedDocs.count)）").textCase(nil)
                            Spacer()
                            Button(isSelectingShare ? "取消" : "选择分享") {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                isSelectingShare.toggle()
                                shareSelectedIDs = []
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.primary)
                            .accessibilityIdentifier("search_share_select_toggle")
                        }
                    }
                }
                if !matchedMembers.isEmpty {
                    Section("家庭成员（\(matchedMembers.count)）") {
                        ForEach(matchedMembers, id: \.id) { m in
                            if m.id == member?.id {
                                HStack(spacing: 10) {
                                    Image(systemName: "person.crop.circle.fill").foregroundStyle(AppTheme.primary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.displayName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        if let notes = m.notes, !notes.isEmpty {
                                            Text(notes).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text("当前").font(.caption).foregroundStyle(AppTheme.secondary)
                                }
                            } else {
                                Button { onSwitchMember(m) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "person.crop.circle.fill").foregroundStyle(AppTheme.primary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(m.displayName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                            if let notes = m.notes, !notes.isEmpty {
                                                Text(notes).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !matchedEncounters.isEmpty {
                    Section("按次就诊（\(matchedEncounters.count)）") {
                        ForEach(matchedEncounters, id: \.id) { enc in
                            NavigationLink(value: RecordsDestination.encounter(enc.id)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                        .font(.subheadline.weight(.medium))
                                    if let items = enc.examItemsText, !items.isEmpty {
                                        Text("检查项目：\(items)").font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                    }
                                    if let diag = enc.diagnosisText, !diag.isEmpty {
                                        Text(diag.medicalDiagnosisDisplay).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                if !matchedObs.isEmpty {
                    Section("指标记录（\(matchedObs.count)）") {
                        ForEach(matchedObs, id: \.id) { obs in
                            let flag = ObservationAbnormality.flag(
                                valueNumeric: obs.valueNumeric, valueText: obs.valueText,
                                referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
                            )
                            let tint: Color = flag == "↓" ? AppTheme.warning : (flag != nil ? AppTheme.abnormal : AppTheme.ink)
                            HStack {
                                Button { onEditObservation(obs) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(obs.indicator?.canonicalName ?? "指标").font(.subheadline).foregroundStyle(AppTheme.ink)
                                            Text(obs.observedAt.medicalDateString).font(.caption).foregroundStyle(AppTheme.secondary)
                                        }
                                        Spacer()
                                        Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")\(flag.map { " \($0)" } ?? "")")
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if let srcDoc = obs.document {
                                    Button {
                                        onOpenDocuments([srcDoc], 0)
                                    } label: {
                                        Text("看原件")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(AppTheme.primary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .frame(minHeight: 36)
                                            .background(AppTheme.primarySoft, in: Capsule())
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                if !matchedMeds.isEmpty {
                    Section("用药记录（\(matchedMeds.count)）") {
                        ForEach(matchedMeds, id: \.id) { med in
                            Button { onEditMedication(med) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(med.drugName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        Text([med.dosage, med.frequency].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(AppTheme.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    if !med.isActive { Text("已停药").font(.caption2).foregroundStyle(AppTheme.secondary) }
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !matchedExps.isEmpty {
                    Section("费用与报销（\(matchedExps.count)）") {
                        ForEach(matchedExps, id: \.id) { x in
                            Button { onEditExpense(x) } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(x.expenseDate?.medicalDateString ?? "未定日期")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(AppTheme.ink)
                                        let clue = expenseClue(for: x)
                                        if !clue.isEmpty {
                                            Text(clue)
                                                .font(.caption)
                                                .foregroundStyle(AppTheme.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text(MoneyParser.formatYuan(x.totalCents))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.ink)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .appListBackground()
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelectingShare, !matchedDocs.isEmpty {
                searchShareBottomBar(matchedDocs: matchedDocs)
            }
        }
        .onChange(of: matchedDocs.map(\.id)) { _, ids in
            applyShareSelectionPrune(visibleIDs: ids, stable: shareSnapshotStable)
        }
        .onChange(of: shareSnapshotStable) { _, stable in
            applyShareSelectionPrune(visibleIDs: matchedDocs.map(\.id), stable: stable)
        }
        .sheet(item: $multiShareRequest) { req in
            ShareDocumentsConfirmSheet(
                request: req,
                memberName: member?.displayName ?? "当前成员",
                onShareCompleted: {
                    shareSelectedIDs = []
                    isSelectingShare = false
                }
            )
        }
        .task(id: SearchTrigger(query: query, filter: filter, dataSignature: dataSignature, editRefreshToken: editRefreshToken)) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty && filter.isEmpty {
                searchResult = GlobalSearchResult()
                completedKey = ""
                isSearching = false
                return
            }
            isSearching = true
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let sig = dataSignature
            let snapshot: GlobalSearchSnapshot
            if let cached = cachedSnapshot, cachedSnapshotSignature == sig {
                snapshot = cached
            } else {
                let built = makeSnapshot()
                cachedSnapshot = built
                cachedSnapshotSignature = sig
                snapshot = built
            }
            let tokens = GlobalSearchEngine.tokenize(trimmed)
            let synonymsByToken = tokens.map { token in
                GlobalSearchEngine.datePrefixes(for: token) == nil
                    ? SmartSuggestionService.shared.hospitalSearchTerms(matching: token)
                    : []
            }
            var activeFilter = filter
            activeFilter.referenceDate = Date()
            let computed = await Task.detached(priority: .userInitiated) {
                GlobalSearchEngine.search(snapshot, query: trimmed, hospitalSynonymsByToken: synonymsByToken, filter: activeFilter)
            }.value
            guard !Task.isCancelled else { return }
            searchResult = computed
            completedKey = currentKey
            isSearching = false
        }
    }

    private var searchSkeletonRow: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(AppTheme.line)
                .frame(width: 42, height: 54)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(AppTheme.line)
                    .frame(width: 168, height: 12)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(AppTheme.line)
                    .frame(width: 116, height: 10)
            }
            Spacer(minLength: 4)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(AppTheme.line)
                .frame(width: 6, height: 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }

    private func expenseClue(for exp: ExpenseRecord) -> String {
        let hospital = exp.encounter?.hospital?.nilIfEmpty
        let notes = exp.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return [hospital, notes].compactMap { $0 }.joined(separator: " · ")
    }

    private func applyShareSelectionPrune(visibleIDs: [UUID], stable: Bool) {
        let result = ShareSelectionPruning.prune(selectedIDs: shareSelectedIDs, visibleIDs: visibleIDs, isSnapshotStable: stable)
        guard result.removedCount > 0 else { return }
        shareSelectedIDs = result.selection
        state.toastMessage = "结果范围已变化，已移除 \(result.removedCount) 份不在当前结果中的勾选"
    }

    private func searchShareBottomBar(matchedDocs: [MedicalDocument]) -> some View {
        let liveIDs = shareSelectedIDs.intersection(Set(matchedDocs.map(\.id)))
        let selectedDocs = matchedDocs.filter { liveIDs.contains($0.id) }
        let allSelected = selectedDocs.count == matchedDocs.count
        return VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(spacing: 10) {
                Button(allSelected ? "取消全选" : "全选当前 \(matchedDocs.count) 份") {
                    if allSelected { shareSelectedIDs = [] } else { shareSelectedIDs = Set(matchedDocs.map(\.id)) }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.primary)
                .buttonStyle(.plain)
                .accessibilityIdentifier("search_share_select_all")

                Text("已选 \(selectedDocs.count) 份")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .accessibilityIdentifier("search_share_selected_count")

                Spacer(minLength: 4)
                Button {
                    guard !selectedDocs.isEmpty else { return }
                    multiShareRequest = MultiShareRequest(docs: selectedDocs)
                } label: {
                    Text("分享原件（\(selectedDocs.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selectedDocs.isEmpty ? AppTheme.secondary : AppTheme.onPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(selectedDocs.isEmpty ? AppTheme.line.opacity(0.4) : AppTheme.primary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedDocs.isEmpty)
                .accessibilityIdentifier("search_share_confirm")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.bar)
        }
    }
}
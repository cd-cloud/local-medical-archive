import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct EncounterDetailView: View {
    @Bindable var encounter: Encounter
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state

    @Query private var observations: [ObservationRecord]
    @Query private var expenses: [ExpenseRecord]
    @Query private var conditions: [ConditionTag]
    @Query private var medications: [MedicationRecord]
    @Query private var allIndicators: [IndicatorDefinition]
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var showAddObs = false
    @State private var showAddMed = false
    @State private var showAddExp = false
    @State private var editingMed: MedicationRecord?
    @State private var editingExp: ExpenseRecord?
    @State private var viewerRequest: DocumentViewerRequest?
    @State private var pendingViewerEditDoc: MedicalDocument?
    @State private var docToEdit: MedicalDocument?
    @State private var reviewSession: ReviewSession?
    @State private var kindBatchFilter: KindBatchFilter?
    /// 页面停留期间冻结单据展示顺序：点类型标签改类型后徽标与顶部计数即时更新，但当前行不跳位，退出重进再按新分类归位
    @State private var frozenOrderedDocIDs: [UUID] = []

    private struct KindBatchFilter: Identifiable {
        let kind: DocumentKind?
        var id: String { kind?.rawValue ?? "unclassified" }
    }

    private func syncFrozenDocOrder(with liveDocs: [MedicalDocument]) {
        let liveByID = Dictionary(liveDocs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let liveIDs = Set(liveByID.keys)
        var order = frozenOrderedDocIDs.filter { liveIDs.contains($0) }
        let known = Set(order)
        let newlyAdded = ArchiveSummary.documentGroups(liveDocs).sortedDocuments
            .map(\.id)
            .filter { !known.contains($0) }
        order.append(contentsOf: newlyAdded)
        if order != frozenOrderedDocIDs { frozenOrderedDocIDs = order }
    }

    /// 保持当前屏幕内行位置稳定，同时类别计数与分组归属按最新类型实时计算
    private func stableDocumentGroups(for docs: [MedicalDocument]) -> ArchiveSummary.DocumentGroups {
        let live = ArchiveSummary.documentGroups(docs)
        let rank = Dictionary(uniqueKeysWithValues: frozenOrderedDocIDs.enumerated().map { ($0.element, $0.offset) })
        let byCategory = Dictionary(grouping: docs) { $0.kind?.category ?? .other }
        let orderedCategories = byCategory.keys.sorted { ca, cb in
            let ra = (byCategory[ca] ?? []).compactMap { rank[$0.id] }.min() ?? Int.max
            let rb = (byCategory[cb] ?? []).compactMap { rank[$0.id] }.min() ?? Int.max
            if ra != rb { return ra < rb }
            return ca.sortOrder < cb.sortOrder
        }
        let orderedDocs = orderedCategories.flatMap { cat in
            (byCategory[cat] ?? []).sorted {
                let la = rank[$0.id] ?? Int.max
                let lb = rank[$1.id] ?? Int.max
                return la != lb ? la < lb : $0.createdAt < $1.createdAt
            }
        }
        return ArchiveSummary.DocumentGroups(
            sortedDocuments: frozenOrderedDocIDs.isEmpty ? live.sortedDocuments : orderedDocs,
            kindCounts: live.kindCounts,
            categories: frozenOrderedDocIDs.isEmpty ? live.categories : orderedCategories
        )
    }

    init(encounter: Encounter) {
        self.encounter = encounter
        let eid = encounter.id
        _observations = Query(filter: #Predicate<ObservationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _expenses = Query(filter: #Predicate<ExpenseRecord> { $0.encounter?.id == eid && $0.isConfirmed })
        _medications = Query(filter: #Predicate<MedicationRecord> { $0.encounter?.id == eid && $0.isConfirmed })
    }

    private var encObs: [ObservationRecord] { observations }
    private var encExpenses: [ExpenseRecord] { expenses }
    private var encMeds: [MedicationRecord] { medications }
    private var encConditions: [ConditionTag] {
        conditions.filter { $0.encounterIDs.contains(encounter.id) }
    }

    static func abnormalFlag(for obs: ObservationRecord) -> String? {
        ObservationAbnormality.flag(
            valueNumeric: obs.valueNumeric, valueText: obs.valueText,
            referenceLow: obs.referenceLow, referenceHigh: obs.referenceHigh
        )
    }

    private var navigationTitleText: String {
        let kindLabel = encounter.kind.label
        if let dept = encounter.department?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            return dept == kindLabel ? dept : "\(kindLabel) · \(dept)"
        }
        return kindLabel
    }

    var body: some View {
        let placeLine = [encounter.hospital, encounter.department].compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
        List {
            Section(placeLine.isEmpty ? "就诊摘要" : placeLine) {
                if let diag = encounter.diagnosisText, !diag.isEmpty {
                    Text(diag.medicalDiagnosisDisplay)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                }
                if let sum = encounter.summaryText, !sum.isEmpty {
                    Text(sum)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.ink)
                }
                if (encounter.diagnosisText?.isEmpty != false) && (encounter.summaryText?.isEmpty != false) && encConditions.isEmpty {
                    Text("点右上角「···」补诊断，或点「+」添加单据")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                if !encConditions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(encConditions, id: \.id) { tag in
                                NavigationLink {
                                    ConditionDetailView(tag: tag, member: encounter.member)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "cross.case.fill").font(.caption2)
                                        Text(tag.name).font(.caption.weight(.medium))
                                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.primarySoft, in: Capsule())
                                    .foregroundStyle(AppTheme.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("查看该疾病的历次看病")
                            }
                        }
                    }
                }
            }

            if !encObs.isEmpty {
                Section("检验指标(\(encObs.count))") {
                    ForEach(encObs, id: \.id) { obs in
                        let flag = Self.abnormalFlag(for: obs)
                        NavigationLink {
                            IndicatorsView(member: encounter.member, initialIndicatorID: obs.indicator?.id)
                                .navigationTitle(obs.indicator?.canonicalName ?? "指标趋势")
                                .navigationBarHidden(false)
                        } label: {
                            HStack(spacing: 8) {
                                Text(obs.indicator?.canonicalName ?? "指标")
                                    .font(.subheadline)
                                    .foregroundStyle(flag == nil ? AppTheme.ink : AppTheme.abnormal)
                                Spacer()
                                Text("\(obs.valueText ?? obs.valueNumeric?.cleanNumberString ?? "") \(obs.unit ?? "")\(flag.map { " \($0)" } ?? "")")
                                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(flag == nil ? AppTheme.ink : AppTheme.abnormal)
                            }
                        }
                    }
                }
            }

            if !encMeds.isEmpty {
                Section("用药记录(\(encMeds.count))") {
                    ForEach(encMeds, id: \.id) { med in
                        Button { editingMed = med } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "pills.fill").foregroundStyle(AppTheme.primary).font(.caption)
                                        Text(med.drugName).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        if !med.isActive {
                                            Text("已停药").font(.caption2).foregroundStyle(.secondary)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(AppTheme.line.opacity(0.3), in: Capsule())
                                        }
                                    }
                                    let detail = [med.dosage, med.frequency, med.durationText]
                                        .compactMap { s -> String? in
                                            guard let s, !s.isEmpty else { return nil }
                                            return s
                                        }.joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !encExpenses.isEmpty {
                Section("费用汇总(\(encExpenses.count) 笔)· 点击可编辑") {
                    let totals = ArchiveSummary.expenseTotals(encExpenses)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        VStack(alignment: .leading) {
                            Text("总费用").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(totals.total)).font(.headline).foregroundStyle(AppTheme.primary)
                        }
                        VStack(alignment: .leading) {
                            Text("个人自付").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(totals.selfPay)).font(.headline)
                        }
                        VStack(alignment: .leading) {
                            Text("医保支付").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(totals.insurancePaid)).font(.headline).foregroundStyle(.blue)
                        }
                        VStack(alignment: .leading) {
                            Text("商保/二次报销").font(.caption).foregroundStyle(.secondary)
                            Text(MoneyParser.formatYuan(totals.reimbursed)).font(.headline).foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if encExpenses.count == 1 { editingExp = encExpenses[0] }
                    }
                    if encExpenses.count > 1 {
                        ForEach(encExpenses, id: \.id) { exp in
                            Button { editingExp = exp } label: {
                                HStack {
                                    Text(exp.expenseDate?.medicalDateString ?? "未定日期")
                                        .font(.caption).foregroundStyle(.secondary)
                                    BadgeView(text: exp.status.label)
                                    Spacer()
                                    Text(MoneyParser.formatYuan(exp.totalCents))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.gray)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            let docGroups = stableDocumentGroups(for: encounter.documents)
            let sortedDocs = docGroups.sortedDocuments
            Section {
                if sortedDocs.isEmpty {
                    Text("尚无单据，点右上角「+」可补拍或导入")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                } else {
                    // 只有 1 份单据时行内徽标已足够清晰，不重复显示顶部类型汇总胶囊
                    if sortedDocs.count > 1 {
                        documentTypeSummaryRow(groups: docGroups)
                    }

                    if docGroups.shouldGroupByCategory {
                        ForEach(docGroups.categories) { category in
                            let groupDocs = docGroups.documents(in: category)
                            Text("\(category.label)（\(groupDocs.count)）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.secondary)
                                .padding(.top, 4)
                                .listRowSeparator(.hidden)
                            ForEach(groupDocs, id: \.id) { doc in
                                encounterDocumentRow(doc, in: sortedDocs)
                            }
                        }
                    } else {
                        ForEach(sortedDocs, id: \.id) { doc in
                            encounterDocumentRow(doc, in: sortedDocs)
                        }
                    }
                }
            } header: {
                Text("原始单据(\(sortedDocs.count))")
            }
        }
        .appListBackground()
        .navigationTitle(navigationTitleText)
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        guard state.guardWritableArchive() else { return }
                        if VNDocumentCameraViewController.isSupported { showScanner = true }
                        else { showFileImporter = true }
                    } label: {
                        Label("补拍单据", systemImage: "doc.viewfinder")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showFileImporter = true } label: {
                        Label("导入图片 / PDF", systemImage: "doc.badge.plus")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddObs = true } label: {
                        Label("记一项指标", systemImage: "waveform.path.ecg")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddMed = true } label: {
                        Label("记一种用药", systemImage: "pills")
                    }
                    Button { guard state.guardWritableArchive() else { return }; showAddExp = true } label: {
                        Label("记一笔费用", systemImage: "yensign.circle")
                    }
                } label: {
                    Label("补充", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityLabel("补充资料")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if encounter.kind == .checkup {
                        NavigationLink {
                            CheckupComparisonView(member: encounter.member, initialCurrentID: encounter.id)
                        } label: {
                            Label("与既往体检对比", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    Button { showEdit = true } label: {
                        Label("编辑就诊信息", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除这次就诊", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("就诊管理")
                .accessibilityIdentifier("encounter_manage_menu")
            }
        }
        .confirmationDialog(
            "确定删除这次就诊记录吗？关联的 \(encounter.documents.count) 份单据会回到待整理单据，原件不会删除。",
            isPresented: $showDeleteConfirm, titleVisibility: .visible
        ) {
            Button("删除就诊", role: .destructive) {
                guard Persistence.update(context, { try ArchiveRepository(context: context).deleteEncounter(encounter) }) else { return }
                state.toastMessage = "就诊已删除，单据已回到待整理"
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showEdit) {
            if let m = encounter.member {
                EncounterEditSheet(member: m, existing: encounter) { showEdit = false }
            }
        }
        .sheet(isPresented: $showScanner, onDismiss: {
            state.isScannerActive = false
        }) {
            DocumentScannerView(onFinish: { pages in
                guard !pages.isEmpty else {
                    showScanner = false
                    state.isScannerActive = false
                    return
                }
                showScanner = false
                state.isScannerActive = false
                Task { @MainActor in
                    var batch: [MedicalDocument] = []
                    for (idx, rawPage) in pages.enumerated() {
                        let data = await Task.detached(priority: .userInitiated) {
                            OCRService.normalizePhotoToJPEG(rawPage) ?? rawPage
                        }.value
                        importDirect(
                            data: data,
                            name: "补拍单据-\(idx + 1).jpg",
                            mime: "image/jpeg"
                        ) { batch.append($0) }
                    }
                    if !batch.isEmpty {
                        try? await Task.sleep(for: .milliseconds(350))
                        if reviewSession == nil {
                            reviewSession = ReviewSession(docs: batch, isBatchImport: false)
                        }
                    }
                }
            }, onCancel: {
                showScanner = false
                state.isScannerActive = false
            })
            .onAppear { state.isScannerActive = true }
            .onDisappear { state.isScannerActive = false }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png, .heic], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { @MainActor in
                let loaded: [(name: String, mime: String, data: Data)] = await Task.detached(priority: .userInitiated) {
                    urls.compactMap { url in
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        guard let raw = try? Data(contentsOf: url) else { return nil }
                        let ext = url.pathExtension.lowercased()
                        if ext == "pdf" { return (url.lastPathComponent, "application/pdf", raw) }
                        let jpeg = OCRService.normalizePhotoToJPEG(raw) ?? raw
                        let mime = (ext == "png" && jpeg == raw) ? "image/png" : "image/jpeg"
                        return (url.lastPathComponent, mime, jpeg)
                    }
                }.value
                if loaded.count < urls.count {
                    state.toastMessage = "有 \(urls.count - loaded.count) 份文件未能读取；若在 iCloud 云盘中，请先下载到本机后重试"
                }
                var batch: [MedicalDocument] = []
                for file in loaded {
                    importDirect(data: file.data, name: file.name, mime: file.mime) { batch.append($0) }
                }
                if !batch.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    if reviewSession == nil {
                        reviewSession = ReviewSession(docs: batch, isBatchImport: false)
                    }
                }
            }
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(session: session)
        }
        .sheet(isPresented: $showAddObs) {
            if let m = encounter.member {
                ObservationEntrySheet(member: m, indicators: allIndicators.filter(\.isActive), encounter: encounter) { ind, summary in
                    state.toastMessage = summary.isEmpty ? "已记录「\(ind.canonicalName)」" : "已记录「\(ind.canonicalName) \(summary)」"
                    showAddObs = false
                }
            }
        }
        .sheet(isPresented: $showAddExp) {
            NewExpenseSheet(encounters: [encounter]) { showAddExp = false }
        }
        .sheet(isPresented: $showAddMed) {
            if let m = encounter.member {
                MedicationEditSheet(member: m, encounter: encounter, existing: nil) { showAddMed = false }
            }
        }
        .sheet(item: $editingMed) { med in
            if let m = encounter.member {
                MedicationEditSheet(member: m, encounter: encounter, existing: med) { editingMed = nil }
            }
        }
        .sheet(item: $editingExp) { exp in
            ExpenseEditSheet(exp: exp) { editingExp = nil }
        }
        .sheet(item: $viewerRequest, onDismiss: {
            if let target = pendingViewerEditDoc {
                pendingViewerEditDoc = nil
                docToEdit = target
            }
        }) { req in
            DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex) { target in
                pendingViewerEditDoc = target
            }
        }
        .sheet(item: $docToEdit) { doc in
            DocumentReviewSheet(doc: doc)
        }
        .onAppear {
            syncFrozenDocOrder(with: encounter.documents)
        }
        .onChange(of: encounter.documents.map(\.id)) { _, _ in
            syncFrozenDocOrder(with: encounter.documents)
        }
        .sheet(item: $kindBatchFilter) { filter in
            let matched = encounter.documents
                .filter { $0.kind == filter.kind }
                .sorted { $0.createdAt > $1.createdAt }
            DocumentKindBatchSheet(
                title: filter.kind?.label ?? "未分类单据",
                docs: matched,
                tintFor: { documentTint(for: $0) },
                onClose: { kindBatchFilter = nil }
            )
        }
    }



    /// 深浅色自适应的单据分类配色，保证深色模式卡片上依然清晰可读
    private func documentTint(for kind: DocumentKind?) -> Color {
        func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
            Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        }
        switch kind?.category ?? .other {
        case .labAndExam:
            return adaptive(UIColor(red: 0.10, green: 0.38, blue: 0.76, alpha: 1),
                            UIColor(red: 0.48, green: 0.75, blue: 1.00, alpha: 1))
        case .recordAndPrescription:
            return AppTheme.primary
        case .billing:
            return adaptive(UIColor(red: 0.74, green: 0.42, blue: 0.04, alpha: 1),
                            UIColor(red: 1.00, green: 0.74, blue: 0.38, alpha: 1))
        case .other:
            return AppTheme.secondary
        }
    }

    /// 单据类型一览：顶部一排小标签直观展示类型分布，点按（尤其「未分类」）可直接弹出快速分类面板
    private func documentTypeSummaryRow(groups: ArchiveSummary.DocumentGroups) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(groups.kindCounts, id: \.kind?.rawValue) { entry in
                    let kind = entry.kind
                    let tint = documentTint(for: kind)
                    Button {
                        kindBatchFilter = KindBatchFilter(kind: kind)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: kind?.iconName ?? "doc.badge.plus")
                                .font(.caption2)
                            Text("\(kind?.label ?? "未分类") \(entry.count)")
                                .font(.caption2.weight(.medium))
                            if kind == nil {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                        }
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.1), in: Capsule())
                        .overlay(
                            Capsule().stroke(tint.opacity(kind == nil ? 0.4 : 0), style: StrokeStyle(lineWidth: 0.8, dash: kind == nil ? [2, 2] : []))
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(kind?.label ?? "未分类") \(entry.count) 份，点按管理类型")
                    .accessibilityIdentifier("encounter_doc_kind_chip_\(kind?.rawValue ?? "unclassified")")
                }
            }
            .padding(.vertical, 2)
        }
        .listRowSeparator(.hidden)
    }

    private func encounterDocumentRow(_ doc: MedicalDocument, in sortedDocs: [MedicalDocument]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                if let idx = sortedDocs.firstIndex(where: { $0.id == doc.id }) {
                    viewerRequest = DocumentViewerRequest(docs: sortedDocs, initialIndex: idx)
                }
            } label: {
                HStack(spacing: 12) {
                    DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                        .frame(width: 44, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.line.opacity(0.4)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(doc.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                            .lineLimit(1)
                        Text("点击查看原图")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                DocumentKindPickerBadge(doc: doc, tint: documentTint(for: doc.kind))
                if doc.kind == nil {
                    Text("点标签选类型")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
            .padding(.leading, 56)
        }
        .padding(.vertical, 3)
        .swipeActions(edge: .trailing) {
            Button("从这次看病移出") {
                guard Persistence.update(context, { try ArchiveRepository(context: context).detachDocumentFromEncounter(doc) }) else { return }
                state.toastMessage = "已从这次看病移出，可在待整理中重新归档"
            }
            .tint(.orange)
        }
    }

    private func importDirect(data: Data, name: String, mime: String, onIngested: @escaping (MedicalDocument) -> Void) {
        guard let member = encounter.member else { return }
        guard !ArchiveRepository.isDemoMember(member) else {
            state.toastMessage = "演示档案仅用于体验，请先建自己的档案再导入真实文件"
            return
        }
        DocumentIngestService.importAndRecognize(
            data: data, name: name, mime: mime, member: member, encounter: encounter, context: context,
            onStart: { state.toastMessage = "已加入本次就诊，正在本机识别…" },
            onIngested: onIngested,
            onDuplicate: { existing in
                let owner = existing.member?.displayName ?? member.displayName
                state.toastMessage = existing.member?.id == member.id
                    ? "相同内容的原件已在本次就诊档案中，已跳过"
                    : "这份文件已在「\(owner)」的档案中，未重复加入"
            },
            onReady: { _ in },
            onError: { state.toastMessage = $0 }
        )
    }
}

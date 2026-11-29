import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct OrganizeRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
    var autoPresented: Bool = false
}

struct BatchChoiceRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
}

struct InboxView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \MedicalDocument.createdAt, order: .reverse) private var allDocs: [MedicalDocument]
    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var processingCount = 0
    @State private var selectionMode = false
    @State private var selectedIDs = Set<UUID>()
    @State private var organizeDocs: OrganizeRequest?
    @State private var reviewSession: ReviewSession?
    @State private var batchChoice: BatchChoiceRequest?

    struct GroupKey: Hashable {
        let date: String
        let hospital: String
    }

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.encounter == nil && $0.member?.id == member?.id }
    }
    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member?.id }
    }
    private var groupedInbox: [(key: GroupKey, docs: [MedicalDocument])] {
        let grouped = Dictionary(grouping: inboxDocs) { doc in
            GroupKey(date: doc.documentDate?.medicalDateString ?? "未定日期",
                     hospital: doc.hospital?.isEmpty == false ? doc.hospital! : "未知医院")
        }
        return grouped.map { ($0.key, $0.value) }.sorted { $0.key.date > $1.key.date }
    }
    private var hasUnreviewed: Bool {
        let repo = ArchiveRepository(context: context)
        return inboxDocs.contains { !repo.isReviewComplete($0) }
    }
    private var activeStep: Int {
        if processingCount > 0 || hasUnreviewed { return 1 }
        if !inboxDocs.isEmpty { return 2 }
        return 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                stepGuide

                HStack(spacing: 10) {
                    Button {
                        if VNDocumentCameraViewController.isSupported {
                            showScanner = true
                        } else {
                            showFileImporter = true
                        }
                    } label: {
                        Label("拍照扫描", systemImage: "doc.viewfinder.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(member == nil || processingCount > 0)

                    PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                        Label("相册", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(member == nil || processingCount > 0)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("PDF", systemImage: "doc.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(member == nil || processingCount > 0)
                }
                .controlSize(.large)

                if processingCount > 0 {
                    Label("正在本机识别文字与提取指标(\(processingCount))…", systemImage: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.primary)
                }

                HStack {
                    Text("待整理(\(inboxDocs.count))").font(.headline)
                    Spacer()
                    if inboxDocs.count > 1 {
                        if selectionMode {
                            Button(selectedIDs.count == inboxDocs.count ? "全不选" : "全选") {
                                selectedIDs = selectedIDs.count == inboxDocs.count ? [] : Set(inboxDocs.map(\.id))
                            }
                            .font(.subheadline)
                            Button("完成") {
                                selectionMode = false
                                selectedIDs = []
                            }
                            .font(.subheadline)
                        } else {
                            Button("多选") {
                                selectionMode = true
                                selectedIDs = []
                            }
                            .font(.subheadline)
                        }
                    }
                }

                if selectionMode {
                    HStack {
                        Text(selectedIDs.isEmpty ? "勾选要合并的单据" : "已选 \(selectedIDs.count) 份")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button("合并为一次就诊") {
                            organizeDocs = OrganizeRequest(docs: inboxDocs.filter { selectedIDs.contains($0.id) })
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedIDs.isEmpty)
                    }
                    .padding(12)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12))
                }

                if inboxDocs.isEmpty {
                    EmptyStateView(
                        icon: "doc.viewfinder",
                        title: "收件箱是空的",
                        hint: "点击上方「拍照扫描」拍下化验单、病历或缴费凭条，核对确认后即可归入就诊。"
                    )
                } else {
                    let repo = ArchiveRepository(context: context)
                    ForEach(groupedInbox, id: \.key) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(group.key.date) · \(group.key.hospital)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.secondary)
                                    .lineLimit(1)
                                Spacer()
                                let reviewedInGroup = group.docs.filter { repo.isReviewComplete($0) }
                                if !reviewedInGroup.isEmpty {
                                    Button("归入这次就诊(\(reviewedInGroup.count))") {
                                        organizeDocs = OrganizeRequest(docs: reviewedInGroup)
                                    }
                                    .font(.caption.weight(.medium))
                                }
                            }
                            ForEach(group.docs) { doc in
                                inboxCard(doc)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("收件箱")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MemberSwitcher(current: member)
            }
        }
        .onAppear { consumeAutoReviewIfNeeded() }
        .onChange(of: state.autoReviewDocID) { _, _ in consumeAutoReviewIfNeeded() }
        .onChange(of: member?.id) { _, _ in
            selectionMode = false
            selectedIDs = []
            reviewSession = nil
            organizeDocs = nil
            batchChoice = nil
        }
        .sheet(isPresented: $showScanner) {
            DocumentScannerView(onFinish: { pages in
                guard let member else { return }
                var batch: [MedicalDocument] = []
                for (idx, data) in pages.enumerated() {
                    importData(
                        data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg", member: member,
                        onIngested: { batch.append($0) }
                    )
                }
                openBatchReview(batch)
            }, onCancel: {})
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png], allowsMultipleSelection: true) { result in
            guard let member, case .success(let urls) = result else { return }
            var batch: [MedicalDocument] = []
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let ext = url.pathExtension.lowercased()
                    let mime = ext == "pdf" ? "application/pdf" : (ext == "png" ? "image/png" : "image/jpeg")
                    importData(data, name: url.lastPathComponent, mime: mime, member: member, onIngested: { batch.append($0) })
                }
            }
            openBatchReview(batch)
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty, let member else { return }
            let picked = items
            photoItems = []
            Task {
                var batch: [MedicalDocument] = []
                for (idx, item) in picked.enumerated() {
                    if let raw = try? await item.loadTransferable(type: Data.self) {
                        let jpeg = OCRService.normalizePhotoToJPEG(raw) ?? raw
                        importData(
                            jpeg,
                            name: "相册照片-\(Int(Date().timeIntervalSince1970))-\(idx + 1).jpg",
                            mime: "image/jpeg",
                            member: member,
                            onIngested: { batch.append($0) }
                        )
                    }
                }
                openBatchReview(batch)
            }
        }
        .sheet(item: $reviewSession) { session in
            DocumentReviewSheet(
                session: session,
                onBatchFinished: { unfiled in
                    guard !unfiled.isEmpty else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        batchChoice = BatchChoiceRequest(docs: unfiled)
                    }
                }
            )
        }
        .sheet(item: $batchChoice) { req in
            if let member {
                BatchOrganizeChoiceSheet(
                    member: member,
                    docs: req.docs,
                    onOrganizeTogether: {
                        batchChoice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            organizeDocs = OrganizeRequest(docs: req.docs, autoPresented: true)
                        }
                    },
                    onMergeInto: { enc in
                        batchChoice = nil
                        assignAll(req.docs, to: enc)
                    },
                    onLeaveInInbox: {
                        batchChoice = nil
                        state.toastMessage = "已留在收件箱，可随时勾选整理"
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $organizeDocs) { req in
            if let member {
                OrganizeSheet(
                    member: member, docs: req.docs,
                    isAutoPresented: req.autoPresented,
                    onDone: {
                        selectionMode = false
                        selectedIDs = []
                        organizeDocs = nil
                        state.selectedTab = .encounters
                    },
                    onCancel: { organizeDocs = nil }
                )
            }
        }
    }

    private var stepGuide: some View {
        HStack(spacing: 6) {
            ForEach(Array(["1 拍照导入", "2 核对确认", "3 归入就诊"].enumerated()), id: \.offset) { idx, label in
                Text(label)
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(idx == activeStep ? AppTheme.primarySoft : AppTheme.surface,
                                in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(idx == activeStep ? AppTheme.primary : AppTheme.secondary)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(
                        idx == activeStep ? AppTheme.primary.opacity(0.4) : AppTheme.line.opacity(0.4)))
            }
        }
    }

    private func inboxCard(_ doc: MedicalDocument) -> some View {
        let reviewed = ArchiveRepository(context: context).isReviewComplete(doc)
        return HStack(spacing: 10) {
            if selectionMode {
                Button {
                    if selectedIDs.contains(doc.id) { selectedIDs.remove(doc.id) }
                    else { selectedIDs.insert(doc.id) }
                } label: {
                    Image(systemName: selectedIDs.contains(doc.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selectedIDs.contains(doc.id) ? AppTheme.primary : AppTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择\(doc.title)")
            }

            Button {
                reviewSession = ReviewSession(docs: [doc], isBatchImport: false)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(doc.kind?.label ?? "未分类")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                    BadgeView(text: reviewed ? "已核对 · 点标题可复查" : (doc.isReady ? "待核对 · 点标题去确认" : "识别中…"),
                              tint: reviewed ? .green : .orange)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Menu {
                Button {
                    organizeDocs = OrganizeRequest(docs: [doc])
                } label: {
                    Label("新建一次就诊归档…", systemImage: "plus.rectangle.on.folder")
                }
                if !memberEncounters.isEmpty {
                    Divider()
                    ForEach(memberEncounters.prefix(8)) { enc in
                        Button("归入 \(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")") {
                            assign(doc, to: enc.id)
                        }
                    }
                }
            } label: {
                Text("归入就诊")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .appCardBackground()
    }

    private func consumeAutoReviewIfNeeded() {
        guard let id = state.autoReviewDocID else { return }
        let batchIDs = state.pendingReviewBatchIDs
        state.pendingReviewBatchIDs = []
        state.autoReviewDocID = nil

        let ids = batchIDs.isEmpty ? [id] : batchIDs
        let docs = ids.compactMap { targetID in allDocs.first(where: { $0.id == targetID }) }
        guard !docs.isEmpty else { return }
        if docs[0].member?.id != member?.id, let owner = docs[0].member {
            state.selectedMemberID = owner.id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            reviewSession = ReviewSession(docs: docs, isBatchImport: true)
        }
    }

    private func openBatchReview(_ docs: [MedicalDocument]) {
        guard !docs.isEmpty, reviewSession == nil else { return }
        state.toastMessage = docs.count > 1 ? "已导入 \(docs.count) 张单据，请逐张核对" : "识别完成，请核对候选"
        reviewSession = ReviewSession(docs: docs, isBatchImport: true)
    }

    private func assign(_ doc: MedicalDocument, to encounterID: UUID) {
        guard let member else { return }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: [doc], member: member, draft: OrganizeDraft(encounterID: encounterID)
            )
            state.toastMessage = "已归入所选就诊"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func assignAll(_ docs: [MedicalDocument], to encounter: Encounter) {
        guard let member else { return }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member, draft: OrganizeDraft(encounterID: encounter.id)
            )
            state.toastMessage = "已将 \(docs.count) 张单据并入 \(encounter.encounterDate?.medicalDateString ?? "该次") 就诊"
            state.selectedTab = .encounters
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func importData(
        _ data: Data, name: String, mime: String, member: FamilyMember,
        onIngested: @escaping (MedicalDocument) -> Void
    ) {
        DocumentIngestService.importAndRecognize(
            data: data, name: name, mime: mime, member: member, context: context,
            onStart: { processingCount += 1 },
            onFinish: { processingCount = max(0, processingCount - 1) },
            onIngested: onIngested,
            onReady: { _ in },
            onError: { state.toastMessage = $0 }
        )
    }
}

/// 本批单据核对完成后的归档选择:只包含本次刚导入/核对的单据,绝不拉取历史遗留收件箱记录
struct BatchOrganizeChoiceSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    let onOrganizeTogether: () -> Void
    let onMergeInto: (Encounter) -> Void
    let onLeaveInInbox: () -> Void

    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member.id }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("本次 \(docs.count) 张单据已全部核对完成", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                    Text("\(member.displayName) · 请选择如何归档这 \(docs.count) 张单据")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }

                Section("本次单据") {
                    ForEach(docs) { doc in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.title).font(.subheadline).lineLimit(1)
                            Text("\(doc.documentDate?.medicalDateString ?? "未定日期") · \(doc.kind?.label ?? "未分类")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("归档方式") {
                    Button {
                        onOrganizeTogether()
                    } label: {
                        Label("这 \(docs.count) 张一起归入一次就诊（新建或并入）", systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.primary)

                    if !memberEncounters.isEmpty {
                        Menu {
                            ForEach(memberEncounters.prefix(10)) { enc in
                                Button("\(enc.encounterDate?.medicalDateString ?? "未定") · \(enc.hospital ?? "未知医院")") {
                                    onMergeInto(enc)
                                }
                            }
                        } label: {
                            Label("直接并入已有就诊…", systemImage: "arrow.merge")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.primary)
                        }
                    }

                    Button {
                        onLeaveInInbox()
                    } label: {
                        Label("先不处理，留在收件箱自行整理", systemImage: "tray")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .appListBackground()
            .navigationTitle("核对完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后整理", action: onLeaveInInbox)
                }
            }
        }
    }
}

struct OrganizeSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    var isAutoPresented: Bool = false
    var onDone: () -> Void
    var onCancel: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allEncounters: [Encounter]

    @State private var date: Date
    @State private var hasDate: Bool
    @State private var hospital: String
    @State private var department = ""
    @State private var diagnosis = ""
    @State private var selectedExistingID: UUID?

    private let distinctDates: [Date]
    private let distinctHospitals: [String]

    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    init(member: FamilyMember, docs: [MedicalDocument], isAutoPresented: Bool = false,
         onDone: @escaping () -> Void, onCancel: @escaping () -> Void = {}) {
        self.member = member
        self.docs = docs
        self.isAutoPresented = isAutoPresented
        self.onDone = onDone
        self.onCancel = onCancel
        let dates = docs.compactMap(\.documentDate)
        let hospitals = docs.compactMap(\.hospital)
        self.distinctDates = Array(Set(dates.map { $0.medicalDateString })).compactMap { ArchiveRepository.parseISODate($0) }
        self.distinctHospitals = Array(Set(hospitals))
        _date = State(initialValue: dates.first ?? Date())
        _hasDate = State(initialValue: true)
        _hospital = State(initialValue: hospitals.first ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("将本次核对的 \(docs.count) 张单据归入就诊，即可生成时间线与指标趋势。")
                        .font(.subheadline).foregroundStyle(AppTheme.secondary)
                    Text("\(member.displayName) · 共 \(docs.count) 份单据").font(.caption.weight(.semibold))
                    if distinctDates.count > 1 || distinctHospitals.count > 1 {
                        Label("所选单据包含不同日期或医院，如非同一次就诊建议分批归档", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Section("就诊信息（已自动识别，可修改）") {
                    Toggle("已知就诊日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    }
                    TextField("医院", text: $hospital)
                    TextField("科室（可选）", text: $department)
                    TextField("诊断（可选）", text: $diagnosis)
                }
                if !memberEncounters.isEmpty {
                    Section("或并入已有就诊（可选）") {
                        Picker("已有就诊", selection: $selectedExistingID) {
                            Text("不并入，新建一次就诊").tag(UUID?.none)
                            ForEach(memberEncounters.prefix(10)) { enc in
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")").tag(UUID?.some(enc.id))
                            }
                        }
                    }
                }
                Section {
                    Button("完成归档") { save() }
                    if isAutoPresented {
                        Button("先留在收件箱", action: onCancel)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
            }
            .appListBackground()
            .navigationTitle("归入就诊")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isAutoPresented ? "稍后整理" : "取消", action: onCancel)
                }
            }
        }
    }

    private func save() {
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member,
                draft: OrganizeDraft(
                    encounterID: selectedExistingID,
                    date: hasDate ? date : nil, hospital: hospital,
                    department: department, diagnosis: diagnosis
                )
            )
            state.toastMessage = "已归入就诊档案"
            onDone()
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

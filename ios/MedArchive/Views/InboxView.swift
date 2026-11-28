import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct InboxView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \MedicalDocument.createdAt, order: .reverse) private var allDocs: [MedicalDocument]
    @Query(sort: \Encounter.encounterDate, order: .reverse) private var allEncounters: [Encounter]

    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var processingCount = 0
    @State private var selectedIDs = Set<UUID>()
    @State private var organizeDocs: OrganizeRequest?
    @State private var reviewDoc: MedicalDocument?

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.encounter == nil && $0.member?.id == member?.id }
    }
    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member?.id }
    }
    private var hasUnreviewed: Bool {
        let repo = ArchiveRepository(context: context)
        return inboxDocs.contains { !repo.isReviewComplete($0) }
    }
    private var reviewedUnfiledCount: Int {
        let repo = ArchiveRepository(context: context)
        return inboxDocs.filter { repo.isReviewComplete($0) }.count
    }
    private var activeStep: Int {
        if processingCount > 0 || hasUnreviewed { return 1 }
        if reviewedUnfiledCount > 0 { return 2 }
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

                    PhotosPicker(selection: $photoItem, matching: .images) {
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

                if reviewedUnfiledCount > 0 && !hasUnreviewed {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("单据已核对完成，最后一步：归入就诊", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primary)
                        Text("归入就诊后，指标趋势、费用汇总和就诊时间线才会正式生成。单张可点卡片上的「归入就诊」，同一次看病的多张单据可一起归档。")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                        Button {
                            let repo = ArchiveRepository(context: context)
                            organizeDocs = OrganizeRequest(docs: inboxDocs.filter { repo.isReviewComplete($0) })
                        } label: {
                            Text("把这 \(reviewedUnfiledCount) 张归入同一次就诊")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12))
                }

                HStack {
                    Text("待整理(\(inboxDocs.count))").font(.headline)
                    Spacer()
                    if !inboxDocs.isEmpty {
                        Button(selectedIDs.count == inboxDocs.count ? "取消全选" : "全选合并") {
                            selectedIDs = selectedIDs.count == inboxDocs.count ? [] : Set(inboxDocs.map(\.id))
                        }
                        .font(.subheadline)
                    }
                }

                if !selectedIDs.isEmpty {
                    HStack {
                        Text("已选 \(selectedIDs.count) 份").font(.subheadline.weight(.medium))
                        Spacer()
                        Button("合并为一次就诊") {
                            organizeDocs = OrganizeRequest(docs: inboxDocs.filter { selectedIDs.contains($0.id) })
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 12))
                }

                if inboxDocs.isEmpty {
                    EmptyStateView(
                        icon: "doc.viewfinder",
                        title: "收件箱是空的",
                        hint: "点击上方「拍照扫描」拍下化验单、病历或缴费凭条，识别核对后归入对应的一次就诊。"
                    )
                } else {
                    ForEach(inboxDocs) { doc in
                        inboxCard(doc)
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
        .sheet(isPresented: $showScanner) {
            DocumentScannerView(onFinish: { pages in
                guard let member else { return }
                for (idx, data) in pages.enumerated() {
                    importData(data, name: "扫描单据-\(idx + 1).jpg", mime: "image/jpeg", member: member)
                }
            }, onCancel: {})
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.pdf, .jpeg, .png], allowsMultipleSelection: true) { result in
            guard let member, case .success(let urls) = result else { return }
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let mime = url.pathExtension.lowercased() == "pdf" ? "application/pdf" : "image/jpeg"
                    importData(data, name: url.lastPathComponent, mime: mime, member: member)
                }
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item, let member else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    importData(data, name: "相册照片-\(Int(Date().timeIntervalSince1970)).jpg", mime: "image/jpeg", member: member)
                }
                photoItem = nil
            }
        }
        .sheet(item: $reviewDoc) { doc in
            DocumentReviewSheet(doc: doc, onConfirmedAll: { advanceToNextUnreviewed(after: doc) })
        }
        .sheet(item: $organizeDocs) { req in
            if let member {
                OrganizeSheet(member: member, docs: req.docs, onDone: {
                    selectedIDs = []
                    organizeDocs = nil
                    state.selectedTab = .encounters
                }, onCancel: {
                    organizeDocs = nil
                })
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

            Button {
                reviewDoc = doc
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text("\(doc.documentDate?.medicalDateString ?? "未定日期") · \(doc.kind?.label ?? "未分类")")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                    BadgeView(text: reviewed ? "已核对 · 点标题可复查" : "待核对 · 点标题去确认",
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

    private func advanceToNextUnreviewed(after current: MedicalDocument) {
        let repo = ArchiveRepository(context: context)
        let remaining = inboxDocs.filter { $0.id != current.id && !repo.isReviewComplete($0) }
        guard let next = remaining.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            reviewDoc = next
        }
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

    private func importData(_ data: Data, name: String, mime: String, member: FamilyMember) {
        let repo = ArchiveRepository(context: context)
        do {
            let doc = try repo.ingest(data: data, originalFileName: name, mimeType: mime, member: member)
            processingCount += 1
            Task {
                let payload = data
                let ocrService = OCRService()
                let parser = MedicalTextParser()
                let result = await Task.detached(priority: .userInitiated) { () -> (String, String, [ParsedCandidate]) in
                    do {
                        let (text, engine) = try await ocrService.recognize(data: payload, mimeType: mime)
                        return (text, engine, parser.parse(text: text))
                    } catch {
                        return ("", "failed", [])
                    }
                }.value
                await MainActor.run {
                    doc.ocrText = result.0
                    doc.ocrEngine = result.1
                    doc.isReady = true
                    repo.saveCandidates(result.2, on: doc)
                    processingCount = max(0, processingCount - 1)
                    if processingCount == 0 && reviewDoc == nil {
                        state.toastMessage = "识别完成，请核对候选后归入就诊"
                        reviewDoc = doc
                    }
                }
            }
        } catch RepositoryError.duplicateDocument {
            state.toastMessage = "相同内容的原件已存在，已跳过"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

struct OrganizeRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
}

struct OrganizeSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    var onDone: () -> Void
    var onCancel: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var date: Date
    @State private var hasDate: Bool
    @State private var hospital: String
    @State private var department = ""
    @State private var diagnosis = ""

    private let distinctDates: [Date]
    private let distinctHospitals: [String]

    init(member: FamilyMember, docs: [MedicalDocument],
         onDone: @escaping () -> Void, onCancel: @escaping () -> Void = {}) {
        self.member = member
        self.docs = docs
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
                    Text("\(member.displayName) · 共 \(docs.count) 份单据")
                    if distinctDates.count > 1 || distinctHospitals.count > 1 {
                        Label("所选单据包含不同日期或医院，如非同一次就诊建议分批归档", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Section("就诊信息（已从单据自动带出，可修改）") {
                    Toggle("已知就诊日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    }
                    TextField("医院", text: $hospital)
                    TextField("科室（可选）", text: $department)
                    TextField("诊断（可选）", text: $diagnosis)
                }
                Section {
                    Button("确认归入就诊") {
                        do {
                            _ = try ArchiveRepository(context: context).organize(
                                documents: docs, member: member,
                                draft: OrganizeDraft(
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
            }
            .appListBackground()
            .navigationTitle("归入就诊")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
        }
    }
}

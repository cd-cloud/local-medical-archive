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
    @State private var showOrganize = false
    @State private var reviewDoc: MedicalDocument?

    private var inboxDocs: [MedicalDocument] {
        allDocs.filter { $0.encounter == nil && $0.member?.id == member?.id }
    }
    private var memberEncounters: [Encounter] {
        allEncounters.filter { $0.member?.id == member?.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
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

                HStack {
                    Text("待整理(\(inboxDocs.count))").font(.headline)
                    Spacer()
                    if !inboxDocs.isEmpty {
                        Button(selectedIDs.count == inboxDocs.count ? "取消全选" : "全选") {
                            selectedIDs = selectedIDs.count == inboxDocs.count ? [] : Set(inboxDocs.map(\.id))
                        }
                        .font(.subheadline)
                    }
                }

                if !selectedIDs.isEmpty {
                    HStack {
                        Text("已选 \(selectedIDs.count) 份").font(.subheadline.weight(.medium))
                        Spacer()
                        Menu("移入已有就诊") {
                            ForEach(memberEncounters) { enc in
                                Button("\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")") {
                                    organizeSelected(into: enc.id)
                                }
                            }
                        }
                        .disabled(memberEncounters.isEmpty)
                        Button("一键整理成新就诊") { showOrganize = true }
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
                        hint: "点击上方「拍照扫描」拍下化验单或病历，系统会在本机自动识别文字与指标。"
                    )
                } else {
                    ForEach(inboxDocs) { doc in
                        HStack(spacing: 10) {
                            Button {
                                if selectedIDs.contains(doc.id) { selectedIDs.remove(doc.id) }
                                else { selectedIDs.insert(doc.id) }
                            } label: {
                                Image(systemName: selectedIDs.contains(doc.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedIDs.contains(doc.id) ? AppTheme.primary : .gray)
                            }
                            .buttonStyle(.plain)

                            Button {
                                reviewDoc = doc
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(doc.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                        Text("\(doc.documentDate?.medicalDateString ?? "未定日期") · \(doc.kind?.label ?? "未分类")")
                                            .font(.caption).foregroundStyle(AppTheme.secondary)
                                    }
                                    Spacer()
                                    if doc.isReady {
                                        BadgeView(text: "已识别", tint: .green)
                                    } else {
                                        BadgeView(text: "待识别", tint: .orange)
                                    }
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg)
        .navigationTitle("收件箱")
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
            DocumentReviewSheet(doc: doc)
        }
        .sheet(isPresented: $showOrganize) {
            if let member {
                OrganizeSheet(member: member, docs: inboxDocs.filter { selectedIDs.contains($0.id) }) {
                    selectedIDs = []
                    showOrganize = false
                    state.selectedTab = .encounters
                }
            }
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
                }
            }
        } catch RepositoryError.duplicateDocument {
            state.toastMessage = "相同内容的原件已归档，已跳过"
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }

    private func organizeSelected(into encounterID: UUID) {
        guard let member else { return }
        let docs = inboxDocs.filter { selectedIDs.contains($0.id) }
        do {
            _ = try ArchiveRepository(context: context).organize(
                documents: docs, member: member, draft: OrganizeDraft(encounterID: encounterID)
            )
            state.toastMessage = "已归入所选就诊"
            selectedIDs = []
        } catch {
            state.toastMessage = error.localizedDescription
        }
    }
}

struct OrganizeSheet: View {
    let member: FamilyMember
    let docs: [MedicalDocument]
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state

    @State private var date: Date
    @State private var hasDate: Bool
    @State private var hospital: String
    @State private var department = ""
    @State private var diagnosis = ""

    private let distinctDates: [Date]
    private let distinctHospitals: [String]

    init(member: FamilyMember, docs: [MedicalDocument], onDone: @escaping () -> Void) {
        self.member = member
        self.docs = docs
        self.onDone = onDone
        let dates = docs.compactMap(\.documentDate)
        let hospitals = docs.compactMap(\.hospital)
        self.distinctDates = Array(Set(dates.map { $0.medicalDateString })).compactMap { ArchiveRepository.parseISODate($0) }
        self.distinctHospitals = Array(Set(hospitals))
        _date = State(initialValue: dates.first ?? Date())
        _hasDate = State(initialValue: !dates.isEmpty)
        _hospital = State(initialValue: hospitals.first ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(member.displayName) · 共 \(docs.count) 份单据")
                    if distinctDates.count > 1 || distinctHospitals.count > 1 {
                        Label("所选单据包含不同日期或医院，如非同一次就诊建议分批整理", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Section("就诊信息（已自动带出）") {
                    Toggle("已知就诊日期", isOn: $hasDate)
                    if hasDate {
                        DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    }
                    TextField("医院", text: $hospital)
                    TextField("科室（可选）", text: $department)
                    TextField("诊断（可选）", text: $diagnosis)
                }
                Section {
                    Button("确认整理") {
                        do {
                            _ = try ArchiveRepository(context: context).organize(
                                documents: docs, member: member,
                                draft: OrganizeDraft(
                                    date: hasDate ? date : nil, hospital: hospital,
                                    department: department, diagnosis: diagnosis
                                )
                            )
                            state.toastMessage = "已整理成一次就诊"
                            onDone()
                        } catch {
                            state.toastMessage = error.localizedDescription
                        }
                    }
                }
            }
            .navigationTitle("一键整理成就诊")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDone() }
                }
            }
        }
    }
}

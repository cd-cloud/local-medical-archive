import SwiftData
import SwiftUI

private struct EncounterDraftItem: Identifiable {
    let id: UUID
    let encounter: Encounter
    let draft: AIEncounterDraft
}

private struct ExternalEncounterRequest: Identifiable {
    let id: UUID
    let encounter: Encounter
}

/// 已归档就诊 AI 整理:
/// - 配置了 API Key:支持一键批量自动梳理;
/// - 没有 API Key(只有 Kimi/ChatGPT 等 App 会员):支持单次就诊「免 Key 接力」整理。
/// 所有草稿均需用户逐次点击「采用并写入」后才进入正式档案。
struct AIBatchOrganizeView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allEncounters: [Encounter]
    @Query private var allObservations: [ObservationRecord]
    @Query(filter: #Predicate<ExpenseRecord> { $0.isConfirmed })
    private var confirmedExpenses: [ExpenseRecord]
    @Query private var allMedications: [MedicationRecord]

    @State private var selectedIDs: Set<UUID> = []
    @State private var onlyIncomplete = true
    @State private var running = false
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var currentLabel = ""
    @State private var errorMessage: String?
    @State private var reviewItems: [EncounterDraftItem] = []
    @State private var cancelRequested = false
    @State private var externalRequest: ExternalEncounterRequest?

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _allEncounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _allObservations = Query(filter: #Predicate<ObservationRecord> { $0.member?.id == mid && $0.isConfirmed })
        _allMedications = Query(filter: #Predicate<MedicationRecord> { $0.member?.id == mid && $0.isConfirmed })
    }

    private var allExpenses: [ExpenseRecord] {
        ArchiveSummary.memberExpenses(
            confirmedExpenses, memberID: member?.id, memberEncounterIDs: Set(allEncounters.map(\.id))
        )
    }

    private var scopedEncounters: [Encounter] {
        allEncounters.sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var visibleEncounters: [Encounter] {
        let organizedIDs = encounterIDsWithConfirmedData
        return scopedEncounters.filter { !onlyIncomplete || needsOrganizing($0, organizedIDs: organizedIDs) }
    }

    private func needsOrganizing(_ enc: Encounter, organizedIDs: Set<UUID>) -> Bool {
        let hasText = enc.documents.contains { !($0.ocrText ?? "").isEmpty }
        guard hasText else { return false }
        let missingSummary = (enc.summaryText ?? "").isEmpty || (enc.diagnosisText ?? "").isEmpty
        return missingSummary || !organizedIDs.contains(enc.id)
    }

    private var encounterIDsWithConfirmedData: Set<UUID> {
        var ids = Set<UUID>()
        for obs in allObservations { if let eid = obs.encounter?.id { ids.insert(eid) } }
        for exp in allExpenses { if let eid = exp.encounter?.id { ids.insert(eid) } }
        for med in allMedications { if let eid = med.encounter?.id { ids.insert(eid) } }
        return ids
    }

    private func combinedText(for enc: Encounter) -> String {
        enc.documents
            .sorted { $0.createdAt < $1.createdAt }
            .compactMap { doc -> String? in
                guard let t = doc.ocrText, !t.isEmpty else { return nil }
                return "【\(doc.title)】\n\(t)"
            }
            .joined(separator: "\n\n")
    }

    var body: some View {
        let organizedIDs = encounterIDsWithConfirmedData
        List {
            Section {
                Toggle("只看还没整理完整的看病记录", isOn: $onlyIncomplete)
                    .font(.subheadline)
                if AISettingsStore.shared.isAPIReady {
                    if running {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(progressDone), total: Double(max(progressTotal, 1)))
                            Text("正在整理 \(progressDone)/\(progressTotal)：\(currentLabel)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondary)
                            Button("停止后续任务", role: .destructive) { cancelRequested = true }
                                .font(.caption)
                        }
                    } else {
                        Button {
                            startBatch()
                        } label: {
                            Label(
                                selectedIDs.isEmpty
                                    ? "自动批量整理全部 \(visibleEncounters.count) 次看病"
                                    : "自动批量整理选中的 \(selectedIDs.count) 次看病",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(visibleEncounters.isEmpty)
                    }
                } else {
                    Label("未配置 API Key。可点下方「用 AI 整理」临时借用手机里的 AI App 帮看（实验功能，需手动复制粘贴）。", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                    Button("去 AI 设置配置 API Key（推荐）") {
                        state.morePath = [.settings, .aiSettings]
                    }
                    .font(.caption)
                    .accessibilityIdentifier("configure_ai_from_batch")
                }
            } footer: {
                Text("AI 只读已存单据文字，生成结果需你逐条点「采用并写入」后才保存。")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }

            if !reviewItems.isEmpty {
                Section("待确认草稿(\(reviewItems.count)) · 确认后写入档案") {
                    ForEach(reviewItems) { item in
                        draftCard(item)
                    }
                }
            }

            Section("已归档看病记录(\(visibleEncounters.count))") {
                if visibleEncounters.isEmpty {
                    Text("没有需要补全的看病记录").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(visibleEncounters, id: \.id) { enc in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            if AISettingsStore.shared.isAPIReady {
                                Button {
                                    if selectedIDs.contains(enc.id) { selectedIDs.remove(enc.id) }
                                    else { selectedIDs.insert(enc.id) }
                                } label: {
                                    Image(systemName: selectedIDs.contains(enc.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedIDs.contains(enc.id) ? AppTheme.primary : AppTheme.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            let incomplete = needsOrganizing(enc, organizedIDs: organizedIDs)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                    .font(.subheadline.weight(.medium))
                                Text("\(enc.documents.count) 份单据 · \(incomplete ? "待补全" : "较完整")")
                                    .font(.caption)
                                    .foregroundStyle(incomplete ? .orange : .secondary)
                            }
                            Spacer()
                        }
                        HStack {
                            Spacer()
                            if AISettingsStore.shared.isAPIReady {
                                Button("自动整理") {
                                    startBatch(targets: [enc])
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(running)
                            } else {
                                Button("用 AI 整理") {
                                    guard !combinedText(for: enc).isEmpty else {
                                        state.toastMessage = "这次看病的单据暂无可识别文字"
                                        return
                                    }
                                    externalRequest = ExternalEncounterRequest(id: enc.id, encounter: enc)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .appListBackground()
        .navigationTitle("AI 批量整理")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member, resetsNavigationStack: true) }
        }
        .onChange(of: member?.id) { _, _ in
            selectedIDs = []
            reviewItems = []
            errorMessage = nil
            cancelRequested = true
        }
        .sheet(item: $externalRequest) { req in
            ExternalAIAssistSheet(
                reviewText: ExternalAIBridgeService.reviewableEncounterText(ocrText: combinedText(for: req.encounter)),
                buildOutboundText: ExternalAIBridgeService.wrapEncounterPrompt(reviewedText:),
                onImportJSON: { raw in
                    let draft = try ExternalAIBridgeService.parseEncounterReply(raw)
                    reviewItems.removeAll { $0.id == req.encounter.id }
                    reviewItems.insert(EncounterDraftItem(id: req.encounter.id, encounter: req.encounter, draft: draft), at: 0)
                    return (draft.observations?.count ?? 0) + (draft.expenses?.count ?? 0)
                        + (draft.medications?.count ?? 0) + (draft.conditions?.count ?? 0)
                },
                onDone: { externalRequest = nil }
            )
        }
    }

    private func draftCard(_ item: EncounterDraftItem) -> some View {
        let d = item.draft
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(item.encounter.encounterDate?.medicalDateString ?? "未定") · \(item.encounter.hospital ?? "未知医院")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondary)
            if let diag = d.diagnosis_text, !diag.isEmpty {
                Text("诊断：\(diag)").font(.subheadline)
            }
            if let sum = d.summary_text, !sum.isEmpty {
                Text(sum).font(.caption).foregroundStyle(AppTheme.ink)
            }
            Text("疾病 \(d.conditions?.count ?? 0) · 指标 \(d.observations?.count ?? 0) · 用药 \(d.medications?.count ?? 0) · 费用 \(d.expenses?.count ?? 0)")
                .font(.caption)
                .foregroundStyle(AppTheme.primary)
            DisclosureGroup("查看拟写入明细") {
                VStack(alignment: .leading, spacing: 6) {
                    if let conds = d.conditions, !conds.isEmpty {
                        Text("疾病标签：\(conds.joined(separator: "、"))")
                    }
                    ForEach(Array((d.observations ?? []).enumerated()), id: \.offset) { _, o in
                        let val = o.value_text ?? o.value_numeric?.cleanNumberString ?? ""
                        let range = (o.reference_low != nil || o.reference_high != nil)
                            ? "（参考 \(o.reference_low?.cleanNumberString ?? "-") ~ \(o.reference_high?.cleanNumberString ?? "-")）" : ""
                        Text("指标：\(o.name ?? "-") \(val) \(o.unit ?? "")\(range)")
                    }
                    ForEach(Array((d.medications ?? []).enumerated()), id: \.offset) { _, m in
                        Text("用药：\([m.name, m.dosage, m.frequency, m.duration_text].compactMap { $0 }.joined(separator: " · "))")
                    }
                    ForEach(Array((d.expenses ?? []).enumerated()), id: \.offset) { _, e in
                        Text("费用：总费用 \(e.total_yuan ?? "-") 元（自付 \(e.self_pay_yuan ?? "-") / 医保 \(e.insurance_paid_yuan ?? "-")）")
                    }
                }
                .font(.caption)
                .foregroundStyle(AppTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            .font(.caption.weight(.medium))
            .tint(AppTheme.primary)
            HStack {
                Button("采用并写入") {
                    var added = 0
                    guard Persistence.update(context, {
                        added = try ArchiveRepository(context: context).applyEncounterDraft(d, to: item.encounter)
                    }) else { return }
                    reviewItems.removeAll { $0.id == item.id }
                    state.toastMessage = "已采用（新增/补全 \(added) 项记录）"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Spacer()
                Button("忽略") {
                    reviewItems.removeAll { $0.id == item.id }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func startBatch(targets explicit: [Encounter]? = nil) {
        let targets = explicit ?? (selectedIDs.isEmpty
            ? visibleEncounters
            : visibleEncounters.filter { selectedIDs.contains($0.id) })
        guard !targets.isEmpty else { return }

        running = true
        cancelRequested = false
        errorMessage = nil
        progressDone = 0
        progressTotal = targets.count
        selectedIDs = []

        Task { @MainActor in
            let service = AIService()
            for enc in targets {
                if cancelRequested { break }
                currentLabel = "\(enc.encounterDate?.medicalDateString ?? "未定") \(enc.hospital ?? "")"
                let combined = combinedText(for: enc)
                if !combined.isEmpty {
                    do {
                        let draft = try await service.organizeEncounter(ocrText: combined)
                        guard draft.hasContent else { throw AIConfigError.invalidResponse }
                        reviewItems.removeAll { $0.id == enc.id }
                        reviewItems.append(EncounterDraftItem(id: enc.id, encounter: enc, draft: draft))
                    } catch {
                        errorMessage = "部分就诊梳理失败：\(error.localizedDescription)"
                    }
                }
                progressDone += 1
            }
            running = false
            state.toastMessage = "梳理完成：请到列表上方「待确认草稿」区逐次核对，点「采用并写入」后才会保存"
        }
    }
}

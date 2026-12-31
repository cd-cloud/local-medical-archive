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
/// - 配置了 API Key:支持一键批量自动生成待确认草稿;
/// - 没有 API Key:支持单次就诊借本机 AI App 接力整理。
/// 所有草稿均需用户点击「采用并写入」后才进入正式档案。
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
                Toggle("只看需补全的记录", isOn: $onlyIncomplete)
                    .font(.subheadline)
                if AISettingsStore.shared.isAPIReady {
                    ZStack {
                        Button {
                            startBatch()
                        } label: {
                            Label(
                                selectedIDs.isEmpty
                                    ? "自动批量整理全部 \(visibleEncounters.count) 次看病"
                                    : "自动批量整理选中的 \(selectedIDs.count) 次看病",
                                systemImage: "sparkles"
                            )
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(visibleEncounters.isEmpty || running)
                        .opacity(running ? 0 : 1)
                        .accessibilityHidden(running)
                        .allowsHitTesting(!running)
                        .accessibilityIdentifier("ai_batch_start")

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                ProgressView(value: Double(progressDone), total: Double(max(progressTotal, 1)))
                                Text(running ? "正在整理 \(progressDone)/\(progressTotal)" : " ")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                cancelRequested = true
                            } label: {
                                Text("停止")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.primary)
                                    .frame(minWidth: 56, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .opacity(running ? 1 : 0)
                        .accessibilityHidden(!running)
                        .allowsHitTesting(running)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)

                    Text(errorMessage ?? " ")
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .topLeading)
                        .accessibilityHidden(errorMessage == nil)
                } else {
                    Label("未配置 API Key，可用本机 AI App 逐次整理（需手动复制粘贴）。", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                    Button {
                        state.morePath = [.settings, .aiSettings]
                    } label: {
                        Text("去「AI 辅助识别」配置 API Key")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("configure_ai_from_batch")
                }
            } footer: {
                Text("仅发送单据文字给 AI（不含原图），草稿确认后才写入档案。")
            }

            if !reviewItems.isEmpty {
                Section("待确认草稿（\(reviewItems.count)）") {
                    ForEach(reviewItems) { item in
                        draftCard(item)
                    }
                }
            }

            Section("已归档看病记录（\(visibleEncounters.count)）") {
                if visibleEncounters.isEmpty {
                    Text("没有需要补全的看病记录")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                ForEach(visibleEncounters, id: \.id) { enc in
                    encounterRow(enc, organizedIDs: organizedIDs)
                }
            }
        }
        .appListBackground()
        .navigationTitle("AI 批量整理")
        .testForcedDynamicTypeSizeIfNeeded()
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

    @ViewBuilder
    private func encounterRow(_ enc: Encounter, organizedIDs: Set<UUID>) -> some View {
        let incomplete = needsOrganizing(enc, organizedIDs: organizedIDs)
        if AISettingsStore.shared.isAPIReady {
            HStack(spacing: 10) {
                Button {
                    if selectedIDs.contains(enc.id) { selectedIDs.remove(enc.id) }
                    else { selectedIDs.insert(enc.id) }
                } label: {
                    Image(systemName: selectedIDs.contains(enc.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selectedIDs.contains(enc.id) ? AppTheme.primary : AppTheme.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(selectedIDs.contains(enc.id) ? "取消选择该就诊" : "选择该就诊")
                .accessibilityIdentifier("ai_batch_select_\(enc.id.uuidString)")

                VStack(alignment: .leading, spacing: 3) {
                    Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                    Text(incomplete ? "\(enc.documents.count) 份单据 · 待补全" : "\(enc.documents.count) 份单据")
                        .font(.caption)
                        .foregroundStyle(incomplete ? AppTheme.warning : AppTheme.secondary)
                }
                Spacer(minLength: 8)

                Button {
                    startBatch(targets: [enc])
                } label: {
                    Text("生成草稿")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(running ? AppTheme.secondary : AppTheme.primary)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(running)
                .accessibilityIdentifier("ai_batch_organize_one_\(enc.id.uuidString)")
            }
        } else {
            Button {
                openExternalAI(for: enc)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.ink)
                        Text("\(enc.documents.count) 份单据")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("用 AI App 整理")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.primary)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ai_external_organize_\(enc.id.uuidString)")
        }
    }

    private func openExternalAI(for enc: Encounter) {
        guard LaunchCapabilities.externalAIEnabled else { return }
        guard !combinedText(for: enc).isEmpty else {
            state.toastMessage = "这次看病的单据暂无可识别文字"
            return
        }
        externalRequest = ExternalEncounterRequest(id: enc.id, encounter: enc)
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
                Button {
                    reviewItems.removeAll { $0.id == item.id }
                } label: {
                    Text("忽略")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private func startBatch(targets explicit: [Encounter]? = nil) {
        guard LaunchCapabilities.externalAIEnabled, !running else { return }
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

        let batchMemberID = member?.id
        Task { @MainActor in
            let service = AIService()
            var generated: [EncounterDraftItem] = []
            var failureCount = 0
            for enc in targets {
                if cancelRequested { break }
                let combined = combinedText(for: enc)
                if !combined.isEmpty {
                    do {
                        let draft = try await service.organizeEncounter(ocrText: combined)
                        guard draft.hasContent else { throw AIConfigError.invalidResponse }
                        generated.removeAll { $0.id == enc.id }
                        generated.append(EncounterDraftItem(id: enc.id, encounter: enc, draft: draft))
                    } catch {
                        failureCount += 1
                    }
                }
                progressDone += 1
            }
            running = false
            guard state.selectedMemberID == batchMemberID else { return }
            for item in generated {
                reviewItems.removeAll { $0.id == item.id }
                reviewItems.append(item)
            }
            if failureCount > 0 {
                errorMessage = "\(failureCount) 次就诊整理失败，可稍后重试"
            }
            if cancelRequested {
                state.toastMessage = generated.isEmpty ? "已停止批量整理" : "已停止批量整理，本次新增 \(generated.count) 份草稿待核对"
            } else if failureCount > 0 {
                state.toastMessage = "批量整理结束：生成 \(generated.count) 份草稿，\(failureCount) 次失败"
            } else {
                state.toastMessage = generated.isEmpty ? "本次未生成新的整理草稿" : "已生成 \(generated.count) 份整理草稿，请核对后采用"
            }
        }
    }
}

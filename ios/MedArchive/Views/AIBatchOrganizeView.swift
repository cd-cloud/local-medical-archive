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
    @Query private var allExpenses: [ExpenseRecord]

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

    private var scopedEncounters: [Encounter] {
        allEncounters
            .filter { $0.member?.id == member?.id }
            .sorted { ($0.encounterDate ?? $0.createdAt) > ($1.encounterDate ?? $1.createdAt) }
    }

    private var visibleEncounters: [Encounter] {
        scopedEncounters.filter { !onlyIncomplete || needsOrganizing($0) }
    }

    private func needsOrganizing(_ enc: Encounter) -> Bool {
        let hasText = enc.documents.contains { !($0.ocrText ?? "").isEmpty }
        guard hasText else { return false }
        let hasObs = allObservations.contains { $0.encounter?.id == enc.id && $0.isConfirmed }
        let hasExp = allExpenses.contains { $0.encounter?.id == enc.id && $0.isConfirmed }
        let missingSummary = (enc.summaryText ?? "").isEmpty || (enc.diagnosisText ?? "").isEmpty
        return missingSummary || (!hasObs && !hasExp)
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
        List {
            Section {
                Toggle("仅显示待补全的就诊（缺摘要/诊断/指标/费用）", isOn: $onlyIncomplete)
                    .font(.subheadline)
                if AISettingsStore.shared.enabled {
                    if running {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(progressDone), total: Double(max(progressTotal, 1)))
                            Text("正在梳理 \(progressDone)/\(progressTotal)：\(currentLabel)")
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
                                    ? "用 API 批量梳理全部 \(visibleEncounters.count) 次就诊"
                                    : "用 API 批量梳理选中的 \(selectedIDs.count) 次就诊",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(visibleEncounters.isEmpty)
                    }
                } else {
                    Label("未配置 API Key：可在下方每次就诊点「免 Key 接力」，用你已安装的 Kimi / ChatGPT App 会员整理。", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                    Button("去配置 API Key（可选）") {
                        state.navigateToMore(.settings)
                    }
                    .font(.caption)
                }
            } footer: {
                Text("AI 仅读取已归档单据的 OCR 文本，生成诊断、摘要、指标、费用与待办草稿；你逐次点击「采用并写入」后才会写入正式档案。")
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

            Section("已归档就诊(\(visibleEncounters.count))") {
                if visibleEncounters.isEmpty {
                    Text("没有需要补全的就诊记录").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(visibleEncounters) { enc in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            if AISettingsStore.shared.enabled {
                                Button {
                                    if selectedIDs.contains(enc.id) { selectedIDs.remove(enc.id) }
                                    else { selectedIDs.insert(enc.id) }
                                } label: {
                                    Image(systemName: selectedIDs.contains(enc.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedIDs.contains(enc.id) ? AppTheme.primary : AppTheme.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "未知医院")")
                                    .font(.subheadline.weight(.medium))
                                Text("\(enc.documents.count) 份单据 · \(needsOrganizing(enc) ? "待补全" : "较完整")")
                                    .font(.caption)
                                    .foregroundStyle(needsOrganizing(enc) ? .orange : .secondary)
                            }
                            Spacer()
                        }
                        HStack {
                            Spacer()
                            Button("免 Key 接力") {
                                guard !combinedText(for: enc).isEmpty else {
                                    state.toastMessage = "该就诊单据暂无 OCR 文字"
                                    return
                                }
                                externalRequest = ExternalEncounterRequest(id: enc.id, encounter: enc)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            if AISettingsStore.shared.enabled {
                                Button("API 梳理") {
                                    startBatch(targets: [enc])
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(running)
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
            ToolbarItem(placement: .topBarTrailing) { MemberSwitcher(current: member) }
        }
        .onChange(of: member?.id) { _, _ in
            selectedIDs = []
            cancelRequested = true
        }
        .sheet(item: $externalRequest) { req in
            ExternalAIAssistSheet(
                promptText: ExternalAIBridgeService.buildEncounterPrompt(ocrText: combinedText(for: req.encounter)),
                onImportJSON: { raw in
                    let draft = try ExternalAIBridgeService.parseEncounterReply(raw)
                    reviewItems.removeAll { $0.id == req.encounter.id }
                    reviewItems.insert(EncounterDraftItem(id: req.encounter.id, encounter: req.encounter, draft: draft), at: 0)
                    return (draft.observations?.count ?? 0) + (draft.expenses?.count ?? 0)
                        + (draft.action_items?.count ?? 0) + (draft.conditions?.count ?? 0)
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
            Text("疾病 \(d.conditions?.count ?? 0) · 指标 \(d.observations?.count ?? 0) · 费用 \(d.expenses?.count ?? 0) · 待办 \(d.action_items?.count ?? 0)")
                .font(.caption)
                .foregroundStyle(AppTheme.primary)
            HStack {
                Button("采用并写入") {
                    let added = ArchiveRepository(context: context).applyEncounterDraft(d, to: item.encounter)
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
                        reviewItems.removeAll { $0.id == enc.id }
                        reviewItems.append(EncounterDraftItem(id: enc.id, encounter: enc, draft: draft))
                    } catch {
                        errorMessage = "部分就诊梳理失败：\(error.localizedDescription)"
                    }
                }
                progressDone += 1
            }
            running = false
            state.toastMessage = "批量梳理完成，请在上方逐次确认草稿"
        }
    }
}

import SwiftData
import SwiftUI

/// 分簇归档总览：把本批未归档单据按「已有就诊 / 按日期+医院新建 / 留在待整理」分组展示，
/// 支持逐张看原图、改归其它组、单独成组、整组留待整理，最后一键原子归档并可一次整体撤销。
struct ReviewArchivePlanSheet: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let vm: DocumentReviewViewModel
    let memberEncounters: [Encounter]
    var backButtonTitle: String = "返回核对页"
    var toolbarBackTitle: String = "返回"
    let onFinish: (ReviewBatchCompletion) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var peekRequest: PeekRequest?
    @State private var actionDocID: UUID?

    private struct PeekRequest: Identifiable {
        let id = UUID()
        let docs: [MedicalDocument]
        let initialIndex: Int
    }

    var body: some View {
        Group {

        let clusters = vm.buildClusterPlan(encounters: memberEncounters)
        let byID = Dictionary(vm.unfiledBatchDocs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newGroupCount = clusters.filter { if case .newGroup = $0.kind { return true }; return false }.count
        let existingGroupCount = clusters.filter { $0.existingEncounterID != nil }.count
        let inboxCount = clusters.first(where: { $0.isInbox })?.docIDs.count ?? 0
        let targetDocCount = clusters.filter { !$0.isInbox }.reduce(0) { $0 + $1.docIDs.count }

        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("按分组添加到就诊")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                        Text("默认按日期和医院分组（可点单据卡调整）。这里只预览，点「按分组添加」后才写入就诊。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                }

                ForEach(clusters) { cluster in
                    clusterCard(cluster, byID: byID, allClusters: clusters)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .appListBackground()
            .navigationTitle("分组添加预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(toolbarBackTitle) { dismiss() }
                        .accessibilityIdentifier("close_archive_plan_button")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar(
                    newGroupCount: newGroupCount,
                    existingGroupCount: existingGroupCount,
                    inboxCount: inboxCount,
                    targetDocCount: targetDocCount
                )
            }
            .confirmationDialog(
                "调整单据分组",
                isPresented: Binding(
                    get: { actionDocID != nil },
                    set: { if !$0 { actionDocID = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let docID = actionDocID {
                    Button("查看原图") {
                        let currentClusters = vm.buildClusterPlan(encounters: memberEncounters)
                        let byID = Dictionary(vm.unfiledBatchDocs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                        if let owner = currentClusters.first(where: { $0.docIDs.contains(docID) }) {
                            let docsInGroup = owner.docIDs.compactMap { byID[$0] }
                            let pos = owner.docIDs.firstIndex(of: docID) ?? 0
                            peekRequest = PeekRequest(docs: docsInGroup, initialIndex: pos)
                        } else if let doc = vm.batchDocs.first(where: { $0.id == docID }) {
                            peekRequest = PeekRequest(docs: [doc], initialIndex: 0)
                        }
                    }
                    .accessibilityIdentifier("cluster_peek_action")

                    Button("单独新建一次就诊") {
                        vm.moveDocToSeparateNewGroup(docID)
                    }

                    let currentClusters = vm.buildClusterPlan(encounters: memberEncounters)
                    let currentClusterID = currentClusters.first(where: { $0.docIDs.contains(docID) })?.id
                    ForEach(Array(currentClusters.filter { $0.id != currentClusterID && $0.id != "inbox" }.enumerated()), id: \.element.id) { pos, target in
                        let others = currentClusters.filter { $0.id != currentClusterID && $0.id != "inbox" }
                        Button(duplicateTargetLabel(target, pos: pos, in: others)) {
                            vm.reassignDoc(docID, toCluster: target)
                        }
                    }
                    if currentClusterID != "inbox" {
                        Button("留在待整理") {
                            vm.setChoice(.leaveInInbox, forDocID: docID)
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    actionDocID = nil
                }
            }
            .sheet(item: $peekRequest) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex, showsEncounterBar: false)
                    .environment(state)
            }
            .toast(Binding(get: { state.toastMessage }, set: { state.toastMessage = $0 }))
        }
    
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }

    private func duplicateTargetLabel(_ target: ReviewArchiveCluster, pos: Int, in others: [ReviewArchiveCluster]) -> String {
        let sameCount = others.filter { $0.title == target.title }.count
        guard sameCount > 1 else { return "移到：\(target.title)" }
        return "移到：\(target.title)（第 \(pos + 1) 组 · \(target.docIDs.count) 份）"
    }

    private func iconName(for kind: ReviewArchiveCluster.GroupKind) -> String {
        switch kind {
        case .existingEncounter: return "calendar"
        case .newGroup: return "plus.circle.fill"
        case .inbox: return "tray"
        }
    }

    private func tint(for kind: ReviewArchiveCluster.GroupKind) -> Color {
        switch kind {
        case .existingEncounter: return AppTheme.primary
        case .newGroup: return AppTheme.primary
        case .inbox: return AppTheme.warning
        }
    }

    private func clusterCard(
        _ cluster: ReviewArchiveCluster,
        byID: [UUID: MedicalDocument],
        allClusters: [ReviewArchiveCluster]
    ) -> some View {
        let docs = cluster.docIDs.compactMap { byID[$0] }
        let repo = ArchiveRepository(context: context)
        let iconView = Image(systemName: iconName(for: cluster.kind))
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(.large)
            .foregroundStyle(tint(for: cluster.kind))
            .padding(.top, 1)
            .accessibilityHidden(true)
        let titleBlock = VStack(alignment: .leading, spacing: 3) {
            Text(cluster.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(cluster.subtitle)
                .font(.caption2)
                .foregroundStyle(cluster.isInbox ? AppTheme.warning : AppTheme.secondary)
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 3 : 2)
        }
        let countText = Text("\(cluster.docIDs.count) 份")
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.secondary)
            .lineLimit(1)
            .fixedSize()
        let actionButton: AnyView? = cluster.docIDs.isEmpty ? nil : (cluster.isInbox ? AnyView(Button {
            let key = "inbox-group-\(cluster.id)"
            for id in cluster.docIDs {
                vm.setChoice(.newEncounter, forDocID: id, customNewClusterKey: key)
            }
        } label: {
            Text("整组新建就诊")
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(AppTheme.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AppTheme.primarySoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("整组新建一次就诊")
        .accessibilityIdentifier("cluster_inbox_new_\(cluster.id)")) : AnyView(Button {
            for id in cluster.docIDs { vm.setChoice(.leaveInInbox, forDocID: id) }
        } label: {
            Text("整组留待整理")
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(AppTheme.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AppTheme.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("整组留在待整理")
        .accessibilityIdentifier("cluster_group_menu_\(cluster.id)")))

        return VStack(alignment: .leading, spacing: 10) {
            if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        iconView
                        titleBlock
                    }
                    HStack(spacing: 10) {
                        countText
                        Spacer(minLength: 4)
                        if let actionButton { actionButton }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    iconView
                    titleBlock
                    Spacer(minLength: 6)
                    countText
                    if let actionButton { actionButton }
                }
            }

            if !docs.isEmpty {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 4),
                    alignment: .center, spacing: 10
                ) {
                    ForEach(Array(docs.enumerated()), id: \.element.id) { idx, doc in
                        docChip(doc, repo: repo)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardBackground(cornerRadius: 14)
    }

    private func docChip(_ doc: MedicalDocument, repo: ArchiveRepository) -> some View {
        let reviewed = repo.isReviewComplete(doc)
        let hasCandidates = !ArchiveRepository.decodeSnapshot(of: doc).items.isEmpty
        let statusLabel = !doc.isReady ? (doc.recognitionError != nil ? "待补录" : "识别中") : (!hasCandidates ? "未识别出指标" : (reviewed ? "已核对" : "待核对"))
        let title = DocumentDisplayNaming.title(for: doc)
        return VStack(alignment: .center, spacing: 4) {
            Button {
                actionDocID = doc.id
            } label: {
                VStack(spacing: 4) {
                    DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                        .frame(width: 58, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                        .padding(.horizontal, 2)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("调整分组：\(title)")
            .accessibilityIdentifier("cluster_doc_menu_\(doc.id.uuidString)")

            Text(statusLabel)
                .font(.caption2.weight(.medium))
                .lineLimit(effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(.center)
                .foregroundStyle(statusLabel == "待核对" ? AppTheme.warning : (statusLabel == "已核对" ? AppTheme.primary : AppTheme.secondary))
        }
        .frame(maxWidth: .infinity)
    }

    private func bottomBar(
        newGroupCount: Int, existingGroupCount: Int, inboxCount: Int, targetDocCount: Int
    ) -> some View {
        let targetCount = newGroupCount + existingGroupCount
        var summary = targetCount > 0
            ? "归入 \(targetCount) 次就诊 \(targetDocCount) 份"
            : "0 份添加到就诊"
        if inboxCount > 0 { summary += "，\(inboxCount) 份留待整理" }

        return VStack(spacing: 6) {
            Divider().opacity(0.5)
            Group {
                if effectiveDynamicTypeSize(dynamicTypeSize).isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                            .lineLimit(2)
                            .accessibilityIdentifier("archive_plan_summary_text")
                        Text("指标确认状态保持不变")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(2)
                            .accessibilityIdentifier("archive_plan_confirm_note")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        Text(summary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                            .accessibilityIdentifier("archive_plan_summary_text")
                        Spacer(minLength: 4)
                        Text("指标确认状态保持不变")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondary)
                            .accessibilityIdentifier("archive_plan_confirm_note")
                    }
                }
            }
            .padding(.horizontal, 16)
            Button {
                if let result = vm.confirmAndArchiveByClusters(context: context, onMessage: { state.toastMessage = $0 }) {
                    onFinish(result)
                }
            } label: {
                Text(vm.isArchivingBatch ? "正在添加…" : "按分组添加 \(targetDocCount) 份")
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        targetDocCount == 0 || vm.isArchivingBatch ? AppTheme.line.opacity(0.5) : AppTheme.primary,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .foregroundStyle(targetDocCount == 0 || vm.isArchivingBatch ? AppTheme.secondary : AppTheme.onPrimary)
            }
            .buttonStyle(.plain)
            .disabled(targetDocCount == 0 || vm.isArchivingBatch)
            .accessibilityIdentifier("confirm_cluster_plan_button")
            .padding(.horizontal, 16)
            Button(backButtonTitle) { dismiss() }
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.line.opacity(0.7)))
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .accessibilityIdentifier("back_to_review_from_plan_button")
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(AppTheme.surface)
    }
}

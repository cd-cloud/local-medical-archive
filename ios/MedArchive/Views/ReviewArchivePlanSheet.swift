import SwiftData
import SwiftUI

/// 分簇归档总览：把本批未归档单据按「已有就诊 / 按日期+医院新建 / 留在待整理」分组展示，
/// 支持逐张看原图、改归其它组、单独成组、整组留待整理，最后一键原子归档并可一次整体撤销。
struct ReviewArchivePlanSheet: View {
    let vm: DocumentReviewViewModel
    let memberEncounters: [Encounter]
    let onFinish: (ReviewBatchCompletion) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var peekRequest: PeekRequest?

    private struct PeekRequest: Identifiable {
        let id = UUID()
        let docs: [MedicalDocument]
        let initialIndex: Int
    }

    var body: some View {
        let clusters = vm.buildClusterPlan(encounters: memberEncounters)
        let byID = Dictionary(vm.unfiledBatchDocs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newGroupCount = clusters.filter { if case .newGroup = $0.kind { return true }; return false }.count
        let existingGroupCount = clusters.filter { $0.existingEncounterID != nil }.count
        let inboxCount = clusters.first(where: { $0.isInbox })?.docIDs.count ?? 0
        let unreadyCount = vm.unfiledBatchDocs.filter { !$0.isReady }.count

        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("先存好原件，按分组一次整理到位")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.ink)
                        Text("默认按「日期 + 医院」自动分组，同日期同医院的单据只建一次就诊；点任意单据卡片可查看原图、改归其它组、单独成组或留在待整理。")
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
            .navigationTitle("分组归档总览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回核对") { dismiss() }
                        .accessibilityIdentifier("close_archive_plan_button")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar(
                    newGroupCount: newGroupCount,
                    existingGroupCount: existingGroupCount,
                    inboxCount: inboxCount,
                    unreadyCount: unreadyCount
                )
            }
            .sheet(item: $peekRequest) { req in
                DocumentViewerSheet(docs: req.docs, initialIndex: req.initialIndex, showsEncounterBar: false)
                    .environment(state)
            }
            .toast(Binding(get: { state.toastMessage }, set: { state.toastMessage = $0 }))
        }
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
        case .inbox: return .orange
        }
    }

    private func clusterCard(
        _ cluster: ReviewArchiveCluster,
        byID: [UUID: MedicalDocument],
        allClusters: [ReviewArchiveCluster]
    ) -> some View {
        let docs = cluster.docIDs.compactMap { byID[$0] }
        let repo = ArchiveRepository(context: context)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: iconName(for: cluster.kind))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint(for: cluster.kind))
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cluster.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(cluster.subtitle)
                        .font(.caption2)
                        .foregroundStyle(cluster.isInbox ? Color.orange : AppTheme.secondary)
                }
                Spacer(minLength: 6)
                Text("\(cluster.docIDs.count) 份")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.secondary)
                    .fixedSize()
                if !cluster.isInbox && !cluster.docIDs.isEmpty {
                    Menu {
                        Button {
                            for id in cluster.docIDs { vm.setChoice(.leaveInInbox, forDocID: id) }
                        } label: {
                            Label("整组留在待整理", systemImage: "tray")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("整组调整")
                    .accessibilityIdentifier("cluster_group_menu_\(cluster.id)")
                }
            }

            if !docs.isEmpty {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
                    alignment: .center, spacing: 10
                ) {
                    ForEach(Array(docs.enumerated()), id: \.element.id) { idx, doc in
                        docChip(
                            doc, index: idx, docsInCluster: docs,
                            cluster: cluster, allClusters: allClusters, repo: repo
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCardBackground(cornerRadius: 14)
    }

    private func docChip(
        _ doc: MedicalDocument,
        index: Int,
        docsInCluster: [MedicalDocument],
        cluster: ReviewArchiveCluster,
        allClusters: [ReviewArchiveCluster],
        repo: ArchiveRepository
    ) -> some View {
        let reviewed = repo.isReviewComplete(doc)
        let title = DocumentDisplayNaming.title(for: doc)
        return VStack(alignment: .center, spacing: 4) {
            Menu {
                Button {
                    peekRequest = PeekRequest(docs: docsInCluster, initialIndex: index)
                } label: {
                    Label("查看原图", systemImage: "photo")
                }
                .accessibilityIdentifier("cluster_peek_\(doc.id.uuidString)")

                Divider()
                Button {
                    vm.moveDocToSeparateNewGroup(doc.id)
                } label: {
                    Label("单独新建一次就诊", systemImage: "doc.badge.plus")
                }
                let others = allClusters.filter { $0.id != cluster.id }
                if !others.isEmpty {
                    Divider()
                    ForEach(others) { target in
                        Button {
                            vm.reassignDoc(doc.id, toCluster: target)
                        } label: {
                            Label("移到：\(target.title)", systemImage: iconName(for: target.kind))
                        }
                    }
                }
                if !cluster.isInbox {
                    Divider()
                    Button {
                        vm.setChoice(.leaveInInbox, forDocID: doc.id)
                    } label: {
                        Label("留在待整理", systemImage: "tray")
                    }
                }
            } label: {
                VStack(spacing: 4) {
                    DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                        .frame(width: 58, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.line.opacity(0.45)))
                    HStack(spacing: 2) {
                        Text(title)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(AppTheme.primary)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("调整分组：\(title)")
            .accessibilityIdentifier("cluster_doc_menu_\(doc.id.uuidString)")

            Text(doc.isReady ? (reviewed ? "已核对" : "待核对") : "识别中")
                .font(.system(size: 10))
                .foregroundStyle(doc.isReady ? (reviewed ? AppTheme.primary : Color.orange) : AppTheme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func bottomBar(
        newGroupCount: Int, existingGroupCount: Int, inboxCount: Int, unreadyCount: Int
    ) -> some View {
        let targetCount = newGroupCount + existingGroupCount
        var summary = targetCount > 0
            ? "将归入 \(targetCount) 次就诊（其中新建 \(newGroupCount) 次）"
            : "全部留在待整理"
        if targetCount > 0, inboxCount > 0 { summary += "，\(inboxCount) 份留待整理" }

        return VStack(spacing: 6) {
            Divider().opacity(0.5)
            Text(summary)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.ink)
                .accessibilityIdentifier("archive_plan_summary_text")
            if unreadyCount > 0 {
                Text("\(unreadyCount) 份仍在识别，将先留在待整理，不会提前归档")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            Button {
                if let result = vm.confirmAndArchiveByClusters(context: context, onMessage: { state.toastMessage = $0 }) {
                    onFinish(result)
                }
            } label: {
                Text(vm.isArchivingBatch ? "正在归档…" : "按分组归档（可整体撤销）")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        vm.unfiledBatchDocs.isEmpty || vm.isArchivingBatch ? AppTheme.line.opacity(0.5) : AppTheme.primary,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .foregroundStyle(vm.unfiledBatchDocs.isEmpty || vm.isArchivingBatch ? AppTheme.secondary : AppTheme.onPrimary)
            }
            .buttonStyle(.plain)
            .disabled(vm.unfiledBatchDocs.isEmpty || vm.isArchivingBatch)
            .accessibilityIdentifier("confirm_cluster_plan_button")
            .padding(.horizontal, 16)
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(.bar)
    }
}

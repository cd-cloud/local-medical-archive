import SwiftData
import SwiftUI

/// 多选合并页：一份多页报告被拍成多张时，勾选同一位家人、同一归属下的若干页一次合成一份多页 PDF 单据。
struct BatchMergePagesSheet: View {
    let vm: DocumentReviewViewModel

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    @State private var selectedIDs = Set<UUID>()

    private var candidateDocs: [MedicalDocument] {
        let firstMemberID = vm.batchDocs.first?.member?.id
        let firstEncID = vm.batchDocs.first?.encounter?.id
        return vm.batchDocs.filter { doc in
            !vm.deletedIDs.contains(doc.id) && doc.modelContext != nil
                && doc.member?.id == firstMemberID && doc.encounter?.id == firstEncID
        }
    }

    private var canSubmit: Bool {
        selectedIDs.count >= 2 && vm.canMergeDocuments(ids: Array(selectedIDs))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("一份多页报告被分开拍成多张时，勾选后按列表顺序合成一份 PDF 单据，重复的医院、日期与相同指标会自动去重。合并后仍停留在合并后的这一张继续核对。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }

                Section("选择要合并的页（已选 \(selectedIDs.count) 页）") {
                    ForEach(Array(candidateDocs.enumerated()), id: \.element.id) { idx, doc in
                        let isSelected = selectedIDs.contains(doc.id)
                        let selectable = isSelected || canSelectAlongside(doc)
                        Button {
                            if isSelected {
                                selectedIDs.remove(doc.id)
                            } else {
                                selectedIDs.insert(doc.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? AppTheme.primary : AppTheme.secondary)
                                DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                                    .frame(width: 40, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("第 \(vm.session.docs.firstIndex(where: { $0.id == doc.id }).map { $0 + 1 } ?? (idx + 1)) 张 · \(DocumentDisplayNaming.title(for: doc))")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(AppTheme.ink)
                                        .lineLimit(2)
                                    Text(subtitle(for: doc))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.secondary)
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!selectable)
                        .accessibilityIdentifier("merge_select_\(doc.id.uuidString)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .appListBackground()
            .navigationTitle("多选合并几页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("cancel_batch_merge")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("合并") {
                        if vm.mergeSelectedDocuments(
                            ids: Array(selectedIDs),
                            context: context,
                            onUndoableMerge: { snapshot, message in
                                presentMergeUndoToast(snapshot: snapshot, toastMessage: message)
                            },
                            onToast: { state.presentToast($0, undo: nil) }
                        ) {
                            dismiss()
                        }
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("confirm_batch_merge")
                }
            }
            .onAppear {
                selectedIDs = []
                let ready = candidateDocs.filter(\.isReady)
                guard !ready.isEmpty else { return }
                if let curIdx = ready.firstIndex(where: { $0.id == vm.currentDoc.id }) {
                    selectedIDs.insert(ready[curIdx].id)
                    if ready.indices.contains(curIdx + 1) {
                        selectedIDs.insert(ready[curIdx + 1].id)
                    } else if curIdx > 0 {
                        selectedIDs.insert(ready[curIdx - 1].id)
                    }
                }
                if selectedIDs.count < 2 { selectedIDs = [] }
            }
        }
    }

    private func presentMergeUndoToast(snapshot: MergeUndoSnapshot, toastMessage: String) {
        let targetID = snapshot.targetID
        let sourceIDs = snapshot.sourceIDs
        let context = self.context
        let store = snapshot.store
        state.presentToast(toastMessage, undo: ToastUndoAction(label: "撤销") {
            let ok = ArchiveRepository(context: context, store: store).undoDocumentMerge(snapshot)
            if ok {
                vm.restoreSessionAfterUndoMerge(targetID: targetID, sourceIDs: sourceIDs, context: context)
                state.presentToast("已撤销合并", undo: nil)
            } else {
                state.presentToast("撤销未完成，请稍后重试", undo: nil)
            }
        })
    }

    private func canSelectAlongside(_ doc: MedicalDocument) -> Bool {
        guard selectedIDs.count < 20 else { return false }
        let next = selectedIDs.union([doc.id])
        let others = candidateDocs.filter { next.contains($0.id) }
        guard others.allSatisfy({ $0.isReady }) else { return false }
        let members = Set(others.compactMap { $0.member?.id })
        let encounters = Set(others.map { $0.encounter?.id })
        return members.count <= 1 && encounters.count <= 1
    }

    private func subtitle(for doc: MedicalDocument) -> String {
        var parts: [String] = []
        if let d = doc.documentDate { parts.append(d.medicalDateString) }
        if let h = doc.hospital, !h.isEmpty { parts.append(h) }
        parts.append(doc.isReady ? "已识别" : (doc.recognitionError != nil ? "识别未完成，可先手动补录" : "识别中，完成后可合并"))
        return parts.joined(separator: " · ")
    }
}

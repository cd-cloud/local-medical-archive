import SwiftUI

struct MultiShareRequest: Identifiable {
    let id = UUID()
    let docs: [MedicalDocument]
}

/// 多份原件分享预检确认页外壳：自带 NavigationStack，核心内容复用 ShareConfirmContent，供页面单层弹窗入口使用。
struct ShareDocumentsConfirmSheet: View {
    let request: MultiShareRequest
    let memberName: String
    var onShareCompleted: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ShareConfirmContent(
                request: request,
                memberName: memberName,
                onCancel: { dismiss() },
                onShareCompleted: {
                    dismiss()
                    onShareCompleted()
                }
            )
        }
        .testForcedDynamicTypeSizeIfNeeded()
    }
}

/// 可内嵌的多份原件分享预检内容（不自带 NavigationStack）：发送前展示家人、份数、缩略图与每份实际外发文件名；
/// 点发送后才复制临时副本并在当前唯一弹窗容器上拉起系统分享面板；不可读文件明确列出且不静默少发；取消保留父级勾选，结束清理临时副本。
struct ShareConfirmContent: View {
    let request: MultiShareRequest
    let memberName: String
    var onCancel: () -> Void = {}
    var onShareCompleted: () -> Void = {}

    @State private var isPreparing = false
    @State private var prepareError: String?
    @State private var statusNote: String?
    @State private var tempDir: URL?
    @State private var shareBox: ShareURLsBox?
    @State private var lastCallbackCompleted = false
    @State private var prepareTask: Task<Void, Never>?
    @State private var prepareToken: SharePrepareToken?

    private final class SharePrepareToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    private struct ShareURLsBox: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    private var docs: [MedicalDocument] {
        request.docs.filter { !$0.isDeleted && $0.modelContext != nil }
    }

    private var outgoingNames: [String] {
        let list = docs
        let titles = list.map { DocumentDisplayNaming.title(for: $0) }
        let exts = list.map {
            ShareFileNaming.fileExtension(storedFileName: $0.storedFileName, originalFileName: $0.originalFileName, mimeType: $0.mimeType)
        }
        return ShareFileNaming.uniqueFileNames(titles: titles, extensions: exts)
    }

    var body: some View {
        let docList = docs
        let names = outgoingNames
        List {
            Section("资料所属人 / 份数") {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.fill")
                        .foregroundStyle(AppTheme.primary)
                        .accessibilityHidden(true)
                    Text("就诊人 ·")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                    Text(memberName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(1)
                        .accessibilityIdentifier("share_confirm_member_name")
                    Spacer(minLength: 4)
                    Text("共 \(docList.count) 份")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("share_confirm_count")
                }
                Text("资料所属人不是收件人，发给谁在下一步选择；每份原件独立发送。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("外发文件名预览（按此顺序发送）") {
                ForEach(Array(docList.enumerated()), id: \.element.id) { idx, doc in
                    HStack(spacing: 10) {
                        DocumentThumbnail(storedFileName: doc.storedFileName, mimeType: doc.mimeType)
                            .frame(width: 36, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(names.indices.contains(idx) ? names[idx] : "单据")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.ink)
                                .lineLimit(2)
                            Text("\((doc.hospital?.isEmpty == false ? doc.hospital : doc.encounter?.hospital) ?? "医院未填") · \(doc.documentDate?.medicalDateString ?? "日期待补")")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("share_preview_row_\(idx)")
                }
            }

            if let prepareError {
                Section {
                    Text(prepareError)
                        .font(.caption)
                        .foregroundStyle(AppTheme.abnormal)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("share_prepare_error")
                }
            }

            if let statusNote {
                Section {
                    Text(statusNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.primary)
                        .accessibilityIdentifier("share_status_note")
                }
            }

            if docList.count > 10 {
                Section {
                    Text("微信等部分应用一次最多接收 10 个文件，超过时请分批发送。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                }
            }
        }
        .appListBackground()
        .navigationTitle("分享原件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") {
                    cancelPreparation()
                    onCancel()
                }
                .accessibilityIdentifier("cancel_multi_share")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider().opacity(0.5)
                Button {
                    prepareAndPresentShare()
                } label: {
                    HStack(spacing: 8) {
                        if isPreparing { ProgressView().controlSize(.small).tint(AppTheme.onPrimary) }
                        Text(isPreparing ? "正在准备原件…" : "分享原件（\(docList.count)）")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(docList.isEmpty || isPreparing ? AppTheme.line.opacity(0.45) : AppTheme.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(docList.isEmpty || isPreparing ? AppTheme.secondary : AppTheme.onPrimary)
                }
                .buttonStyle(.plain)
                .disabled(docList.isEmpty || isPreparing)
                .accessibilityIdentifier("confirm_multi_share")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
        .sheet(item: $shareBox, onDismiss: {
            handleShareSheetDismissed()
        }) { box in
            ShareSheet(items: box.urls, onComplete: { completed, error in
                lastCallbackCompleted = completed && error == nil
            })
        }
        .onDisappear {
            cancelPreparation()
            cleanupTemp()
        }
    }

    private func cleanupTemp() {
        guard let dir = tempDir else { return }
        tempDir = nil
        Task.detached(priority: .utility) {
            ShareTempFileStore.remove(directory: dir)
        }
    }

    private func handleShareSheetDismissed() {
        cleanupTemp()
        let completed = lastCallbackCompleted
        lastCallbackCompleted = false
        if completed {
            onShareCompleted()
        } else {
            statusNote = "已取消或未完成分享，勾选保持不变；点左上角「返回」可调整勾选后再发送"
        }
    }

    private func cancelPreparation() {
        prepareToken?.cancel()
        prepareTask?.cancel()
        prepareToken = nil
        prepareTask = nil
        isPreparing = false
    }

    private func prepareAndPresentShare() {
        guard !isPreparing, !docs.isEmpty else { return }
        cancelPreparation()
        isPreparing = true
        prepareError = nil
        statusNote = nil

        let docList = docs
        let names = outgoingNames
        let items: [(stored: String, displayTitle: String, fileName: String)] = docList.indices.map { idx in
            let doc = docList[idx]
            return (stored: doc.storedFileName, displayTitle: DocumentDisplayNaming.title(for: doc), fileName: names[idx])
        }
        let token = SharePrepareToken()
        prepareToken = token
        prepareTask = Task { @MainActor in
            let outcome = await Task.detached(priority: .userInitiated) {
                ShareTempFileStore.prepareBatchFromStore(items: items) {
                    token.isCancelled || Task<Never, Never>.isCancelled
                }
            }.value

            guard !token.isCancelled, !Task.isCancelled, !outcome.cancelled else {
                ShareTempFileStore.remove(directory: outcome.dir)
                return
            }
            isPreparing = false
            prepareToken = nil
            prepareTask = nil
            if let urls = outcome.urls, let dir = outcome.dir {
                cleanupTemp()
                tempDir = dir
                lastCallbackCompleted = false
                shareBox = ShareURLsBox(urls: urls)
            } else {
                prepareError = "以下文件读取失败，本次未发送任何文件（不静默少发）：\n"
                    + outcome.failures.map { "· \($0)" }.joined(separator: "\n")
                    + "\n请点左上角「返回」取消勾选无法读取的文件后再分享。"
            }
        }
    }
}

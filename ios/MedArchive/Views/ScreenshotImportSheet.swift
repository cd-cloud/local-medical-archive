import SwiftData
import SwiftUI
import UIKit

/// 回到前台检测到新截图时的轻量确认卡片:支持勾选、切换归属成员、一键本机识别。
struct ScreenshotImportSheet: View {
    let candidates: [ScreenshotCandidate]
    let defaultMember: FamilyMember?
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query(sort: \FamilyMember.createdAt) private var members: [FamilyMember]

    @State private var selectedIDs: Set<String>
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var targetMemberID: UUID?
    @State private var starting = false

    init(candidates: [ScreenshotCandidate], defaultMember: FamilyMember?, onDismiss: @escaping () -> Void) {
        self.candidates = candidates
        self.defaultMember = defaultMember
        self.onDismiss = onDismiss
        _selectedIDs = State(initialValue: Set(candidates.map(\.id)))
        _targetMemberID = State(initialValue: defaultMember?.id)
    }

    private var chosenCount: Int { selectedIDs.count }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("检测到最近 5 分钟内有 \(candidates.count) 张新截图（例如微信小程序里的报告）。勾选需要归档的图片，即可在本机自动识别。")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)

                if members.count > 1 {
                    HStack {
                        Text("归档到成员").font(.subheadline).foregroundStyle(AppTheme.secondary)
                        Spacer()
                        Picker("归档成员", selection: $targetMemberID) {
                            ForEach(members) { m in
                                Text(m.displayName).tag(UUID?.some(m.id))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(candidates) { cand in
                            let isSelected = selectedIDs.contains(cand.id)
                            Button {
                                if isSelected { selectedIDs.remove(cand.id) }
                                else { selectedIDs.insert(cand.id) }
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Group {
                                        if let img = thumbnails[cand.id] {
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFit()
                                        } else {
                                            ProgressView()
                                        }
                                    }
                                    .frame(width: 108, height: 150)
                                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))

                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isSelected ? AppTheme.primary : AppTheme.secondary)
                                        .padding(6)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .padding(4)
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isSelected ? AppTheme.primary : AppTheme.line.opacity(0.5), lineWidth: isSelected ? 2 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(isSelected ? "取消选择" : "选择")截图")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Spacer(minLength: 0)

                VStack(spacing: 10) {
                    Button {
                        startImport()
                    } label: {
                        Text(starting ? "正在准备导入…" : "一键导入并识别 (\(chosenCount))")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.primary)
                    .disabled(chosenCount == 0 || targetMemberID == nil || starting)

                    Button("暂不导入") {
                        dismissAndMarkSeen()
                    }
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .disabled(starting)
                }
            }
            .padding(16)
            .background(AppTheme.bg)
            .navigationTitle("发现新截图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismissAndMarkSeen() }
                        .disabled(starting)
                }
            }
            .task {
                for cand in candidates {
                    if let img = await ScreenshotSenseService.loadThumbnail(for: cand.asset) {
                        thumbnails[cand.id] = img
                    }
                }
            }
        }
    }

    private func dismissAndMarkSeen() {
        ScreenshotSenseService.markSeen(candidates.map(\.id))
        onDismiss()
    }

    private func startImport() {
        guard let member = members.first(where: { $0.id == targetMemberID }) ?? defaultMember else {
            dismissAndMarkSeen()
            return
        }
        let chosen = candidates.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else {
            dismissAndMarkSeen()
            return
        }

        starting = true
        ScreenshotSenseService.markSeen(candidates.map(\.id))
        state.selectedMemberID = member.id
        state.toastMessage = "正在导入 \(chosen.count) 张截图并本机识别…"
        onDismiss()

        Task { @MainActor in
            var handled = 0
            var batchIDs: [UUID] = []
            var duplicates = 0
            for (idx, cand) in chosen.enumerated() {
                guard let raw = await ScreenshotSenseService.loadFullImageData(for: cand.asset) else {
                    handled += 1
                    continue
                }
                let jpeg = OCRService.normalizePhotoToJPEG(raw) ?? raw
                DocumentIngestService.importAndRecognize(
                    data: jpeg,
                    name: "微信截图-\(Int(Date().timeIntervalSince1970))-\(idx + 1).jpg",
                    mime: "image/jpeg",
                    member: member,
                    context: context,
                    onIngested: { doc in batchIDs.append(doc.id) },
                    onReady: { _ in
                        handled += 1
                        if handled == chosen.count {
                            let dupText = duplicates > 0 ? "（\(duplicates) 张重复已跳过）" : ""
                            state.toastMessage = "已导入 \(batchIDs.count) 张截图\(dupText)，请核对识别结果"
                        }
                    },
                    onError: { msg in
                        handled += 1
                        if msg.contains("已存在") {
                            duplicates += 1
                            if handled == chosen.count && batchIDs.isEmpty {
                                state.toastMessage = "所选截图均已存在（单一原件库），已跳过重复导入"
                            }
                        } else {
                            state.toastMessage = msg
                        }
                    }
                )
            }
            if !batchIDs.isEmpty {
                state.pendingReviewBatchIDs = batchIDs
                state.selectedTab = .records
                state.autoReviewDocID = batchIDs[0]
            }
        }
    }
}

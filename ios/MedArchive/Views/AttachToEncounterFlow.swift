import SwiftData
import SwiftUI

struct AttachDocumentsRequest: Identifiable, Equatable {
    let id: UUID
    let memberID: UUID
    let documentIDs: [UUID]

    init(memberID: UUID, documentIDs: [UUID], id: UUID = UUID()) {
        self.id = id
        self.memberID = memberID
        self.documentIDs = documentIDs
    }
}

extension View {
    /// 统一承载「添加到就诊 → 选已有就诊 / 新建并添加 → 原子关联 → 打开目标就诊并提供撤销」流程。
    /// 默认完成动作：关闭选择器后从当前导航栈 push 目标就诊（返回保留来源位置），高亮新增文件并显示可撤销横幅。
    func attachToEncounterFlow(request: Binding<AttachDocumentsRequest?>) -> some View {
        modifier(AttachToEncounterFlowModifier(request: request, onFinished: nil))
    }

    func attachToEncounterFlow(
        request: Binding<AttachDocumentsRequest?>,
        onFinished: @escaping (Encounter, AttachmentReceipt) -> Void
    ) -> some View {
        modifier(AttachToEncounterFlowModifier(request: request, onFinished: onFinished))
    }
}

private struct AttachToEncounterFlowModifier: ViewModifier {
    @Binding var request: AttachDocumentsRequest?
    let onFinished: ((Encounter, AttachmentReceipt) -> Void)?
    @Environment(AppState.self) private var state

    func body(content: Content) -> some View {
        content.sheet(item: $request) { req in
            AttachEncounterFlowView(
                request: req,
                onCancel: { self.request = nil },
                onFinished: { enc, receipt in
                    self.request = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if let onFinished {
                            onFinished(enc, receipt)
                        } else {
                            runDefaultCompletion(enc: enc, receipt: receipt)
                        }
                    }
                }
            )
            .environment(state)
        }
    }

    private func runDefaultCompletion(enc: Encounter, receipt: AttachmentReceipt) {
        if receipt.addedDocumentIDs.isEmpty {
            state.toastMessage = "所选文件已在该就诊中"
            AttachmentActions.openEncounter(enc.id, memberID: receipt.memberID, state: state, delay: 0)
        } else {
            AttachmentActions.presentUndoBanner(
                message: "已添加 \(receipt.addedDocumentIDs.count) 份文件", receipt: receipt, state: state
            )
            AttachmentActions.openEncounter(
                enc.id, highlightDocIDs: receipt.addedDocumentIDs, memberID: receipt.memberID, state: state, delay: 0
            )
        }
    }
}

private struct NewEncounterAttachSession: Identifiable {
    let id = UUID()
    let prefill: EncounterPrefill
}

private struct AttachEncounterFlowView: View {
    let request: AttachDocumentsRequest
    let onCancel: () -> Void
    let onFinished: (Encounter, AttachmentReceipt) -> Void

    @Environment(\.modelContext) private var context
    @Query private var memberEncounters: [Encounter]
    @Query private var members: [FamilyMember]
    @Query private var memberDocs: [MedicalDocument]

    @State private var newFormSession: NewEncounterAttachSession?
    @State private var errorMessage: String?
    @State private var createdReceipt: AttachmentReceipt?
    @State private var createdEncounter: Encounter?

    init(request: AttachDocumentsRequest,
         onCancel: @escaping () -> Void,
         onFinished: @escaping (Encounter, AttachmentReceipt) -> Void) {
        self.request = request
        self.onCancel = onCancel
        self.onFinished = onFinished
        let mid = request.memberID
        _memberEncounters = Query(filter: #Predicate<Encounter> { $0.member?.id == mid })
        _members = Query(filter: #Predicate<FamilyMember> { $0.id == mid })
        _memberDocs = Query(filter: #Predicate<MedicalDocument> { $0.member?.id == mid })
    }

    private var member: FamilyMember? {
        members.first(where: { !$0.isDeleted && !ArchiveRepository.isDemoMember($0) })
    }

    private var docIDs: [UUID] { request.documentIDs }

    private var currentPrefill: EncounterPrefill {
        let docs = memberDocs.filter { docIDs.contains($0.id) && !$0.isDeleted }
        return EncounterPrefill.from(docs: docs)
    }

    var body: some View {
        Group {
            if let member {
                ZStack(alignment: .top) {
                    EncounterPickerSheet(
                        title: "添加到哪次就诊？",
                        encounters: memberEncounters,
                        onNewEncounter: { newFormSession = NewEncounterAttachSession(prefill: currentPrefill) },
                        onPick: { enc in
                            attachToExisting(enc.id)
                        },
                        onCancel: onCancel
                    )
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.red.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 20)
                            .padding(.top, 90)
                            .accessibilityIdentifier("attach_encounter_error")
                    }
                }
                .sheet(item: $newFormSession) { session in
                    EncounterEditSheet(
                        member: member,
                        submitTitle: "新建并添加",
                        showsQuickExtras: false,
                        defaultDate: session.prefill.date,
                        defaultHospital: session.prefill.hospital,
                        defaultKind: session.prefill.kind,
                        defaultHasDate: session.prefill.hasConfidentDate,
                        onCancel: { newFormSession = nil },
                        newEncounterTransaction: { enc in
                            let repo = ArchiveRepository(context: context)
                            createdReceipt = try repo.attachDocumentsInCurrentContext(
                                documentIDs: docIDs, memberID: member.id, encounter: enc, createdEncounterID: enc.id
                            )
                            createdEncounter = enc
                        },
                        onDone: {
                            let savedEnc = createdEncounter
                            let savedReceipt = createdReceipt
                            createdEncounter = nil
                            createdReceipt = nil
                            newFormSession = nil
                            if let savedEnc, let savedReceipt {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    onFinished(savedEnc, savedReceipt)
                                }
                            }
                        }
                    )
                }
            } else {
                ContentUnavailableView("成员不存在或不可用", systemImage: "person.crop.circle.badge.exclamationmark")
            }
        }
    }

    private func attachToExisting(_ encounterID: UUID) {
        errorMessage = nil
        do {
            let receipt = try ArchiveRepository(context: context).attachDocuments(
                documentIDs: docIDs, memberID: request.memberID, toEncounterID: encounterID
            )
            guard let enc = try context.fetch(FetchDescriptor<Encounter>(predicate: #Predicate { $0.id == encounterID })).first else {
                errorMessage = "目标就诊已被删除，请重新选择"
                return
            }
            onFinished(enc, receipt)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

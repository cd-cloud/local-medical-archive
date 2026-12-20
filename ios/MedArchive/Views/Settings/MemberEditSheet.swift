import SwiftData
import SwiftUI

struct MemberEditSheet: View {
    @Bindable var member: FamilyMember
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var allMembers: [FamilyMember]
    @State private var name: String
    @State private var birthYear: String
    @State private var notes: String
    @State private var validationError: String?
    @State private var showDeleteConfirm = false

    private var recordCount: Int {
        member.documents.count + member.encounters.count + member.observations.count + member.medications.count
    }

    init(member: FamilyMember, onDone: @escaping () -> Void) {
        self.member = member
        self.onDone = onDone
        _name = State(initialValue: member.displayName)
        _birthYear = State(initialValue: member.birthYear.map(String.init) ?? "")
        _notes = State(initialValue: member.notes ?? "")
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("成员信息") {
                    TextField("姓名/称呼", text: $name)
                    TextField("出生年份(可选)", text: $birthYear).keyboardType(.numberPad)
                    TextField("备注(过敏史、血型等)", text: $notes, axis: .vertical).lineLimit(2...4)
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("member_validation_error")
                    }
                }
                Section {
                    Button("保存修改") {
                        let trimmedName = name.trimmingCharacters(in: .whitespaces)
                        guard !trimmedName.isEmpty else { return }
                        let currentYear = Calendar.current.component(.year, from: Date())
                        let yRaw = birthYear.trimmingCharacters(in: .whitespaces)
                        let parsedYear: Int?
                        if !yRaw.isEmpty {
                            guard let y = Int(yRaw), (1900...currentYear).contains(y) else {
                                validationError = "请输入有效的出生年份（1900–\(currentYear)）"
                                return
                            }
                            parsedYear = y
                        } else {
                            parsedYear = nil
                        }
                        validationError = nil
                        let cleanedNotes = notes.trimmingCharacters(in: .whitespaces)
                        guard Persistence.update(context, {
                            member.birthYear = parsedYear
                            member.displayName = trimmedName
                            member.notes = cleanedNotes.isEmpty ? nil : cleanedNotes
                        }) else { return }
                        state.toastMessage = "成员信息已更新"
                        onDone()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    if allMembers.count > 1 {
                        Button("删除此成员", role: .destructive) { showDeleteConfirm = true }
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑家庭成员")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
            .confirmationDialog(
                recordCount > 0
                    ? "「\(member.displayName)」名下有 \(recordCount) 条档案/单据记录，删除成员将一并删除这些本地记录，确定继续吗？"
                    : "确定删除成员「\(member.displayName)」吗？",
                isPresented: $showDeleteConfirm, titleVisibility: .visible
            ) {
                Button("删除成员及名下记录", role: .destructive) {
                    guard Persistence.update(context, { try ArchiveRepository(context: context).deleteMember(member) }) else { return }
                    if state.selectedMemberID == member.id {
                        state.selectedMemberID = allMembers.first(where: { $0.id != member.id })?.id
                    }
                    state.toastMessage = "成员已删除"
                    onDone()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

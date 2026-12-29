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

    private var deleteWarningText: String {
        recordCount > 0
            ? "「\(member.displayName)」名下有 \(recordCount) 条档案/单据记录，删除成员将一并删除这些本地记录，确定继续吗？"
            : "确定删除成员「\(member.displayName)」吗？"
    }

    init(member: FamilyMember, onDone: @escaping () -> Void) {
        self.member = member
        self.onDone = onDone
        _name = State(initialValue: member.displayName)
        _birthYear = State(initialValue: member.birthYear.map(String.init) ?? "")
        _notes = State(initialValue: member.notes ?? "")
    }

    private func saveChanges() {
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

    private func deleteMember() {
        guard Persistence.update(context, { try ArchiveRepository(context: context).deleteMember(member) }) else { return }
        if state.selectedMemberID == member.id {
            state.selectedMemberID = allMembers.first(where: { $0.id != member.id })?.id
        }
        state.toastMessage = "成员已删除"
        onDone()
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
                            .foregroundStyle(AppTheme.abnormal)
                            .accessibilityIdentifier("member_validation_error")
                    }
                }
                if allMembers.count > 1 {
                    Section {
                        if showDeleteConfirm {
                            Text(deleteWarningText)
                                .font(.caption)
                                .foregroundStyle(AppTheme.abnormal)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(role: .destructive, action: deleteMember) {
                                Text("删除成员及名下记录")
                                    .foregroundStyle(AppTheme.abnormal)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("member_delete_confirm_button")
                            Button {
                                showDeleteConfirm = false
                            } label: {
                                Text("取消")
                                    .foregroundStyle(AppTheme.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(role: .destructive) { showDeleteConfirm = true } label: {
                                Text("删除此成员")
                                    .foregroundStyle(AppTheme.abnormal)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑家庭成员")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存修改", action: saveChanges)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                KeyboardBarToolbar.dismissItem()
            }
            .toast($state.toastMessage)
        }
    }
}

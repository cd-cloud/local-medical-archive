import SwiftData
import SwiftUI

struct MedicationEditSheet: View {
    let member: FamilyMember
    var encounter: Encounter?
    var existing: MedicationRecord?
    var onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @State private var drugName: String
    @State private var dosage: String
    @State private var frequency: String
    @State private var durationText: String
    @State private var isActive: Bool
    @State private var notes: String
    @State private var saved = false

    init(member: FamilyMember, encounter: Encounter? = nil, existing: MedicationRecord? = nil, onDone: @escaping () -> Void) {
        self.member = member
        self.encounter = encounter
        self.existing = existing
        self.onDone = onDone
        _drugName = State(initialValue: existing?.drugName ?? "")
        _dosage = State(initialValue: existing?.dosage ?? "")
        _frequency = State(initialValue: existing?.frequency ?? "")
        _durationText = State(initialValue: existing?.durationText ?? "")
        _isActive = State(initialValue: existing?.isActive ?? true)
        _notes = State(initialValue: existing?.notes ?? "")
    }

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            Form {
                Section("药品与用法") {
                    TextField("药品名称（如 盐酸二甲双胍缓释片）", text: $drugName)
                    TextField("每次剂量（如 0.5g / 1片）", text: $dosage)
                    TextField("频次与用法（如 每日2次 口服）", text: $frequency)
                    TextField("疗程（可选，如 7天 / 长期）", text: $durationText)
                    Toggle("目前仍在服用", isOn: $isActive)
                    TextField("备注（可选，如 随餐服用）", text: $notes, axis: .vertical).lineLimit(2...4)
                }
                Section {
                    Button(action: save) {
                        Text("保存")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(saved || drugName.trimmingCharacters(in: .whitespaces).isEmpty)
                    if existing != nil {
                        Button("删除此用药记录", role: .destructive) {
                            guard let existing, Persistence.update(context, { context.delete(existing) }) else { return }
                            state.toastMessage = "用药记录已删除"
                            onDone()
                        }
                    }
                }
            }
            .appListBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(existing == nil ? "记一种用药" : "编辑用药")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saved || drugName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button("收起键盘") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .accessibilityIdentifier("keyboard_dismiss_done")
                    }
                }
            }
            .toast($state.toastMessage)
        }
    }

    private func save() {
        guard !saved else { return }
        let name = drugName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let med = existing ?? MedicationRecord(
            member: member, drugName: name, startDate: encounter?.encounterDate ?? Date(), encounter: encounter
        )
        let cleanedDosage = dosage.trimmingCharacters(in: .whitespaces)
        let cleanedFreq = frequency.trimmingCharacters(in: .whitespaces)
        let cleanedDuration = durationText.trimmingCharacters(in: .whitespaces)
        let cleanedNotes = notes.trimmingCharacters(in: .whitespaces)
        guard Persistence.update(context, {
            if existing == nil { context.insert(med) }
            med.drugName = name
            med.dosage = cleanedDosage.isEmpty ? nil : cleanedDosage
            med.frequency = cleanedFreq.isEmpty ? nil : cleanedFreq
            med.durationText = cleanedDuration.isEmpty ? nil : cleanedDuration
            med.isActive = isActive
            med.notes = cleanedNotes.isEmpty ? nil : cleanedNotes
        }) else { return }
        saved = true
        state.toastMessage = existing == nil ? "已记录用药" : "用药已更新"
        onDone()
    }
}

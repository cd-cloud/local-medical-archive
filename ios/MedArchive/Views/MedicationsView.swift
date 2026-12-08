import SwiftData
import SwiftUI

/// 在服药清单：一眼看清当前家人每天在吃哪些药，支持处方自动汇总与脱离就诊直接添加长期用药。
struct MedicationsView: View {
    let member: FamilyMember?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var state
    @Query private var medications: [MedicationRecord]
    @State private var editingMed: MedicationRecord?
    @State private var showAddMed = false
    @State private var showStopped = false

    init(member: FamilyMember?) {
        self.member = member
        let mid: UUID = (member?.id).orUnmatchable
        _medications = Query(
            filter: #Predicate<MedicationRecord> { $0.member?.id == mid && $0.isConfirmed },
            sort: \MedicationRecord.createdAt, order: .reverse
        )
    }

    private var activeMeds: [MedicationRecord] { medications.filter(\.isActive) }
    private var stoppedMeds: [MedicationRecord] { medications.filter { !$0.isActive } }

    var body: some View {
        List {
            if medications.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "pills",
                        title: "还没有用药记录",
                        hint: "拍一张处方确认后会自动汇总到这里，也可点右上角「+」直接添加长期用药。",
                        buttonTitle: "添加一种用药",
                        action: { showAddMed = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            } else {
                Section("正在服用（\(activeMeds.count) 种）") {
                    if activeMeds.isEmpty {
                        Text("当前没有正在服用的药物，可在下方查看已停药记录或点右上角「+」添加。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                    ForEach(activeMeds) { med in
                        medicationRow(med)
                    }
                }

                if !stoppedMeds.isEmpty {
                    Section {
                        Button {
                            withAnimation { showStopped.toggle() }
                        } label: {
                            HStack {
                                Text("已停药（\(stoppedMeds.count) 种）")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.secondary)
                                Spacer()
                                Image(systemName: showStopped ? "chevron.up" : "chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        if showStopped {
                            ForEach(stoppedMeds) { med in
                                medicationRow(med)
                            }
                        }
                    }
                }
            }
        }
        .appListBackground()
        .navigationTitle("在服药清单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAddMed = true } label: {
                    Image(systemName: "plus")
                }
                .disabled(member == nil)
                .accessibilityLabel("添加用药")
                .accessibilityIdentifier("add_medication_button")
            }
        }
        .sheet(item: $editingMed) { med in
            if let member = med.member {
                MedicationEditSheet(member: member, encounter: med.encounter, existing: med) { editingMed = nil }
            }
        }
        .sheet(isPresented: $showAddMed) {
            if let member {
                MedicationEditSheet(member: member, encounter: nil, existing: nil) { showAddMed = false }
            }
        }
    }

    private func medicationRow(_ med: MedicationRecord) -> some View {
        Button { editingMed = med } label: {
            HStack(spacing: 10) {
                Image(systemName: "pills.fill")
                    .foregroundStyle(med.isActive ? AppTheme.primary : AppTheme.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(med.drugName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(med.isActive ? AppTheme.ink : AppTheme.secondary)
                    let usage = [med.dosage, med.frequency, med.durationText]
                        .compactMap { s -> String? in
                            guard let s, !s.isEmpty else { return nil }
                            return s
                        }.joined(separator: " · ")
                    if !usage.isEmpty {
                        Text(usage).font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                    Text(sourceLabel(for: med))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.gray)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            Button(med.isActive ? "标记停药" : "恢复服用") {
                med.isActive.toggle()
                guard Persistence.save(context) else { return }
                state.toastMessage = med.isActive ? "已恢复为正在服用" : "已标记为停药"
            }
            .tint(med.isActive ? .orange : AppTheme.primary)
        }
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) {
                context.delete(med)
                guard Persistence.save(context) else { return }
                state.toastMessage = "用药记录已删除"
            }
        }
    }

    private func sourceLabel(for med: MedicationRecord) -> String {
        if let enc = med.encounter {
            return "\(enc.encounterDate?.medicalDateString ?? "未定日期") · \(enc.hospital ?? "就诊用药")"
        }
        if let doc = med.document {
            return "来自单据：\(doc.title)"
        }
        if let start = med.startDate {
            return "自 \(start.medicalDateString) 起 · 长期/手动记录"
        }
        return "长期/手动记录"
    }
}

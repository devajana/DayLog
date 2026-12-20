import SwiftUI
import DayLogCore

/// Session Detail: change times, category, subject, activity and note; delete with confirmation.
/// Saving warns (without blocking) when the new times overlap other sessions.
struct SessionDetailView: View {
    @State private var detail: SessionDetailController
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false

    /// The controller is kept in @State so the draft survives the parent redrawing.
    init(detail: SessionDetailController, onDelete: @escaping () -> Void) {
        _detail = State(initialValue: detail)
        self.onDelete = onDelete
    }

    private func date(_ instant: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(instant))
    }

    /// Start, end and length, kept separate so it type-checks quickly.
    private var whenSection: some View {
        let now = date(detail.now)
        return Section("When") {
            DatePicker("Start", selection: dateBinding($detail.draft.startAt), in: ...now)
            if detail.isRunning {
                LabeledContent("End", value: "Still running")
            } else if let end = detail.draft.endAt {
                let endBinding = Binding<Date>(
                    get: { date(end) },
                    set: { detail.draft.endAt = Int64($0.timeIntervalSince1970) }
                )
                DatePicker("End", selection: endBinding, in: date(detail.draft.startAt)...now)
                LabeledContent("Length", value: TimeFormat.short(max(0, end - detail.draft.startAt)))
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if detail.wasAutoEnded {
                    Section {
                        Label("This session ended at a check-in that wasn't answered. Fix the end time if you kept going.",
                              systemImage: "bell.slash.fill")
                            .foregroundStyle(.orange)
                            .font(.subheadline)
                    }
                }
                Section("What") {
                    Picker("Category", selection: Binding(get: { detail.draft.categoryId }, set: { detail.selectCategory($0) })) {
                        ForEach(detail.categoryChoices) { category in
                            Text(category.archivedAt == nil ? category.name : "\(category.name) (archived)").tag(category.id)
                        }
                    }
                    subPicker(.subject, selection: $detail.draft.subjectId)
                    subPicker(.activity, selection: $detail.draft.activityId)
                }
                whenSection
                Section("Note") {
                    TextEditor(text: Binding(get: { detail.draft.note ?? "" }, set: { detail.draft.note = $0 }))
                        .frame(minHeight: 80)
                        .accessibilityLabel("Note")
                }
                if let message = detail.errorMessage {
                    Section { Text(message).foregroundStyle(.red) }
                }
                Section {
                    Button("Delete session", role: .destructive) { confirmingDelete = true }
                }
            }
            .navigationTitle(detail.details.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if detail.save() { dismiss() }
                    }
                    .disabled(!detail.hasChanges)
                }
            }
            .alert("Overlaps other sessions", isPresented: Binding(
                get: { !detail.overlapWarning.isEmpty },
                set: { if !$0 { detail.cancelOverlapWarning() } }
            )) {
                Button("Save anyway") {
                    if detail.save(confirmOverlap: true) { dismiss() }
                }
                Button("Cancel", role: .cancel) { detail.cancelOverlapWarning() }
            } message: {
                Text(detail.overlapWarning.map(\.title).joined(separator: ", "))
            }
            .confirmationDialog("Delete this session?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            } message: {
                Text("You can undo this right after.")
            }
        }
    }

    @ViewBuilder
    private func subPicker(_ kind: SubcategoryKind, selection: Binding<UUID?>) -> some View {
        let choices = detail.choices(kind)
        if !choices.isEmpty || selection.wrappedValue != nil {
            Picker(kind.singularName, selection: selection) {
                Text("None").tag(UUID?.none)
                ForEach(choices) { item in
                    Text(item.archivedAt == nil ? item.name : "\(item.name) (archived)").tag(UUID?.some(item.id))
                }
            }
        }
    }

    private func dateBinding(_ value: Binding<Int64>) -> Binding<Date> {
        Binding(
            get: { Date(timeIntervalSince1970: TimeInterval(value.wrappedValue)) },
            set: { value.wrappedValue = Int64($0.timeIntervalSince1970) }
        )
    }
}

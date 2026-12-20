import SwiftUI
import DayLogCore

/// Design 5 "History": a week day strip, the chosen day's totals and session cards, + Add a manual entry,
/// note search, and delete with Undo. Tap a session to edit it.
struct HistoryView: View {
    let env: AppEnvironment
    let user: User
    let history: HistoryController

    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    @State private var editing: SessionDetails?
    @State private var addingManual = false
    @State private var confirmingDelete: SessionDetails?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let message = history.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                    if let deleted = history.recentlyDeleted {
                        undoBar(deleted)
                    }
                    if history.isSearching {
                        searchResults
                    } else {
                        dayStrip
                        dayContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("History")
            .searchable(text: $search, prompt: "Search notes")
            .onChange(of: search) { _, text in history.updateSearch(text) }
            .onAppear {
                if history.mode != .day { history.setMode(.day) }
                history.load()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { history.load() }
            }
            .refreshable { history.load() }
            .sheet(item: $editing, onDismiss: { history.afterChange() }) { details in
                SessionDetailView(
                    detail: env.sessionDetailController(for: user, details: details),
                    onDelete: { history.delete(details.id) }
                )
            }
            .sheet(isPresented: $addingManual, onDismiss: { history.afterChange() }) {
                ManualEntryView(entry: env.manualEntryController(
                    for: user, day: SummaryService.dayRange(containing: history.selectedDayStart, timeZone: history.timeZone)
                ))
            }
            .confirmationDialog("Delete this session?", isPresented: Binding(
                get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }
            ), titleVisibility: .visible, presenting: confirmingDelete) { item in
                Button("Delete", role: .destructive) { history.delete(item.id) }
            } message: { _ in
                Text("You can undo this right after.")
            }
        }
    }

    // MARK: Day strip

    private var dayStrip: some View {
        HStack(spacing: 6) {
            Button { history.shiftWeek(by: -1) } label: {
                Image(systemName: "chevron.left").frame(width: 28, height: 60)
            }
            .accessibilityLabel("Previous week")
            ForEach(history.stripDays, id: \.self) { day in
                let selected = day == history.selectedDayStart
                let future = history.isFuture(day)
                let date = Date(timeIntervalSince1970: TimeInterval(day))
                Button {
                    history.openDay(containing: day)
                } label: {
                    VStack(spacing: 2) {
                        Text(date, format: .dateTime.weekday(.abbreviated))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(selected ? Theme.accentTint : Theme.muted)
                        Text(date, format: .dateTime.day())
                            .font(Theme.display(.headline))
                            .foregroundStyle(selected ? .white : Theme.ink)
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(selected ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(selected ? .clear : Theme.border))
                    .opacity(future ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(future)
                .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Button { history.shiftWeek(by: 1) } label: {
                Image(systemName: "chevron.right").frame(width: 28, height: 60)
            }
            .disabled(history.isCurrentWeek)
            .accessibilityLabel("Next week")
        }
        .foregroundStyle(Theme.muted)
        .padding(.top, 4)
    }

    // MARK: Day

    @ViewBuilder
    private var dayContent: some View {
        if let day = history.day {
            let date = Date(timeIntervalSince1970: TimeInterval(day.start))
            HStack(alignment: .firstTextBaseline) {
                Text(date, format: .dateTime.weekday(.wide))
                    .font(Theme.display(.title3))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(day.categories.map { "\($0.name) \(TimeFormat.short($0.seconds))" }.joined(separator: " \u{00B7} "))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.top, 4)
            if day.sessions.isEmpty {
                Text("Nothing logged this day.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .card(radius: 16)
            } else {
                ForEach(day.sessions) { item in
                    sessionButton(item)
                }
            }
            Button { addingManual = true } label: {
                Text("+ Add a manual entry")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.accentText)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.muted, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    // MARK: Search

    @ViewBuilder
    private var searchResults: some View {
        if history.searchResults.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            Text("Notes matching \u{201C}\(search)\u{201D}")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.muted)
            ForEach(history.searchResults) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(DayText.header(item.session.startAt)).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    sessionButton(item)
                }
            }
        }
    }

    private func sessionButton(_ item: SessionDetails) -> some View {
        Button { editing = item } label: { SessionCard(details: item) }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Edit") { editing = item }
                Button("Delete", role: .destructive) { confirmingDelete = item }
            }
            .accessibilityHint("Opens the session to edit it")
            .accessibilityAction(named: "Delete") { confirmingDelete = item }
    }

    private func undoBar(_ deleted: SessionDetails) -> some View {
        HStack {
            Text("Deleted \(deleted.title)").font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
            Button("Undo") { history.undoDelete() }
                .font(.subheadline.weight(.bold))
            Button { history.dismissUndo() } label: { Image(systemName: "xmark") }
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("Dismiss")
        }
        .padding(14)
        .card(radius: 16)
    }
}

/// "+ Add a manual entry": a finished session typed in after the fact.
struct ManualEntryView: View {
    @State private var entry: ManualEntryController
    @Environment(\.dismiss) private var dismiss

    init(entry: ManualEntryController) {
        _entry = State(initialValue: entry)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What") {
                    Picker("Category", selection: Binding(get: { entry.draft.categoryId }, set: { entry.selectCategory($0) })) {
                        ForEach(entry.categoryChoices) { Text($0.name).tag($0.id) }
                    }
                    let activities = entry.choices(.activity)
                    if !activities.isEmpty {
                        Picker("Activity", selection: $entry.draft.activityId) {
                            Text("None").tag(UUID?.none)
                            ForEach(activities) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    }
                    let subjects = entry.choices(.subject)
                    if !subjects.isEmpty {
                        Picker("Subject", selection: $entry.draft.subjectId) {
                            Text("None").tag(UUID?.none)
                            ForEach(subjects) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                    }
                }
                Section("When") {
                    let nowDate = Date(timeIntervalSince1970: TimeInterval(entry.now))
                    DatePicker("Start", selection: Binding(
                        get: { Date(timeIntervalSince1970: TimeInterval(entry.draft.startAt)) },
                        set: { entry.draft.startAt = Int64($0.timeIntervalSince1970) }
                    ), in: ...nowDate)
                    DatePicker("End", selection: Binding(
                        get: { Date(timeIntervalSince1970: TimeInterval(entry.draft.endAt ?? entry.draft.startAt)) },
                        set: { entry.draft.endAt = Int64($0.timeIntervalSince1970) }
                    ), in: ...nowDate)
                    LabeledContent("Length", value: TimeFormat.short(max(0, (entry.draft.endAt ?? entry.draft.startAt) - entry.draft.startAt)))
                }
                Section("Note") {
                    TextField("Optional", text: Binding(get: { entry.draft.note ?? "" }, set: { entry.draft.note = $0 }), axis: .vertical)
                        .lineLimit(3...6)
                }
                if let message = entry.errorMessage {
                    Section { Text(message).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Manual entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { if entry.save() { dismiss() } }
                }
            }
            .alert("Overlaps other sessions", isPresented: Binding(
                get: { !entry.overlapWarning.isEmpty },
                set: { if !$0 { entry.cancelOverlapWarning() } }
            )) {
                Button("Add anyway") { if entry.save(confirmOverlap: true) { dismiss() } }
                Button("Cancel", role: .cancel) { entry.cancelOverlapWarning() }
            } message: {
                Text(entry.overlapWarning.map(\.title).joined(separator: ", "))
            }
        }
    }
}

import SwiftUI
import DayLogCore

// MARK: - Start sheet (design 2 "Start timer")

/// Pick what you're doing (activity tiles) and the subject (chips, with + Add subject), then Start timer.
/// The Start timer button is pinned to the bottom of the sheet, so it is visible whatever the sheet height.
struct StartSheet: View {
    let timer: TimerController
    let checkInMinutes: Int

    @Environment(\.dismiss) private var dismiss
    @State private var addingSubject = false
    @State private var newSubject = ""

    var body: some View {
        if let draft = timer.draft {
            VStack(spacing: 0) {
                header(draft)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !draft.activities.isEmpty {
                            activitySection(draft)
                        }
                        if draft.category.name == DefaultData.studyCategoryName || !draft.subjects.isEmpty {
                            subjectSection(draft)
                        }
                        goalsSection
                        checkInNote
                        if let message = timer.errorMessage {
                            Text(message).font(.footnote).foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 12)
                }
            }
            .safeAreaInset(edge: .bottom) { startButton(draft) }
            .background(Theme.card)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .alert("Add a subject", isPresented: $addingSubject) {
                TextField("e.g. Algorithms", text: $newSubject)
                    .textInputAutocapitalization(.words)
                Button("Add") { timer.addSubjectToDraft(name: newSubject) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    // Pieces of the sheet, kept separate so each one type-checks quickly.

    private func activitySection(_ draft: StartDraft) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(3, draft.activities.count))
        let title = draft.category.name == DefaultData.studyCategoryName ? "What are you doing?" : "Activity"
        return VStack(spacing: 8) {
            FieldLabel(title)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(draft.activities) { item in
                    ChoiceChip(
                        title: item.name,
                        systemImage: ActivityIcon.name(for: item.name, fallback: draft.category.icon),
                        selected: draft.activityId == item.id,
                        color: draft.category.color,
                        tile: true
                    ) {
                        timer.draft?.activityId = draft.activityId == item.id ? nil : item.id
                    }
                }
            }
        }
    }

    private func subjectSection(_ draft: StartDraft) -> some View {
        VStack(spacing: 8) {
            FieldLabel("Subject")
            FlowLayout(spacing: 8) {
                ForEach(draft.subjects) { item in
                    ChoiceChip(title: item.name, selected: draft.subjectId == item.id, color: draft.category.color) {
                        timer.draft?.subjectId = draft.subjectId == item.id ? nil : item.id
                    }
                }
                addSubjectButton
            }
        }
    }

    private var addSubjectButton: some View {
        Button {
            newSubject = ""
            addingSubject = true
        } label: {
            Text("+ Add subject")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Theme.muted, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var goalsSection: some View {
        let goals = timer.draftGoals
        if !goals.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                FieldLabel("Counts toward")
                ForEach(goals) { item in
                    GoalLine(impact: item, detail: GoalText.progress(item.progress))
                }
            }
        }
    }

    private var checkInNote: some View {
        Text("A check-in will ask if you are still going every \(checkInMinutes) minutes.")
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 14))
    }

    private func startButton(_ draft: StartDraft) -> some View {
        Button {
            timer.startDraft()
        } label: {
            Label("Start timer", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle(color: Color(hex: draft.category.color)))
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Theme.card)
    }

    private func header(_ draft: StartDraft) -> some View {
        HStack(spacing: 12) {
            Image(systemName: draft.category.icon ?? "circle.fill")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color(hex: draft.category.color), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(StartText.title(for: draft.category.name))
                .font(Theme.display(.title2))
                .foregroundStyle(Theme.ink)
            Spacer()
            Button("Cancel") { dismiss() }
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }
}

enum StartText {
    /// "Start studying", "Start a workout", "Start Music".
    static func title(for category: String) -> String {
        switch category {
        case DefaultData.studyCategoryName: return "Start studying"
        case "Workout": return "Start a workout"
        default: return "Start \(category)"
        }
    }

    /// "Studying", "Working out", "Music".
    static func running(for category: String) -> String {
        switch category {
        case DefaultData.studyCategoryName: return "Studying"
        case "Workout": return "Working out"
        default: return category
        }
    }
}

// MARK: - Timer running (design 3)

/// Full-screen timer in the category's colour: ring, elapsed time, next check-in, Stop session.
struct ActiveTimerView: View {
    let details: SessionDetails
    let timer: TimerController

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            screen(now: Int64(context.date.timeIntervalSince1970))
        }
        .background(Color(hex: details.color).ignoresSafeArea())
        .onChange(of: timer.running?.id) { _, id in
            if id != details.id { dismiss() }
        }
    }

    // Pieces of the screen, kept separate so each one type-checks quickly.

    private func screen(now: Int64) -> some View {
        VStack(spacing: 28) {
            topBar
            runningPill
            ring(now: now)
            Label(checkInText(now: now, session: details.session), systemImage: "bell")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.white.opacity(0.16), in: Capsule())
            goalsCard
            Spacer()
            stopButton
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Minimise")
            Spacer()
        }
    }

    private var runningText: String {
        let parts: [String] = [StartText.running(for: details.categoryName)]
            + [details.activityName, details.subjectName].compactMap { $0 }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var runningPill: some View {
        HStack(spacing: 8) {
            Circle().fill(.white).frame(width: 8, height: 8)
            Text(runningText)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.white.opacity(0.16), in: Capsule())
    }

    private func ring(now: Int64) -> some View {
        let session = details.session
        let elapsed: Int64 = max(0, now - session.startAt)
        let intervalStart: Int64 = session.nextCheckInAt - session.checkInInterval
        let interval = Double(max(1, session.checkInInterval))
        let progress: Double = min(1, max(0, Double(now - intervalStart) / interval))
        return ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 10)
            Circle().trim(from: 0, to: progress)
                .stroke(.white, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 6) {
                Text(TimeFormat.clock(elapsed))
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityLabel("Elapsed \(TimeFormat.short(elapsed))")
                Text("Started \(DayText.time(session.startAt))")
                    .font(.subheadline)
                    .opacity(0.8)
            }
            .padding(24)
        }
        .frame(maxWidth: 280, maxHeight: 280)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var goalsCard: some View {
        let goals = timer.runningGoals
        if !goals.isEmpty {
            VStack(spacing: 12) {
                ForEach(goals) { item in
                    GoalLine(impact: item, detail: GoalText.progress(item.progress), onColor: true)
                }
            }
            .padding(16)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var stopButton: some View {
        Button {
            timer.stop()
            dismiss()
        } label: {
            Label("Stop session", systemImage: "stop.fill")
        }
        .buttonStyle(PrimaryButtonStyle(color: .white, foreground: Theme.ink))
        .environment(\.colorScheme, .light)
    }

    private func checkInText(now: Int64, session: Session) -> String {
        let minutes = max(0, (session.nextCheckInAt - now + 59) / 60)
        return minutes == 0 ? "Check-in due now" : "Next check-in in \(minutes) min"
    }
}

/// Compact bar on Today while a timer runs; tapping opens the full timer.
struct RunningTimerBar: View {
    let details: SessionDetails
    let onOpen: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: details.icon ?? "timer")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(details.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(TimeFormat.clock(max(0, Int64(context.date.timeIntervalSince1970) - details.session.startAt)))
                                .font(Theme.display(.title2))
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the timer")
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.headline)
                    .foregroundStyle(Color(hex: details.color))
                    .frame(width: 48, height: 48)
                    .background(.white, in: Circle())
            }
            .accessibilityLabel("Stop session")
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(Color(hex: details.color), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - Stop and save (design 4)

/// "Session complete": length, what it was, when, an optional note, Save session or Discard.
struct SessionCompleteSheet: View {
    let details: SessionDetails
    let errorMessage: String?
    /// Returns true if saved.
    let onSave: (String) -> Bool
    let onDiscard: () -> Void
    /// What this session added to each goal ("+42m, now 8h 2m of 10h").
    var goals: [GoalImpact] = []

    @State private var note = ""
    @State private var confirmingDiscard = false
    @FocusState private var focused: Bool

    var body: some View {
        let session = details.session
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Session complete").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                Text(TimeFormat.short(session.duration(now: session.endAt ?? session.startAt)))
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Text(details.title).font(.headline).foregroundStyle(Theme.ink)
                Text(DayText.range(session, now: session.endAt ?? session.startAt))
                    .font(.subheadline).foregroundStyle(Theme.muted)

                if !goals.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FieldLabel("Goal progress")
                        ForEach(goals) { item in
                            GoalLine(impact: item, detail: GoalText.impact(item))
                        }
                    }
                    .padding(.top, 16)
                }

                FieldLabel("Notes (optional)").padding(.top, 16)
                TextField("What did you work on?", text: $note, axis: .vertical)
                    .lineLimit(4...8)
                    .focused($focused)
                    .padding(14)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 14))
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red)
                }

                Button("Save session") { _ = onSave(note) }
                    .buttonStyle(PrimaryButtonStyle(color: Color(hex: details.color)))
                    .padding(.top, 16)
                Button("Discard") { confirmingDiscard = true }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(24)
        }
        .background(Theme.card)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear { note = session.note ?? "" }
        .confirmationDialog("Discard this session?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard session", role: .destructive, action: onDiscard)
        } message: {
            Text("It won't count toward your totals. You can't undo this here.")
        }
    }
}

/// A text box for a session's note, used after Stop ("Save" / "Skip") and to edit a note later.
struct NoteSheet: View {
    let title: String
    let subtitle: String
    let initialText: String
    let errorMessage: String?
    let saveTitle: String
    let cancelTitle: String
    /// Returns true if saved (the sheet then closes).
    let onSave: (String) -> Bool
    let onCancel: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What did you do?", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused)
                } header: {
                    Text(subtitle)
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    } else {
                        Text("Optional. You can edit it later in History.")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(cancelTitle, action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) { _ = onSave(text) }
                }
            }
            .onAppear {
                text = initialText
                focused = true
            }
        }
        .presentationDetents([.medium])
    }
}

/// "Your Study session ended at 3:00 PM because a check-in wasn't answered."
struct AutoEndBanner: View {
    let details: SessionDetails
    let onEditEndTime: () -> Void
    let onAddNote: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Timer stopped", systemImage: "bell.slash.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("Your \(details.title) session ended at \(endTime) because a check-in wasn't answered.")
                .font(.subheadline)
            HStack {
                Button("Edit end time", action: onEditEndTime).buttonStyle(.bordered)
                Button(details.session.note == nil ? "Add note" : "Edit note", action: onAddNote).buttonStyle(.bordered)
                Spacer()
                Button("Done", action: onDone)
            }
        }
        .padding(.vertical, 4)
    }

    private var endTime: String {
        let date = Date(timeIntervalSince1970: TimeInterval(details.session.endAt ?? details.session.startAt))
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Pick a new end time between the session's start and now.
struct EndTimeSheet: View {
    let details: SessionDetails
    let errorMessage: String?
    /// Returns true if saved.
    let onSave: (Int64) -> Bool
    let onCancel: () -> Void

    @State private var end = Date()

    private var start: Date { Date(timeIntervalSince1970: TimeInterval(details.session.startAt)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Started", value: start.formatted(date: .abbreviated, time: .shortened))
                    DatePicker("Ended", selection: $end, in: start...Date(), displayedComponents: [.date, .hourAndMinute])
                    LabeledContent("Duration", value: TimeFormat.short(Int64(end.timeIntervalSince(start))))
                } header: {
                    Text(details.title)
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    } else {
                        Text("When did you actually stop?")
                    }
                }
            }
            .navigationTitle("Edit end time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { _ = onSave(Int64(end.timeIntervalSince1970)) }
                }
            }
            .onAppear {
                end = Date(timeIntervalSince1970: TimeInterval(details.session.endAt ?? details.session.startAt))
            }
        }
        .presentationDetents([.medium])
    }
}

/// Shown the first time a timer starts, before the iOS permission prompt.
struct CheckInPermissionSheet: View {
    let onTurnOn: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Check-ins while a timer runs")
                .font(.title2.bold())
            Text("While a timer runs, DayLog asks \u{201C}Still going?\u{201D} every 30 minutes (you can change that in Settings). Answer from the lock screen with Still going or Stop. If a check-in isn't answered before the next one is due, the timer ends at that check-in, so a forgotten timer never runs all night.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button {
                onTurnOn()
            } label: {
                Text("Turn on check-ins").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Not now", action: onNotNow)
            Text("Without notifications the timer simply runs until you stop it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
    }
}

/// A session as a card, as in the History design: colour bar, title, note, times, length.
struct SessionCard: View {
    let details: SessionDetails
    var now: Int64 = Int64(Date().timeIntervalSince1970)

    var body: some View {
        let s = details.session
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(Color(hex: details.color)).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(([details.categoryName, details.activityName].compactMap { $0 }).joined(separator: " \u{00B7} "))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    if s.endReason == .unansweredCheckIn {
                        Text("Auto-ended")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Theme.badge, in: Capsule())
                            .accessibilityLabel("Ended at an unanswered check-in")
                    }
                    if s.isRunning {
                        Text("Running")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Theme.badge, in: Capsule())
                    }
                }
                let detail = [details.subjectName.map { s.note == nil ? $0 : "\($0): \(s.note!)" } ?? s.note].compactMap { $0 }.first
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
                }
                Text(DayText.range(s, now: now)).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Text(TimeFormat.short(max(0, s.duration(now: now))))
                .font(Theme.display(.body))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card(radius: 16)
        .accessibilityElement(children: .combine)
    }
}

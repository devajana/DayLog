import SwiftUI
import DayLogCore

// MARK: - Ring

/// A progress ring in the goal's colour (Goals rows, Today, the timer screens).
struct GoalRing: View {
    let fraction: Double
    let color: Color
    var lineWidth: CGFloat = 6
    var track: Color = Theme.track

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.001, fraction))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if fraction >= 1 {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(color)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Goals tab (design "Goals")

/// Active / Paused / Past goals, each with its ring, this period's progress and the last 4 periods as dots.
struct GoalsView: View {
    let env: AppEnvironment
    let user: User
    let goals: GoalsController

    @State private var creating = false
    @State private var editing: Goal?
    @State private var deleting: GoalRow?

    var body: some View {
        NavigationStack {
            withSheets
        }
    }

    // Kept in two pieces so each one type-checks quickly.

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Show", selection: Binding(get: { goals.tab }, set: { goals.tab = $0 })) {
                    ForEach(GoalsController.Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                if goals.visibleRows.isEmpty {
                    emptyState
                }
                ForEach(goals.visibleRows) { row in
                    Button { editing = row.goal } label: { GoalRowView(row: row) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edit this goal")
                        .contextMenu { menu(for: row) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Goals")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New goal")
            }
        }
        .refreshable { goals.load() }
        .onAppear { goals.load() }
    }

    private var withSheets: some View {
        list
        .sheet(isPresented: $creating, onDismiss: { goals.load() }) {
            NewGoalSheet(env: env, user: user, editing: nil) { creating = false }
        }
        .sheet(item: $editing, onDismiss: { goals.load() }) { goal in
            NewGoalSheet(env: env, user: user, editing: goal) { editing = nil }
        }
        .confirmationDialog(
            "Delete this goal?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { row in
            Button("Delete goal", role: .destructive) { goals.delete(row.id) }
        } message: { row in
            Text("\(row.title) and its history will be removed. Your sessions stay.")
        }
        .alert(
            "Couldn't do that",
            isPresented: Binding(get: { goals.errorMessage != nil }, set: { if !$0 { goals.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(goals.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func menu(for row: GoalRow) -> some View {
        switch GoalsController.tab(for: row.goal, now: Int64(Date().timeIntervalSince1970)) {
        case .active:
            Button { goals.pause(row.id) } label: { Label("Pause", systemImage: "pause") }
            Button { goals.archive(row.id) } label: { Label("Archive", systemImage: "archivebox") }
        case .paused:
            Button { goals.resume(row.id) } label: { Label("Resume", systemImage: "play") }
            Button { goals.archive(row.id) } label: { Label("Archive", systemImage: "archivebox") }
        case .past:
            if row.goal.status == .archived {
                Button { goals.resume(row.id) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
            }
        }
        Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(goals.tab == .active ? "No goals yet" : "Nothing here")
                .font(.headline)
                .foregroundStyle(Theme.ink)
            Text(goals.tab == .active
                 ? "Set a target, like 10 hours of Study a week, and DayLog will track it from your timers."
                 : "Paused and finished goals show up here.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
            if goals.tab == .active {
                Button("New goal") { creating = true }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// "Study, 10 h a week / 7h 2m of 10h · Repeats weekly / ●●○● Hit 3 of last 4 weeks"
struct GoalRowView: View {
    let row: GoalRow

    var body: some View {
        let color = Color(hex: row.color)
        HStack(alignment: .center, spacing: 14) {
            GoalRing(fraction: row.progress.fraction, color: color)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.headline).foregroundStyle(Theme.ink)
                Text(row.detail).font(.subheadline).foregroundStyle(Theme.muted)
                HStack(spacing: 4) {
                    if row.goal.repeats {
                        ForEach(Array(row.history.enumerated()), id: \.offset) { _, item in
                            Circle()
                                .fill(item.isMet ? color : Theme.track)
                                .frame(width: 8, height: 8)
                        }
                    }
                    Text(row.footnote)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(.leading, row.history.isEmpty || !row.goal.repeats ? 0 : 4)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
        }
        .padding(16)
        .card()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - New goal (design "New goal")

/// Keeps one New goal controller for the life of the sheet.
struct NewGoalSheet: View {
    let onClose: () -> Void
    @State private var controller: NewGoalController

    init(env: AppEnvironment, user: User, editing: Goal?, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _controller = State(initialValue: env.newGoalController(for: user, editing: editing))
    }

    var body: some View {
        NewGoalView(controller: controller, onClose: onClose)
    }
}

/// Activity, optional sub-category, Time spent or Sessions, a target stepper, the period, "Renew every week",
/// a one-line summary and Save goal. Also used to edit a goal.
struct NewGoalView: View {
    let controller: NewGoalController
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                if let draft = controller.draft {
                    form(draft)
                } else {
                    Text("Add a category in Settings first.")
                        .foregroundStyle(Theme.muted)
                        .padding(24)
                }
            }
            .background(Theme.card.ignoresSafeArea())
            .navigationTitle(controller.editing == nil ? "New goal" : "Edit goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onClose)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if controller.draft != nil {
                    VStack(spacing: 10) {
                        Text(controller.summary)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.center)
                        if let message = controller.errorMessage {
                            Text(message).font(.footnote).foregroundStyle(.red)
                        }
                        Button(controller.editing == nil ? "Save goal" : "Save changes") {
                            if controller.save() { onClose() }
                        }
                        .buttonStyle(PrimaryButtonStyle(color: color))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Theme.card)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var color: Color {
        let category = controller.categories.first { $0.id == controller.draft?.categoryId }
        return Color(hex: category?.color ?? "#3340C4")
    }

    private func form(_ draft: GoalDraft) -> some View {
        let hex = controller.categories.first { $0.id == draft.categoryId }?.color ?? "#3340C4"
        return VStack(alignment: .leading, spacing: 20) {
            section("Activity") {
                FlowLayout(spacing: 8) {
                    ForEach(controller.categories) { category in
                        ChoiceChip(title: category.name, selected: category.id == draft.categoryId, color: category.color) {
                            controller.selectCategory(category.id)
                        }
                    }
                }
            }
            if !controller.subcategories.isEmpty {
                section("Sub-category (optional)") {
                    FlowLayout(spacing: 8) {
                        ChoiceChip(title: "Any", selected: controller.selectedSubcategoryId == nil, color: hex) {
                            controller.selectSubcategory(nil)
                        }
                        ForEach(controller.subcategories) { sub in
                            ChoiceChip(title: sub.name, selected: controller.selectedSubcategoryId == sub.id, color: hex) {
                                controller.selectSubcategory(sub.id)
                            }
                        }
                    }
                }
            }
            section("Measure") {
                Picker("Measure", selection: Binding(get: { draft.metric }, set: { controller.setMetric($0) })) {
                    Text("Time spent").tag(GoalMetric.minutes)
                    Text("Sessions").tag(GoalMetric.sessions)
                }
                .pickerStyle(.segmented)
            }
            section("Target") {
                HStack(spacing: 16) {
                    stepButton("minus", label: "Less") { controller.decrement() }
                    VStack(spacing: 0) {
                        Text(controller.targetNumber)
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink)
                        Text(controller.targetUnit).font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    stepButton("plus", label: "More") { controller.increment() }
                }
                .padding(12)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            section("Period") {
                Picker("Period", selection: Binding(get: { draft.period }, set: { controller.setPeriod($0) })) {
                    ForEach(GoalPeriod.allCases, id: \.self) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                if draft.period == .weekly {
                    Text(controller.weekNote).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            Toggle(controller.renewLabel, isOn: Binding(get: { draft.repeats }, set: { controller.setRepeats($0) }))
                .font(.body.weight(.semibold))
                .tint(color)
            if !draft.repeats {
                DatePicker(
                    "Until",
                    selection: Binding(
                        get: { Date(timeIntervalSince1970: TimeInterval((draft.endAt ?? 0) - 1)) },
                        set: { controller.setEndDay(Int64($0.timeIntervalSince1970)) }
                    ),
                    in: Date()...,
                    displayedComponents: .date
                )
                .environment(\.timeZone, controller.timeZone)
            }
        }
        .padding(20)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(title)
            content()
        }
    }

    private func stepButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.bold))
                .frame(width: 52, height: 52)
                .background(Theme.card, in: Circle())
                .overlay(Circle().stroke(Theme.border, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .accessibilityLabel(label)
    }
}

// MARK: - Today, start and stop

/// "Goals" card on Today: one ring per active goal.
struct TodayGoalsCard: View {
    let rows: [GoalRow]
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Goals").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                Spacer()
                Button("See all", action: onOpen).font(.footnote.weight(.semibold))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(rows) { row in
                        VStack(spacing: 6) {
                            ZStack {
                                GoalRing(fraction: row.progress.fraction, color: Color(hex: row.color), lineWidth: 7)
                                Text("\(Int((row.progress.fraction * 100).rounded()))%")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Theme.ink)
                                    .opacity(row.progress.isMet ? 0 : 1)
                            }
                            .frame(width: 60, height: 60)
                            Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                            Text(GoalText.progress(row.progress)).font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        .frame(width: 96)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(row.title): \(GoalText.progress(row.progress))")
                    }
                }
            }
        }
        .padding(18)
        .card()
    }
}

/// A goal line on the start sheet, the timer and the Session complete sheet.
struct GoalLine: View {
    let impact: GoalImpact
    /// Text under the title, e.g. "7h 2m of 10h" or "+42m, now 8h 2m of 10h".
    let detail: String
    var onColor = false

    var body: some View {
        HStack(spacing: 12) {
            GoalRing(
                fraction: impact.progress.fraction,
                color: onColor ? .white : Color(hex: impact.color),
                lineWidth: 4,
                track: onColor ? .white.opacity(0.25) : Theme.track
            )
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(impact.title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).opacity(0.8)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(onColor ? Color.white : Theme.ink)
        .accessibilityElement(children: .combine)
    }
}

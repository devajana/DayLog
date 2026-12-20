import SwiftUI
import DayLogCore

/// The signed-in app: Today, History, Goals and Charts (the designs' tab bar), plus Settings.
enum HomeTab: Hashable {
    case today, history, goals, charts, settings
}

struct HomeView: View {
    let env: AppEnvironment
    let user: User

    @State private var categories: CategoriesController
    @State private var timer: TimerController
    @State private var today: TodayController
    @State private var history: HistoryController
    @State private var charts: ChartsController
    @State private var goals: GoalsController
    @State private var tab = HomeTab.today

    init(env: AppEnvironment, user: User) {
        self.env = env
        self.user = user
        _categories = State(initialValue: env.categoriesController(for: user))
        _timer = State(initialValue: env.timerController(for: user))
        _today = State(initialValue: env.todayController(for: user))
        _history = State(initialValue: env.historyController(for: user))
        _charts = State(initialValue: env.chartsController(for: user))
        _goals = State(initialValue: env.goalsController(for: user))
    }

    var body: some View {
        TabView(selection: $tab) {
            TodayHomeView(env: env, user: user, categories: categories, timer: timer, today: today, goals: goals,
                          openGoals: { tab = .goals })
                .tabItem { Label("Today", systemImage: "clock") }
                .tag(HomeTab.today)
            HistoryView(env: env, user: user, history: history)
                .tabItem { Label("History", systemImage: "list.bullet") }
                .tag(HomeTab.history)
            GoalsView(env: env, user: user, goals: goals)
                .tabItem { Label("Goals", systemImage: "target") }
                .tag(HomeTab.goals)
            ChartsView(charts: charts)
                .tabItem { Label("Charts", systemImage: "chart.bar") }
                .tag(HomeTab.charts)
            SettingsView(env: env, controller: env.activeUser, categories: categories, user: user)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(HomeTab.settings)
        }
        .tint(Theme.accent)
    }
}

/// Design 1 "Home": the date, "Today", the Logged today card, a big start card per category, and the running timer.
private struct TodayHomeView: View {
    let env: AppEnvironment
    let user: User
    let categories: CategoriesController
    let timer: TimerController
    let today: TodayController
    let goals: GoalsController
    let openGoals: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var addingFirstSubject = false
    @State private var draftSubject = ""
    @State private var editingNote: SessionDetails?
    @State private var editingEndTime: SessionDetails?
    @State private var showingTimer = false

    private var checkInMinutes: Int {
        if let override = env.timer.checkInIntervalOverride { return Int(override / 60) }
        let settings = ((try? env.users.find(id: user.id)) ?? nil)?.preferences ?? UserSettings()
        return Int(settings.checkInInterval / 60)
    }

    // The body is split into small pieces so the Swift compiler can type-check each one quickly.
    var body: some View {
        NavigationStack {
            withDialogs
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(DayText.header(Int64(Date().timeIntervalSince1970)))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                    Text("Today")
                        .font(Theme.display(.largeTitle))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 8)

                if let ended = timer.autoEnded {
                    AutoEndBanner(
                        details: ended,
                        onEditEndTime: { editingEndTime = ended },
                        onAddNote: { editingNote = ended },
                        onDone: { timer.dismissAutoEndBanner() }
                    )
                    .padding(16)
                    .card()
                }

                if let running = timer.running {
                    RunningTimerBar(details: running, onOpen: { showingTimer = true }, onStop: { timer.stop() })
                }

                loggedTodayCard

                if !goals.activeRows.isEmpty {
                    TodayGoalsCard(rows: goals.activeRows, onOpen: openGoals)
                }

                if categories.showsFirstSubjectPrompt {
                    firstSubjectCard
                }

                startCards

                if let summary = today.summary, !summary.sessions.isEmpty {
                    Text("Today's sessions")
                        .font(Theme.display(.title3))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, 4)
                    ForEach(summary.sessions) { item in
                        Button { editingNote = item } label: { SessionCard(details: item) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Add or edit the note")
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }

    private var withLifecycle: some View {
        content
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { reload() }
            .onAppear {
                reload()
                env.checkIns.onChange = { [timer, today, goals] in
                    timer.refresh()
                    today.load()
                    goals.load()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task {
                        await env.checkIns.refreshPermission()
                        timer.load()
                        today.load()
                    }
                }
            }
            .onChange(of: timer.running?.id) { old, new in
                today.load()
                goals.load()
                // A timer was just started: open the full timer, as in the design.
                if new != nil && new != old { showingTimer = true }
            }
            .onChange(of: timer.justStopped?.id) { _, _ in
                today.load()
                goals.load()
            }
    }

    private var withTimerSheets: some View {
        withLifecycle
            .fullScreenCover(isPresented: $showingTimer) {
                if let running = timer.running {
                    ActiveTimerView(details: running, timer: timer)
                }
            }
            .sheet(item: Binding(get: { timer.draft }, set: { timer.draft = $0 })) { _ in
                StartSheet(timer: timer, checkInMinutes: checkInMinutes)
            }
            .sheet(isPresented: Binding(
                get: { timer.justStopped != nil && !showingTimer },
                set: { if !$0 { timer.skipNote() } }
            )) {
                if let stopped = timer.justStopped {
                    SessionCompleteSheet(
                        details: stopped,
                        errorMessage: timer.errorMessage,
                        onSave: { timer.saveNote($0) },
                        onDiscard: { timer.discardJustStopped() },
                        goals: timer.stoppedGoals
                    )
                }
            }
    }

    private var withEditSheets: some View {
        withTimerSheets
            .sheet(isPresented: Binding(
                get: { timer.needsPermissionExplanation && !showingTimer },
                set: { if !$0 { timer.declineNotificationPermission() } }
            )) {
                CheckInPermissionSheet(
                    onTurnOn: { Task { await timer.requestNotificationPermission() } },
                    onNotNow: { timer.declineNotificationPermission() }
                )
            }
            .sheet(item: $editingEndTime) { item in
                EndTimeSheet(
                    details: item,
                    errorMessage: timer.errorMessage,
                    onSave: { endAt in
                        let ok = timer.editEndTime(sessionId: item.session.id, endAt: endAt)
                        if ok { editingEndTime = nil; today.load() }
                        return ok
                    },
                    onCancel: { editingEndTime = nil }
                )
            }
            .sheet(item: $editingNote) { item in
                NoteSheet(
                    title: "Note",
                    subtitle: item.title,
                    initialText: item.session.note ?? "",
                    errorMessage: timer.errorMessage,
                    saveTitle: "Save",
                    cancelTitle: "Cancel",
                    onSave: { text in
                        let ok = timer.editNote(sessionId: item.session.id, text: text)
                        if ok { editingNote = nil; today.load() }
                        return ok
                    },
                    onCancel: { editingNote = nil }
                )
            }
    }

    private var withDialogs: some View {
        withEditSheets
            .confirmationDialog(
                "Switch timers?",
                isPresented: Binding(get: { timer.pendingSwitch != nil }, set: { if !$0 { timer.cancelSwitch() } }),
                titleVisibility: .visible,
                presenting: timer.pendingSwitch
            ) { _ in
                Button("Stop and start") { timer.confirmSwitch() }
                Button("Cancel", role: .cancel) { timer.cancelSwitch() }
            } message: { pending in
                Text(pending.message)
            }
            .alert("Add your first subject", isPresented: $addingFirstSubject) {
                TextField("e.g. Algorithms", text: $draftSubject)
                    .textInputAutocapitalization(.words)
                Button("Add") { categories.addFirstSubject(name: draftSubject) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can add more when you start a timer, or in Settings > Categories.")
            }
            .alert(
                "Couldn't do that",
                isPresented: Binding(
                    get: { showsError },
                    set: { if !$0 { categories.errorMessage = nil; timer.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(categories.errorMessage ?? timer.errorMessage ?? "")
            }
    }

    private var showsError: Bool {
        if categories.errorMessage != nil && !addingFirstSubject { return true }
        guard timer.errorMessage != nil else { return false }
        return timer.justStopped == nil && editingNote == nil && editingEndTime == nil && timer.draft == nil
    }

    private func reload() {
        categories.load()
        timer.load()
        today.load()
        goals.load()
    }

    // MARK: Logged today

    private var loggedTodayCard: some View {
        // Redraws every 30 seconds so a running timer moves the total.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let summary = today.summary
            let total = summary?.total ?? 0
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Logged today").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text(TimeFormat.short(total))
                        .font(Theme.display(.title))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                }
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        if total == 0 {
                            Capsule().fill(Theme.track)
                        } else {
                            ForEach(summary?.categories ?? []) { item in
                                Rectangle()
                                    .fill(Color(hex: item.color))
                                    .frame(width: max(4, geo.size.width * CGFloat(item.seconds) / CGFloat(total)))
                            }
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 12)
                .accessibilityHidden(true)
                if total > 0 {
                    FlowLayout(spacing: 16) {
                        ForEach(summary?.categories ?? []) { item in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3).fill(Color(hex: item.color)).frame(width: 12, height: 12)
                                Text("\(item.name) \(TimeFormat.short(item.seconds))")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.ink)
                            }
                        }
                    }
                } else {
                    Text("Nothing logged yet. Start a timer below.")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(18)
            .card()
            .accessibilityElement(children: .combine)
            .task(id: Int(Date().timeIntervalSince1970 / 30)) {
                today.load()
                if timer.running != nil { goals.load() }
            }
        }
    }

    // MARK: Start cards

    private var startCards: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(categories.active) { group in
                let isRunning = timer.running?.session.categoryId == group.id
                Button {
                    timer.beginStart(categoryId: group.id)
                } label: {
                    VStack(alignment: .leading, spacing: 18) {
                        Image(systemName: group.category.icon ?? "circle.fill")
                            .font(.title)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.category.name)
                                .font(Theme.display(.title2))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(isRunning ? "Running" : (timer.running == nil ? "Start timer" : "Switch to this"))
                                .font(.subheadline.weight(.semibold))
                                .opacity(0.85)
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
                    .padding(18)
                    .background(Color(hex: group.category.color), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(timer.running == nil ? "Start \(group.category.name)" : "Switch to \(group.category.name)")
            }
        }
    }

    private var firstSubjectCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Add your first subject", systemImage: "graduationcap.fill")
                .font(.headline)
                .foregroundStyle(Theme.ink)
            Text("When you start studying you'll pick a subject, like Algorithms or Databases, so you can see time per subject.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
            HStack {
                Button("Add subject") {
                    draftSubject = ""
                    categories.errorMessage = nil
                    addingFirstSubject = true
                }
                .buttonStyle(.borderedProminent)
                Button("Not now") { categories.dismissFirstSubjectPrompt() }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

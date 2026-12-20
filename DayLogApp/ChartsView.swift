import SwiftUI
import Charts
import DayLogCore

/// Design 8 "Charts": Day / Week / Month, hours per day stacked by category, totals per category, best day.
struct ChartsView: View {
    let charts: ChartsController

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    periodPicker
                    rangeHeader
                    if let message = charts.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                    if let summary = charts.summary {
                        chartCard(summary)
                        totals(summary)
                        if charts.period != .day, let best = summary.bestDay {
                            HStack {
                                Text("Best day").font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(Date(timeIntervalSince1970: TimeInterval(best.start)).formatted(.dateTime.weekday(.wide).day())), \(TimeFormat.short(best.total))")
                                    .font(.subheadline.weight(.bold))
                            }
                            .foregroundStyle(Theme.ink)
                            .padding(16)
                            .card(radius: 16)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Charts")
            .onAppear { charts.load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { charts.load() }
            }
            .refreshable { charts.load() }
        }
    }

    private var periodPicker: some View {
        HStack(spacing: 4) {
            ForEach(ChartsController.Period.allCases) { period in
                let selected = period == charts.period
                Button { charts.setPeriod(period) } label: {
                    Text(period.title)
                        .font(.subheadline.weight(selected ? .bold : .semibold))
                        .foregroundStyle(selected ? Theme.ink : Theme.muted)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(selected ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var rangeHeader: some View {
        HStack {
            Button { charts.showPrevious() } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Previous")
            Spacer()
            Text(rangeText).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
            Spacer()
            Button { charts.showNext() } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .disabled(charts.isCurrent)
                .accessibilityLabel("Next")
        }
        .foregroundStyle(Theme.muted)
    }

    private var rangeText: String {
        let r = charts.range
        let start = Date(timeIntervalSince1970: TimeInterval(r.start))
        let last = Date(timeIntervalSince1970: TimeInterval(r.end - 1))
        switch charts.period {
        case .day: return start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        case .week: return "\(start.formatted(.dateTime.month(.abbreviated).day())) to \(last.formatted(.dateTime.month(.abbreviated).day()))"
        case .month: return start.formatted(.dateTime.month(.wide).year())
        }
    }

    private struct Bar: Identifiable {
        let id = UUID()
        let x: String
        let order: Int
        let category: String
        let hours: Double
    }

    private func bars(_ summary: PeriodSummary) -> [Bar] {
        if charts.period == .day {
            return summary.categories.enumerated().map { Bar(x: $1.name, order: $0, category: $1.name, hours: Double($1.seconds) / 3_600) }
        }
        return summary.days.enumerated().flatMap { index, day in
            let date = Date(timeIntervalSince1970: TimeInterval(day.start))
            let label = charts.period == .week ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.day())
            return day.categories.map { Bar(x: label, order: index, category: $0.name, hours: Double($0.seconds) / 3_600) }
        }
    }

    private func xLabels(_ summary: PeriodSummary) -> [String] {
        if charts.period == .day { return summary.categories.map(\.name) }
        return summary.days.map {
            let date = Date(timeIntervalSince1970: TimeInterval($0.start))
            return charts.period == .week ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.day())
        }
    }

    private func chartCard(_ summary: PeriodSummary) -> some View {
        let names = summary.categories.map(\.name)
        let colors = summary.categories.map { Color(hex: $0.color) }
        return VStack(alignment: .leading, spacing: 10) {
            Text(charts.period == .day ? "Hours by category" : "Hours per day")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.ink)
            if summary.total == 0 {
                Text("Nothing logged in this period.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                Chart(bars(summary)) { bar in
                    BarMark(x: .value("Day", bar.x), y: .value("Hours", bar.hours))
                        .foregroundStyle(by: .value("Category", bar.category))
                        .cornerRadius(4)
                }
                .chartXScale(domain: xLabels(summary))
                .chartForegroundStyleScale(domain: names, range: colors)
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel { if let h = value.as(Double.self) { Text("\(h, specifier: "%.0f")h") } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: charts.period == .month ? xLabels(summary).enumerated().filter { $0.offset % 5 == 0 }.map(\.element) : xLabels(summary))
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 220)
                .accessibilityLabel("Hours chart, \(TimeFormat.short(summary.total)) in total")
            }
        }
        .padding(16)
        .card()
    }

    private func totals(_ summary: PeriodSummary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(summary.categories) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.footnote.weight(.semibold)).foregroundStyle(Color(hex: item.color))
                    Text(TimeFormat.short(item.seconds))
                        .font(Theme.display(.title))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                    Text("\(item.sessionCount) session\(item.sessionCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .card(radius: 18)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

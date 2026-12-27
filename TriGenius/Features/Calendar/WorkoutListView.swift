import SwiftUI

// MARK: - Workout list
//
// The calendar's List: every workout, newest first in training weeks, with today as a
// line across it. Above the line is what is still planned, below it what was done and
// the plans that weren't. It opens at the line, so however far ahead the plans reach,
// today and the next sessions are what the athlete sees. Search and filter are in the
// header (`CalendarNavBar`).

struct WorkoutListView: View {
    @Bindable var viewModel: CalendarViewModel
    let onOpen: (CalendarDetailItem) -> Void

    @State private var didInitialScroll = false

    /// One type for all that can be on screen, or the scroll view reports only the weeks.
    private enum Place: Hashable {
        case today
        case week(ActivityWeek.ID)
    }

    private var filter: ActivityFilter { viewModel.listFilter }

    var body: some View {
        let timeline = ActivityList.timeline(viewModel.listItems ?? [], filter: filter, query: viewModel.listQuery)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    ForEach(timeline.upcoming) { weekSection($0).id(Place.week($0.id)) }
                    if !timeline.isEmpty { todayLine.id(Place.today) }
                    ForEach(timeline.past) { weekSection($0).id(Place.week($0.id)) }
                }
                .scrollTargetLayout()
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.l)
            }
            .onScrollTargetVisibilityChange(idType: Place.self, threshold: 0.1) { trackMonth($0) }
            .onAppear {
                guard !didInitialScroll else { return }
                didInitialScroll = true
                scrollToToday(proxy)
            }
            .onChange(of: viewModel.listScrollTick) { scrollToToday(proxy, animated: true) }
            .onChange(of: filter) { scrollToToday(proxy) }
            .onChange(of: viewModel.listQuery) { scrollToToday(proxy) }
            // The first sync brings the workouts only after the list is up.
            .onChange(of: viewModel.listItems?.isEmpty) { scrollToToday(proxy) }
        }
        .overlay { if viewModel.listItems != nil, timeline.isEmpty { emptyState } }
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        #endif
    }

    /// Deferred, so the lazy weeks have a layout to scroll in. The line goes below the
    /// middle: the next sessions stand above it.
    private func scrollToToday(_ proxy: ScrollViewProxy, animated: Bool = false) {
        DispatchQueue.main.async {
            withAnimation(animated ? .snappy : nil) {
                proxy.scrollTo(Place.today, anchor: UnitPoint(x: 0.5, y: 0.45))
            }
        }
    }

    private func trackMonth(_ visible: [Place]) {
        let days = visible.map { place in
            switch place {
            case .today: Date.now
            case .week(let id): id.weekStart
            }
        }
        let thisWeek = TrainingVolume.weekStart(of: .now)
        guard let middle = days.contains(where: { TrainingVolume.weekStart(of: $0) == thisWeek }) ? .now
                : days.dropFirst(days.count / 2).first,
              !Calendar.current.isDate(middle, equalTo: viewModel.listMonth, toGranularity: .month) else { return }
        viewModel.listMonth = middle
    }

    private var todayLine: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text("Today").font(.subheadline.weight(.semibold))
            Rectangle().frame(height: 1)
            Text(Date.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                .font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(Color.accentColor)
        .accessibilityElement(children: .combine)
    }

    // MARK: Week

    private func weekSection(_ week: ActivityWeek) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            weekHeader(week)
            VStack(spacing: 0) {
                ForEach(Array(week.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { WorkoutRow.Separator() }
                    row(item)
                }
            }
            .contentCard(padding: 0)
        }
    }

    private func row(_ item: ActivityListItem) -> some View {
        Button { onOpen(.workout(id: item.id)) } label: {
            WorkoutRow(date: item.start, family: item.family, title: item.name, summary: item.summary,
                       isFilled: item.plan == nil, isLighter: item.plan?.isLighter == true,
                       repeats: item.plan?.repeats == true)
        }
        .buttonStyle(.plain)
        .accessibilityHint(item.plan == nil ? "" : "Planned")
        .contextMenu { WorkoutListMenu(viewModel: viewModel, id: item.id) }
    }

    /// The week, then its totals: planned ahead of today, done behind it. Under a sport
    /// filter only that sport's, with its distance (summed across sports, a distance
    /// means nothing).
    private func weekHeader(_ week: ActivityWeek) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title(week)).font(.headline)
            Spacer(minLength: Theme.Spacing.s)
            Text(totals(week))
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }

    private func title(_ week: ActivityWeek) -> String {
        if isThisWeek(week) { return week.id.isUpcoming ? "Rest of this week" : "This week" }
        let end = week.weekStart.addingTimeInterval(6 * 86400)
        let days = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        // Only where the month alone could be another year's.
        let isClear = Calendar.current.isDate(end, equalTo: .now, toGranularity: .year)
            || week.id.isUpcoming && week.weekStart.timeIntervalSinceNow < 300 * 86400
        guard isClear else { return (week.weekStart..<end).formatted(days.year()) }
        // An interval across New Year brings its years back on its own.
        let isAcrossYears = !Calendar.current.isDate(week.weekStart, equalTo: end, toGranularity: .year)
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return isAcrossYears ? "\(week.weekStart.formatted(day)) – \(end.formatted(day))" : (week.weekStart..<end).formatted(days)
    }

    private func isThisWeek(_ week: ActivityWeek) -> Bool {
        week.weekStart == TrainingVolume.weekStart(of: .now)
    }

    private func totals(_ week: ActivityWeek) -> String {
        let t = week.totals
        guard t.sessions > 0 else { return "" }
        // A strength plan has no duration of its own: a week of those only would read 0:00h.
        var parts = t.durationMinutes.rounded() > 0 ? [durationHM(t.durationMinutes)] : []
        if !week.id.isUpcoming, let sport = filter.sport, t.distanceKm > 0 {
            parts.append(sport.distanceLabel(t.distanceKm, decimals: 1))
        }
        // As in a row: points are counted from sets, only TSS is estimated.
        let isEstimated = week.items.contains { $0.plan?.isEstimated == true && $0.load.total > $0.load.strengthPoints }
        parts.append(t.load.sumLabel(approximate: week.id.isUpcoming && isEstimated))
        if filter != .all { parts.insert(filter.label, at: 0) }
        let line = parts.joined(separator: " · ")
        return week.id.isUpcoming ? "Planned \(line)" : isThisWeek(week) ? "Done \(line)" : line
    }

    // MARK: Empty

    @ViewBuilder private var emptyState: some View {
        if viewModel.listItems?.isEmpty == true {
            ContentUnavailableView("No workouts yet", systemImage: "figure.run",
                                   description: Text("Planned workouts appear here, and completed ones after a sync."))
        } else if !viewModel.listQuery.isEmpty {
            ContentUnavailableView.search(text: viewModel.listQuery)
        } else {
            ContentUnavailableView("No \(filter.label.lowercased()) workouts",
                                   systemImage: filter.sport?.icon ?? "figure.run")
        }
    }
}

/// A row's `WorkoutMenu`, its record fetched only as the menu opens.
private struct WorkoutListMenu: View {
    let viewModel: CalendarViewModel
    let id: String

    var body: some View {
        if let record = TrainingDataStore.shared.activity(id: id) ?? TrainingDataStore.shared.scheduledWorkout(id: id) {
            WorkoutMenu(viewModel: viewModel, record: record)
        }
    }
}

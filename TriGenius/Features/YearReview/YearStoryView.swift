import SwiftUI

// MARK: - Year in review
//
// The story of a season (`YearReview`), from the season page. The opening stands while the
// rest is computed.

extension YearReview {
    @MainActor
    static func load(year: Int) async -> YearReview {
        let store = TrainingDataStore.shared
        let today = Date.now, comparison = SeasonComparison.current(year: year, today: today)
        let season = comparison.season, last = season.end.addingTimeInterval(-1)
        let before = Season(year: year - 1, today: today), beforeEnd = before.end.addingTimeInterval(-1)
        let history = store.performanceHistory(), workouts = store.seasonWorkouts(since: season.start)
        async let markers = Task.detached(priority: .userInitiated) { SeasonMarker.all(history, season: season) }.value
        async let details = Task.detached(priority: .userInitiated) { (YearTotals(workouts, season: season), SeasonTechnique(workouts, season: season)) }.value
        var sources = Sources(items: store.activityListItems())
        sources.power = PowerCurve.aggregate(records: store.activities(from: season.start, to: last))
        sources.previousPower = PowerCurve.aggregate(records: store.activities(from: before.start, to: beforeEnd))
        sources.pace = store.paceCurve(from: season.start, to: last)
        sources.previousPace = store.paceCurve(from: before.start, to: beforeEnd)
        sources.strength = store.performedStrength(from: season.start, to: last).values.map(\.sets)
        if AppSettings.storedGamification() {
            sources.streak = store.planStreak(since: season.start, atpPlan: ATPEngine.current(store: store, today: today), isSynced: false).longest(in: season)
        }
        sources.routes = await StreamCache.routeLines(since: season.start, before: season.end)
        sources.markers = await markers
        (sources.totals, sources.technique) = await details
        return YearReview(comparison, firstWorkout: store.firstWorkoutDate, today: today, sources)
    }

    var isRunning: Bool { Calendar.current.component(.year, from: .now) == season.year }
}

struct YearStoryView: View {
    let year: Int
    @Environment(\.dismiss) private var dismiss
    @State private var review: YearReview?
    @State private var index = 0

    var body: some View {
        StoryPlayer(pages: review?.pages ?? [.opening], index: $index, isReady: review != nil, onClose: { dismiss() }) { page in
            if page == .opening { OpeningPage(year: year) } else if let review { self.page(page, review) }
        }
        .task { review = await .load(year: year) }
        #if os(macOS)
        .frame(width: 440, height: 780)
        #endif
    }

    @ViewBuilder private func page(_ page: YearReview.Page, _ review: YearReview) -> some View {
        let length = review.days.count + review.daysLeft
        switch page {
        case .opening: EmptyView()
        case .hours: HoursPage(review: review)
        case .clock: if let clock = review.clock { ClockPage(clock: clock, text: review.clockText(clock)) }
        case .distance: DistancePage(review: review)
        case .climb: if let climb = review.climb { ClimbPage(climb: climb, days: length, text: review.climbText(climb)) }
        case .routes: RoutesPage(routes: review.routes, text: review.routesText)
        case .longest: if let longest = review.longest { LongestPage(longest: longest, text: review.longestText(longest)) }
        case .record: if let record = review.record { RecordPage(record: record, text: review.recordText(record)) }
        case .newcomer: if let sport = review.newcomer { NewcomerPage(newcomer: sport, text: review.newcomerText(sport)) }
        case .effort: if let effort = review.effort { EffortPage(effort: effort, text: review.effortText(effort)) }
        case .week: if let week = review.week { WeekPage(week: week, text: review.weekText(week)) }
        case .row: RowPage(start: review.day(review.rhythm.row.lowerBound), count: review.rhythm.row.count, text: review.rowText)
        case .comeback: if let gap = review.rhythm.gap { ComebackPage(days: review.days, length: length, gap: gap, text: review.comebackText(gap)) }
        case .heartbeats: if let heart = review.heart { HeartPage(perMinute: heart.perMinute, text: review.heartText(heart)) }
        case .economy: if let (row, speeds) = review.economy {
            EconomyPage(before: row.change.before, now: row.change.recent, text: review.economyText(row, speeds))
        }
        case .lifted: if let lift = review.lifted { LiftPage(tonnes: lift.kg / 1000, text: review.liftText(lift)) }
        case .marker: if let marker = review.marker, let metric = PerformanceMetric.metric(for: marker.key) {
            MarkerPage(marker: marker, metric: metric, text: review.markerText(marker, metric))
        }
        case .streak: StreakPage(weeks: review.streak, text: review.streakText)
        case .kind: KindPage(review: review)
        case .finale: FinalePage(review: review) { index = 0 }
        }
    }
}

/// The way into the story: on top of the season page, and around New Year on the dashboard.
struct YearStoryCard: View {
    let year: Int
    /// Called once the story was watched or waved off; nil keeps the card for good.
    var onDone: (() -> Void)?
    @State private var isPlaying = false
    #if os(iOS)
    @State private var isPartying = false
    #endif

    private var isRunning: Bool { Calendar.current.component(.year, from: .now) == year }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                Button { isPlaying = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your \(String(year)) as a Story").font(.headline)
                        Text(isRunning ? "The year so far, page by page" : "The year, page by page").font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                if let onDone {
                    Button(action: onDone) {
                        Image(systemName: "xmark").font(.footnote.bold())
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.2), in: .circle)
                            .padding(7)
                            .contentShape(.rect)
                    }
                    // The tap area reaches past the circle, which keeps the card's inset.
                    .padding(-7)
                    .accessibilityLabel("Dismiss")
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button { isPlaying = true } label: { capsule("Play", icon: "play.fill") }
                #if os(iOS)
                Button { isPartying = true } label: { capsule("Watch Together", icon: "person.2.fill") }
                #endif
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(Theme.Spacing.l)
        .background { StoryBands(progress: 1).background(StoryGround.night) }
        .clipShape(.rect(cornerRadius: Theme.Radius.l, style: .continuous))
        #if os(iOS)
        .fullScreenCover(isPresented: $isPlaying, onDismiss: onDone) { YearStoryView(year: year) }
        .fullScreenCover(isPresented: $isPartying, onDismiss: onDone) { PartyView(year: year) }
        #else
        .sheet(isPresented: $isPlaying, onDismiss: onDone) { YearStoryView(year: year) }
        #endif
    }

    private func capsule(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
            .padding(.horizontal, Theme.Spacing.l)
            .frame(height: 36)
            .background(.white.opacity(0.2), in: .capsule)
    }
}

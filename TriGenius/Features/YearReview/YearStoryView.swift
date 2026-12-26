import SwiftUI

// MARK: - Year in review
//
// The story of a season (`YearReview`), from the season page. The opening stands while the
// rest is computed.

extension YearReview {
    @MainActor
    static func load(year: Int) async -> YearReview {
        let store = TrainingDataStore.shared
        let comparison = SeasonComparison.current(year: year)
        let season = comparison.season
        let items = store.activityListItems(since: season.start).filter { season.contains($0.start) }
        let last = season.end.addingTimeInterval(-1)
        let power = PowerCurve.aggregate(records: store.activities(from: season.start, to: last))
        let pace = store.paceCurve(from: season.start, to: last)
        let streak = AppSettings.storedGamification()
            ? store.planStreak(since: season.start, isSynced: false).longest(in: season) : 0
        let history = store.performanceHistory()
        async let markers = Task.detached(priority: .userInitiated) { SeasonMarker.all(history, season: season) }.value
        let routes = await RouteCache.lines(since: season.start, before: season.end)
        return YearReview(comparison, items: items, routes: routes, pace: pace, power: power, markers: await markers, streak: streak)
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
            switch page {
            case .opening: OpeningPage(year: year)
            case .hours: if let review { HoursPage(review: review) }
            case .distance: if let review {
                DistancePage(sports: review.distances, total: review.distanceKm, days: review.days.count, isRunning: review.isRunning)
            }
            case .longest: if let longest = review?.longest { LongestPage(longest: longest) }
            case .routes: if let review { RoutesPage(routes: review.routes) }
            case .effort: if let effort = review?.effort { EffortPage(effort: effort, year: year) }
            case .marker: if let marker = review?.marker, let metric = PerformanceMetric.metric(for: marker.key) {
                MarkerPage(marker: marker, metric: metric)
            }
            case .streak: if let review { StreakPage(weeks: review.streak) }
            case .finale: if let review { FinalePage(review: review) { index = 0 } }
            }
        }
        .task { review = await .load(year: year) }
        #if os(macOS)
        .frame(width: 440, height: 780)
        #endif
    }
}

/// The way into the story, on top of the season page.
struct YearStoryCard: View {
    let season: Season
    @State private var isPlaying = false
    #if os(iOS)
    @State private var isPartying = false
    #endif

    private var isRunning: Bool { Calendar.current.component(.year, from: .now) == season.year }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Button { isPlaying = true } label: {
                HStack(spacing: Theme.Spacing.l) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your \(String(season.year)) as a Story").font(.headline)
                        Text(isRunning ? "The year so far, page by page" : "The year, page by page").font(.subheadline)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill").font(.title3)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.2), in: .circle)
                }
                .contentShape(.rect)
            }
            #if os(iOS)
            Button { isPartying = true } label: {
                Label("Watch Together", systemImage: "person.2.fill").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(height: 36)
                    .background(.white.opacity(0.2), in: .capsule)
            }
            #endif
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(Theme.Spacing.l)
        .background { StoryBands(progress: 1).background(StoryGround.night) }
        .clipShape(.rect(cornerRadius: Theme.Radius.l, style: .continuous))
        #if os(iOS)
        .fullScreenCover(isPresented: $isPlaying) { YearStoryView(year: season.year) }
        .fullScreenCover(isPresented: $isPartying) { PartyView(year: season.year) }
        #else
        .sheet(isPresented: $isPlaying) { YearStoryView(year: season.year) }
        #endif
    }
}

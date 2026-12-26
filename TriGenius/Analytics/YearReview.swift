import Foundation

// MARK: - Year in review
//
// What the story of a season tells, and which of its pages it has: every figure comes from
// the computation that shows it elsewhere, and a page without a figure, or with one that
// isn't settled, is left out. A thin year makes a short story.

struct YearReview {
    enum Page: Hashable, CaseIterable, Sendable {
        case opening, hours, distance, longest, routes, effort, marker, streak, finale
    }

    /// The workout that took the most time.
    struct Longest: Equatable, Sendable {
        let name: String
        let family: SportFamily
        let day: Date
        let minutes: Double
        let distanceKm: Double
    }

    /// The best of the year in the sport with more training time that has one.
    enum Effort: Equatable, Sendable {
        /// Fastest times, the distance the page leads with first.
        case run([PaceCurve.Point])
        /// Best average powers, the duration the page leads with first.
        case bike([PowerCurve.Point])
    }

    let comparison: SeasonComparison
    /// The days of the season so far, in minutes trained.
    let days: [Double]
    let longest: Longest?
    let routes: [RouteLine]
    let effort: Effort?
    let marker: MarkerMilestone?
    /// The longest run of weeks on plan; 0 with gamification off.
    let streak: Int

    var season: Season { comparison.season }
    var volume: SeasonVolume { comparison.volume }
    var trainedDays: Int { days.count { $0 > 0 } }

    /// Swimming, cycling and running with a distance.
    var distances: [SeasonVolume.Sport] {
        volume.sports.filter { SportFamily.triathlon.contains($0.family) && $0.distanceKm >= 1 }
    }
    var distanceKm: Double { distances.reduce(0) { $0 + $1.distanceKm } }

    static let minRoutes = 3
    static let minStreak = 2

    init(_ comparison: SeasonComparison, items: [ActivityListItem], routes: [RouteLine], pace: PaceCurve.Curve,
         power: [PowerCurve.Point], markers: [SeasonMarker], streak: Int) {
        self.comparison = comparison
        self.routes = routes
        self.streak = streak
        let hours = comparison.volume.hours
        days = hours.indices.map { max(0, hours[$0].hours - ($0 > 0 ? hours[$0 - 1].hours : 0)) * 60 }
        longest = items.filter { comparison.season.contains($0.start) && $0.durationMinutes > 0 }
            .max { ($0.durationMinutes, $1.start) < ($1.durationMinutes, $0.start) }
            .map { Longest(name: $0.name, family: $0.family, day: $0.start, minutes: $0.durationMinutes, distanceKm: $0.distanceKm) }
        effort = Self.effort(comparison.volume, pace: pace, power: power)
        marker = markers.compactMap { marker in
            guard marker.outcome == .improved, let from = marker.from, let since = marker.since else { return nil }
            return MarkerMilestone(key: marker.key, from: from, to: marker.value, since: since)
        }.max { ($0.steps, $1.key) < ($1.steps, $0.key) }
    }

    var pages: [Page] {
        guard volume.workouts > 0 else { return [] }
        return Page.allCases.filter { page in
            switch page {
            case .opening, .hours, .finale: true
            case .distance: !distances.isEmpty
            // With one workout the hours page has told it already.
            case .longest: longest != nil && volume.workouts > 1
            case .routes: routes.count >= Self.minRoutes
            case .effort: effort != nil
            case .marker: marker != nil
            case .streak: streak >= Self.minStreak
            }
        }
    }

    /// The distances (m) and durations (s) told, the first one there is leading.
    static let runDistances: [Double] = [10_000, 5_000, 21_097.5, 42_195]
    static let rideDurations = [1200, 300, 3600]

    private static func effort(_ volume: SeasonVolume, pace: PaceCurve.Curve, power: [PowerCurve.Point]) -> Effort? {
        func minutes(_ family: SportFamily) -> Double { volume.sports.first { $0.family == family }?.minutes ?? 0 }
        // While runs are missing their times, nobody knows which was the fastest.
        let runs = pace.notLoaded.isEmpty ? runDistances.compactMap { m in pace.points.first { $0.meters == m } } : []
        let rides = rideDurations.compactMap { s in power.first { $0.durationSeconds == s } }
        let run = runs.isEmpty ? nil : Effort.run(runs), ride = rides.isEmpty ? nil : Effort.bike(rides)
        return minutes(.run) >= minutes(.bike) ? run ?? ride : ride ?? run
    }
}

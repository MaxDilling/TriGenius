import Foundation

// MARK: - Year in review
//
// What the story of a season tells, and which of its pages it has: every figure comes from
// the computation that shows it elsewhere, or from `YearFacts` where nothing else does. A page
// without a figure, or with one that isn't settled, is left out, and of the others the story
// takes the strongest.

struct YearReview {
    /// The year whose story the app offers by itself around `date`: from December 15 to the end of
    /// January, nil the rest of the year.
    static func featuredYear(on date: Date, calendar: Calendar = .current) -> Int? {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let day = day.day else { return nil }
        return switch month {
        case 12 where day >= 15: year
        case 1: year - 1
        default: nil
        }
    }

    /// In the order they are told.
    enum Page: Hashable, CaseIterable, Sendable {
        case opening, hours, clock, distance, climb, routes, longest, record, newcomer, effort, week, row,
             comeback, heartbeats, economy, lifted, marker, streak, kind, finale

        /// In every story that has them.
        static let fixed: Set<Page> = [.opening, .hours, .kind, .finale]
        /// The others by what they are about, the most telling first. The story takes the best of
        /// each in turn, so it never tells the same kind of thing three times over.
        static let groups: [[Page]] = [
            [.streak, .heartbeats, .clock, .row, .lifted],
            [.distance, .climb, .routes],
            [.comeback, .marker, .record, .newcomer, .effort, .economy, .longest, .week],
        ]
        /// How many of those there are at most.
        static let chosen = 8
    }

    /// A workout the story names.
    struct Session: Equatable, Sendable {
        let name: String
        let family: SportFamily
        let day: Date
        let minutes: Double
        let distanceKm: Double

        init(_ item: ActivityListItem) {
            (name, family, day, minutes, distanceKm) = (item.name, item.family, item.start, item.durationMinutes, item.distanceKm)
        }
    }

    /// The best of the year in the sport with more training time that has one.
    enum Effort: Equatable, Sendable {
        /// Fastest times, the distance the page leads with first, and the year before's over that
        /// distance where it was slower.
        case run([PaceCurve.Point], before: Double?)
        /// Best average powers, the duration the page leads with first, likewise.
        case bike([PowerCurve.Point], before: Double?)
    }

    /// What the store holds of the season and the time before it.
    struct Sources {
        /// Every workout, back to the first one.
        var items: [ActivityListItem]
        var routes: [RouteLine] = []
        var pace = PaceCurve.Curve(), previousPace = PaceCurve.Curve()
        var power: [PowerCurve.Point] = [], previousPower: [PowerCurve.Point] = []
        var markers: [SeasonMarker] = []
        var totals: YearTotals?
        var technique: SeasonTechnique?
        /// The recorded sets of each strength session of the season.
        var strength: [[StrengthSets.SetRow]] = []
        /// The longest run of weeks on plan; 0 with gamification off.
        var streak = 0
    }

    let comparison: SeasonComparison
    /// The days of the season so far, in minutes trained.
    let days: [Double]
    let clock: YearClock?
    let climb: YearClimb?
    let routes: [RouteLine]
    /// The workout that took the most time.
    let longest: Session?
    /// The first and the last workout, one and the same if it is the only one.
    let ends: (first: Session, last: Session)?
    let record: YearRecord?
    let newcomer: YearNewcomer?
    let effort: Effort?
    let week: YearWeek?
    let rhythm: YearDays
    /// The first workout after `rhythm`'s gap.
    let comeback: Session?
    let heart: YearHeart?
    /// Metres per heartbeat over the season's comparable runs, and the speeds (m/s) they are from.
    let economy: (row: SeasonTechnique.Row, speeds: ClosedRange<Double>)?
    let lifted: YearLift?
    let marker: MarkerMilestone?
    let streak: Int
    /// The habits of the year, the clearest first; empty for a year too thin to have any.
    let traits: [YearTrait]

    var season: Season { comparison.season }
    var volume: SeasonVolume { comparison.volume }

    /// Swimming, cycling and running with a distance.
    var distances: [SeasonVolume.Sport] {
        volume.sports.filter { SportFamily.triathlon.contains($0.family) && $0.distanceKm >= 1 }
    }
    var distanceKm: Double { distances.reduce(0) { $0 + $1.distanceKm } }

    static let minRoutes = 3
    static let minStreak = 2

    init(_ comparison: SeasonComparison, firstWorkout: Date?, today: Date, _ sources: Sources) {
        let season = comparison.season, volume = comparison.volume
        let items = sources.items.filter { season.contains($0.start) }
        self.comparison = comparison
        routes = sources.routes
        streak = sources.streak
        days = volume.dailyMinutes
        clock = YearClock(items.map(\.start))
        climb = sources.totals?.climb
        heart = sources.totals?.heart
        longest = items.filter { $0.durationMinutes > 0 }
            .max { ($0.durationMinutes, $1.start) < ($1.durationMinutes, $0.start) }
            .map(Session.init)
        let inOrder = items.sorted { $0.start < $1.start }
        ends = inOrder.first.flatMap { first in inOrder.last.map { (Session(first), Session($0)) } }
        record = YearRecord(sources.items, season: season)
        newcomer = YearNewcomer(sources.items, season: season, firstWorkout: firstWorkout, today: today)
        effort = Self.effort(volume, sources)
        week = YearWeek(items, volume: volume)
        let calendar = Calendar.current
        let perDay = Dictionary(grouping: items) { calendar.dateComponents([.day], from: season.start, to: $0.start).day ?? 0 }
        rhythm = YearDays(days.indices.map { perDay[$0]?.count ?? 0 })
        comeback = rhythm.gap.flatMap { gap in inOrder.first { calendar.dateComponents([.day], from: season.start, to: $0.start).day == gap.upperBound } }
            .map(Session.init)
        economy = sources.technique?.runs.flatMap { runs in
            runs.rows.first { $0.figure == .metresPerBeat && $0.isReal && $0.change.isRise }.map { ($0, runs.basis) }
        }
        lifted = YearLift(sources.strength)
        marker = sources.markers.compactMap { marker in
            guard marker.outcome == .improved, let from = marker.from, let since = marker.since else { return nil }
            return MarkerMilestone(key: marker.key, from: from, to: marker.value, since: since)
        }.max { ($0.steps, $1.key) < ($1.steps, $0.key) }
        // Counted from the first workout where the records begin in this season.
        let covered = firstWorkout.map { calendar.dateComponents([.day], from: max(season.start, calendar.startOfDay(for: $0)), to: season.end).day ?? 0 }
        traits = YearTrait.all(items, volume: volume, clock: clock, days: covered ?? days.count)
    }

    // MARK: Pages

    /// How much a page has to say.
    private enum Weight { case strong, solid }

    private func weight(of page: Page) -> Weight? {
        switch page {
        case .opening, .hours, .finale: .strong
        case .kind: traits.isEmpty ? nil : .strong
        case .clock: clock.map { Double($0.hours[$0.hour]) >= 0.15 * Double($0.count) ? .strong : .solid }
        case .distance: distances.isEmpty ? nil : YearLandmark.matching(distanceKm, in: YearLandmark.distances) == nil ? .solid : .strong
        case .climb: climb.map { $0.meters >= YearLandmark.everest.size ? .strong : .solid }
        case .routes: routes.count < Self.minRoutes ? nil : routes.count >= 50 ? .strong : .solid
        // With one workout the hours page has told it already, and a record is told as one.
        case .longest: longest.flatMap { volume.workouts < 2 || $0.day == record?.day ? nil : $0.minutes >= 180 ? .strong : .solid }
        case .record: record == nil ? nil : .strong
        case .newcomer: newcomer == nil ? nil : .strong
        case .effort: effort.map {
            switch $0 { case .run(_, let before), .bike(_, let before): before == nil ? .solid : .strong }
        }
        case .week: week.map { $0.minutes >= 2 * $0.average ? .strong : .solid }
        case .row: rhythm.row.count < YearDays.minRow ? nil : rhythm.row.count >= 14 ? .strong : .solid
        case .comeback: rhythm.gap == nil ? nil : .strong
        case .heartbeats: heart.map { $0.beats >= 1_000_000 ? .strong : .solid }
        case .economy: economy == nil ? nil : .strong
        case .lifted: lifted.map { $0.kg >= 50_000 ? .strong : .solid }
        case .marker: marker == nil ? nil : .strong
        case .streak: streak < Self.minStreak ? nil : streak >= 4 ? .strong : .solid
        }
    }

    /// The fixed pages and up to `Page.chosen` others: in each group the strong ones come before
    /// the solid ones, then the groups give one each in turn until there are enough.
    var pages: [Page] {
        guard volume.workouts > 0 else { return [] }
        let ranked: [[Page]] = Page.groups.map { group in
            group.filter { weight(of: $0) == .strong } + group.filter { weight(of: $0) == .solid }
        }
        var inTurn: [Page] = []
        for turn in 0..<(ranked.map(\.count).max() ?? 0) {
            for group in ranked where turn < group.count { inTurn.append(group[turn]) }
        }
        let told = Page.fixed.union(inTurn.prefix(Page.chosen))
        return Page.allCases.filter { told.contains($0) && weight(of: $0) != nil }
    }

    // MARK: Best effort

    /// The distances (m) and durations (s) told, the first one there is leading.
    static let runDistances: [Double] = [10_000, 5_000, 21_097.5, 42_195]
    static let rideDurations = [1200, 300, 3600]

    private static func effort(_ volume: SeasonVolume, _ sources: Sources) -> Effort? {
        func minutes(_ family: SportFamily) -> Double { volume.sports.first { $0.family == family }?.minutes ?? 0 }
        // While runs are missing their times, nobody knows which was the fastest.
        let runs = sources.pace.notLoaded.isEmpty ? runDistances.compactMap { m in sources.pace.points.first { $0.meters == m } } : []
        let rides = rideDurations.compactMap { s in sources.power.first { $0.durationSeconds == s } }
        let run = runs.first.map { best in
            let before = sources.previousPace.notLoaded.isEmpty ? sources.previousPace.points.first { $0.meters == best.meters }?.seconds : nil
            return Effort.run(runs, before: before.flatMap { $0 > best.seconds ? $0 : nil })
        }
        let ride = rides.first.map { best in
            let before = sources.previousPower.first { $0.durationSeconds == best.durationSeconds }?.watts
            return Effort.bike(rides, before: before.flatMap { $0 < best.watts ? $0 : nil })
        }
        return minutes(.run) >= minutes(.bike) ? run ?? ride : ride ?? run
    }
}

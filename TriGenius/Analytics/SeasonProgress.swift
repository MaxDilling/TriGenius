import Foundation

// MARK: - Season progress
//
// The facts of the Progress screen: what the athlete did in a season (the calendar
// year), what became of their performance markers, and what it cost in time and
// recovery. Every comparison is between like and like — the running season against the
// same days of the one before, a marker against itself on the same basis — or it is not
// made. Nothing here says why something changed.

nonisolated struct Season: Hashable, Identifiable, Sendable {
    let year: Int
    /// From January 1 up to and without `end`: the day after today in the running season.
    let start: Date, end: Date
    var id: Int { year }

    init(year: Int, today: Date, calendar: Calendar = .current) {
        func january(_ year: Int) -> Date { calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? today }
        self.year = year
        start = january(year)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)) ?? today
        end = min(january(year + 1), max(tomorrow, start))
    }

    private init(year: Int, start: Date, end: Date) { (self.year, self.start, self.end) = (year, start, end) }

    /// The same days of the year before.
    func previous(calendar: Calendar = .current) -> Season {
        func back(_ date: Date) -> Date { calendar.date(byAdding: .year, value: -1, to: date) ?? date }
        return Season(year: year - 1, start: back(start), end: back(end))
    }

    func contains(_ date: Date) -> Bool { date >= start && date < end }

    /// Whether the stored history reaches back to the start of the season, give or take
    /// the days off around New Year.
    func isCovered(from firstWorkout: Date?) -> Bool {
        firstWorkout.map { $0 < start.addingTimeInterval(7 * 86_400) } ?? false
    }

    /// The seasons with workouts, newest first, at most `limit`.
    static func all(firstWorkout: Date?, today: Date, limit: Int = 5, calendar: Calendar = .current) -> [Season] {
        let current = calendar.component(.year, from: today)
        let first = firstWorkout.map { calendar.component(.year, from: $0) } ?? current
        return (max(min(first, current), current - limit + 1)...current).reversed().map { Season(year: $0, today: today, calendar: calendar) }
    }
}

/// A completed workout as stored, for what the season page computes from its details.
nonisolated struct SeasonWorkout: Sendable {
    let start: Date
    let family: SportFamily
    /// Who recorded it: "garmin", "healthkit".
    let provider: String
    let minutes: Double
    let detailsJSON: String, segmentsJSON: String
    let zoneHistogramData: Data
    let hasEnteredTSS: Bool
    /// The points of its hard sets, which no threshold changes; nil for anything else.
    var strengthPoints: Double?
}

/// The training load of a season in points: TSS plus strength points.
nonisolated struct SeasonLoad: Equatable, Sendable {
    let points: Double
    /// The share of the training time that has a load.
    let coverage: Double

    init(_ workouts: [(minutes: Double, points: Double?)]) {
        points = workouts.reduce(0) { $0 + ($1.points ?? 0) }
        let minutes = workouts.reduce(0) { $0 + $1.minutes }
        coverage = minutes > 0 ? workouts.reduce(0) { $0 + ($1.points == nil ? 0 : $1.minutes) } / minutes : 0
    }

    /// Below this share a total says more about the gaps than about the training.
    static let minCoverage = 0.9

    func isComparable(with other: SeasonLoad) -> Bool { min(coverage, other.coverage) >= Self.minCoverage }
}

/// Both seasons' workouts scored with one and the same thresholds, so equal work
/// counts equally in both.
nonisolated struct SeasonRescore: Equatable, Sendable {
    let load: SeasonLoad, previous: SeasonLoad

    init(_ workouts: [SeasonWorkout], season: Season, snapshot: PerformanceSnapshot, calendar: Calendar = .current) {
        func load(_ season: Season) -> SeasonLoad {
            SeasonLoad(workouts.filter { season.contains($0.start) }
                .map { ($0.minutes, $0.strengthPoints ?? TSSScoring.rescored($0, snapshot: snapshot)) })
        }
        self.load = load(season)
        previous = load(season.previous(calendar: calendar))
    }
}

/// What the athlete did.
nonisolated struct SeasonVolume: Sendable {
    struct Sport: Identifiable, Sendable {
        let family: SportFamily
        let distanceKm: Double, minutes: Double
        let sessions: Int
        let load: TrainingLoad
        var id: SportFamily { family }
    }

    /// The hours and the points up to and including a day of the season.
    struct Day: Equatable, Identifiable, Sendable {
        let date: Date
        let hours: Double, points: Double
        var id: Date { date }
    }

    let minutes: Double
    let workouts: Int
    let load: SeasonLoad
    let sports: [Sport]
    /// Ends on the season's last day so far; empty without a workout.
    let days: [Day]
    /// The week with the most training, by its start.
    let biggestWeek: (start: Date, minutes: Double)?
    /// The mean per week, over the part of the season the history covers.
    let weeklyMinutes: Double

    @MainActor
    init(_ items: [ActivityListItem], season: Season, firstWorkout: Date?, calendar: Calendar = .current) {
        let items = items.filter { season.contains($0.start) }
        let total = ActivityList.totals(items, sport: nil)
        minutes = total.durationMinutes
        workouts = total.sessions
        load = SeasonLoad(items.map { ($0.durationMinutes, $0.load.total > 0 ? $0.load.total : nil) })
        sports = SportFamily.allCases.compactMap { family in
            let t = ActivityList.totals(items, sport: family)
            return t.sessions > 0 ? Sport(family: family, distanceKm: t.distanceKm, minutes: t.durationMinutes, sessions: t.sessions, load: t.load) : nil
        }
        func dayCount(from: Date) -> Int { calendar.dateComponents([.day], from: from, to: season.end).day ?? 0 }
        let perDay = Dictionary(grouping: items) { calendar.startOfDay(for: $0.start) }
            .mapValues { items in
                (hours: items.reduce(0.0) { $0 + $1.durationMinutes } / 60, points: items.reduce(0.0) { $0 + $1.load.total })
            }
        var hours = 0.0, points = 0.0
        days = items.isEmpty ? [] : (0..<dayCount(from: season.start)).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: season.start).map { date in
                hours += perDay[date]?.hours ?? 0
                points += perDay[date]?.points ?? 0
                return Day(date: date, hours: hours, points: points)
            }
        }
        var weeks: [Date: Double] = [:]
        for item in items { weeks[TrainingVolume.weekStart(of: item.start, calendar: calendar), default: 0] += item.durationMinutes }
        biggestWeek = weeks.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { ($0.key, $0.value) }
        let covered = dayCount(from: max(season.start, firstWorkout.map(calendar.startOfDay) ?? season.start))
        weeklyMinutes = covered > 0 ? minutes / (Double(covered) / 7) : 0
    }

    var hasStrengthLoad: Bool { sports.contains { $0.load.strength > 0 } }

    /// The minutes trained on each day of the season so far.
    var dailyMinutes: [Double] {
        days.indices.map { max(0, days[$0].hours - ($0 > 0 ? days[$0 - 1].hours : 0)) * 60 }
    }
    var trainedDays: Int { dailyMinutes.count { $0 > 0 } }
}

/// A season's volume beside the season before.
nonisolated struct SeasonComparison: Sendable {
    let season: Season
    let volume: SeasonVolume
    /// The same days of the year before; nil where the history doesn't reach back over all
    /// of them, or nothing was trained in them.
    let previous: SeasonVolume?
    /// All of the year before, on this season's dates.
    let previousDays: [SeasonVolume.Day]

    /// What the load of the two years is called: only a sum that holds strength is in points.
    var loadUnit: String { volume.hasStrengthLoad || previous?.hasStrengthLoad == true ? "points" : "TSS" }

    @MainActor
    init(_ items: [ActivityListItem], season: Season, firstWorkout: Date?, today: Date, calendar: Calendar = .current) {
        self.season = season
        volume = SeasonVolume(items, season: season, firstWorkout: firstWorkout, calendar: calendar)
        let sameDays = season.previous(calendar: calendar)
        let before = sameDays.isCovered(from: firstWorkout)
            ? SeasonVolume(items, season: sameDays, firstWorkout: firstWorkout, calendar: calendar) : nil
        previous = before.flatMap { $0.workouts > 0 ? $0 : nil }
        previousDays = previous == nil ? [] : SeasonVolume(
            items, season: Season(year: season.year - 1, today: today, calendar: calendar),
            firstWorkout: firstWorkout, calendar: calendar
        ).days.compactMap { day in
            calendar.date(byAdding: .year, value: 1, to: day.date).map { .init(date: $0, hours: day.hours, points: day.points) }
        }
    }

    /// Whether the years' loads compare: both cover enough of their training.
    var hasComparableLoad: Bool { previous.map { volume.load.isComparable(with: $0.load) } ?? false }
}

/// How a performance marker moved over a season.
nonisolated struct SeasonMarker: Equatable, Identifiable, Sendable {
    enum Outcome: Equatable, Sendable {
        case improved, declined
        /// Moved by less than the marker's `MarkerMilestone.Rule.step`, the smallest
        /// change that is more than the calculation finding its level.
        case steady
        /// No earlier value of the season compares with this one.
        case unknown
        /// An estimate still calibrating or resting on old evidence.
        case unsettled
    }

    let key: String
    let value: Double
    /// The value it is measured from and its day; nil where nothing compares.
    let from: Double?
    let since: Date?
    let outcome: Outcome
    var id: String { key }

    /// A comparison spans at least this, so January compares nothing.
    static let minDays = 28.0

    /// The days a season's baseline is looked for on: January 1, else the first of the
    /// first month whose value compares.
    static func baselineDays(_ season: Season, calendar: Calendar = .current) -> [Date] {
        let latest = season.end.addingTimeInterval(-minDays * 86_400)
        return (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: season.start) }.filter { $0 <= latest }
    }

    /// The marker's story from the first of `days` whose reading compares with `now`.
    init?(_ key: String, now: MarkerReading, days: [Date], reading: (Date) -> MarkerReading?) {
        guard let rule = MarkerMilestone.rules[key] else { return nil }
        self.key = key
        value = now.value
        guard now.isSettled else { (from, since, outcome) = (nil, nil, .unsettled); return }
        for day in days {
            guard let then = reading(day), then.isSettled, then.basis == now.basis else { continue }
            let gain = rule.gain(from: then.value, to: now.value)
            // Watts estimated per kilogram move with the scale alone, so the move also has
            // to stand at the weight of the baseline.
            var trained = gain
            if let before = then.massKg, let after = now.massKg, after > 0 {
                trained = rule.gain(from: then.value, to: now.value * before / after)
            }
            (from, since) = (then.value, day)
            outcome = min(gain, trained) >= rule.step ? .improved : max(gain, trained) <= -rule.step ? .declined : .steady
            return
        }
        (from, since, outcome) = (nil, nil, .unknown)
    }

    static func all(_ history: PerformanceHistory, season: Season, calendar: Calendar = .current) -> [SeasonMarker] {
        let last = season.end.addingTimeInterval(-1)
        let days = baselineDays(season, calendar: calendar)
        var now: [String: MarkerReading] = [:]
        for key in MarkerMilestone.rules.keys { now[key] = history.markerReading(key, asOf: last) }
        MarkerMilestone.dropTwin(&now)
        return now.compactMap { key, reading in
            SeasonMarker(key, now: reading, days: days) { history.markerReading(key, asOf: $0) }
        }
    }
}

/// A daily signal's first four weeks of a season against its last four.
nonisolated struct SeasonSignal: Identifiable, Sendable {
    let key: String
    let change: Trend.Change
    /// False where the change stays inside the signal's scatter or is too small to state.
    let isReal: Bool
    /// The first day of the four weeks it starts from.
    let since: Date
    var id: String { key }

    static let days = 28

    /// Nil unless both stretches hold a reading on more than half their days and do not
    /// overlap. The first begins with the season's first reading.
    init?(_ key: String, points: [MetricPoint], season: Season, minChange: Double, calendar: Calendar = .current) {
        let points = points.filter { season.contains($0.date) }
        guard let first = points.first?.date,
              let firstEnd = calendar.date(byAdding: .day, value: Self.days, to: first),
              let lastStart = calendar.date(byAdding: .day, value: -Self.days, to: season.end), firstEnd <= lastStart
        else { return nil }
        let before = points.filter { $0.date < firstEnd }.map(\.value), recent = points.filter { $0.date >= lastStart }.map(\.value)
        guard before.count * 2 > Self.days, recent.count * 2 > Self.days,
              let change = Trend.Change(before: before, recent: recent) else { return nil }
        self.key = key
        self.change = change
        isReal = change.isReal && abs(change.recent - change.before) >= minChange
        since = first
    }
}

import Foundation

// MARK: - Trend
//
// When a metric's recent average has left the time before it. A daily signal compares the
// last 7 days with the 21 before them, a training volume the last 4 full weeks with the 8
// before them: whole weeks only, and always four, so that a recovery week falls into every
// stretch and never makes a trend. A trend says that a level changed and by how much,
// never whether that is good or why it did.

nonisolated struct Trend: Equatable, Sendable, Identifiable {

    enum Subject: Hashable, Sendable {
        /// A daily signal, by its metric key.
        case metric(String)
        /// Weekly training: a sport's distance in km, all of it (nil) in minutes.
        case volume(SportFamily?)
    }

    /// How many values each side averages.
    struct Periods: Equatable, Sendable {
        let before: Int, recent: Int
        var count: Int { before + recent }

        static let days = Periods(before: 21, recent: 7)
        static let weeks = Periods(before: 8, recent: 4)
    }

    let subject: Subject
    /// One slot per day or week, oldest first; nil where nothing was recorded.
    let values: [Double?]
    let periods: Periods
    let change: Change
    var id: Subject { subject }

    /// The averages of two samples of one signal, and how sure their difference is.
    struct Change: Equatable, Sendable {
        let before: Double, recent: Double
        /// The difference in standard errors, from the scatter of the values before.
        let certainty: Double

        /// Below this the values' own scatter explains the difference.
        static let minCertainty = 2.0
        var isReal: Bool { certainty >= Self.minCertainty }
        var isRise: Bool { recent > before }

        init?(before: [Double], recent: [Double]) {
            guard before.count > 1, !recent.isEmpty else { return nil }
            let (n, m) = (Double(before.count), Double(recent.count))
            self.before = before.reduce(0, +) / n
            self.recent = recent.reduce(0, +) / m
            let mean = self.before
            let variance = before.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (n - 1)
            let difference = abs(self.recent - self.before)
            certainty = difference == 0 ? 0 : difference / (variance * (1 / n + 1 / m)).squareRoot()
        }
    }

    /// The trend in `values`, or nil when there is none to speak of: more than half of the
    /// slots on each side have to hold a value, and the difference has to clear both the
    /// scatter and `minChange`, the smallest one worth stating.
    init?(_ subject: Subject, values: [Double?], periods: Periods, minChange: Double) {
        guard values.count == periods.count else { return nil }
        let before = values.prefix(periods.before).compactMap(\.self)
        let recent = values.suffix(periods.recent).compactMap(\.self)
        guard before.count * 2 > periods.before, recent.count * 2 > periods.recent,
              let change = Change(before: before, recent: recent),
              change.isReal, abs(change.recent - change.before) >= minChange else { return nil }
        self.subject = subject
        self.values = values
        self.periods = periods
        self.change = change
    }

    /// The daily trend of a metric up to `today`, which counts once it has a reading.
    static func daily(_ key: String, points: [MetricPoint], minChange: Double,
                      today: Date, calendar: Calendar = .current) -> Trend? {
        let byDay = Dictionary(points.map { (calendar.startOfDay(for: $0.date), $0.value) }) { $1 }
        let end = calendar.startOfDay(for: today)
        let values = (0..<Periods.days.count).reversed().map { offset in
            calendar.date(byAdding: .day, value: -offset, to: end).flatMap { byDay[$0] }
        }
        return Trend(.metric(key), values: values, periods: .days, minChange: minChange)
    }

    /// The first day the volume trends of `today` look at.
    static func volumeStart(today: Date, calendar: Calendar = .current) -> Date {
        let thisWeek = TrainingVolume.weekStart(of: today, calendar: calendar)
        return calendar.date(byAdding: .day, value: -7 * Periods.weeks.count, to: thisWeek) ?? thisWeek
    }

    /// The smallest change of a volume worth stating, as a share of the larger average.
    static let minVolumeChange = 0.1

    /// The volume trend of one sport, or of all training, over the full weeks before
    /// `today`. A week without a session counts as zero, one that began before
    /// `firstWorkout` as unknown. A sport has to fill more than half the weeks of its stronger side: one
    /// session a month is no habit to have a trend in.
    @MainActor static func volume(_ family: SportFamily?, items: [ActivityListItem], firstWorkout: Date?,
                       today: Date, calendar: Calendar = .current) -> Trend? {
        guard let firstWorkout else { return nil }
        let start = volumeStart(today: today, calendar: calendar)
        let values = (0..<Periods.weeks.count).map { week -> Double? in
            guard let from = calendar.date(byAdding: .day, value: 7 * week, to: start),
                  let to = calendar.date(byAdding: .day, value: 7, to: from), firstWorkout <= from else { return nil }
            let totals = ActivityList.totals(items.filter { $0.start >= from && $0.start < to }, sport: family)
            return family == nil ? totals.durationMinutes : totals.distanceKm
        }
        let sides = [values.prefix(Periods.weeks.before), values.suffix(Periods.weeks.recent)].map { $0.compactMap(\.self) }
        guard sides.contains(where: { side in side.count { $0 > 0 } * 2 > side.count }) else { return nil }
        let larger = sides.map { $0.reduce(0, +) / Double(max($0.count, 1)) }.max() ?? 0
        return Trend(.volume(family), values: values, periods: .weeks, minChange: minVolumeChange * larger)
    }
}

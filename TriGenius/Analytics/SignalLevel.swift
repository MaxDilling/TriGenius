import Foundation

// MARK: - Signal level
//
// The level behind a noisy daily signal (resting HR, HRV, sleep): its trailing average,
// the range its readings usually fall in, and where the level moved by more than chance.
// The athlete picks how many days the average spans; whether the level moved is always
// judged over four weeks, because a few days cannot tell a change from scatter.

nonisolated struct SignalLevel: Sendable {
    /// The days on each side of a comparison.
    static let days = 28
    /// The spans the average can have.
    static let averageDays = [7, 14, 28, 56]

    /// A stretch of the line in one state; neighbours share their boundary point.
    struct Stretch: Identifiable, Equatable, Sendable {
        let id: Int
        /// Whether the level rose or fell here; nil while it held.
        let isRise: Bool?
        var points: [MetricPoint]

        static func == (a: Stretch, b: Stretch) -> Bool {
            a.id == b.id && a.isRise == b.isRise && a.points.map(\.date) == b.points.map(\.date)
        }
    }

    /// The average on every day of the range with a reading and enough of them behind it.
    let line: [MetricPoint]
    let stretches: [Stretch]
    /// The mean of the range's readings, one standard deviation either way.
    let usual: ClosedRange<Double>?
    /// The last four weeks against the range's first four, or the four before them where the
    /// range is too short to hold both. Nil without enough readings.
    let change: Trend.Change?
    /// Whether `change` is more than scatter and large enough to state.
    let isReal: Bool

    /// How sure a shift inside the line has to be. A single comparison is held to
    /// `Trend.Change.minCertainty`; the line makes one a day, and at that bar pure noise
    /// would colour some part of nearly every year.
    static let minShiftCertainty = 4.0

    /// `points` is the whole history in date order, so that the range's first days average
    /// full weeks too; `start` cuts it, nil for all of it.
    init(_ points: [MetricPoint], from start: Date?, average: Int = days, minChange: Double, timeZone: TimeZone = .current) {
        // Whole local days, so that a clock change does not move a window's edge.
        let days = points.map {
            Int((($0.date.timeIntervalSinceReferenceDate + Double(timeZone.secondsFromGMT(for: $0.date))) / 86_400).rounded(.down))
        }
        let values = points.map(\.value)
        /// The readings of the `span` days that end with `last`, when more than half have one.
        func window(endingOn last: Int, span: Int = Self.days) -> ArraySlice<Double>? {
            let lower = days.partitioningIndex { $0 > last - span }, upper = days.partitioningIndex { $0 > last }
            return (upper - lower) * 2 > span ? values[lower..<upper] : nil
        }
        func change(endingOn last: Int, against before: Int) -> Trend.Change? {
            guard let before = window(endingOn: before), let recent = window(endingOn: last) else { return nil }
            return Trend.Change(before: Array(before), recent: Array(recent))
        }

        let first = start.map { start in points.partitioningIndex { $0.date >= start } } ?? 0
        guard first < points.count, let today = days.last else {
            (line, stretches, usual, self.change, isReal) = ([], [], nil, nil, false)
            return
        }

        var line: [MetricPoint] = [], stretches: [Stretch] = [], lastDay = 0
        for i in first..<points.count {
            guard let window = window(endingOn: days[i], span: average) else { continue }
            let point = MetricPoint(date: points[i].date, value: window.reduce(0, +) / Double(window.count))
            // Four weeks after a level changed the comparison is surest, so it is read two
            // weeks on: that colours the stretch that climbs, not the one after it.
            let end = min(days[i] + Self.days / 2, today)
            let shift = change(endingOn: end, against: end - Self.days)
                .flatMap { $0.certainty >= Self.minShiftCertainty && abs($0.recent - $0.before) >= minChange ? $0.isRise : nil }
            // A window with a value has no gap this long, so readings are missing here.
            if line.isEmpty || days[i] - lastDay > max(average / 2, 1) {
                stretches.append(Stretch(id: stretches.count, isRise: shift, points: [point]))
            } else {
                stretches[stretches.count - 1].points.append(point)
                if stretches[stretches.count - 1].isRise != shift {
                    stretches.append(Stretch(id: stretches.count, isRise: shift, points: [point]))
                }
            }
            line.append(point)
            lastDay = days[i]
        }
        self.line = line
        self.stretches = stretches

        let readings = values[first...]
        if readings.count * 2 > Self.days {
            let mean = readings.reduce(0, +) / Double(readings.count)
            let deviation = (readings.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(readings.count - 1)).squareRoot()
            usual = (mean - deviation)...(mean + deviation)
        } else {
            usual = nil
        }

        let whole = change(endingOn: today, against: min(days[first] + Self.days - 1, today - Self.days))
        self.change = whole
        isReal = whole.map { $0.isReal && abs($0.recent - $0.before) >= minChange } ?? false
    }
}

nonisolated private extension Array {
    /// The first index whose element satisfies `predicate`, in an array where all that do
    /// come after all that don't.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

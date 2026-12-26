import Foundation

// MARK: - Season technique
//
// How the athlete's running form and swimming economy changed over a season. The figures
// move with speed, stroke, pool length and the device that measured them, so only sessions
// alike in all of these are compared: the season's first few with its last few.

nonisolated struct SeasonTechnique: Equatable, Sendable {

    enum Figure: String, Sendable {
        case metresPerBeat, groundContact, verticalRatio, strideLength, swolf

        /// The smallest change worth stating: m, ms, percentage points, cm, points. For a run
        /// more than `maxSpeedDifference` alone moves the figure.
        var step: Double {
            switch self {
            case .metresPerBeat: 0.03
            case .groundContact: 5
            case .verticalRatio: 0.3
            case .strideLength: 4
            case .swolf: 3
            }
        }
        /// Nil where neither direction is better in itself.
        var higherIsBetter: Bool? {
            switch self {
            case .metresPerBeat: true
            case .groundContact, .verticalRatio, .swolf: false
            case .strideLength: nil
            }
        }
    }

    struct Row: Equatable, Identifiable, Sendable {
        let figure: Figure
        let change: Trend.Change
        /// The day of the first session compared.
        let since: Date
        var id: Figure { figure }
        /// False where the sessions' own scatter explains the change or it is too small to state.
        var isReal: Bool { change.isReal && abs(change.recent - change.before) >= figure.step }
    }

    /// The comparable sessions and what they show; no rows where they are too few, too close
    /// together, or were done at different speeds after all.
    struct Group<Basis: Equatable & Sendable>: Equatable, Sendable {
        let basis: Basis
        let sessions: Int
        let rows: [Row]
    }

    struct Swimming: Hashable, Sendable {
        let stroke: String
        let poolMeters: Double
    }

    /// Compared within a range of speeds, m/s.
    let runs: Group<ClosedRange<Double>>?
    let swims: Group<Swimming>?

    /// The sessions averaged on each side.
    static let perSide = 6
    static let minRunKm = 3.0
    /// How far a run's speed may lie from the season's median run.
    static let speedBand = 0.075
    /// How far the mean speeds of the two sides may lie apart.
    static let maxSpeedDifference = 0.03
    static let minLengths = 4

    private struct Session {
        let start: Date
        var speed: Double?
        let values: [Figure: Double]
    }

    init(_ workouts: [SeasonWorkout], season: Season, calendar: Calendar = .current) {
        let sorted = workouts.filter { season.contains($0.start) }.sorted { $0.start < $1.start }

        let running = Self.largest(sorted.compactMap { workout in Self.run(workout).map { (workout.provider, $0) } })
        runs = running.flatMap { _, all in
            let speeds = all.compactMap(\.speed).sorted()
            guard let median = speeds.isEmpty ? nil : speeds[speeds.count / 2] else { return nil }
            let band = median * (1 - Self.speedBand)...median * (1 + Self.speedBand)
            return Self.group(all.filter { $0.speed.map(band.contains) ?? false }, basis: band,
                              figures: [.metresPerBeat, .groundContact, .verticalRatio, .strideLength], calendar: calendar)
        }
        swims = Self.largest(sorted.flatMap(Self.swims)).map { basis, all in
            Self.group(all, basis: basis, figures: [.swolf], calendar: calendar)
        }
    }

    /// The kind with the most sessions.
    private static func largest<Kind: Hashable>(_ sessions: [(Kind, Session)]) -> (Kind, [Session])? {
        Dictionary(grouping: sessions, by: \.0).max { a, b in
            (a.value.count, b.value[0].1.start) < (b.value.count, a.value[0].1.start)
        }.map { ($0.key, $0.value.map(\.1)) }
    }

    private static func group<Basis>(_ sessions: [Session], basis: Basis, figures: [Figure], calendar: Calendar) -> Group<Basis> {
        Group(basis: basis, sessions: sessions.count, rows: figures.compactMap { figure in
            let measured = sessions.filter { $0.values[figure] != nil }
            guard measured.count >= 2 * perSide else { return nil }
            let first = measured.prefix(perSide), last = measured.suffix(perSide)
            guard let end = first.last?.start, let start = last.first?.start,
                  start.timeIntervalSince(end) >= SeasonMarker.minDays * 86_400 else { return nil }
            func mean(_ side: ArraySlice<Session>) -> Double? {
                let speeds = side.compactMap(\.speed)
                return speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count)
            }
            if let before = mean(first), let after = mean(last), abs(after / before - 1) > maxSpeedDifference { return nil }
            return Trend.Change(before: first.compactMap { $0.values[figure] }, recent: last.compactMap { $0.values[figure] })
                .map { Row(figure: figure, change: $0, since: calendar.startOfDay(for: measured[0].start)) }
        })
    }

    /// A run outdoors on even ground, as far as its sport says so.
    private static func run(_ workout: SeasonWorkout) -> Session? {
        guard workout.family == .run, let details = workout.detailsJSON.jsonObject,
              let sport = (details["sport"] as? String)?.lowercased(),
              !["treadmill", "indoor", "virtual", "trail"].contains(where: sport.contains),
              let km = Coerce.double(details["distance_km"]), km >= minRunKm, workout.minutes > 0 else { return nil }
        let running = details["running"] as? [String: Any]
        func measured(_ key: String) -> Double? { Coerce.double(running?[key]).flatMap { $0 > 0 ? $0 : nil } }
        var values: [Figure: Double] = [:]
        values[.groundContact] = measured("avg_ground_contact_time_ms")
        values[.strideLength] = measured("avg_stride_length_cm")
        if let bounce = measured("avg_vertical_oscillation_cm"), let stride = values[.strideLength] {
            values[.verticalRatio] = bounce / stride * 100
        }
        if let heartRate = Coerce.double(details["avg_hr"]), heartRate > 0 {
            values[.metresPerBeat] = km * 1000 / (workout.minutes * heartRate)
        }
        return Session(start: workout.start, speed: km * 1000 / (workout.minutes * 60), values: values)
    }

    /// A pool swim's SWOLF per stroke. An interval whose lengths the cleaning had to correct
    /// is left out: its SWOLF averages over lengths that were counted wrong.
    private static func swims(_ workout: SeasonWorkout) -> [(Swimming, Session)] {
        guard workout.family == .swim, let swim = workout.detailsJSON.jsonObject?["swimming"] as? [String: Any],
              let pool = Coerce.double(swim["pool_length_m"]), pool > 0,
              let intervals = swim["intervals"] as? [[String: Any]] else { return [] }
        var strokes: [String: (lengths: Double, sum: Double)] = [:]
        for interval in intervals {
            guard let stroke = interval["stroke"] as? String,
                  ["freestyle", "backstroke", "breaststroke", "butterfly"].contains(stroke),
                  let lengths = Coerce.double(interval["lengths"]), lengths == Coerce.double(interval["garmin_lengths"]),
                  let swolf = Coerce.double(interval["swolf"]), swolf > 0 else { continue }
            let sum = strokes[stroke] ?? (0, 0)
            strokes[stroke] = (sum.lengths + lengths, sum.sum + swolf * lengths)
        }
        return strokes.filter { $0.value.lengths >= Double(minLengths) }.map { stroke, sum in
            (Swimming(stroke: stroke, poolMeters: pool), Session(start: workout.start, values: [.swolf: sum.sum / sum.lengths]))
        }
    }
}

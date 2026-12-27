import Foundation

// MARK: - Running pace curve (fastest time per distance)
//
// The running counterpart of `PowerCurve`: the shortest time a run took for each
// distance of a fixed grid, found by a window sliding over the recorded cumulative
// distance, on a clock that keeps running through pauses, so the times stand next to race
// times. The pace actually run is computed at ingest and stored in
// `WorkoutRecord.paceCurveJSON`; the grade-adjusted one comes from the stored streams
// (`StreamCache.gradeAdjustedPace`).

nonisolated enum PaceCurve {

    enum Basis: String, CaseIterable, Sendable {
        /// The time the same effort takes on the flat (`GradeAdjustedPace`).
        case gradeAdjusted = "grade_adjusted"
        case actual
    }

    /// The distances (m, ascending) every run is measured over. Only the source has the
    /// recorded distance, so adding one later means re-fetching the whole history
    /// (`GarminService.ingestVersion`): the grid holds every common race and test
    /// distance, `shown` the ones on screen.
    static let distances: [Double] = [
        400, 800, 1000, 1500, 1609.344, 2000, 3000, 3218.688, 5000, 8046.72, 10_000, 15_000,
        16_093.44, 20_000, 21_097.5, 25_000, 30_000, 42_195, 50_000, 100_000
    ]

    /// The distances the chart, its list and the coach report.
    static let shown: Set<Double> = [
        400, 800, 1000, 1609.344, 2000, 3000, 5000, 10_000, 15_000, 21_097.5, 30_000, 42_195
    ]

    /// World records (m, s): a recording that beats one holds a GPS jump or more than
    /// running, such as the drive home.
    static let records: [(meters: Double, seconds: Double)] = [(100, 9.58), (400, 43.03)]

    /// How far the run had come at a moment of its elapsed time.
    typealias Reading = (seconds: Double, meters: Double)

    /// One run's fastest times.
    struct Efforts: Codable, Equatable, Sendable {
        struct Best: Codable, Equatable, Sendable {
            let meters: Double
            let seconds: Double

            enum CodingKeys: String, CodingKey { case meters = "m", seconds = "s" }
        }

        /// Ascending, as far along `distances` as the run went.
        var best: [Best] = []
        /// Set when the recording can't vouch for any time.
        var leftOut: LeftOut?

        enum CodingKeys: String, CodingKey { case best, leftOut = "left_out" }
    }

    enum LeftOut: String, Codable, Sendable {
        /// No GPS track or no recorded distance, such as on a treadmill.
        case unrecorded
        /// Faster than anyone runs.
        case implausible
        /// Nothing to adjust its pace by.
        case noElevation = "no_elevation"
    }

    /// A run's fastest times, or why it has none.
    static func efforts(_ recorded: [Reading], hasTrack: Bool) -> Efforts {
        let readings = advancing(recorded)
        guard hasTrack, let total = readings.last?.meters, total > 0 else { return Efforts(leftOut: .unrecorded) }
        if records.contains(where: { fastest($0.meters, over: readings) ?? .infinity < $0.seconds }) {
            return Efforts(leftOut: .implausible)
        }
        return Efforts(best: distances.compactMap { meters in
            fastest(meters, over: readings).map { .init(meters: meters, seconds: ($0 * 10).rounded() / 10) }
        })
    }

    /// A run's fastest times at its flat-equivalent pace: every stretch between two readings
    /// counts as the metres the same effort covers on the flat.
    static func gradeAdjustedEfforts(_ streams: [WorkoutStreams.Metric: [Double?]]) -> Efforts {
        let elevation = streams[.elevation] ?? []
        guard var altitude = elevation.lazy.compactMap(\.self).first else { return Efforts(leftOut: .noElevation) }
        // A second without a reading keeps the altitude of the one before.
        let altitudes = elevation.map { value in altitude = value ?? altitude; return altitude }
        let readings = advancing((streams[.distance] ?? []).enumerated().compactMap { second, meters in
            meters.map { (Double(second), $0) }
        })
        guard let first = readings.first else { return Efforts(leftOut: .unrecorded) }
        let stretches = zip(readings, readings.dropFirst()).map { a, b in
            (speed: (b.meters - a.meters) / (b.seconds - a.seconds), seconds: b.seconds - a.seconds,
             altitude: altitudes[min(Int(a.seconds), altitudes.count - 1)])
        }
        var flat = [Reading(first.seconds, 0)]
        for (stretch, grade) in zip(stretches, GradeAdjustedPace.smoothedGrades(stretches)) {
            let last = flat[flat.count - 1]
            flat.append((last.seconds + stretch.seconds,
                         last.meters + stretch.speed * stretch.seconds * GradeAdjustedPace.gradeFactor(grade)))
        }
        return efforts(flat, hasTrack: true)
    }

    /// The readings without the ones where the clock stands or the distance falls back.
    private static func advancing(_ recorded: [Reading]) -> [Reading] {
        var kept: [Reading] = []
        kept.reserveCapacity(recorded.count)
        for reading in recorded {
            if let last = kept.last, reading.seconds <= last.seconds || reading.meters < last.meters { continue }
            kept.append(reading)
        }
        return kept
    }

    /// The shortest time for `meters`, to the fraction of a second: between two readings
    /// the pace is constant, so the best window starts or ends on one. Nil when the run
    /// is shorter.
    static func fastest(_ meters: Double, over readings: [Reading]) -> Double? {
        /// The moment `distance` was reached between two readings that enclose it.
        func moment(_ distance: Double, _ a: Reading, _ b: Reading) -> Double {
            a.seconds + (distance - a.meters) / (b.meters - a.meters) * (b.seconds - a.seconds)
        }
        var best: Double?
        func offer(_ time: Double) { if time < best ?? .infinity { best = time } }

        var end = 0
        for start in readings {
            while end < readings.count, readings[end].meters - start.meters < meters { end += 1 }
            guard end < readings.count else { break }
            offer(moment(start.meters + meters, readings[end - 1], readings[end]) - start.seconds)
        }
        var start = 0
        for end in readings where end.meters - readings[0].meters >= meters {
            // The last reading before the window, so a stop in front of it stays outside.
            while end.meters - readings[start + 1].meters >= meters { start += 1 }
            offer(end.seconds - moment(end.meters - meters, readings[start], readings[start + 1]))
        }
        return best
    }

    // MARK: `paceCurveJSON` codec

    /// `{"best":[{"m":400,"s":95.2},…]}` or `{"best":[],"left_out":"unrecorded"}`.
    static func encode(_ efforts: Efforts) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(efforts)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The run legs of a multisport session as one run, the fastest per distance; "" for none.
    static func encode(legs: [Efforts]) -> String { merge(legs).map(encode) ?? "" }

    static func merge(_ legs: [Efforts]) -> Efforts? {
        guard !legs.isEmpty else { return nil }
        let best = Dictionary(legs.flatMap(\.best).map { ($0.meters, $0) }) { $0.seconds <= $1.seconds ? $0 : $1 }
        guard !best.isEmpty else { return Efforts(leftOut: legs.lazy.compactMap(\.leftOut).first) }
        return Efforts(best: best.values.sorted { $0.meters < $1.meters })
    }

    /// Nil for "": not a run, or one stored before its times were.
    static func decode(_ json: String) -> Efforts? {
        try? JSONDecoder().decode(Efforts.self, from: Data(json.utf8))
    }

    // MARK: Range aggregation

    /// One run of a range. Without `efforts` it is not loaded yet: its source has to
    /// deliver it again.
    struct Run {
        let id: String
        let name: String
        let date: Date
        let source: DataSource?
        let efforts: Efforts?
    }

    /// The fastest time over one distance and the run that set it.
    struct Point: Equatable, Identifiable, Sendable {
        var id: Double { meters }
        let meters: Double
        let seconds: Double
        let activityId: String
        let activityName: String
        let date: Date

        var secondsPerKm: Double { seconds / meters * 1000 }
    }

    /// A range's best times, ascending by distance.
    struct Curve: Equatable, Sendable {
        var points: [Point] = []
        /// How many of the range's runs were left out, by reason.
        var leftOut: [LeftOut: Int] = [:]
        /// How many are not loaded yet, by the source that has them.
        var notLoaded: [DataSource: Int] = [:]
    }

    /// The fastest per distance across runs; of two equal times the earlier listed stands.
    static func aggregate(_ runs: [Run]) -> Curve {
        var best: [Double: Point] = [:]
        var curve = Curve()
        for run in runs {
            guard let efforts = run.efforts else {
                if let source = run.source { curve.notLoaded[source, default: 0] += 1 }
                else { curve.leftOut[.unrecorded, default: 0] += 1 }
                continue
            }
            if let reason = efforts.leftOut { curve.leftOut[reason, default: 0] += 1 }
            for effort in efforts.best where shown.contains(effort.meters)
                && effort.seconds < best[effort.meters]?.seconds ?? .infinity {
                best[effort.meters] = Point(meters: effort.meters, seconds: effort.seconds, activityId: run.id,
                                            activityName: run.name, date: run.date)
            }
        }
        curve.points = best.values.sorted { $0.meters < $1.meters }
        return curve
    }

    static func distanceLabel(_ meters: Double) -> String {
        switch meters {
        case ..<1000: "\(Int(meters)) m"
        case 1609.344: "1 mile"
        case 21_097.5: "Half marathon"
        case 42_195: "Marathon"
        default: "\(Int(meters / 1000)) km"
        }
    }
}

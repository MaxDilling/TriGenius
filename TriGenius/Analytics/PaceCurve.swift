import Foundation

// MARK: - Running pace curve (fastest time per distance)
//
// The running counterpart of `PowerCurve`: the shortest time a run took for each
// distance of a fixed grid, found by a window sliding over the stored per-second
// speed. The pace is the one actually run, not grade-adjusted, and the clock keeps
// running through pauses — the times stand next to race times. Kept per workout in
// `WorkoutCache.paceCurve`.

nonisolated enum PaceCurve {

    /// Metres, ascending.
    static let distances: [Double] = [
        400, 800, 1000, 1609.344, 3000, 5000, 10_000, 15_000, 21_097.5, 30_000, 42_195
    ]

    /// Above any human's top speed (m/s): a reading beyond it is a GPS jump.
    static let topSpeed = 12.5
    /// The 400 m world record (s): a recording that beats it holds more than running,
    /// such as the drive home.
    static let recordSeconds400 = 43.03
    /// How far the summed speed may miss the recorded distance.
    static let distanceTolerance = 0.02
    /// Seconds without a reading that a per-second recording is still read across.
    static let dropoutSeconds = 2

    /// One run's fastest times: `seconds[i]` over `distances[i]`, as far as its recorded
    /// distance goes.
    struct Efforts: Codable, Equatable, Sendable {
        var seconds: [Double] = []
        /// Set when the recording can't vouch for any time.
        var leftOut: LeftOut?
    }

    enum LeftOut: String, Codable, Sendable {
        /// No GPS track or no speed stream: a treadmill, or an import without streams.
        case unrecorded
        /// The speed doesn't add up to the recorded distance, or is faster than anyone runs.
        case implausible
    }

    /// A run's fastest times, or why it has none.
    static func efforts(streams: [WorkoutStreams.Metric: [Double?]], distanceKm: Double) -> Efforts {
        guard let speed = streams[.speed], streams[.latitude]?.contains(where: { $0 != nil }) == true,
              distanceKm > 0 else { return Efforts(leftOut: .unrecorded) }
        let steps = metersPerSecond(speed)
        let recorded = distanceKm * 1000
        guard abs(steps.reduce(0, +) / recorded - 1) <= distanceTolerance else {
            return Efforts(leftOut: .implausible)
        }
        var seconds: [Double] = []
        for meters in distances where meters <= recorded {
            guard let time = fastest(meters, over: steps) else { break }
            seconds.append(time)
        }
        if let first = seconds.first, first < recordSeconds400 { return Efforts(leftOut: .implausible) }
        return Efforts(seconds: seconds)
    }

    /// The metres covered in each second. In a per-second recording a hole is a pause and
    /// covers none, short dropouts aside. A recording with a hole after more than every
    /// tenth reading only stores changes, so there the last speed holds, as long as
    /// `StreamPlot.holdSeconds`.
    static func metersPerSecond(_ speed: [Double?]) -> [Double] {
        let readings = speed.map { $0.flatMap { $0 <= topSpeed ? $0 : nil } }
        let recorded = readings.indices.filter { readings[$0] != nil }
        let holes = zip(recorded, recorded.dropFirst()).count { $1 - $0 > 1 }
        let hold = holes * 10 > recorded.count ? Int(StreamPlot.holdSeconds) : dropoutSeconds

        var steps = readings.map { $0 ?? 0 }
        for (last, next) in zip(recorded, recorded.dropFirst()) where next - last > 1 && next - last - 1 <= hold {
            for second in (last + 1)..<next { steps[second] = steps[last] }
        }
        return steps
    }

    /// The shortest time for `meters`, to the fraction of a second: the speed is constant
    /// within a second, so the best window starts or ends on a full one. Nil when the run
    /// is shorter.
    static func fastest(_ meters: Double, over steps: [Double]) -> Double? {
        var covered = [0.0]
        covered.reserveCapacity(steps.count + 1)
        for step in steps { covered.append(covered[covered.count - 1] + step) }

        var best: Double?
        func offer(_ time: Double) { if time < best ?? .infinity { best = time } }
        var end = 0
        for start in steps.indices {
            while end < steps.count, covered[end] - covered[start] < meters { end += 1 }
            let surplus = covered[end] - covered[start] - meters
            guard surplus >= 0 else { break }
            offer(Double(end - start) - surplus / steps[end - 1])
        }
        var start = 0
        for end in covered.indices.dropFirst() where covered[end] >= meters {
            while covered[end] - covered[start + 1] >= meters { start += 1 }
            let surplus = covered[end] - covered[start] - meters
            if steps[start] > 0 { offer(Double(end - start) - surplus / steps[start]) }
        }
        return best
    }

    // MARK: Range aggregation

    /// The fastest time over one distance and the run that set it.
    struct Point: Codable, Equatable, Identifiable, Sendable {
        var id: Double { meters }
        let meters: Double
        let seconds: Double
        let activityId: String
        let activityName: String
        let date: Date

        var secondsPerKm: Double { seconds / meters * 1000 }
    }

    /// A range's best times, ascending by distance.
    struct Curve: Codable, Equatable, Sendable {
        var points: [Point] = []
        /// How many of the range's runs were left out, by reason.
        var leftOut: [LeftOut: Int] = [:]
    }

    /// The fastest per distance across runs; of two equal times the earlier listed stands.
    static func aggregate(_ runs: [(id: String, name: String, date: Date, efforts: [Efforts])]) -> Curve {
        var best: [Double: Point] = [:]
        for run in runs {
            for (meters, seconds) in run.efforts.flatMap({ zip(distances, $0.seconds) })
            where seconds < best[meters]?.seconds ?? .infinity {
                best[meters] = Point(meters: meters, seconds: seconds, activityId: run.id,
                                     activityName: run.name, date: run.date)
            }
        }
        return Curve(points: best.values.sorted { $0.meters < $1.meters },
                     leftOut: runs.flatMap(\.efforts).compactMap(\.leftOut).reduce(into: [:]) { $0[$1, default: 0] += 1 })
    }

    /// The curve over every run and multisport run leg since `since` (nil for all of them).
    @concurrent static func load(since: Date?) async -> Curve {
        let perf = Perf.begin("PaceCurve.load"); defer { Perf.end(perf) }
        return aggregate(await WorkoutCache.paceCurve.entries(since: since).map {
            ($0.item.id, $0.item.name, $0.item.start, $0.values)
        })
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

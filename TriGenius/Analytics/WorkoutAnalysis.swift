import Foundation

// MARK: - Workout analysis
//
// One session condensed from its stored 1 Hz streams: splits, the first half against the
// second, and how far heart rate drifted from the output. Time is
// recorded time: a stretch without any reading for longer than `StreamPlot.holdSeconds`
// is a pause and takes none.

nonisolated struct WorkoutAnalysis {

    typealias Streams = [WorkoutStreams.Metric: [Double?]]

    /// A part of the session. Averages are over time; nil where nothing was recorded.
    struct Stretch: Equatable {
        /// Recorded seconds from the session's start to the end of this part.
        var end = 0.0
        var seconds = 0.0
        /// From the recorded distance, the start of the session to the end of this part.
        var endMeters: Double?
        var meters: Double?
        var heartRate: Double?
        var power: Double?
        /// m/s, from the speed stream.
        var speed: Double?
        /// These only count while the athlete moves.
        var cadence: Double?
        var verticalOscillation: Double?
        var groundContactTime: Double?
        var strideLength: Double?
        /// Vertical oscillation as a share of stride length, in percent.
        var verticalRatio: Double?
        /// How much higher (m) this part ends than it starts.
        var netElevation: Double?
    }

    /// Below this a drift says nothing.
    static let minDriftSeconds = 20 * 60.0

    private(set) var halves: [Stretch] = []
    /// Per distance for a run, per time for a ride — at most about 22, whatever the length.
    private(set) var splits: [Stretch] = []
    /// How much less speed (run) or power (ride) a heartbeat bought in the second half,
    /// in percent of the first.
    private(set) var driftPercent: Double?

    private let held: Streams
    /// `clock[i]` is the recorded time before bin `i`.
    private let clock: [Double]
    private let distance: RecordedDistance

    init(_ streams: Streams, family: SportFamily) {
        held = streams.mapValues(Self.holding)
        distance = RecordedDistance(streams[.distance] ?? [])
        let count = held.values.map(\.count).max() ?? 0
        var clock = [0.0]
        clock.reserveCapacity(count + 1)
        for i in 0..<count {
            let recorded = held.values.contains { i < $0.count && $0[i] != nil }
            clock.append(clock[i] + (recorded ? 1 : 0))
        }
        self.clock = clock
        guard let total = clock.last, total > 0 else { return }

        halves = stretches(endingAt: [bin(at: total / 2), Double(count)])
        switch family {
        case .run:
            if let total = distance.total {
                let step = Self.step(total, of: [1000, 2000, 5000])
                splits = splits(everyMeters: step)
            }
        case .bike:
            let step = Self.step(total, of: [300, 600, 900, 1200, 1800])
            splits = stretches(endingAt: Self.marks(step, upTo: total, leastRest: 60).map(bin(at:)))
        case .swim, .strength, .other: break
        }

        func perBeat(_ half: Stretch) -> Double? {
            let output = family == .run ? half.meters.map { $0 / half.seconds } : family == .bike ? half.power : nil
            guard let output, let heartRate = half.heartRate, output > 0, heartRate > 0 else { return nil }
            return output / heartRate
        }
        if total >= Self.minDriftSeconds, let first = perBeat(halves[0]), let second = perBeat(halves[1]) {
            driftPercent = (first - second) / first * 100
        }
    }

    // MARK: Parts

    /// The session cut every `step` metres of its recorded distance; what is left at the
    /// end is a part of its own from 100 m on. Empty without a recorded distance.
    func splits(everyMeters step: Double) -> [Stretch] {
        guard let total = distance.total else { return [] }
        return stretches(endingAt: Self.marks(step, upTo: total, leastRest: 100).compactMap(distance.bin(meters:)))
    }

    /// Consecutive parts from the start, each ending at one of the ascending bins.
    private func stretches(endingAt ends: [Double]) -> [Stretch] {
        var start = 0.0
        return ends.map { end in
            defer { start = end }
            return stretch(start, end)
        }
    }

    private func stretch(_ from: Double, _ to: Double) -> Stretch {
        let bins = Int(from.rounded())..<max(Int(from.rounded()), Int(to.rounded()))
        func values(_ metric: WorkoutStreams.Metric) -> [Double] {
            held[metric].map { $0[bins.clamped(to: 0..<$0.count)].compactMap(\.self) } ?? []
        }
        func mean(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        func moving(_ metric: WorkoutStreams.Metric) -> Double? { mean(values(metric).filter { $0 > 0 }) }

        var part = Stretch(end: time(to), seconds: time(to) - time(from))
        if let start = distance.meters(at: from), let end = distance.meters(at: to) {
            part.endMeters = end
            part.meters = end - start
        }
        part.heartRate = mean(values(.heartRate))
        part.power = mean(values(.power))
        part.speed = mean(values(.speed))
        part.cadence = moving(.cadence)
        part.verticalOscillation = moving(.verticalOscillation)
        part.groundContactTime = moving(.groundContactTime)
        part.strideLength = moving(.strideLength)
        if let oscillation = held[.verticalOscillation], let stride = held[.strideLength] {
            part.verticalRatio = mean(bins.clamped(to: 0..<min(oscillation.count, stride.count)).compactMap { i in
                guard let up = oscillation[i], let along = stride[i], up > 0, along > 0 else { return nil }
                return up / along * 100
            })
        }
        let elevation = values(.elevation)
        if let first = elevation.first, let last = elevation.last { part.netElevation = last - first }
        return part
    }

    /// Each reading held over the empty bins after it, up to `StreamPlot.holdSeconds`.
    private static func holding(_ values: [Double?]) -> [Double?] {
        var out = values
        var last: Int?
        for (i, value) in values.enumerated() where value != nil {
            if let last, i - last > 1, Double((i - last - 1) * WorkoutStreams.binSeconds) <= StreamPlot.holdSeconds {
                for j in (last + 1)..<i { out[j] = values[last] }
            }
            last = i
        }
        return out
    }

    // MARK: Positions

    /// The recorded time at a bin position.
    private func time(_ bin: Double) -> Double {
        let i = min(Int(bin), clock.count - 1)
        guard i + 1 < clock.count else { return clock[i] }
        return clock[i] + (bin - Double(i)) * (clock[i + 1] - clock[i])
    }

    /// The bin position by which `time` was recorded.
    private func bin(at time: Double) -> Double {
        Double(clock.firstIndex { $0 >= time } ?? clock.count - 1)
    }

    /// The finest step that cuts `total` into at most 22 parts, else the coarsest.
    private static func step(_ total: Double, of steps: [Double]) -> Double {
        steps.first { total / $0 <= 22 } ?? steps[steps.count - 1]
    }

    /// Every full step up to `total`, then `total` itself unless less than `leastRest` is left.
    private static func marks(_ step: Double, upTo total: Double, leastRest: Double) -> [Double] {
        let full = (0..<Int(total / step)).map { Double($0 + 1) * step }
        return total - (full.last ?? 0) >= leastRest ? full + [total] : full
    }
}

/// A run's recorded distance stream, readable between two readings.
nonisolated struct RecordedDistance: Equatable {
    private struct Reading: Equatable { let bin, meters: Double }
    private let readings: [Reading]

    /// `stream` is metres from the start per bin, nil where nothing was recorded.
    init(_ stream: [Double?]) {
        readings = stream.enumerated().compactMap { i, meters in meters.map { Reading(bin: Double(i), meters: $0) } }
    }

    /// Nil without any reading.
    var total: Double? { readings.last?.meters }

    /// The distance covered at a bin position.
    func meters(at bin: Double) -> Double? {
        guard let first = readings.first, let last = readings.last else { return nil }
        if bin <= first.bin { return first.meters }
        guard let next = readings.firstIndex(where: { $0.bin >= bin }) else { return last.meters }
        let a = readings[next - 1], b = readings[next]
        return a.meters + (bin - a.bin) / (b.bin - a.bin) * (b.meters - a.meters)
    }

    /// The bin position at which the run had come `meters` far, nil beyond its end.
    func bin(meters: Double) -> Double? {
        guard let next = readings.firstIndex(where: { $0.meters >= meters }) else { return nil }
        guard next > 0 else { return readings[0].bin }
        let a = readings[next - 1], b = readings[next]
        return a.bin + (meters - a.meters) / (b.meters - a.meters) * (b.bin - a.bin)
    }
}

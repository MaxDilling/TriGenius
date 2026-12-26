import Foundation

// MARK: - Marker milestones
//
// Whether a performance marker has improved enough to be celebrated. A baseline remembers
// a *day*, not a value: both ends of the comparison are resolved from the same history
// under the same settings, so a re-import, a recompute or a changed formula moves them
// together and never reads as progress.

/// One marker's value on a date, with what it takes to say whether two are comparable.
nonisolated struct MarkerReading: Equatable, Sendable {
    /// In the metric's stored unit (paces in m/s).
    let value: Double
    let basis: Basis
    /// False for an estimate still calibrating or resting on old evidence, whose moves
    /// are the calculation finding its level.
    var isSettled = true
    /// The weight behind a value in watts estimated per kilogram; nil for any other.
    var massKg: Double?

    /// Where the value comes from. Two readings compare only on the same basis.
    enum Basis: Codable, Equatable, Sendable {
        case manual
        /// A source's own reading, by its rank (`PerformanceHistory.Entry`).
        case synced(rank: Int)
        /// The app's calculation, under the max HR it scales every effort by.
        case estimate(maxHR: Int?)
    }
}

/// One improvement as the athlete is shown it.
nonisolated struct MarkerMilestone: Codable, Hashable, Identifiable, Sendable {
    let key: String
    let from: Double
    let to: Double
    /// The day `from` stood on.
    let since: Date
    /// The name of the workout that raised the marker most since then; nil for a synced
    /// reading.
    var workout: String?

    var id: String { key }

    /// How many celebrated steps the improvement spans, comparable across markers.
    var steps: Double { Self.rules[key].map { $0.gain(from: from, to: to) / $0.step } ?? 0 }
}

nonisolated extension MarkerMilestone {
    /// What the next improvement is measured from: the marker as it stood on `date`.
    struct Baseline: Codable, Equatable, Sendable {
        let date: Date
        let basis: MarkerReading.Basis
    }

    /// The step a marker has to climb, in the unit it is shown in.
    struct Rule: Sendable {
        let step: Double
        /// The distance a speed-stored marker is shown as a pace over.
        var paceMeters: Double?

        /// How much better `to` is than `from`, in the shown unit.
        func gain(from: Double, to: Double) -> Double {
            guard let paceMeters else { return to - from }
            return from > 0 && to > 0 ? paceMeters / from - paceMeters / to : 0
        }
    }

    /// The markers that count: capacity the athlete trains for. Threshold and max heart
    /// rate say nothing about being fitter, W′ trades off against CP, and a
    /// lower weight is not a better one.
    static let rules: [String: Rule] = [
        "vo2max_running": Rule(step: 1),
        "vo2max_cycling": Rule(step: 1),
        "cycling_ftp": Rule(step: 5),
        "critical_power": Rule(step: 5),
        "running_ftp": Rule(step: 10),
        "lactate_threshold_speed": Rule(step: 5, paceMeters: 1000),
        "swim_css_speed": Rule(step: 2, paceMeters: 100),
    ]

    /// Estimated FTP is CP in another unit: one marker, told once.
    static func dropTwin(_ readings: inout [String: MarkerReading]) {
        if case .estimate = readings["cycling_ftp"]?.basis, case .estimate = readings["critical_power"]?.basis {
            readings["critical_power"] = nil
        }
    }

    enum Verdict: Equatable, Sendable {
        /// Nothing to say; the baseline stands, so small gains add up.
        case wait
        /// Not comparable with the baseline: start over from today, silently.
        case rebase
        case improved(from: Double, to: Double)
    }

    /// `then` and `now` are the marker on the baseline's day and today, both resolved now.
    static func verdict(_ key: String, baseline: Baseline?, then: MarkerReading?, now: MarkerReading?) -> Verdict {
        guard let rule = rules[key], let now, now.isSettled else { return .wait }
        // The athlete's own entry stands for as long as they want it to.
        if now.basis == .manual { return baseline?.basis == .manual ? .wait : .rebase }
        guard let baseline, baseline.basis == now.basis,
              let then, then.basis == now.basis, then.isSettled else { return .rebase }
        // Watts estimated per kilogram rise with the scale alone.
        var trained = now.value
        if let before = then.massKg, let after = now.massKg, after > before { trained *= before / after }
        return rule.gain(from: then.value, to: trained) >= rule.step
            ? .improved(from: then.value, to: now.value) : .wait
    }

    /// The workout to thank: the one that raised the marker most. Nil when none did, and
    /// then an estimate's rise is not training.
    static func cause(_ moves: [MarkerMove]) -> MarkerMove? {
        func gain(_ move: MarkerMove) -> Double { move.before.map { move.after - $0 } ?? 0 }
        return moves.filter { gain($0) > 0 }.max { gain($0) < gain($1) }
    }
}

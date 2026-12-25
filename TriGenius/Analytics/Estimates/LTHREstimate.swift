import Foundation

// MARK: - Lactate-threshold HR estimated from HRmax + sustained efforts

/// Recovers an LTHR for watches that never detect one (fēnix 6 Pro and older).
///
/// HRmax is an **input**, not something inferred: athletes generally know it, it
/// barely moves with training, and knowing it makes artifact rejection exact — a
/// reading above the true maximum is by definition a sensor fault. Age formulas are
/// deliberately not used; they under-predict trained athletes by 7–19 bpm.
///
/// The lab twin, with the derivation and rejected alternatives in its comments:
/// `ref/threshold_lab/cycling/lthr.py` (`estimate_lthr`).
nonisolated enum LTHREstimate {

    /// LTHR sits at 85–92 % of HRmax in trained athletes. The conservative end is
    /// deliberate: this is reached only when *no* effort has ever cleared the gate, and
    /// over-reading LTHR inflates every HR zone boundary and the HR-derived TL with it.
    ///
    /// It is never combined with observed evidence. Taking `max(fraction, observed)`
    /// buried both reference athletes' measured cycling values — one population constant
    /// cannot serve two sports, and cycling LTHR runs 5–10 bpm under running LTHR.
    static let fractionOfHRMax = 0.85

    /// Friel's threshold protocol measures mean HR over the final 20 min of a 30-min
    /// time trial. This finds the same 20 minutes opportunistically in real training.
    static let windowSeconds = 1200

    /// A window whose HR is flat sits *at* threshold; one whose HR climbs sits
    /// *above* it and its mean overstates LTHR. Below normal thermal drift, above
    /// 20-minute measurement noise.
    static let steadySlopeMaxBpmPerMinute = 0.15

    /// A window must *start* within this much of the activity. Cardiac drift keeps
    /// accumulating, so a flat window late in a long race is a drifted steady state
    /// reading several bpm high — flat within itself, but not comparable to a 30-min
    /// time trial. This bounds the drift exposure to roughly Friel's.
    static let maxWindowStartSeconds = 2400

    /// How far back sustained efforts are gathered. Long on purpose: hard 20-minute
    /// efforts are rare in ordinary training, and LTHR itself moves little — what
    /// improves with fitness is the pace/power at LTHR, not the heart rate.
    ///
    /// At 180 days one reference athlete's series swung over 16.9 bpm as single efforts
    /// entered and left a thin pool; 365 halves that *and* lands closer to her measured
    /// value, so the length is not a stability-for-accuracy trade. Longer still was
    /// rejected: with this kernel's tail, two-season-old efforts keep a fifth of full
    /// weight, long enough to outlast a real change in the athlete.
    static let historyDays = 365

    /// Best *steady* 20-minute mean HR inside one activity, or nil when the activity
    /// holds no qualifying window. Samples are `(bpm, seconds)` as the sources shape
    /// them for zone bucketing; they are expanded to 1 Hz here.
    static func steadyWindow(_ samples: [NormalizedStream.Sample]) -> Double? {
        let hr = NormalizedStream.expanded(samples.filter { $0.value > 0 })
        let n = windowSeconds
        guard hr.count >= n else { return nil }

        // Prefix sums of h and of i·h make both the mean and the least-squares slope
        // O(1) per window, so the sweep stays linear.
        var sum: [Double] = [0], weighted: [Double] = [0]
        sum.reserveCapacity(hr.count + 1); weighted.reserveCapacity(hr.count + 1)
        for (i, v) in hr.enumerated() {
            sum.append(sum[i] + v)
            weighted.append(weighted[i] + Double(i) * v)
        }
        // Σ(x−x̄)² for x = 0…n−1 in minutes.
        let nd = Double(n)
        let xMean = (nd - 1) / 2
        let xVar = (nd * nd * nd - nd) / 12 / 3600      // /3600: seconds² → minutes²

        var best: Double?
        let lastStart = min(hr.count - n, maxWindowStartSeconds)
        for start in stride(from: 0, through: lastStart, by: 30) {
            let total = sum[start + n] - sum[start]
            let mean = total / nd
            if let b = best, mean <= b { continue }
            // Σ(j·y) with j local to the window, from the global weighted prefix.
            let jy = (weighted[start + n] - weighted[start]) - Double(start) * total
            let cov = (jy - xMean * total) / 60                  // seconds → minutes
            if cov / xVar <= steadySlopeMaxBpmPerMinute { best = mean }
        }
        return best
    }

    /// One session of the sport: its best steady 20-minute HR (0 when it holds none, or its
    /// sensor misread), the power held across the same 20 minutes when the sport measures
    /// it, and the HRmax of its own date — each effort is gated against the maximum it was
    /// produced under, not today's.
    struct Effort: Sendable, Equatable {
        /// The activity's id (`Track.updates`).
        let id: String
        let date: Date
        let steadyHR: Double
        let watts: Double?
        let hrMax: Double

        init(id: String = "", date: Date, steadyHR: Double, watts: Double? = nil, hrMax: Double) {
            self.id = id; self.date = date; self.steadyHR = steadyHR; self.watts = watts; self.hrMax = hrMax
        }
    }

    /// How hard an effort had to be before it says anything about a threshold.
    ///
    /// The sports are not symmetric and the difference is not cosmetic. On a power sport
    /// the intensity is *measured*, so the gate runs on watts; a heart-rate gate cannot
    /// separate a threshold effort from a bad strap, and on real data it did not — one
    /// ride at 57 % of the athlete's test power but 9 bpm *higher* heart rate set his
    /// cycling LTHR 11 bpm too high, having cleared every artifact filter because its
    /// window was stable and its peak below HRmax.
    enum Gate: Sendable { case heartRate, power }

    struct Estimate: Sendable, Equatable {
        let bpm: Double
        let confidence: EstimateConfidence
        let effortCount: Int
        /// The newest effort the value rests on; nil for the population fraction.
        let evidenceDate: Date?
    }

    /// Fraction of HRmax an effort must reach before it carries threshold information.
    /// Easy running below it drags a quantile far under threshold. Both reference
    /// athletes' pools are bimodal — one steps straight from 175 to 162 bpm — so the
    /// corridor this sits in is wide, not a fitted edge.
    static let effortGateFractionOfHRMax = 0.84

    /// Fraction of the athlete's own best 20-minute power in the window that a ride must
    /// reach. Deliberately not a fraction of a configured FTP: that value is back-solved
    /// and swings by tens of watts on an easy ride.
    static let powerGateFractionOfBest = 0.85

    /// Not the maximum. One hot day or one mis-read window would set the value and, inside
    /// the window, never let it fall again.
    static let quantile = 0.75

    /// An aggregate below this fraction of HRmax is not a threshold, and is refused.
    ///
    /// The check exists for `Gate.power`, whose reference is *relative* — the athlete's
    /// own best 20-minute power inside the window. That is what makes it immune to a bad
    /// strap, and also what makes it degenerate when the window holds no hard effort at
    /// all: the hardest easy ride becomes its own reference, 85 % of it admits the rest
    /// of the easy riding, and the quantile settles on a jogging heart rate. On real
    /// data that ran for eight months at 151-162 bpm — 73-79 % of HRmax — labelled
    /// `.anchored`, until one 297 W test arrived and moved it to 170.9 in a day.
    ///
    /// LTHR sits at 85-92 % of HRmax and cycling LTHR 5-10 bpm under running, so the
    /// floor is set under the *cycling* case rather than the running one: it clears both
    /// reference athletes' measured cycling values (0.830 and 0.816) and rejects that
    /// entire degenerate stretch. Refusing is the point — with nothing above the floor
    /// the athlete's own LTHR on record answers instead, which is what "not measured
    /// yet" should look like. Inert on `Gate.heartRate`, whose efforts already have to
    /// clear `effortGateFractionOfHRMax`.
    static let minimumFractionOfHRMax = 0.80

    /// Longer than the pace estimator's kernel: LTHR moves slowly enough that a season of
    /// evidence is all one level.
    static let ageTauDays = 180.0

    /// Below this the answer rests on one or two sessions. It is a label, not a filter —
    /// suppressing the value would leave nothing at all for an athlete who clears the gate
    /// twice in six months, which is a real case rather than a pathological one.
    static let minimumEfforts = 4

    /// No single session may carry more than this share of the pool's weight. The kernel
    /// gives today's effort weight 1 against 0.2 for a year-old one, so in a pool of five
    /// the run that just happened held half the weight on a reference athlete and moved
    /// the quantile 6.9 bpm in a day. On a pool of ten no effort reaches it.
    static let maxWeightShare = 0.25

    /// LTHR moves a few bpm per season, so a jump of several bpm between two sessions is a
    /// thin pool re-ranking itself as one effort enters or leaves the window, not the
    /// athlete. 1 bpm a month leaves room for a few bpm per training block while no single
    /// effort redraws the level. Slower limits (0.25–0.5) read no closer to a field test
    /// and show a real change half as fast.
    static let maxDriftBpmPerDay = 1.0 / 30.0

    /// LTHR for one sport, walked forward over every session date. **Build it from a single
    /// sport's efforts.** Pooling sports reads a cycling ride as a running threshold, and
    /// the two differ by 5–10 bpm in the same athlete.
    ///
    /// At each date the gated efforts are reduced by a recency-weighted quantile, and while
    /// the pool is `.anchored` the answer may travel at most `maxDriftBpmPerDay` from the
    /// previous date's. The limit binds the *series*: a value read today carries the whole
    /// history that produced it. A pool that is not anchored releases it — that is a cold
    /// start or a break emptying the window, and pinning to it is worse than being free.
    struct Track: Sendable {
        private let gate: Gate
        /// Efforts that can inform a threshold — a steady window at or below their HRmax.
        private let evidence: [Effort]
        /// Every distinct session date, ascending: the steps the limit walks.
        private let steps: [Date]
        /// After each step, the limited answer while the pool is anchored, else nil.
        private let held: [Held?]

        private struct Held: Sendable {
            let bpm: Double
            let date: Date
        }

        init(efforts: [Effort], gate: Gate) {
            let sorted = efforts.sorted { $0.date < $1.date }
            self.gate = gate
            evidence = sorted.filter { $0.steadyHR > 0 && $0.steadyHR <= $0.hrMax }
            var steps: [Date] = [], held: [Held?] = []
            var state: Held?
            for effort in sorted where effort.date != steps.last {
                state = Self.step(evidence[...], gate, from: state, at: effort.date, hrMax: effort.hrMax).held
                steps.append(effort.date)
                held.append(state)
            }
            self.steps = steps
            self.held = held
        }

        /// Every date the series can move on: each session, and each day an effort leaves
        /// the window.
        var changeDates: [Date] {
            steps + evidence.map { $0.date.addingTimeInterval(Double(historyDays) * 86_400) }
        }

        /// The answer on `asOf`, with `hrMax` that day's maximum.
        ///
        /// With no gated effort in the window the last answer that had one is carried
        /// forward as `.stale`, never replaced by the population fraction: that fraction
        /// is a different quantity, and substituting it mid-series draws a cliff that reads
        /// as a change in the athlete when it only means the window went quiet. Only when
        /// nothing has *ever* qualified does the fraction stand, as `.rough`.
        func estimate(hrMax: Double, asOf: Date) -> Estimate? {
            estimate(evidence[...], hrMax: hrMax, asOf: asOf)
        }

        /// The answer on each effort's own date without it and with it. The limited series
        /// also walks toward its pool between hard efforts; that step is in both answers,
        /// so the difference is the effort's alone.
        func updates() -> [(effort: Effort, before: Estimate?, after: Estimate?)] {
            evidence.indices.map { i in
                let effort = evidence[i]
                return (effort, estimate(evidence[..<i], hrMax: effort.hrMax, asOf: effort.date),
                        estimate(evidence[...i], hrMax: effort.hrMax, asOf: effort.date))
            }
        }

        private func estimate(_ evidence: ArraySlice<Effort>, hrMax: Double, asOf: Date) -> Estimate? {
            guard hrMax > 0 else { return nil }
            let prior = steps.lastIndex { $0 < asOf }.flatMap { held[$0] }
            if let value = Self.step(evidence, gate, from: prior, at: asOf, hrMax: hrMax).estimate {
                return value
            }
            for effort in evidence.reversed() where effort.date <= asOf {
                if let last = LTHREstimate.windowed(evidence, gate: gate, endingAt: effort.date,
                                                    hrMax: effort.hrMax) {
                    return Estimate(bpm: last.bpm, confidence: .stale, effortCount: 0,
                                    evidenceDate: last.evidenceDate)
                }
            }
            return Estimate(bpm: fractionOfHRMax * hrMax, confidence: .rough, effortCount: 0,
                            evidenceDate: nil)
        }

        /// The windowed aggregate on `date`, limited against `prior` when anchored.
        private static func step(_ evidence: ArraySlice<Effort>, _ gate: Gate, from prior: Held?,
                                 at date: Date, hrMax: Double) -> (estimate: Estimate?, held: Held?) {
            let raw = LTHREstimate.windowed(evidence, gate: gate, endingAt: date, hrMax: hrMax)
            guard let raw, raw.confidence == .anchored else { return (raw, nil) }
            var bpm = raw.bpm
            if let prior {
                let budget = maxDriftBpmPerDay * date.timeIntervalSince(prior.date) / 86_400
                bpm = min(max(bpm, prior.bpm - budget), prior.bpm + budget)
            }
            return (Estimate(bpm: bpm, confidence: .anchored, effortCount: raw.effortCount,
                             evidenceDate: raw.evidenceDate), Held(bpm: bpm, date: date))
        }
    }

    /// The unlimited aggregate of the window ending at `end`; `hrMax` is that day's, which
    /// only the plausibility floor reads — the intensity gate takes each effort's own.
    private static func windowed(_ efforts: ArraySlice<Effort>, gate: Gate, endingAt end: Date,
                                 hrMax: Double) -> Estimate? {
        let cutoff = end.addingTimeInterval(-Double(historyDays) * 86_400)
        let window = efforts.filter { $0.date > cutoff && $0.date <= end }
        let gated: [Effort]
        switch gate {
        case .heartRate:
            gated = window.filter { $0.steadyHR >= effortGateFractionOfHRMax * $0.hrMax }
        case .power:
            let powered = window.filter { ($0.watts ?? 0) > 0 }
            guard let best = powered.compactMap(\.watts).max() else { return nil }
            gated = powered.filter { ($0.watts ?? 0) >= powerGateFractionOfBest * best }
        }
        guard !gated.isEmpty else { return nil }

        let weights = RecencyWeighting.capped(gated.map {
            RecencyWeighting.weight(ageDays: end.timeIntervalSince($0.date) / 86_400,
                                    tauDays: ageTauDays)
        }, share: maxWeightShare)
        guard let bpm = RecencyWeighting.quantile(gated.map(\.steadyHR),
                                                  weights: weights, q: quantile),
              bpm >= minimumFractionOfHRMax * hrMax else { return nil }
        return Estimate(bpm: bpm,
                        confidence: gated.count >= minimumEfforts ? .anchored : .thin,
                        effortCount: gated.count, evidenceDate: gated.map(\.date).max())
    }
}

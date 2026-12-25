import Foundation

/// One performance metric's value on a given day — the unit the Performance
/// Insights progression charts work on.
nonisolated struct MetricPoint: Sendable, Identifiable {
    let date: Date
    let value: Double
    /// True when the value was derived (`CriticalPowerEstimate`/`LTHREstimate`) instead of
    /// reported by a source. Nothing writes an estimate into the metric series, so
    /// such a point exists only by re-resolution (`PerformanceHistory.estimatedSeries`)
    /// — and every reader has to mark it as the estimate it is.
    var isEstimated: Bool = false
    /// What the estimate behind this point rests on, when it is one. Nil for a stored
    /// reading, which is a measurement and carries no confidence.
    var confidence: EstimateConfidence?
    /// A synced reading standing in for an estimate the athlete opted into, where the
    /// estimate cannot answer yet — the watch's model, not ours, so it must not read as one.
    var isStandIn: Bool = false
    /// Whether the point has to be read as provisional: a stand-in, an estimate still
    /// calibrating, or one resting on evidence that is thin or old. Drawn dashed — a
    /// solid line makes any of those read as a measurement.
    var isProvisional: Bool { isStandIn || (confidence != nil && confidence != .anchored) }
    var id: Date { date }

    /// One drawable stretch of a series: consecutive points that share a styling.
    struct Stretch: Identifiable, Sendable {
        let id: Int
        let isProvisional: Bool
        var points: [MetricPoint]
    }

    /// Collapse daily wellness points into one mean per calendar week, labelled by the
    /// week's start day — the trend of a signal whose day-to-day noise swamps a
    /// first-to-last change.
    static func weeklyMeans(_ points: [MetricPoint]) -> [MetricPoint] {
        var byWeek: [Date: [Double]] = [:]
        for p in points {
            byWeek[TrainingVolume.weekStart(of: p.date), default: []].append(p.value)
        }
        return byWeek
            .map { MetricPoint(date: $0.key, value: $0.value.reduce(0, +) / Double($0.value.count)) }
            .sorted { $0.date < $1.date }
    }

    /// The mean of the trailing `days` at every point of a date-ordered series — the
    /// trend of a signal whose day-to-day noise swamps a first-to-last change. Dated
    /// like the points themselves, so the line spans exactly the readings it smooths.
    static func rollingMeans(_ points: [MetricPoint], days: Int = 28) -> [MetricPoint] {
        let window = Double(days) * 86_400
        var start = 0
        var sum = 0.0
        return points.indices.map { i in
            sum += points[i].value
            while points[i].date.timeIntervalSince(points[start].date) >= window {
                sum -= points[start].value
                start += 1
            }
            return MetricPoint(date: points[i].date, value: sum / Double(i - start + 1))
        }
    }

    /// Cut a series into stretches a chart can draw as separate lines.
    ///
    /// Needed because `lineStyle` in Swift Charts applies to a whole *series*: styling
    /// each point individually makes one of them style the entire line, which drew a
    /// three-month window fully dashed and a six-month one fully solid off the same
    /// data. Each stretch becomes its own series instead.
    ///
    /// An edge counts as provisional when **either** end is, so the approach to a
    /// carried value and the return from it are both drawn as what they are; that also
    /// makes consecutive stretches share their boundary point and meet on the page.
    static func stretches(_ points: [MetricPoint]) -> [Stretch] {
        guard points.count > 1 else { return [] }
        var out: [Stretch] = []
        for i in 0 ..< points.count - 1 {
            let provisional = points[i].isProvisional || points[i + 1].isProvisional
            if out.last?.isProvisional == provisional {
                out[out.count - 1].points.append(points[i + 1])
            } else {
                out.append(Stretch(id: out.count, isProvisional: provisional,
                                   points: [points[i], points[i + 1]]))
            }
        }
        return out
    }
}

/// What one workout did to an estimated marker: the estimate on the workout's own day
/// without it and with it, in the metric's stored unit (LT pace in m/s). Whatever else
/// moves the marker — detraining, evidence ageing out, a new weight — is in both values
/// and never lands on a workout.
nonisolated struct MarkerMove: Sendable, Identifiable, Equatable {
    let activityID: String
    let date: Date
    /// Nil when the workout is what made the estimate answer: no value was calculated
    /// before it, or a hand-entered one stood.
    let before: Double?
    let after: Double
    var id: String { activityID }
}

/// Latest value per performance metric, read from the DB to build the coach's
/// system-prompt context and the Settings display.
nonisolated struct PerformanceSnapshot: Sendable {
    /// Keys whose newest reading was entered by hand — where no `…IsEstimated` is set,
    /// the value shown is the athlete's own and must say so.
    var handEnteredKeys: Set<String> = []
    var cyclingFTP: Int?
    /// True when `cyclingFTP` was derived from the critical-power estimate
    /// (`CriticalPowerEstimate.ftp`) rather than measured. Rendered wherever the value is
    /// shown so an estimate is never read as a measurement.
    var cyclingFTPIsEstimated: Bool = false
    var cyclingFTPConfidence: EstimateConfidence = .rough
    /// Cycling critical power, W: the joint estimate (`CriticalPowerEstimate`) or a
    /// hand-entered test result.
    var criticalPower: Double?
    var criticalPowerIsEstimated: Bool = false
    /// The estimate's 80 % interval, W.
    var criticalPowerRange: ClosedRange<Double>?
    /// What the CP/W′ estimate rests on — one posterior, so W′ shares it.
    var criticalPowerConfidence: EstimateConfidence = .rough
    /// W′, kJ — the envelope no ride of the athlete overdraws.
    var wPrimeKJ: Double?
    var wPrimeIsEstimated: Bool = false
    var wPrimeRange: ClosedRange<Double>?
    var runningFTP: Int?
    /// Swim critical-swim-speed pace, in seconds per 100 m.
    var cssPaceSeconds: Double?
    /// **Running** lactate-threshold HR — the value a watch publishes, and the one that
    /// stands for every discipline that has nothing of its own. Read through
    /// `thresholdHR(for:)`, never directly, wherever a sport is known.
    var lactateThrHR: Int?
    /// True when `lactateThrHR` was derived (`LTHREstimate`) rather than measured.
    var lactateThrHRIsEstimated: Bool = false
    /// What the estimate rests on — how many qualifying efforts, and how recent.
    /// `.rough` means the HRmax fraction alone, with nothing the athlete did behind it.
    var lactateThrHRConfidence: EstimateConfidence = .rough
    /// Cycling lactate-threshold HR, reconstructed from power-gated rides. Nil until
    /// enough ride evidence exists; `thresholdHR(for:)` then answers with the running
    /// value, which is what the athlete has on record.
    var cyclingLactateThrHR: Int?
    var cyclingLactateThrHRIsEstimated: Bool = false
    var cyclingLactateThrHRConfidence: EstimateConfidence = .rough
    /// Maximum heart rate, in bpm.
    var maxHR: Int?
    /// Resting heart rate, in bpm: the 28-day median.
    var restingHR: Double?
    /// The zone model heart rate is bucketed on.
    var hrZones = HRZones()
    /// Running lactate-threshold pace, in seconds per km.
    var lactateThrPaceSeconds: Double?
    /// True when `lactateThrPaceSeconds` was reconstructed from ordinary runs
    /// (`LTPaceEstimate`) rather than reported by a source.
    var lactateThrPaceIsEstimated: Bool = false
    /// Whether that reconstruction answered from the current window or is carrying an
    /// older one forward. For a low-volume runner the latter is the common case.
    var lactateThrPaceConfidence: EstimateConfidence = .rough
    /// The share of reconstructed MAS the estimate used — the athlete's own setting, or
    /// what their LTHR implies. Surfaced so the UI shows the value actually applied
    /// rather than re-deriving it and drifting from the resolver.
    var ltPaceFractionUsed: Double?
    var vo2maxRunning: Double?
    /// True when `vo2maxRunning` was reconstructed from ordinary runs — the same MAS
    /// `lactateThrPaceSeconds` rests on, under the ACSM running economy equation.
    var vo2maxRunningIsEstimated: Bool = false
    var vo2maxRunningConfidence: EstimateConfidence = .rough
    var vo2maxCycling: Double?
    /// True when `vo2maxCycling` was reconstructed from submaximal rides
    /// (`VO2maxEstimate`) rather than reported by a source.
    var vo2maxCyclingIsEstimated: Bool = false
    var vo2maxCyclingConfidence: EstimateConfidence = .rough
    var weightKg: Double?

    /// The lactate-threshold HR that applies to one discipline.
    ///
    /// Two values, not one: cycling LTHR runs 5–10 bpm under running LTHR in the same
    /// athlete, so scoring a ride against the running value reads the ride as easier
    /// than it was and draws its heart-rate zones on bounds it never trained in.
    ///
    /// With no ride evidence the bike falls back to **the lower of** the athlete's
    /// running LTHR and `LTHREstimate.fractionOfHRMax`. The running value alone is not
    /// the safer half of that pair, which is the trap: it is measured, but it measures a
    /// different quantity, and how far above cycling it sits is itself athlete-specific
    /// — the two reference athletes hold 0.863 and 0.910 of HRmax at running threshold
    /// against 0.830 and 0.816 at cycling, so using it read 6.9 and **19.1 bpm** high.
    /// The bound cuts that to 4.2 and 6.9 while adding the constraint that has to hold
    /// physiologically: the bike threshold cannot sit above the run threshold.
    ///
    /// Still a stand-in that reads a few bpm high on both, so rides scored on heart rate
    /// come out slightly low until a hard ride exists. Dropping to nil instead would
    /// remove their training load entirely, which is worse.
    func thresholdHR(for family: SportFamily) -> Int? {
        guard family == .bike else { return lactateThrHR }
        if let cyclingLactateThrHR { return cyclingLactateThrHR }
        guard let lactateThrHR else { return nil }
        guard let maxHR, maxHR > 0 else { return lactateThrHR }
        return min(lactateThrHR, Int((LTHREstimate.fractionOfHRMax * Double(maxHR)).rounded()))
    }

    /// CSS pace formatted as "m:ss" per 100 m.
    var cssPaceFormatted: String? {
        cssPaceSeconds.flatMap { $0 > 0 ? MMSS.format($0) : nil }
    }

    /// Lactate-threshold pace formatted as "m:ss" per km.
    var lactateThrPaceFormatted: String? {
        lactateThrPaceSeconds.flatMap { $0 > 0 ? MMSS.format($0) : nil }
    }
}

/// The full performance-metric history, queryable as a `PerformanceSnapshot` *as
/// of any date*. A completed activity must be scored against the thresholds that
/// were current on its OWN date — an FTP bump today must not retroactively rescore
/// a January ride — so TSS at ingest reads `snapshot(asOf: activity.date)`, not the
/// latest values. Built once from the store and queried per activity in an ingest
/// loop (avoids a DB round-trip per activity).
nonisolated struct PerformanceHistory: Sendable {
    /// One dated metric reading, pre-ranked by source so ties resolve the same way
    /// `latestSnapshot` does.
    struct Entry: Sendable {
        let date: Date
        let value: Double
        let rank: Int
    }

    /// `sourceRank` of a hand-entered reading — the tier an estimate must not replace.
    static let manualRank = 3

    /// One activity's threshold evidence: the sustained-HR window `LTHREstimate`
    /// reads and the pace/HR profile `LTPaceEstimate` reads. Both estimates resolve
    /// from the same fetch — materializing every stored stream blob twice would be
    /// the expensive part.
    struct ActivityEvidence: Sendable {
        var id = ""
        let date: Date
        let steadyHR20: Double
        let peakHR: Double
        var paceProfile: [Int: Double] = [:]
        /// Duration → (best mean power, concurrent mean HR). Empty without power.
        var submaxProfile: [Int: (watts: Double, hr: Double)] = [:]
        /// The W′ floor at each CP of `CriticalPowerEstimate`'s grid, kJ, padded to the
        /// full grid. Empty unless a single-sport ride with power.
        var wPrimeFloors: [Double] = []
        /// Which sport's threshold this effort can speak to. LTHR differs by 5-10 bpm
        /// between running and cycling in the same athlete, so pooling them reads a ride
        /// as a run.
        var family: SportFamily? = nil
    }

    /// metricKey → readings, ascending by date.
    private let byKey: [String: [Entry]]
    /// Carried on the resolver so every consumer of `snapshot(asOf:)` sees the same
    /// answer. Both are opt-ins: an estimate replaces the source's value only when
    /// the athlete asked for it.
    private let estimateVO2maxFromRides: Bool
    private let estimateFTPFromCP: Bool
    private let estimateCPFromRides: Bool
    private let estimateLTPaceFromRuns: Bool
    private let estimateRunningVO2maxFromRuns: Bool
    /// The share of reconstructed MAS held at threshold, in force for **every** date —
    /// the athlete's own measurement (`ltPaceFractionOverride`) or what their resolved
    /// LTHR implies.
    ///
    /// An athlete constant, so it is resolved once from the values standing now rather
    /// than re-derived per date. Deriving it per date puts the LTHR series' own
    /// trajectory into the *shape* of the pace series, where only its scale belongs:
    /// on a real season this athlete's LTHR moved 176 → 184 → 182 bpm, which is 6.8 %
    /// of fraction and ~20 s/km of pure artifact, in a curve whose whole purpose is
    /// to show how the pace itself moved.
    private var ltPaceFraction: Double?
    private let evidence: [ActivityEvidence]
    private let hrZones: HRZones
    /// The cycling VO2max filter and every ride's W′ floors, built once over every ride.
    private var cycling: Cycling?
    /// The running MAS filter as the athlete is shown it, built once the same way
    /// (`LTPaceEstimate.track` through `VO2maxEstimate.SmoothedTrack`).
    private var running: VO2maxEstimate.SmoothedTrack?
    /// Running and cycling LTHR, each walked once over its sport's sessions.
    private var runLTHR: LTHREstimate.Track?
    private var bikeLTHR: LTHREstimate.Track?

    private struct Cycling: Sendable {
        let track: VO2maxEstimate.Track
        let floors: [CriticalPowerEstimate.Ride]

        /// The newest ride the posterior at `date` rests on — a filter observation or a floor.
        func lastEvidence(_ date: Date) -> Date? {
            [track.lastObservation(at: date), floors.last { $0.date <= date }?.date].compactMap { $0 }.max()
        }
    }

    init(byKey: [String: [Entry]], estimateFTPFromCP: Bool,
         estimateVO2maxFromRides: Bool = false, estimateCPFromRides: Bool = false,
         estimateLTHRFromHRMax: Bool = false, estimateLTPaceFromRuns: Bool = false,
         estimateRunningVO2maxFromRuns: Bool = false,
         estimateCyclingLTHRFromRides: Bool = false,
         /// The athlete's own %HRR at threshold, when they measured it in a threshold
         /// test. Nil derives the fraction from the resolved LTHR.
         ltPaceFractionOverride: Double? = nil,
         hrZones: HRZones = HRZones(),
         evidence: [ActivityEvidence] = [],
         sessionDates: [Date] = []) {
        self.byKey = byKey.mapValues { $0.sorted { $0.date < $1.date } }
        self.hrZones = hrZones
        self.estimateFTPFromCP = estimateFTPFromCP
        self.estimateCPFromRides = estimateCPFromRides
        self.estimateVO2maxFromRides = estimateVO2maxFromRides
        self.estimateLTPaceFromRuns = estimateLTPaceFromRuns
        self.estimateRunningVO2maxFromRuns = estimateRunningVO2maxFromRuns
        self.evidence = evidence.sorted { $0.date < $1.date }
        if estimateVO2maxFromRides || estimateFTPFromCP || estimateCPFromRides {
            cycling = buildCycling(sessionDates: sessionDates)
        }
        if estimateLTPaceFromRuns || estimateRunningVO2maxFromRuns {
            running = buildRunning(sessionDates: sessionDates)
        }
        if estimateLTHRFromHRMax { runLTHR = buildLTHR(.heartRate) }
        if estimateCyclingLTHRFromRides { bikeLTHR = buildLTHR(.power) }
        guard estimateLTPaceFromRuns else { return }
        if let ltPaceFractionOverride {
            ltPaceFraction = ltPaceFractionOverride
            return
        }
        let now = Date()
        // The resolved LTHR, so the fraction matches the threshold HR the athlete is
        // shown rather than whichever reading happens to be stored.
        guard let lthr = snapshot(asOf: now, resolving: ["lactate_threshold_hr"]).lactateThrHR,
              let hrMax = hrMax(on: now), let hrRest = restingHR(asOf: now)
        else { return }
        ltPaceFraction = LTPaceEstimate.fractionOfMAS(lthr: Double(lthr), hrRest: hrRest,
                                                      hrMax: hrMax)
    }

    /// Metrics the athlete supplies: once a hand-entered reading stands, no synced one
    /// replaces it, however recent — Garmin re-reports the HRmax configured on the watch,
    /// which is not a measurement and was overriding the athlete's own value.
    static let manualFirstKeys: Set<String> = ["max_hr"]

    /// The reading of one metric as it stood on `date`: the newest on or before
    /// `date`, ties broken by source rank — among manual readings only, for
    /// `manualFirstKeys` once one exists. Nil when none exists yet by then.
    private func entry(_ key: String, asOf date: Date) -> Entry? {
        assert(Self.readKeys.contains(key))
        guard var entries = byKey[key] else { return nil }
        if Self.manualFirstKeys.contains(key),
           entries.contains(where: { $0.rank == Self.manualRank && $0.date <= date }) {
            entries = entries.filter { $0.rank == Self.manualRank }
        }
        var best: Entry?
        for e in entries where e.date <= date {
            guard let b = best else { best = e; continue }
            if e.date > b.date || (e.date == b.date && e.rank > b.rank) { best = e }
        }
        return best
    }

    private func value(_ key: String, asOf date: Date) -> Double? { entry(key, asOf: date)?.value }

    /// Days of resting-HR readings the heart-rate reserve is taken over.
    static let restingHRBaselineDays = 28.0

    /// Resting HR as a *baseline* rather than as one morning's reading.
    ///
    /// The reserve scales an aggregate built from three months of running, so a single
    /// day's value is the wrong quantity: submaximal heart rate fluctuates 2-8 bpm
    /// day to day (Achten & Jeukendrup 2003; Blagrove 2017) and this athlete's series
    /// spans 45-56 bpm, which is the sawtooth on the threshold-pace chart, not fitness.
    /// The median over the trailing window rejects the single bad night that a mean
    /// would carry. Falls back to the latest reading before the window has filled.
    private func restingHR(asOf date: Date) -> Double? {
        guard let entries = byKey["resting_hr"] else { return nil }
        let cutoff = date.addingTimeInterval(-Self.restingHRBaselineDays * 86_400)
        let window = entries.filter { $0.date > cutoff && $0.date <= date }.map(\.value).sorted()
        guard !window.isEmpty else { return value("resting_hr", asOf: date) }
        let mid = window.count / 2
        return window.count.isMultiple(of: 2) ? (window[mid - 1] + window[mid]) / 2 : window[mid]
    }

    private func isManual(_ key: String, asOf date: Date) -> Bool {
        entry(key, asOf: date)?.rank == Self.manualRank
    }

    /// A hand-entered reading is the athlete correcting the record, so it stands over an
    /// estimate until that estimate rests on evidence newer than it: a correction entered
    /// today holds, and a test ridden after an old entry still moves the value on. An
    /// estimate with no evidence of its own (`nil`) never displaces one.
    private func manualStands(_ key: String, asOf date: Date, over evidence: Date?) -> Bool {
        guard let e = entry(key, asOf: date), e.rank == Self.manualRank else { return false }
        return evidence.map { e.date >= $0 } ?? true
    }

    /// HRmax and the resting-HR baseline in force on `date`. Resting HR is a hard input,
    /// not a defaulted one: without it the reserve the reconstructions scale by does not
    /// exist.
    private func heartRange(on date: Date) -> (max: Double, rest: Double)? {
        guard let hrMax = hrMax(on: date), let hrRest = restingHR(asOf: date), hrRest > 0
        else { return nil }
        return (hrMax, hrRest)
    }

    /// HRmax on `date`: the reading in force, through the decline since it was taken.
    private func hrMax(on date: Date) -> Double? {
        guard let hrMax = entry("max_hr", asOf: date), hrMax.value > 0 else { return nil }
        return VO2maxEstimate.hrMax(hrMax.value, measured: hrMax.date, on: date)
    }

    private func mass(on date: Date) -> Double? {
        value("weight_kg", asOf: date).flatMap { $0 > 0 ? $0 : nil }
    }

    /// A ride peaking above the athlete's own maximum has a misreading sensor, and an HR
    /// wrong in either direction moves the reserve, so its heart rate is dropped whole;
    /// its watts still prove floors.
    private func buildCycling(sessionDates: [Date]) -> Cycling? {
        let rides = evidence.compactMap { o -> VO2maxEstimate.Ride? in
            guard o.family == .bike, !o.submaxProfile.isEmpty,
                  let hr = heartRange(on: o.date), o.peakHR <= hr.max,
                  let mass = mass(on: o.date) else { return nil }
            return .init(id: o.id, date: o.date, profile: o.submaxProfile,
                         hrMax: hr.max, hrRest: hr.rest, massKg: mass)
        }
        guard let track = VO2maxEstimate.track(rides: rides, sessions: sessionDates) else { return nil }
        return Cycling(track: track,
                       floors: evidence.filter { !$0.wPrimeFloors.isEmpty }
                           .map { .init(date: $0.date, floors: $0.wPrimeFloors) })
    }

    /// The aerobic CP (W) and its log sd on `date` — the prior `CriticalPowerEstimate` reads.
    private func aerobicCP(_ date: Date) -> (cp: Double, logSD: Double)? {
        aerobicCP(cycling?.track.state(at: date), on: date)
    }

    private func aerobicCP(_ state: (log: Double, sd: Double)?, on date: Date) -> (cp: Double, logSD: Double)? {
        guard let state, let mass = mass(on: date) else { return nil }
        return (CriticalPowerEstimate.wattsPerAbsoluteVO2 * mass * exp(state.log), state.sd)
    }

    /// Runs only: a triathlon or brick leg carries a `ZoneMetric.pace` stream like any run,
    /// but after hours of prior work heart rate no longer tracks the metabolic cost, so
    /// `MAS = v / %HRR` reads high — one race leg moved a real athlete's peak 12 s/km. A run
    /// peaking above the athlete's own maximum has a misreading sensor and is dropped.
    private func buildRunning(sessionDates: [Date]) -> VO2maxEstimate.SmoothedTrack? {
        let runs = evidence.compactMap { o -> LTPaceEstimate.Run? in
            guard o.family == .run, !o.paceProfile.isEmpty,
                  let hr = heartRange(on: o.date), o.peakHR <= hr.max else { return nil }
            return .init(id: o.id, date: o.date, profile: o.paceProfile, hrMax: hr.max, hrRest: hr.rest)
        }
        return LTPaceEstimate.track(runs: runs, sessions: sessionDates).map { .init($0, through: .now) }
    }

    /// The gate's sport — runs on heart rate, rides on power — every session against the
    /// HRmax of its own date. One whose heart rate peaked above that maximum has a
    /// misreading sensor: it stays a date the series walks, but carries no heart rate.
    private func buildLTHR(_ gate: LTHREstimate.Gate) -> LTHREstimate.Track {
        let family: SportFamily = gate == .heartRate ? .run : .bike
        let efforts = evidence.compactMap { o -> LTHREstimate.Effort? in
            guard o.family == family, let hrMax = hrMax(on: o.date) else { return nil }
            let trusted = o.peakHR <= hrMax
            switch gate {
            case .heartRate:
                return .init(id: o.id, date: o.date, steadyHR: trusted ? o.steadyHR20 : 0, hrMax: hrMax)
            case .power:
                let best = o.submaxProfile[LTHREstimate.windowSeconds]
                return .init(id: o.id, date: o.date, steadyHR: trusted ? best?.hr ?? 0 : 0, watts: best?.watts,
                             hrMax: hrMax)
            }
        }
        return LTHREstimate.Track(efforts: efforts, gate: gate)
    }

    /// The metric snapshot as it stood on `date`, assembled for the TSS engine.
    /// Pass `.distantFuture` to get the latest value of every metric.
    ///
    /// `resolving` narrows which estimates actually run; nil runs every one that is
    /// switched on, which is what the TSS engine needs. `estimatedSeries` passes a
    /// single key's dependencies instead — it evaluates this per date, and running the
    /// other three estimates on each of them was half the cost of drawing the charts.
    func snapshot(asOf date: Date, resolving: Set<String>? = nil) -> PerformanceSnapshot {
        func wanted(_ key: String) -> Bool { resolving?.contains(key) ?? true }
        var snap = PerformanceSnapshot()
        snap.cyclingFTP = value("cycling_ftp", asOf: date).map { Int($0.rounded()) }
        snap.runningFTP = value("running_ftp", asOf: date).map { Int($0.rounded()) }
        // CSS / LT thresholds are stored as raw speed (m/s); convert to the
        // pace-seconds the snapshot (and the TSS engine) consume.
        if let s = value("swim_css_speed", asOf: date), s > 0 { snap.cssPaceSeconds = 100.0 / s }
        snap.lactateThrHR = value("lactate_threshold_hr", asOf: date).map { Int($0.rounded()) }
        snap.cyclingLactateThrHR = value("lactate_threshold_hr_cycling", asOf: date).map { Int($0.rounded()) }
        snap.maxHR = value("max_hr", asOf: date).map { Int($0.rounded()) }
        if let s = value("lactate_threshold_speed", asOf: date), s > 0 { snap.lactateThrPaceSeconds = 1000.0 / s }
        snap.vo2maxRunning = value("vo2max_running", asOf: date)
        snap.vo2maxCycling = value("vo2max_cycling", asOf: date)
        snap.weightKg = value("weight_kg", asOf: date)
        snap.criticalPower = value("critical_power", asOf: date)
        snap.wPrimeKJ = value("w_prime", asOf: date)
        // `.distantFuture` asks for the latest value, so every observation window has to
        // hang off today — not off a window ending in the year 4000.
        let anchor = min(date, .now)
        snap.restingHR = restingHR(asOf: anchor)
        snap.hrZones = hrZones

        if estimateVO2maxFromRides, wanted("vo2max_cycling"), let track = cycling?.track,
           let state = track.state(at: anchor),
           !manualStands("vo2max_cycling", asOf: date, over: track.lastObservation(at: anchor)) {
            snap.vo2maxCycling = exp(state.log)
            snap.vo2maxCyclingIsEstimated = true
            snap.vo2maxCyclingConfidence = track.confidence(at: anchor)
        }
        // CP, W′ and FTP are one posterior. Opting in *replaces* the synced source's FTP:
        // the reason to enable it is that the watch's own number is absent or stale. A
        // manual reading stands until newer rides (`manualStands`); the source FTP still
        // stands when the estimate cannot be computed — a nil threshold silently drops TL
        // scoring. The evidence is checked first, so a posterior no key needs is not paid for.
        let cyclingEvidence = cycling?.lastEvidence(anchor)
        let wantsCP = estimateCPFromRides && wanted("critical_power")
            && !manualStands("critical_power", asOf: date, over: cyclingEvidence)
        let wantsWPrime = estimateCPFromRides && wanted("w_prime")
            && !manualStands("w_prime", asOf: date, over: cyclingEvidence)
        let wantsFTP = estimateFTPFromCP && wanted("cycling_ftp")
            && !manualStands("cycling_ftp", asOf: date, over: cyclingEvidence)
        if wantsCP || wantsWPrime || wantsFTP, let cycling,
           let est = CriticalPowerEstimate.estimate(asOf: anchor, rides: cycling.floors, aerobic: aerobicCP) {
            let confidence = cycling.track.confidence(at: anchor)
            // Without a single ride's floor the priors alone answered — W′ is the
            // population's — and that must not read as "backed by recent efforts".
            let cpConfidence = est.ridesWithFloors > 0 ? confidence : .rough
            if wantsCP {
                snap.criticalPower = est.cp
                snap.criticalPowerRange = est.cpRange
                snap.criticalPowerIsEstimated = true
                snap.criticalPowerConfidence = cpConfidence
            }
            if wantsWPrime {
                snap.wPrimeKJ = est.wPrimeKJ
                snap.wPrimeRange = est.wPrimeRange
                snap.wPrimeIsEstimated = true
                snap.criticalPowerConfidence = cpConfidence
            }
            if wantsFTP {
                snap.cyclingFTP = Int(CriticalPowerEstimate.ftp(cp: est.cp).rounded())
                snap.cyclingFTPIsEstimated = true
                snap.cyclingFTPConfidence = confidence
            }
        }
        // Running LTHR specifically. Cycling LTHR runs 5-10 bpm lower in the same
        // athlete, so one pooled value would read a ride as a run — and this is the
        // value Garmin publishes and the HR zones are drawn against.
        if wanted("lactate_threshold_hr"), let hrMax = hrMax(on: anchor),
           let est = runLTHR?.estimate(hrMax: hrMax, asOf: anchor),
           !manualStands("lactate_threshold_hr", asOf: date, over: est.evidenceDate) {
            snap.lactateThrHR = Int(est.bpm.rounded())
            snap.lactateThrHRIsEstimated = true
            snap.lactateThrHRConfidence = est.confidence
        }
        // Cycling LTHR, from the power-gated rides. The gate is on watts and not on heart
        // rate because on a power sport the intensity is *measured*: one ride at 57 % of
        // this athlete's test power but 9 bpm higher heart rate had set his threshold
        // 11 bpm high under a heart-rate gate, having cleared every artifact filter.
        //
        // `.rough` is refused rather than published: with no qualifying ride the
        // population fraction (0.85 × HRmax) buried both reference athletes' measured
        // cycling values, and `thresholdHR(for:)` falling through to the athlete's own
        // running LTHR is the better answer than a constant.
        if wanted("lactate_threshold_hr_cycling"), let hrMax = hrMax(on: anchor),
           let est = bikeLTHR?.estimate(hrMax: hrMax, asOf: anchor), est.confidence != .rough,
           !manualStands("lactate_threshold_hr_cycling", asOf: date, over: est.evidenceDate) {
            snap.cyclingLactateThrHR = Int(est.bpm.rounded())
            snap.cyclingLactateThrHRIsEstimated = true
            snap.cyclingLactateThrHRConfidence = est.confidence
        }
        // One reconstruction, two thresholds: MAS is LT pace in one unit and running
        // VO2max in another, so it is resolved once here and read by both opt-ins.
        let runEvidence = running?.track.lastObservation(at: anchor)
        let wantsPace = estimateLTPaceFromRuns && wanted("lactate_threshold_speed")
            && !manualStands("lactate_threshold_speed", asOf: date, over: runEvidence)
        let wantsVO2 = estimateRunningVO2maxFromRuns && wanted("vo2max_running")
            && !manualStands("vo2max_running", asOf: date, over: runEvidence)
        if wantsPace || wantsVO2, let running, let state = running.state(at: anchor) {
            let mas = exp(state.log), confidence = running.track.confidence(at: anchor)
            snap.ltPaceFractionUsed = ltPaceFraction
            if wantsPace, let fraction = ltPaceFraction,
               let speed = LTPaceEstimate.ltSpeed(mas: mas, fractionOfMAS: fraction) {
                snap.lactateThrPaceSeconds = 1000.0 / speed
                snap.lactateThrPaceIsEstimated = true
                snap.lactateThrPaceConfidence = confidence
            }
            if wantsVO2, let vo2 = VO2maxEstimate.running(mas: mas) {
                snap.vo2maxRunning = vo2
                snap.vo2maxRunningIsEstimated = true
                snap.vo2maxRunningConfidence = confidence
            }
        }
        snap.handEnteredKeys = Set((Self.estimatedKeys + ["running_ftp", "swim_css_speed", "max_hr", "weight_kg"])
            .filter { wanted($0) && isManual($0, asOf: date) })
        return snap
    }

    /// The thresholds an opt-in can resolve from an estimate instead of a stored
    /// reading. Nothing writes those estimates to the metric series, so their
    /// progression only exists by re-resolution — a reader of the series asks for it
    /// through `estimatedSeries`.
    static let estimatedKeys = ["vo2max_cycling", "cycling_ftp", "critical_power", "w_prime",
                                "lactate_threshold_hr",
                                "lactate_threshold_hr_cycling", "lactate_threshold_speed",
                                "vo2max_running"]

    /// One estimated threshold's resolved progression: `snapshot(asOf:)` evaluated on
    /// every date the value can move — the estimate's inputs, the metric's own readings
    /// (a manual one stands until newer evidence), and for LTHR both the day a sustained
    /// effort was recorded and the day it ages out of the observation window. Only
    /// change dates are kept, plus a final point at today so the series runs to the
    /// value in force now. Empty when the athlete hasn't opted in — the stored series
    /// stands then.
    func estimatedSeries(_ key: String) -> [MetricPoint] { estimatedSeries([key])[key] ?? [] }

    /// Several keys' series off one pass: the dates of all of them, each date resolved
    /// once and only for these keys. CP, W′ and FTP are one posterior per date
    /// (`seriesFamily`), the one expensive estimate, so resolving them apart would pay for
    /// it three times.
    ///
    /// `latestOnly` resolves just the final point — the value in force now, for a card
    /// that shows it before the series behind it has been resolved.
    func estimatedSeries(_ keys: [String], latestOnly: Bool = false) -> [String: [MetricPoint]] {
        var perKey: [String: Set<Date>] = [:]
        for key in keys { perKey[key] = seriesDates(key) }
        let resolving = Set(perKey.keys)
        let now = Date()
        var out: [String: [MetricPoint]] = [:]
        for date in (latestOnly ? [] : Set(perKey.values.joined()).filter({ $0 < now }).sorted()) + [now] {
            let snap = snapshot(asOf: date, resolving: resolving)
            for key in perKey.keys {
                guard var point = Self.point(key, snap, date) else { continue }
                point.isStandIn = !point.isEstimated && !isManual(key, asOf: date)
                if date < now, let last = out[key]?.last, last.value == point.value,
                   last.isEstimated == point.isEstimated,
                   last.isProvisional == point.isProvisional { continue }
                out[key, default: []].append(point)
            }
        }
        return out
    }

    /// Every metric the resolver reads — the only series the store fetches for it, so a
    /// key missing here resolves to nil.
    static let readKeys = estimatedKeys + ["running_ftp", "swim_css_speed", "max_hr", "weight_kg", "resting_hr"]

    /// Every estimated key resolved together with `key` — the posterior it shares.
    static func seriesFamily(of key: String) -> [String] {
        cpPosteriorKeys.contains(key) ? cpPosteriorKeys : [key]
    }

    static let cpPosteriorKeys = ["critical_power", "w_prime", "cycling_ftp"]

    /// The estimates scoring an activity reads. The cycling ones only matter to a ride or
    /// a multisport session (its legs include one); everything else skips the posterior.
    static func scoringKeys(sport: String, multisport: Bool) -> Set<String>? {
        multisport || SportFamily(sportKey: sport) == .bike
            ? nil : Set(estimatedKeys).subtracting(cpPosteriorKeys + ["vo2max_cycling"])
    }

    /// The dates `key` can move on, nil when the athlete has not opted in.
    private func seriesDates(_ key: String) -> Set<Date>? {
        var dates: Set<Date>
        switch key {
        case "vo2max_cycling", "cycling_ftp", "critical_power", "w_prime":
            guard key == "vo2max_cycling" ? estimateVO2maxFromRides
                : key == "cycling_ftp" ? estimateFTPFromCP : estimateCPFromRides else { return nil }
            // Every ride moves the filter or the floors, and between rides the level still
            // detrains and floors age out — so a weekly grid on top of the rides.
            dates = readingDates([key])
            let rides = evidence.filter {
                $0.family == .bike && (!$0.submaxProfile.isEmpty || !$0.wPrimeFloors.isEmpty)
            }.map(\.date)
            dates.formUnion(rides)
            if let first = rides.first {
                dates.formUnion(stride(from: first, to: Date(), by: 7 * 86_400))
            }
        case "lactate_threshold_hr", "lactate_threshold_hr_cycling":
            guard let track = key == "lactate_threshold_hr" ? runLTHR : bikeLTHR else { return nil }
            dates = readingDates(["max_hr", key]).union(track.changeDates)
        case "lactate_threshold_speed", "vo2max_running":
            guard key == "vo2max_running" ? estimateRunningVO2maxFromRuns
                                          : estimateLTPaceFromRuns else { return nil }
            // As for rides: every run moves the filter, and between runs it still detrains.
            dates = readingDates([key])
            let runs = evidence.filter { $0.family == .run && !$0.paceProfile.isEmpty }.map(\.date)
            dates.formUnion(runs)
            if let first = runs.first {
                dates.formUnion(stride(from: first, to: Date(), by: 7 * 86_400))
            }
        default:
            return nil
        }
        return dates
    }

    /// One key's point on `date` from the snapshot resolved there, nil when it has no value.
    private static func point(_ key: String, _ snap: PerformanceSnapshot, _ date: Date) -> MetricPoint? {
        // The series is stored in the metric's own unit, so LT pace goes back to the m/s
        // the `*_speed` key holds. Only an estimate carries a confidence — a stored
        // reading is a measurement.
        let (value, isEstimated, confidence): (Double?, Bool, EstimateConfidence) = switch key {
        case "vo2max_cycling":
            (snap.vo2maxCycling, snap.vo2maxCyclingIsEstimated, snap.vo2maxCyclingConfidence)
        case "cycling_ftp":
            (snap.cyclingFTP.map(Double.init), snap.cyclingFTPIsEstimated, snap.cyclingFTPConfidence)
        case "critical_power":
            (snap.criticalPower, snap.criticalPowerIsEstimated, snap.criticalPowerConfidence)
        case "w_prime":
            (snap.wPrimeKJ, snap.wPrimeIsEstimated, snap.criticalPowerConfidence)
        case "lactate_threshold_hr":
            (snap.lactateThrHR.map(Double.init), snap.lactateThrHRIsEstimated, snap.lactateThrHRConfidence)
        case "lactate_threshold_hr_cycling":
            (snap.cyclingLactateThrHR.map(Double.init), snap.cyclingLactateThrHRIsEstimated,
             snap.cyclingLactateThrHRConfidence)
        case "vo2max_running":
            (snap.vo2maxRunning, snap.vo2maxRunningIsEstimated, snap.vo2maxRunningConfidence)
        default:
            (snap.lactateThrPaceSeconds.map { 1000.0 / $0 }, snap.lactateThrPaceIsEstimated,
             snap.lactateThrPaceConfidence)
        }
        return value.map {
            MetricPoint(date: date, value: $0, isEstimated: isEstimated, confidence: isEstimated ? confidence : nil)
        }
    }

    /// One marker on `date` as `MarkerMilestone` compares it.
    func markerReading(_ key: String, asOf date: Date) -> MarkerReading? {
        if Self.estimatedKeys.contains(key) {
            let snap = snapshot(asOf: date, resolving: [key])
            if let point = Self.point(key, snap, date), point.isEstimated {
                return MarkerReading(value: point.value, basis: .estimate(maxHR: snap.maxHR),
                                     isSettled: point.confidence == .anchored,
                                     massKg: Self.cpPosteriorKeys.contains(key) ? snap.weightKg : nil)
            }
        }
        return entry(key, asOf: date).map {
            MarkerReading(value: $0.value, basis: $0.rank == Self.manualRank ? .manual : .synced(rank: $0.rank))
        }
    }

    // MARK: What each workout did

    /// Every workout that moved one of `keys`, ascending by date — or only `activityID`'s
    /// moves, or those after `since`. Each is read off the estimator itself: the filter's update for VO2max and LT
    /// pace, the posterior with and without the ride for CP, W′ and FTP, the pool with and
    /// without the effort for LTHR. Two workouts of one day count one after the other.
    ///
    /// The run markers are shown smoothed (`VO2maxEstimate.SmoothedTrack`), so their curve
    /// takes a move in over the days after it.
    ///
    /// CP, W′ and FTP cost two posteriors per ride — ask for them together
    /// (`seriesFamily`) and off the main actor.
    func moves(_ keys: [String], of activityID: String? = nil, since start: Date = .distantPast) -> [String: [MarkerMove]] {
        var out: [String: [MarkerMove]] = [:]
        /// `since` and `evidence` are the newest evidence without and with the workout,
        /// which a hand-entered value is weighed against.
        func add(_ key: String, _ id: String, _ date: Date, before: Double?, since: Date?,
                 after: Double?, evidence: Date?) {
            guard let after, activityID == nil || id == activityID, date > start,
                  !manualStands(key, asOf: date, over: evidence) else { return }
            let before = manualStands(key, asOf: date, over: since) ? nil : before
            guard before != after else { return }
            out[key, default: []].append(.init(activityID: id, date: date, before: before, after: after))
        }
        func addUpdates(_ key: String, _ track: VO2maxEstimate.Track?, _ family: SportFamily,
                        value: (Double) -> Double?) {
            guard let track else { return }
            let index = Dictionary(zip(track.ids, track.ids.indices)) { $1 }
            var previous: Date?
            for o in evidence where o.family == family {
                guard let i = index[o.id] else { continue }
                let update = track.update(i)
                add(key, o.id, o.date, before: update.before.flatMap { value(exp($0.log)) }, since: previous,
                    after: update.after.flatMap { value(exp($0.log)) }, evidence: o.date)
                previous = o.date
            }
        }

        if estimateVO2maxFromRides, keys.contains("vo2max_cycling") {
            addUpdates("vo2max_cycling", cycling?.track, .bike) { $0 }
        }
        if estimateRunningVO2maxFromRuns, keys.contains("vo2max_running") {
            addUpdates("vo2max_running", running?.track, .run, value: VO2maxEstimate.running)
        }
        if estimateLTPaceFromRuns, keys.contains("lactate_threshold_speed"), let ltPaceFraction {
            // Off the published 1 s/km grid, on which most moves would round away.
            addUpdates("lactate_threshold_speed", running?.track, .run) { $0 * ltPaceFraction }
        }
        for (key, track) in [("lactate_threshold_hr", runLTHR), ("lactate_threshold_hr_cycling", bikeLTHR)]
        where keys.contains(key) {
            for (effort, before, after) in track?.updates() ?? [] {
                // `.rough` is the population fraction, which no effort produced.
                let before = before?.confidence == .rough ? nil : before
                let after = after?.confidence == .rough ? nil : after
                add(key, effort.id, effort.date, before: before?.bpm, since: before?.evidenceDate,
                    after: after?.bpm, evidence: after?.evidenceDate)
            }
        }
        addCriticalPowerMoves(keys, of: activityID, since: start, add)
        return out
    }

    /// CP, W′ and FTP: a ride enters the posterior twice, through the VO2max filter (the
    /// aerobic prior) and through its W′ floors, and is taken out of both.
    private func addCriticalPowerMoves(
        _ keys: [String], of activityID: String?, since start: Date,
        _ add: (String, String, Date, Double?, Date?, Double?, Date?) -> Void
    ) {
        let wantsCP = estimateCPFromRides && keys.contains("critical_power")
        let wantsWPrime = estimateCPFromRides && keys.contains("w_prime")
        let wantsFTP = estimateFTPFromCP && keys.contains("cycling_ftp")
        guard wantsCP || wantsWPrime || wantsFTP, let cycling else { return }
        let index = Dictionary(zip(cycling.track.ids, cycling.track.ids.indices)) { $1 }
        var floors = 0
        var previous: Date?
        for o in evidence {
            let proven = floors
            if !o.wPrimeFloors.isEmpty { floors += 1 }
            let observation = index[o.id]
            guard floors > proven || observation != nil else { continue }
            defer { previous = o.date }
            guard activityID == nil || o.id == activityID, o.date > start else { continue }

            func posterior(_ level: (log: Double, sd: Double)?, floors: Int) -> CriticalPowerEstimate.Estimate? {
                CriticalPowerEstimate.estimate(asOf: o.date, rides: Array(cycling.floors.prefix(floors))) {
                    $0 == o.date ? aerobicCP(level, on: $0) : aerobicCP($0)
                }
            }
            // A ride the filter could not read moves the posterior through its floors alone.
            let state = cycling.track.state(at: o.date)
            let level = observation.map(cycling.track.update) ?? (before: state, after: state)
            guard let after = posterior(level.after, floors: floors) else { continue }
            let before = posterior(level.before, floors: proven)
            if wantsCP {
                add("critical_power", o.id, o.date, before?.cp, previous, after.cp, o.date)
            }
            if wantsFTP {
                add("cycling_ftp", o.id, o.date, before.map { CriticalPowerEstimate.ftp(cp: $0.cp) }, previous,
                    CriticalPowerEstimate.ftp(cp: after.cp), o.date)
            }
            // Without any floor W′ is the population's, which no ride produced.
            if wantsWPrime, after.ridesWithFloors > 0 {
                add("w_prime", o.id, o.date, before.flatMap { $0.ridesWithFloors > 0 ? $0.wPrimeKJ : nil }, previous,
                    after.wPrimeKJ, o.date)
            }
        }
    }

    /// Every date on which one of `keys` has a stored reading.
    private func readingDates(_ keys: [String]) -> Set<Date> {
        Set(keys.flatMap { byKey[$0]?.map(\.date) ?? [] })
    }
}

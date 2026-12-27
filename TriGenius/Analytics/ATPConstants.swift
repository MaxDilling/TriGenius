import Foundation

// MARK: - ATP periods + tuning constants
//
// The SINGLE source of every ATP shape constant — no magic numbers in the engine.
// These are *initial* values, meant to be fit against a corpus of TrainingPeaks
// example plans in `ref/atp_lab/` and then hand-ported back here.
// Tuning the season shape = editing this file, nothing else.

/// Periodization blocks, ordered base → race. `transition` is the post-event /
/// "Not-Set" recovery tail.
enum ATPPeriod: String, Codable, Sendable, CaseIterable {
    case base1, base2, base3, build1, build2, peak, race, transition

    var label: String {
        switch self {
        case .base1: "Base 1"; case .base2: "Base 2"; case .base3: "Base 3"
        case .build1: "Build 1"; case .build2: "Build 2"; case .peak: "Peak"
        case .race: "Race"; case .transition: "Transition"
        }
    }

    /// The blocks that carry a periodic recovery week at their end (peak/race/
    /// transition don't — they're taper/rest already).
    var isBaseOrBuild: Bool {
        switch self {
        case .base1, .base2, .base3, .build1, .build2: true
        default: false
        }
    }
}

enum ATPConstants {

    // MARK: Periodization layout

    /// Fixed length (weeks) of the race-proximal blocks. Base/build blocks are NOT
    /// here — they're `recoveryCycle` weeks long (see `ladderWeeks`) so each ends on a
    /// recovery week and the block length follows the athlete's recovery cadence.
    static let fixedBlockWeeks: [ATPPeriod: Int] = [.peak: 2, .race: 1]

    /// Length (weeks) of a ladder block, consumed backward from an A event. Base/build
    /// span one full recovery cycle (the last week is the recovery week); peak/race are
    /// fixed. Surplus season weeks extend Base 1 (the foundation stretches, with a
    /// recovery week every cycle); a short run-in drops base blocks first, keeping the
    /// race-proximal taper intact.
    static func ladderWeeks(_ p: ATPPeriod, recoveryCycle: Int) -> Int {
        p.isBaseOrBuild ? max(2, recoveryCycle) : (fixedBlockWeeks[p] ?? 1)
    }

    /// Ladder consumed backward from each A event (race-proximal first).
    static let ladder: [ATPPeriod] = [.race, .peak, .build2, .build1, .base3, .base2, .base1]

    /// Recovery weeks after an A event before the next block begins.
    static let transitionWeeks = 1

    /// Weeks of detraining tail the CTL curves run past the last event ("Not-Set"
    /// decay) — drawn beyond the last plan bar so the post-event drop is visible.
    static let chartTailWeeks = 5

    /// Taper length (weeks ending at the event) by priority. C events never taper.
    static func taperWeeks(_ p: ATPEventPriority) -> Int {
        switch p { case .a: 2; case .b: 1; case .c: 0 }
    }

    // MARK: Weekly-load shape

    /// Base/build load rises by this factor per active load week within a segment
    /// (progressive overload). The plan *level* is solved on top of this shape, so a
    /// steeper value only back-loads the segment more — it never violates the target.
    static let loadProgression = 1.05

    /// Coefficient for the naturally-light periods (peak/race/transition) — base/build
    /// load comes from `loadProgression`, not from here. The race week's share is its training
    /// before the race; the race's expected load comes on top (`ATPEngine.raceWeeks`).
    static let periodLoad: [ATPPeriod: Double] = [.peak: 0.80, .race: 0.40, .transition: 0.20]
    /// Recovery week load relative to its block level (a real down-week every cycle).
    static let recoveryLoadFactor = 0.60
    /// Taper week load relative to its block level — peak/race already carry their own dip.
    static let taperLoadFactor = 0.70

    /// Hard bounds on a week's TSS, as fractions of the weekly average. The easiest
    /// floor doesn't apply to race/transition weeks — those stay naturally light.
    static let easiestFraction = 0.60
    static let hardestFraction = 1.45

    // MARK: Starting-CTL estimate (Appendix A)

    /// Estimated CTL per weekly training hour, by athlete type (TP "Estimate
    /// Starting Fitness"). Seeds `startingCTL` when there isn't enough history.
    static let startingCTLPerHour: [String: Double] = [
        "cyclist": 7, "triathlete": 8, "runner": 9,
    ]

    // MARK: Suggested volume (Appendix B)

    /// TP "Suggested Weekly TSS and Target CTL" per event type — pre-fills the wizard.
    /// `weeklyTSS` low…high, `targetCTL` low…high. (Weekly-TSS ÷ 7 ≈ Target CTL.)
    /// The figures are endurance, so a plan with strength needs its share on top; one for
    /// strength alone has none.
    static func suggestedVolume(for type: ATPEventType, strengthShare: Double) -> (weeklyTSS: ClosedRange<Double>, targetCTL: ClosedRange<Double>)? {
        guard strengthShare < 1 else { return nil }
        let endurance = enduranceVolume(for: type), scale = StrengthInPlan.scale(share: strengthShare)
        return (scale(endurance.weeklyTSS.lowerBound)...scale(endurance.weeklyTSS.upperBound),
                scale(endurance.targetCTL.lowerBound)...scale(endurance.targetCTL.upperBound))
    }

    private static func enduranceVolume(for type: ATPEventType) -> (weeklyTSS: ClosedRange<Double>, targetCTL: ClosedRange<Double>) {
        switch type {
        // Triathlon
        case .triSprint:   return (290...740,  40...105)
        case .triOlympic:  return (390...880,  55...125)
        case .triHalf:     return (490...980,  70...140)
        case .triFull:     return (590...1470, 85...210)
        // Cycling
        case .roadRace:    return (290...1230, 40...175)
        case .century:     return (290...740,  40...105)
        case .gravelFondo: return (490...1230, 70...175)
        case .mtbXCO:      return (290...980,  40...140)
        case .mtbMarathon: return (390...1230, 55...175)
        case .mtbUltra:    return (390...1230, 55...175)
        // Running
        case .run5k10k:      return (220...820,  35...135)
        case .halfMarathon:  return (330...990,  55...160)
        case .marathon:      return (440...990,  70...160)
        case .ultra:         return (550...1100, 90...180)
        // Other (by "A" race duration)
        case .otherUpTo3h: return (290...880,  40...125)
        case .other3to8h:  return (390...1080, 55...155)
        case .other8hPlus: return (490...1230, 70...175)
        }
    }
}

import Foundation

// MARK: - Strength joining an existing season plan
//
// A plan made before strength had a share holds endurance numbers. Strength then joins it
// once, when the athlete says so: with a proposed share, and with the plan's own numbers
// raised by what strength adds, so that endurance keeps the load it had.

nonisolated enum StrengthInPlan {

    static let step = 0.05
    /// The history the proposal is read from.
    static let proposalDays = 56

    /// The shares to choose from: every sport keeps at least one step.
    static func range(enduranceSports: Int) -> ClosedRange<Double> {
        step...max(step, 1 - step * Double(enduranceSports))
    }

    /// Strength's part of all points in `load`, in steps; what a new athlete starts with
    /// when there is no load to read it from.
    static func proposedShare(_ load: [DailyLoad], enduranceSports: Int) -> Double {
        let strength = load.reduce(0) { $0 + $1.load.strength }, total = load.reduce(0) { $0 + $1.load.total }
        guard total > 0 else { return WeeklyStructure.startStrengthShare }
        let range = range(enduranceSports: enduranceSports)
        return min(max((strength / total / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// Raises one of the plan's numbers, in whole points. A plan for strength alone keeps
    /// its numbers: there is no endurance part to hold.
    static func scale(share: Double) -> (Double) -> Double {
        share > 0 && share < 1 ? { ($0 / (1 - share)).rounded() } : { $0 }
    }

    /// The plan's ramp limit raised the same way, but up to the next whole point: rounded
    /// down, it would flag weeks that kept to it before.
    static func rampLimit(_ limit: Double, share: Double) -> Double {
        share > 0 && share < 1 ? (limit / (1 - share) - 1e-9).rounded(.up) : limit
    }
}

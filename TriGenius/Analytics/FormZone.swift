import Foundation

/// What a Form (TSB) value means. Coaching rules of thumb, not hard science; the tile, the
/// insight, the coach's signals and the week planner all read these bounds.
nonisolated enum FormZone: CaseIterable {
    case overreaching, building, grey, fresh, veryFresh

    init(tsb: Double) {
        self = switch tsb {
        case ...(-30): .overreaching
        case ..<(-10): .building
        case ..<5: .grey
        case ..<20: .fresh
        default: .veryFresh
        }
    }

    /// Below this Fitness a very fresh Form points to detraining, not to a taper.
    static let detrainedCTL = 20.0

    var label: String {
        switch self {
        case .overreaching: "Overreaching"
        case .building: "Optimal training"
        case .grey: "Grey zone"
        case .fresh: "Fresh"
        case .veryFresh: "Very fresh"
        }
    }
}

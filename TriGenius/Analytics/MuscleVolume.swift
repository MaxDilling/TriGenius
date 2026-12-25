import Foundation

// MARK: - Muscle volume
//
// The week's hard sets (`StrengthPoints.hardSets`) per muscle, against the athlete's own
// average of the four weeks before. Garmin's 17 muscles, finer than the 13 tissue groups:
// this is volume, not recovery. A set counts whole for each primary muscle and half for
// each secondary one.
//
// Push and pull count whole sets by their primary muscles. Chest or triceps make a set a
// push; lats, biceps or traps a pull — so a face pull or a reverse fly, which Garmin gives
// shoulders and traps, is a pull. Shoulders alone are a push unless the trunk or legs work
// as hard (a dead bug). A set of both kinds is neither.

nonisolated struct MuscleVolume: Equatable, Sendable {
    nonisolated struct Row: Equatable, Identifiable, Sendable {
        let muscle: GarminMuscle
        /// Hard sets this week so far, and a week's mean of the four before.
        var sets = 0.0
        var average = 0.0
        var id: GarminMuscle { muscle }
    }

    nonisolated struct Balance: Equatable, Sendable {
        var push = 0.0
        var pull = 0.0
        var isEmpty: Bool { push + pull == 0 }
    }

    /// All 17 muscles, the most trained first.
    var rows: [Row]
    var balance = Balance()
    var averageBalance = Balance()
    /// This week's hard sets of no known muscle, missing from `rows`.
    var unassignedSets = 0

    static let averageWeeks = 4

    /// The start of the first week `init` reads.
    static func start(today: Date) -> Date {
        let week = TrainingVolume.weekStart(of: today)
        return Calendar.current.date(byAdding: .weekOfYear, value: -averageWeeks, to: week) ?? week
    }

    /// Nil when the five weeks hold no hard set.
    init?(sessions: [(date: Date, sets: [StrengthSets.SetRow])], today: Date = Date()) {
        let start = Self.start(today: today), week = TrainingVolume.weekStart(of: today)
        var rows = Dictionary(uniqueKeysWithValues: GarminMuscle.allCases.map { ($0, Row(muscle: $0)) })
        var isEmpty = true
        for session in sessions where session.date >= start && session.date <= today {
            let isThisWeek = session.date >= week
            for set in StrengthPoints.hardSets(session.sets) {
                isEmpty = false
                guard let worked = set.workedMuscles, !worked.primary.isEmpty else {
                    if isThisWeek { unassignedSets += 1 }
                    continue
                }
                func add(_ muscle: GarminMuscle, _ share: Double) {
                    if isThisWeek { rows[muscle]?.sets += share } else { rows[muscle]?.average += share / Double(Self.averageWeeks) }
                }
                for muscle in worked.primary { add(muscle, 1) }
                for muscle in worked.secondary where !worked.primary.contains(muscle) { add(muscle, TissueConstants.secondaryShare) }
                guard let side = Self.side(of: worked.primary) else { continue }
                if isThisWeek { balance[keyPath: side] += 1 } else { averageBalance[keyPath: side] += 1 / Double(Self.averageWeeks) }
            }
        }
        guard !isEmpty else { return nil }
        let order = GarminMuscle.allCases
        self.rows = order.compactMap { rows[$0] }.enumerated().sorted {
            let (a, b) = (max($0.element.sets, $0.element.average), max($1.element.sets, $1.element.average))
            return a == b ? $0.offset < $1.offset : a > b
        }.map(\.element)
    }

    /// The side a set with these primary muscles counts for; nil for neither.
    static func side(of primary: [GarminMuscle]) -> WritableKeyPath<Balance, Double>? {
        let muscles = Set(primary)
        let pushes = !muscles.isDisjoint(with: [.chest, .triceps])
        let pulls = !muscles.isDisjoint(with: [.lats, .biceps])
        if pushes || pulls { return pushes == pulls ? nil : pushes ? \.push : \.pull }
        if muscles.contains(.traps) { return \.pull }
        return muscles.contains(.shoulders) && muscles.isSubset(of: [.shoulders, .forearm]) ? \.push : nil
    }
}

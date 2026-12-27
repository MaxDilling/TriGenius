import Foundation

// MARK: - Plan check: whether proposed sessions may go onto the free days
//
// The algorithm's last word on what the AI proposes for a `WeekLayout`: nothing is shown
// or written that breaks a rule here. A session's load and its hard minutes are the app's
// own numbers (`PlannedTSS`), never the AI's. Every problem names the day it is about and
// what would be right, because it goes back to the AI once.

nonisolated enum PlanCheck {

    struct Session: Equatable, Sendable {
        var date: Date
        var family: SportFamily
        var tss: Double
        var isHard: Bool
        /// Strength: ids that are not in the library or that the athlete's profile excludes.
        var refusedExercises: [String] = []
    }

    struct Problem: Equatable, Sendable {
        /// The sessions that must go if this is not fixed; empty for a problem that is
        /// no reason to leave one out.
        var days: Set<Date>
        var text: String
    }

    static let weekTolerance = 0.1
    /// A small week's tolerance: 10 % of 40 TSS is no meaningful difference.
    static let leastTolerance = 10.0

    static func problems(_ sessions: [Session], for layout: WeekLayout, sports: Set<SportFamily>, calendar: Calendar = .current) -> [Problem] {
        var problems: [Problem] = []
        func add(_ days: Set<Date>, _ text: String) { problems.append(Problem(days: days, text: text)) }
        func ymd(_ date: Date) -> String { DateFormatter.ymd.string(from: date) }
        func day(_ offset: Int, from date: Date) -> Date { calendar.date(byAdding: .day, value: offset, to: date) ?? date }
        func tss(_ value: Double) -> Int { Int(value.rounded()) }
        // Strength without a weekly goal has slots without a size, so its sets are not judged.
        func isSized(_ family: SportFamily) -> Bool { family != .strength || layout.input.countsStrength }
        func amount(_ value: Double, _ family: SportFamily) -> String {
            family == .strength ? "\(StrengthPoints.sets(value)) hard sets" : "\(tss(value)) TSS"
        }

        let open = Set(layout.slots.map(\.date))
        for (date, onDay) in Dictionary(grouping: sessions, by: \.date).sorted(by: { $0.key < $1.key }) {
            if !open.contains(date) {
                add([date], "\(ymd(date)): this day must stay as it is. Use only the days in SESSIONS TO WRITE.")
            } else if onDay.count > 1 {
                add([date], "\(ymd(date)): \(onDay.count) sessions. Write exactly one.")
            }
            for session in onDay {
                if !sports.contains(session.family) {
                    add([date], "\(ymd(date)): the athlete does not train \(session.family.coachName).")
                }
                if !session.refusedExercises.isEmpty {
                    add([date], "\(ymd(date)): not allowed: \(session.refusedExercises.joined(separator: ", ")). Use only ids from EXERCISES.")
                }
                let cap = WeekLayout.cap(session.family, layout.input.habits[session.family])
                if isSized(session.family), session.tss > cap * 1.02 {
                    add([date], "\(ymd(date)): \(amount(session.tss, session.family)) is too large a step for this athlete. At most \(session.family == .strength ? StrengthPoints.sets(cap) : tss(cap)).")
                }
            }
        }

        // Hard days: apart from each other and from every hard day that is there already.
        let hard = Dictionary(grouping: sessions.filter(\.isHard), by: \.date).mapValues { $0[0] }
        let fixedHard = Set(layout.input.fixed.filter(\.isHard).map(\.date))
        for (date, session) in hard.sorted(by: { $0.key < $1.key }) {
            let neighbours = [day(-1, from: date), day(1, from: date)]
            if let other = neighbours.first(where: { fixedHard.contains($0) || ($0 < date && hard[$0] != nil) }) {
                add([date], "\(ymd(date)): hard, but \(ymd(other)) is a hard day too. Make this one easy.")
            }
            if layout.input.loaded[date]?.contains(session.family) == true {
                add([date], "\(ymd(date)): the muscles and tendons for hard \(session.family.coachName) are not recovered yet. Make it easy.")
            }
        }

        for (monday, slots) in Dictionary(grouping: layout.slots, by: { TrainingVolume.weekStart(of: $0.date, calendar: calendar) }).sorted(by: { $0.key < $1.key }) {
            let inWeek = sessions.filter { TrainingVolume.weekStart(of: $0.date, calendar: calendar) == monday }
            let hardInWeek = inWeek.filter(\.isHard).sorted { $0.date < $1.date }
            let hardAllowed = slots.filter(\.isHard).count
            if hardInWeek.count > hardAllowed {
                add(Set(hardInWeek.dropFirst(hardAllowed).map(\.date)),
                    "Week of \(ymd(monday)): \(hardInWeek.count) hard sessions, only \(hardAllowed) allowed. Make the others easy.")
            }

            let wanted = slots.reduce(0) { $0 + $1.tss }
            let sized = inWeek.filter { isSized($0.family) }.sorted { $0.date < $1.date }
            let got = sized.reduce(0) { $0 + $1.tss }
            let tolerance = max(wanted * weekTolerance, leastTolerance)
            guard abs(got - wanted) > tolerance else { continue }
            // The session furthest above its place is the one to go.
            let above = inWeek.max { a, b in
                func excess(_ s: Session) -> Double { s.tss - (slots.first { $0.date == s.date }?.tss ?? 0) }
                return excess(a) < excess(b)
            }
            let perDay = sized.map { s in
                let slot = slots.first { $0.date == s.date }?.tss ?? 0
                return s.family == .strength ? "\(ymd(s.date)) has \(StrengthPoints.sets(s.tss)) of \(amount(slot, .strength))"
                    : "\(ymd(s.date)) has \(tss(s.tss)) of \(tss(slot))"
            }.joined(separator: ", ")
            let withSets = sized.contains { $0.family == .strength } || slots.contains { $0.sets != nil }
            add(got > wanted ? Set([above?.date].compactMap { $0 }) : [],
                "Week of \(ymd(monday)): \(tss(got)) \(withSets ? "points (1 TSS = 1 point, 1 hard set = \(Int(StrengthPoints.perHardSet)) points)" : "TSS"), it needs \(tss(wanted)). \(perDay). Make the sessions \(got > wanted ? "shorter" : "longer")\(withSets ? ", a strength session by \(got > wanted ? "fewer" : "more") sets" : "").")
        }
        return problems
    }

    /// The days whose sessions pass: those at fault left out one problem at a time, because
    /// leaving one out can settle the next.
    static func passing(_ sessions: [Session], for layout: WeekLayout, sports: Set<SportFamily>, calendar: Calendar = .current) -> Set<Date> {
        var kept = sessions
        while let days = problems(kept, for: layout, sports: sports, calendar: calendar).first(where: { !$0.days.isEmpty })?.days {
            kept.removeAll { days.contains($0.date) }
        }
        return Set(kept.map(\.date))
    }
}

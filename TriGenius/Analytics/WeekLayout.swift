import Foundation

// MARK: - Week layout: what the free days of the next 7 days should hold
//
// The algorithm's half of planning (`Coach/WeekPlanner.swift` holds the AI's): which days
// are free, how much load each week still needs, and in what kinds of session. It only
// ever reads what is planned or done; it fills free days and never proposes a change.
//
// Load: per Monday week and sport, the weekly target minus what is done and planned. The
// next week reaches past the 7 days, so its free days here only take their share of it.
//
// Sessions: as many as the athlete usually does per week, none larger than 10 % above
// their largest of the last 4 weeks, and one day of every week stays without training.
// What does not fit stays open rather than making a session bigger.
//
// Strength counts like any other sport once it has a weekly goal, sized in whole hard
// sets; until then it is as many sessions as the athlete usually does, without a load.
//
// Hard: at most two hard sessions a week, one in a lighter week, none in deep fatigue,
// never next to another hard day and never on tissue that is not clear.

nonisolated struct WeekLayout: Equatable, Sendable {

    // MARK: Input

    /// Why a day takes no session, or that it does.
    enum Day: Equatable, Sendable { case free, planned, done, over, restDay, calendar, filledBefore }

    /// A session that is there already: done, or planned.
    struct Fixed: Equatable, Sendable {
        var date: Date
        var family: SportFamily
        /// What it adds to the week, a plan the app will still lighten at its lighter size.
        var tss: Double
        var isHard = false
    }

    /// What the athlete usually does in a sport, over the last 4 weeks.
    struct Habit: Equatable, Sendable {
        var sessionsPerWeek: Double
        var largestTSS: Double
    }

    struct Input: Sendable {
        var today: Date
        var fixed: [Fixed] = []
        /// Every day of the horizon that is no plain free day.
        var closed: [Date: Day] = [:]
        /// The weekly points per sport with a goal, by the week's Monday.
        var targets: [Date: [SportFamily: Double]] = [:]
        /// Weeks the season plan makes a recovery week, and taper or race weeks.
        var recovery: Set<Date> = []
        var eased: Set<Date> = []
        var habits: [SportFamily: Habit] = [:]
        var trainsStrength = false
        /// The weekly goals count strength.
        var countsStrength = false
        /// `Calendar` weekdays, 1 = Sunday.
        var restWeekday: Int?
        var longWeekdays: [SportFamily: Int] = [:]
        /// Sports whose tissue is not clear for hard work on a day.
        var loaded: [Date: Set<SportFamily>] = [:]
        /// Form so low that nothing hard is planned.
        var isDeeplyFatigued = false
    }

    // MARK: Output

    enum Kind: String, Codable, Sendable { case easy, long, quality, strength }

    struct Slot: Equatable, Sendable, Identifiable {
        var date: Date
        var family: SportFamily
        var kind: Kind
        /// In points; 0 for strength without a weekly goal.
        var tss: Double
        var minutes: Int
        var id: Date { date }
        var isHard: Bool { kind == .quality || (family != .strength && tss >= WeekLayout.hardTSS) }
        /// Strength's size; nil for a session without one.
        var sets: Int? { family == .strength && tss > 0 ? StrengthPoints.sets(tss) : nil }
    }

    /// The horizon's days, ascending.
    let days: [(date: Date, state: Day)]
    let slots: [Slot]
    let input: Input

    static func == (a: Self, b: Self) -> Bool { a.slots == b.slots && a.days.elementsEqual(b.days, by: ==) }

    static let horizonDays = 7
    /// As much load as an hour at threshold: hard however easy it was.
    static let hardTSS = 100.0
    /// Hard work from which a session is a hard one.
    static let hardSeconds = 480.0
    static let largestShare = 1.1
    static let mostTrainingDays = 6
    /// Load too small to plan a session for.
    static let leastTSS = 15.0
    /// Below this a sport's load is not split any further.
    static let leastHours = 0.5
    /// A long session against the sport's others, and so the largest part of a week one
    /// session may be: what the week has missed is not made up on its last days.
    static let longShare = 1.6

    static func isHard(tss: Double, hardSeconds: Double) -> Bool { tss >= hardTSS || hardSeconds >= Self.hardSeconds }

    static func hardLimit(isLighterWeek: Bool, isDeeplyFatigued: Bool) -> Int {
        isDeeplyFatigued ? 0 : isLighterWeek ? 1 : 2
    }

    /// The largest session of a sport: 10 % above the athlete's largest, or an hour in a
    /// sport without one.
    static func cap(_ family: SportFamily, _ habit: Habit?) -> Double {
        guard let habit, habit.largestTSS > 0 else { return hourTSS(family) }
        return habit.largestTSS * largestShare
    }

    /// An hour at the intensity the app assumes for the sport, of strength at its usual sets.
    private static func hourTSS(_ family: SportFamily) -> Double {
        family == .strength ? StrengthPoints.perHour : pow(TSSConstants.assumedIF(family), 2) * 100
    }

    /// How a session the app wrote for this week is stored. What is sized to a recovery
    /// week's lighter goal must not be cut again by `Deload`; strength without a goal is
    /// written in full and gets its one cut there.
    static func deload(_ family: SportFamily, inRecovery: Bool, countsStrength: Bool) -> Deload.State {
        inRecovery && (family != .strength || countsStrength) ? .off : .season
    }

    // MARK: Plan ids

    private static let idPrefix = "local:auto-"

    /// The id of the session the app itself writes for `day`: the same on every device, so
    /// two that fill it at once end up with one. Two parts, where a series' has three
    /// (`Recurrence.slot(ofPlan:)`).
    static func planId(day: Date) -> String { idPrefix + DateFormatter.ymd.string(from: day) }

    static func isFilled(planId: String) -> Bool { planId.hasPrefix(idPrefix) }

    // MARK: Rest day

    /// The weekday the athlete's free-text rest day names, in any of `locales`; nil when it
    /// names none or several.
    static func weekday(named text: String, locales: [Locale]) -> Int? {
        let found = locales.reduce(into: Set<Int>()) { found, locale in
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            for (index, name) in calendar.weekdaySymbols.enumerated() where text.localizedCaseInsensitiveContains(name) {
                found.insert(index + 1)
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// `weekday(named:locales:)` in the languages the athlete may have told the coach in.
    static func weekday(stored text: String?) -> Int? {
        let locales = [Locale(identifier: "en"), .current] + Locale.preferredLanguages.map(Locale.init(identifier:))
        return text.flatMap { weekday(named: $0, locales: locales) }
    }

    /// The weekdays as a chosen one is stored, Sunday first as `Calendar` counts.
    static let weekdayNames: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en")
        return calendar.weekdaySymbols
    }()

    /// The stored form of a weekday written in any of the athlete's languages.
    static func weekdayName(stored text: String) -> String? { weekday(stored: text).map { weekdayNames[$0 - 1] } }

    // MARK: Layout

    init(_ input: Input, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: input.today)
        func day(_ offset: Int, from date: Date) -> Date { calendar.date(byAdding: .day, value: offset, to: date) ?? date }
        let days = (0..<Self.horizonDays).map { offset -> (date: Date, state: Day) in
            let date = day(offset, from: today)
            if let closed = input.closed[date] { return (date, closed) }
            if input.fixed.contains(where: { $0.date == date }) { return (date, .planned) }
            return (date, calendar.component(.weekday, from: date) == input.restWeekday ? .restDay : .free)
        }
        var slots: [Slot] = []
        for week in Set(days.map { TrainingVolume.weekStart(of: $0.date, calendar: calendar) }).sorted() {
            slots += Self.week(week, days: days, input: input, before: slots, calendar: calendar)
        }
        self.days = days
        self.slots = slots.sorted { $0.date < $1.date }
        self.input = input
    }

    private static func week(_ monday: Date, days: [(date: Date, state: Day)], input: Input, before: [Slot], calendar: Calendar) -> [Slot] {
        func day(_ offset: Int, from date: Date) -> Date { calendar.date(byAdding: .day, value: offset, to: date) ?? date }
        let week = (0..<7).map { day($0, from: monday) }
        let fixed = input.fixed.filter { week.contains($0.date) }
        let trained = Set(fixed.map(\.date))
        var open = days.filter { $0.state == .free && week.contains($0.date) }.map(\.date)
        let room = min(open.count, mostTrainingDays - trained.count)
        guard room > 0, let last = days.last?.date else { return [] }

        // The part of the week's open load that falls to the days within the horizon.
        let later = week.filter { $0 > last && !trained.contains($0) && calendar.component(.weekday, from: $0) != input.restWeekday }
        let share = Double(open.count) / Double(open.count + later.count)

        // How much and how often, per sport.
        var need: [(family: SportFamily, tss: Double, count: Int)] = []
        var largest: [SportFamily: Double] = [:]
        for family in input.countsStrength ? SportFamily.selectable : SportFamily.triathlon {
            let target = input.targets[monday]?[family] ?? 0
            let left = target - fixed.filter { $0.family == family }.reduce(0) { $0 + $1.tss }
            guard left >= leastTSS else { continue }
            let least = hourTSS(family) * leastHours
            let usual = Int((input.habits[family]?.sessionsPerWeek ?? 0).rounded())
            let missing = Double(usual - fixed.filter { $0.family == family }.count) * share
            let load = min(left, max(left * share, least))
            let count = max(1, min(Int(missing.rounded()), Int(load / least)))
            need.append((family, load, count))
            largest[family] = min(cap(family, input.habits[family]), max(least, longShare * target / Double(max(1, usual))))
        }
        if input.trainsStrength, !input.countsStrength {
            let usual = Int((input.habits[.strength]?.sessionsPerWeek ?? 1).rounded()) - fixed.filter { $0.family == .strength }.count
            let count = Int((Double(usual) * share).rounded())
            if count > 0 { need.append((.strength, 0, count)) }
        }
        while need.reduce(0, { $0 + $1.count }) > room {
            // The sport with the most sessions gives one up; between equals the one with least load.
            guard let index = need.indices.min(by: { (-need[$0].count, need[$0].tss) < (-need[$1].count, need[$1].tss) }) else { break }
            need[index].count -= 1
            if need[index].count == 0 { need.remove(at: index) }
        }

        // Which kinds.
        let isLighter = input.recovery.contains(monday) || input.eased.contains(monday)
        var hardLeft = hardLimit(isLighterWeek: isLighter, isDeeplyFatigued: input.isDeeplyFatigued) - fixed.filter(\.isHard).count
        var wanted: [(family: SportFamily, kind: Kind, tss: Double)] = []
        for (family, tss, count) in need.sorted(by: { $0.tss > $1.tss }) {
            let cap = cap(family, input.habits[family])
            let sessions = count + fixed.filter { $0.family == family }.count
            var kinds = Array(repeating: family == .strength ? Kind.strength : .easy, count: count)
            if family == .run || family == .bike, sessions >= 2, !isLighter,
               !fixed.contains(where: { $0.family == family && $0.tss >= 0.8 * cap / largestShare }) {
                kinds[0] = .long
            }
            if family != .strength, sessions >= 2, hardLeft > 0, let index = kinds.firstIndex(of: .easy) {
                kinds[index] = .quality
                hardLeft -= 1
            }
            let parts = kinds.reduce(0) { $0 + ($1 == .long ? longShare : 1) }
            wanted += kinds.map { (family, $0, min(largest[family] ?? 0, tss * ($0 == .long ? longShare : 1) / parts)) }
        }

        // Which days: the ones that are hardest to place first.
        var slots: [Slot] = []
        var hardDays = Set(input.fixed.filter(\.isHard).map(\.date)).union(before.filter(\.isHard).map(\.date))
        func isNextToHard(_ date: Date) -> Bool { hardDays.contains(day(-1, from: date)) || hardDays.contains(day(1, from: date)) }
        func allowsHard(_ date: Date, _ family: SportFamily) -> Bool {
            !isNextToHard(date) && input.loaded[date]?.contains(family) != true
        }
        func sameSportNearby(_ date: Date, _ family: SportFamily) -> Int {
            let near = [day(-1, from: date), day(1, from: date)]
            return near.filter { near in
                input.fixed.contains { $0.date == near && $0.family == family }
                    || (before + slots).contains { $0.date == near && $0.family == family }
            }.count
        }
        func place(_ family: SportFamily, _ kind: Kind, _ tss: Double, on date: Date) {
            let load = family == .strength ? Double(StrengthPoints.sets(tss)) * StrengthPoints.perHardSet : tss.rounded()
            let slot = Slot(date: date, family: family, kind: kind, tss: load, minutes: minutes(family, kind, tss))
            slots.append(slot)
            open.removeAll { $0 == date }
            if slot.isHard { hardDays.insert(date) }
        }
        let order: [Kind] = [.long, .quality, .strength, .easy]
        for (family, kind, tss) in order.flatMap({ kind in wanted.filter { $0.kind == kind } }) {
            let isHard = kind == .quality || (kind != .strength && tss >= hardTSS)
            let possible = open.filter { !isHard || allowsHard($0, family) }
            switch kind {
            case .long:
                let weekday = input.longWeekdays[family]
                let best = possible.first { calendar.component(.weekday, from: $0) == weekday }
                    ?? possible.last { calendar.isDateInWeekend($0) } ?? possible.last
                if let best {
                    place(family, .long, tss, on: best)
                } else if let date = open.last {
                    place(family, .easy, min(tss, hardTSS - 5), on: date)
                }
            case .quality:
                if let date = possible.min(by: { sameSportNearby($0, family) < sameSportNearby($1, family) }) {
                    place(family, .quality, tss, on: date)
                } else if let date = open.first {
                    place(family, .easy, min(tss, hardTSS - 5), on: date)
                }
            case .strength:
                // Never on the day before a hard one.
                if let date = open.first(where: { !hardDays.contains(day(1, from: $0)) }) { place(family, .strength, tss, on: date) }
            case .easy:
                if let date = open.min(by: { sameSportNearby($0, family) < sameSportNearby($1, family) }) {
                    place(family, .easy, isHard ? min(tss, hardTSS - 5) : tss, on: date)
                }
            }
        }
        return slots
    }

    /// About how long a session of `tss` takes, at what the app assumes for the sport and
    /// a little more for a hard one. Strength without a load gets a usual session's time.
    static func minutes(_ family: SportFamily, _ kind: Kind, _ tss: Double) -> Int {
        if kind == .strength { return tss > 0 ? Int((tss / StrengthPoints.perHour * 60 / 5).rounded()) * 5 : 40 }
        let intensity = TSSConstants.assumedIF(family) + (kind == .quality ? 0.07 : 0)
        return Int((tss / (intensity * intensity * 100) * 60 / 5).rounded()) * 5
    }
}

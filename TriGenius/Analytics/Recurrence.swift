import Foundation

// MARK: - Recurrence: the days a library template repeats on
//
// One rule per template (`WorkoutTemplate.recurrenceJSON`): weekdays, every
// `intervalWeeks` weeks counted from the Monday week of `start`, for good, until a
// day or for a number of sessions. Its slots are calendar days ("yyyy-MM-dd"),
// so every device resolves the same ones. A skipped day keeps its slot: a block
// of six with one skipped day still ends when it was going to.
//
// A slot becomes a planned workout whose id names the template and the slot's
// day (`planId`); the workout can move, its id can't. So "already planned" is
// "a row with that id exists", on every device alike.

nonisolated struct Recurrence: Codable, Equatable, Sendable {
    /// `Calendar` weekdays, 1 = Sunday.
    var weekdays: [Int]
    var intervalWeeks = 1
    /// The first day the rule covers; the first slot is the first matching weekday from it on.
    var start: String
    var startMinute: Int?
    /// The last day a slot may fall on.
    var until: String?
    /// How many sessions the block has, `elapsed` included.
    var count: Int?
    /// Slots the athlete deleted.
    var skipped: [String] = []
    /// Sessions of the block before `start`, from the weekdays the rule had until then.
    var elapsed = 0

    /// How far ahead slots become planned workouts.
    static let horizonDays = 28

    // MARK: Slots

    /// Every slot up to and including `last`, skipped ones too, ascending.
    func slots(through last: Date, calendar: Calendar = .current) -> [Date] {
        guard let first = DateFormatter.ymd.date(from: start) else { return [] }
        let limit = min(last, until.flatMap(DateFormatter.ymd.date(from:)) ?? last)
        let offsets = Set(weekdays.map(Self.mondayOffset)).sorted()
        guard !offsets.isEmpty else { return [] }
        var slots: [Date] = []
        var week = TrainingVolume.weekStart(of: first, calendar: calendar)
        while week <= limit {
            for offset in offsets {
                guard let day = calendar.date(byAdding: .day, value: offset, to: week), day >= first else { continue }
                if day > limit || count.map({ elapsed + slots.count >= $0 }) == true { return slots }
                slots.append(day)
            }
            guard let next = calendar.date(byAdding: .day, value: 7 * max(1, intervalWeeks), to: week) else { break }
            week = next
        }
        return slots
    }

    /// The slots in `from...through` that are planned: not skipped.
    func dates(from: Date, through last: Date, calendar: Calendar = .current) -> [Date] {
        let from = calendar.startOfDay(for: from)
        return slots(through: last, calendar: calendar)
            .filter { $0 >= from && !skipped.contains(DateFormatter.ymd.string(from: $0)) }
    }

    /// The days to have planned on `today`: those within the horizon, at least the next one.
    func upcoming(today: Date, calendar: Calendar = .current) -> [Date] {
        let horizon = calendar.date(byAdding: .day, value: Self.horizonDays, to: calendar.startOfDay(for: today)) ?? today
        let near = dates(from: today, through: horizon, calendar: calendar)
        return near.isEmpty ? next(from: today, calendar: calendar).map { [$0] } ?? [] : near
    }

    /// The first planned day on or after `day`; nil once the rule has ended.
    func next(from day: Date, calendar: Calendar = .current) -> Date? {
        // Far enough for a rule yet to start or with a run of skipped days.
        let base = max(day, DateFormatter.ymd.date(from: start) ?? day)
        let reach = calendar.date(byAdding: .day, value: 7 * max(1, intervalWeeks) * (skipped.count + 2), to: base) ?? base
        return dates(from: day, through: reach, calendar: calendar).first
    }

    /// Which session of the block the slot on `day` is, 1-based; nil for a day that is
    /// no slot, or before the rule's current weekdays.
    func position(of day: String, calendar: Calendar = .current) -> Int? {
        guard let date = DateFormatter.ymd.date(from: day),
              let index = slots(through: date, calendar: calendar).firstIndex(of: date) else { return nil }
        return elapsed + index + 1
    }

    // MARK: Changes

    /// The rule with `edited`'s settings from `today` on. Other weekdays or another
    /// interval count from today, or the next week the rule was due: the sessions
    /// before stay counted, today's too once it is `doneToday`; the rest then begins
    /// tomorrow. A rule that hasn't begun just takes them.
    func changed(to edited: Recurrence, today: Date, doneToday: Bool = false, calendar: Calendar = .current) -> Recurrence {
        var next = edited
        next.skipped = skipped
        let today = calendar.date(byAdding: .day, value: doneToday ? 1 : 0, to: calendar.startOfDay(for: today)) ?? today
        guard Set(edited.weekdays) != Set(weekdays) || edited.intervalWeeks != intervalWeeks,
              let first = DateFormatter.ymd.date(from: start), first < today, edited.start == start,
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return next }
        next.elapsed = elapsed + slots(through: yesterday, calendar: calendar).count
        var from = today
        if edited.intervalWeeks == intervalWeeks, intervalWeeks > 1 {
            let week = TrainingVolume.weekStart(of: today, calendar: calendar)
            let weeks = (calendar.dateComponents([.day], from: TrainingVolume.weekStart(of: first, calendar: calendar), to: week).day ?? 0) / 7
            let off = weeks % intervalWeeks
            if off > 0 { from = calendar.date(byAdding: .day, value: 7 * (intervalWeeks - off), to: week) ?? today }
        }
        next.start = DateFormatter.ymd.string(from: from)
        return next
    }

    /// The rule without the slot on `day` and all after it; nil when none is left.
    func ending(before day: String, calendar: Calendar = .current) -> Recurrence? {
        guard let date = DateFormatter.ymd.date(from: day),
              let last = calendar.date(byAdding: .day, value: -1, to: date),
              !slots(through: last, calendar: calendar).isEmpty else { return nil }
        var ended = self
        ended.until = DateFormatter.ymd.string(from: last)
        ended.count = nil
        return ended
    }

    // MARK: Plan ids

    static func planId(template: String, day: String) -> String { "local:\(template):\(day)" }

    /// The template and slot a planned workout's id names; nil for any other plan.
    static func slot(ofPlan id: String) -> (template: String, day: String)? {
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "local" else { return nil }
        return (String(parts[1]), String(parts[2]))
    }

    // MARK: Wording

    /// "Every Tue", "Every 2 weeks on Tue, Thu", "Every day".
    func pattern(calendar: Calendar = .current) -> String {
        let days = Set(weekdays).sorted { Self.mondayOffset($0) < Self.mondayOffset($1) }
        let names = days.map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        if intervalWeeks > 1 { return "Every \(intervalWeeks) weeks on \(names)" }
        return days.count == 7 ? "Every day" : "Every \(names)"
    }

    /// `pattern` with the time and the end: "Every Tue · 18:00 · 6 times".
    func summary(calendar: Calendar = .current) -> String {
        var parts = [pattern(calendar: calendar)]
        if let startMinute { parts.append(MinuteOfDay.format(startMinute)) }
        if let count {
            parts.append(count == 1 ? "once" : "\(count) times")
        } else if let end = until.flatMap(DateFormatter.ymd.date(from:)) {
            parts.append("until \(end.formatted(.dateTime.day().month(.abbreviated)))")
        }
        return parts.joined(separator: " · ")
    }

    /// Days from Monday to `weekday`.
    static func mondayOffset(_ weekday: Int) -> Int { (weekday + 5) % 7 }

    // MARK: Storage

    init(weekdays: [Int], intervalWeeks: Int = 1, start: String, startMinute: Int? = nil,
         until: String? = nil, count: Int? = nil, skipped: [String] = [], elapsed: Int = 0) {
        self.weekdays = weekdays
        self.intervalWeeks = intervalWeeks
        self.start = start
        self.startMinute = startMinute
        self.until = until
        self.count = count
        self.skipped = skipped
        self.elapsed = elapsed
    }

    init?(json: String) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard !json.isEmpty, let rule = try? decoder.decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = rule
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

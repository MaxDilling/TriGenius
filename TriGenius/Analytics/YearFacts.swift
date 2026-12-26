import Foundation

// MARK: - Year facts
//
// What only the year in review tells of a season: when the athlete trained, what they had
// never done before, what the climbing and the heartbeats add up to, and the kind of year it
// makes. Counted from what the workouts recorded; what too few of them recorded is left out.

// MARK: When

/// The hour workouts began at. A day runs from 4 to 4, so a ride after midnight is a late one
/// and not an early one.
nonisolated struct YearClock: Equatable, Sendable {
    /// Workouts begun in each hour from midnight on.
    let hours: [Int]
    /// The weekday with the most workouts, 1 for Sunday, and how many.
    let weekday: Int, onWeekday: Int
    let earliest: Date, latest: Date

    var count: Int { hours.reduce(0, +) }
    /// The hour with the most; of two alike the earlier one.
    var hour: Int { hours.firstIndex(of: hours.max() ?? 0) ?? 0 }

    static let minWorkouts = 12
    static let dayStart = 4

    init?(_ starts: [Date], calendar: Calendar = .current) {
        // A workout without a time of day is stored at midnight.
        let timed = starts.filter { $0 != calendar.startOfDay(for: $0) }.sorted()
        func minute(_ date: Date) -> Int {
            let clock = calendar.dateComponents([.hour, .minute], from: date)
            return ((clock.hour ?? 0) + 24 - Self.dayStart) % 24 * 60 + (clock.minute ?? 0)
        }
        guard timed.count >= Self.minWorkouts, let earliest = timed.min(by: { minute($0) < minute($1) }),
              let latest = timed.max(by: { minute($0) < minute($1) }) else { return nil }
        var hours = Array(repeating: 0, count: 24), weekdays = Array(repeating: 0, count: 8)
        for start in timed {
            hours[calendar.component(.hour, from: start)] += 1
            weekdays[calendar.component(.weekday, from: start)] += 1
        }
        self.hours = hours
        onWeekday = weekdays.max() ?? 0
        weekday = weekdays.firstIndex(of: onWeekday) ?? 1
        (self.earliest, self.latest) = (earliest, latest)
    }
}

/// The week with the most training, day by day.
nonisolated struct YearWeek: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let family: SportFamily
        let minutes: Double
    }

    let start: Date
    let minutes: Double
    /// What a week of the season had on average.
    let average: Double
    let workouts: Int
    /// Monday to Sunday, each by sport.
    let days: [[Part]]

    /// The fullest day, 0 for Monday; of two alike the first.
    var fullestDay: Int {
        let sums = days.map { $0.reduce(0) { $0 + $1.minutes } }
        return sums.firstIndex(of: sums.max() ?? 0) ?? 0
    }

    /// How far above the average week it has to stand.
    static let minRatio = 1.25

    @MainActor
    init?(_ items: [ActivityListItem], volume: SeasonVolume, calendar: Calendar = .current) {
        guard let week = volume.biggestWeek, volume.workouts >= 10, week.minutes >= Self.minRatio * volume.weeklyMinutes else { return nil }
        let inside = items.filter { TrainingVolume.weekStart(of: $0.start, calendar: calendar) == week.start }
        (start, minutes, average, workouts) = (week.start, week.minutes, volume.weeklyMinutes, inside.count)
        days = (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: week.start) ?? week.start
            let legs = inside.filter { calendar.isDate($0.start, inSameDayAs: day) }.flatMap(\.contributions)
            return SportFamily.allCases.compactMap { family in
                let minutes = legs.filter { $0.family == family }.reduce(0) { $0 + $1.durationMinutes }
                return minutes > 0 ? Part(family: family, minutes: minutes) : nil
            }
        }
    }
}

/// Days on end with a workout, and the longest time without one.
nonisolated struct YearDays: Equatable, Sendable {
    /// Days of the season, counted from its first.
    let row: Range<Int>
    /// The longest gap between two days with training, if it was a long one, and the workouts after it.
    let gap: Range<Int>?
    let workoutsSince: Int

    static let minRow = 5, minGap = 21, minSince = 5

    /// `workouts` on each day of the season so far.
    init(_ workouts: [Int]) {
        var row = 0..<0, start: Int?, last: Int?, gap = 0..<0
        for (day, count) in workouts.enumerated() {
            guard count > 0 else { start = nil; continue }
            let from = start ?? day
            start = from
            if day + 1 - from > row.count { row = from..<(day + 1) }
            if let last, day - last - 1 > gap.count { gap = (last + 1)..<day }
            last = day
        }
        let since = workouts[gap.upperBound...].reduce(0, +)
        self.row = row
        self.gap = gap.count >= Self.minGap && since >= Self.minSince ? gap : nil
        workoutsSince = since
    }
}

// MARK: Never before

/// The furthest the athlete ever went in a sport, reached in this season.
nonisolated struct YearRecord: Equatable, Sendable {
    let family: SportFamily
    let name: String
    let day: Date
    let km: Double
    /// The furthest before the season, and the year the sport's history starts in.
    let before: Double
    let since: Int

    /// The sessions before the season it takes to speak of a record, and the least distance (km)
    /// that counts as one of them.
    static let minSessions = 5
    static let minKm: [SportFamily: Double] = [.swim: 0.4, .bike: 10, .run: 3]
    /// Less than this may be the recording and not the way.
    static let minGain = 1.03

    /// Of several sports the one with the largest gain. `items` reach back to the first workout.
    @MainActor
    init?(_ items: [ActivityListItem], season: Season, calendar: Calendar = .current) {
        let found = SportFamily.triathlon.compactMap { family -> YearRecord? in
            let far = items.compactMap { item in
                item.contributions.filter { $0.family == family }.map(\.distanceKm).max().map { (item: item, km: $0) }
            }.filter { $0.km >= Self.minKm[family] ?? 0 }
            let earlier = far.filter { $0.item.start < season.start }
            guard earlier.count >= Self.minSessions, let before = earlier.map(\.km).max(), let first = earlier.map(\.item.start).min(),
                  let best = far.filter({ season.contains($0.item.start) }).max(by: { ($0.km, $1.item.start) < ($1.km, $0.item.start) }),
                  best.km >= before * Self.minGain else { return nil }
            return YearRecord(family: family, name: best.item.name, day: best.item.start, km: best.km, before: before,
                              since: calendar.component(.year, from: first))
        }
        guard let best = found.max(by: { $0.km / $0.before < $1.km / $1.before }) else { return nil }
        self = best
    }

    init(family: SportFamily, name: String, day: Date, km: Double, before: Double, since: Int) {
        (self.family, self.name, self.day, self.km, self.before, self.since) = (family, name, day, km, before, since)
    }
}

/// A sport the athlete took up: the year before had none of it, or next to none.
nonisolated struct YearNewcomer: Equatable, Sendable {
    let family: SportFamily
    let sessions: Int
    let before: Int
    let first: Date
    /// 0 for strength.
    let furthestKm: Double

    static let minSessions = 10
    /// How many times the sessions of the year before.
    static let minFactor = 10

    @MainActor
    init?(_ items: [ActivityListItem], season: Season, firstWorkout: Date?, today: Date, calendar: Calendar = .current) {
        let yearBefore = Season(year: season.year - 1, today: today, calendar: calendar)
        guard yearBefore.isCovered(from: firstWorkout) else { return nil }
        let found = SportFamily.selectable.compactMap { family -> YearNewcomer? in
            let all = items.filter { $0.contributions.contains { $0.family == family } }
            let now = all.filter { season.contains($0.start) }, before = all.count { yearBefore.contains($0.start) }
            guard now.count >= Self.minSessions, before * Self.minFactor <= now.count, let first = now.map(\.start).min() else { return nil }
            let km = family == .strength ? 0 : now.flatMap(\.contributions).filter { $0.family == family }.map(\.distanceKm).max() ?? 0
            return YearNewcomer(family: family, sessions: now.count, before: before, first: first, furthestKm: km)
        }
        guard let most = found.max(by: { $0.sessions < $1.sessions }) else { return nil }
        self = most
    }

    init(family: SportFamily, sessions: Int, before: Int, first: Date, furthestKm: Double) {
        (self.family, self.sessions, self.before, self.first, self.furthestKm) = (family, sessions, before, first, furthestKm)
    }
}

// MARK: Added up

/// The metres climbed, outdoors and wherever the source gives a figure.
nonisolated struct YearClimb: Equatable, Sendable {
    let meters: Double
    /// The metres climbed up to and including each day of the season so far.
    let days: [Double]

    static let minMeters = 1000.0
    /// The share of the distance on land that has to come with its climbing.
    static let minCoverage = 0.9
}

/// Every beat of the heart in a workout that recorded it: its average rate over its time.
nonisolated struct YearHeart: Equatable, Sendable {
    let beats: Double
    let minutes: Double
    let counted: Int
    let workouts: Int

    var perMinute: Double { beats / minutes }
    static let minCoverage = 0.5
    static let minWorkouts = 10
}

/// What the recorded sets moved: reps times weight, without the athlete's own.
nonisolated struct YearLift: Equatable, Sendable {
    let kg: Double
    let sets: Int
    /// The sessions with a weight in them, of all strength sessions.
    let counted: Int
    let sessions: Int

    static let minKg = 1000.0
    static let minCoverage = 0.5
    static let minSessions = 5

    init?(_ sessions: [[StrengthSets.SetRow]]) {
        let loads = sessions.map { sets in
            sets.compactMap { set in set.reps.flatMap { reps in set.weightKg.map { Double(reps) * $0 } } }.filter { $0 > 0 }
        }
        let weighted = loads.filter { !$0.isEmpty }
        kg = weighted.joined().reduce(0, +)
        sets = weighted.reduce(0) { $0 + $1.count }
        counted = weighted.count
        self.sessions = sessions.count
        guard counted >= Self.minSessions, Double(counted) >= Self.minCoverage * Double(sessions.count), kg >= Self.minKg else { return nil }
    }
}

/// What the stored details of the season's workouts add up to.
nonisolated struct YearTotals: Equatable, Sendable {
    var climb: YearClimb?
    var heart: YearHeart?

    init(_ workouts: [SeasonWorkout], season: Season, calendar: Calendar = .current) {
        let count = max(calendar.dateComponents([.day], from: season.start, to: season.end).day ?? 0, 1)
        var perDay = Array(repeating: 0.0, count: count)
        var km = 0.0, kmWithClimb = 0.0
        var beats = 0.0, beating = 0.0, all = 0.0, counted = 0, total = 0
        for workout in workouts where season.contains(workout.start) {
            let details = workout.detailsJSON.jsonObject ?? [:]
            total += 1
            all += workout.minutes
            if let rate = Coerce.double(details["avg_hr"]), rate > 0, workout.minutes > 0 {
                beats += rate * workout.minutes
                beating += workout.minutes
                counted += 1
            }
            guard workout.family != .swim else { continue }
            let distance = Coerce.double(details["distance_km"]) ?? 0
            km += distance
            if let gain = Coerce.double(details["elevation_gain_m"]) {
                kmWithClimb += distance
                let day = calendar.dateComponents([.day], from: season.start, to: workout.start).day ?? 0
                perDay[min(max(day, 0), count - 1)] += gain
            }
        }
        let meters = perDay.reduce(0, +)
        if meters >= YearClimb.minMeters, kmWithClimb >= YearClimb.minCoverage * km {
            var sum = 0.0
            climb = YearClimb(meters: meters, days: perDay.map { sum += $0; return sum })
        }
        if counted >= YearHeart.minWorkouts, beating >= YearHeart.minCoverage * all {
            heart = YearHeart(beats: beats, minutes: beating, counted: counted, workouts: total)
        }
    }
}

// MARK: Set against something

/// Something with a length everybody can look up.
nonisolated struct YearLandmark: Equatable, Sendable {
    let size: Double
    let fact: String

    /// Kilometres. Two cities are apart by the great circle between their centres on a 6,371 km
    /// sphere; an Ironman is 3.8 + 180 + 42.2 km; Britain is the usual 874 miles by road from
    /// Land's End to John o' Groats; the Danube is Britannica's figure, Moon and Earth are the mean
    /// diameters and circumferences of NASA's fact sheets.
    static let distances = [
        YearLandmark(size: 42.195, fact: "A marathon is 42 km."),
        YearLandmark(size: 226, fact: "An Ironman is 226 km."),
        YearLandmark(size: 344, fact: "London to Paris is 344 km as the crow flies."),
        YearLandmark(size: 1105, fact: "Paris to Rome is 1,105 km as the crow flies."),
        YearLandmark(size: 1407, fact: "Britain from end to end is 1,407 km by road."),
        YearLandmark(size: 2850, fact: "The Danube is 2,850 km long."),
        YearLandmark(size: 3475, fact: "The Moon is 3,475 km across."),
        YearLandmark(size: 3936, fact: "New York to Los Angeles is 3,936 km as the crow flies."),
        YearLandmark(size: 7239, fact: "Cairo to Cape Town is 7,239 km as the crow flies."),
        YearLandmark(size: 10_921, fact: "Once around the Moon is 10,921 km."),
        YearLandmark(size: 12_742, fact: "The Earth is 12,742 km across."),
        YearLandmark(size: 40_075, fact: "Once around the equator is 40,075 km."),
    ]

    /// Metres above the sea, or above the ground for a building.
    static let heights = [
        YearLandmark(size: 828, fact: "The Burj Khalifa is 828 m high."),
        YearLandmark(size: 2962, fact: "The Zugspitze is 2,962 m high."),
        YearLandmark(size: 4478, fact: "The Matterhorn is 4,478 m high."),
        YearLandmark(size: 5895, fact: "Kilimanjaro is 5,895 m high."),
        everest,
    ]
    static let everest = YearLandmark(size: 8849, fact: "Everest is 8,849 m high.")

    /// The largest one reached, or the next one if less than 1 % is missing.
    static func matching(_ value: Double, in landmarks: [YearLandmark]) -> YearLandmark? {
        landmarks.last { $0.size <= value / 0.99 }
    }
}

// MARK: What kind of year

/// A habit the athlete's year shows, and how much of it makes a title.
nonisolated struct YearTrait: Equatable, Sendable {
    enum Kind: CaseIterable, Sendable {
        case shortHaul, longHaul, early, late, weekend, daily, purist, allRound
    }

    let kind: Kind
    /// 0 to 1.
    let share: Double
    /// The sport of a purist.
    var family: SportFamily?

    /// The share from which on the habit names the year.
    var needed: Double {
        switch kind {
        case .shortHaul, .late: 0.5
        case .longHaul, .early: 0.4
        case .weekend: 0.45
        case .daily: 0.6
        case .purist: 0.8
        case .allRound: 0.15
        }
    }
    var isTitle: Bool { share >= needed }

    static let minWorkouts = 12
    static let shortMinutes = 30.0, longMinutes = 120.0
    static let earlyHours = 4..<9, lateHour = 18

    /// All of them, the one furthest over its mark first; empty for a year too thin to have habits.
    @MainActor
    static func all(_ items: [ActivityListItem], volume: SeasonVolume, clock: YearClock?, days: Int, calendar: Calendar = .current) -> [YearTrait] {
        guard items.count >= minWorkouts, volume.minutes > 0 else { return [] }
        func ofTime(_ isIn: (ActivityListItem) -> Bool) -> Double { items.filter(isIn).reduce(0) { $0 + $1.durationMinutes } / volume.minutes }
        func sport(_ family: SportFamily) -> Double { (volume.sports.first { $0.family == family }?.minutes ?? 0) / volume.minutes }
        let main = SportFamily.selectable.max { sport($0) < sport($1) } ?? .run
        var traits = [
            YearTrait(kind: .shortHaul, share: Double(items.count { $0.durationMinutes < shortMinutes }) / Double(items.count)),
            YearTrait(kind: .longHaul, share: ofTime { $0.durationMinutes >= longMinutes }),
            YearTrait(kind: .weekend, share: ofTime { [1, 7].contains(calendar.component(.weekday, from: $0.start)) }),
            YearTrait(kind: .daily, share: min(Double(volume.trainedDays) / Double(max(days, 1)), 1)),
            YearTrait(kind: .purist, share: sport(main), family: main),
            YearTrait(kind: .allRound, share: SportFamily.triathlon.map(sport).min() ?? 0),
        ]
        if let clock {
            let started = Double(clock.count)
            traits.append(YearTrait(kind: .early, share: Double(clock.hours[earlyHours].reduce(0, +)) / started))
            traits.append(YearTrait(kind: .late, share: Double(clock.hours[lateHour...].reduce(0, +) + clock.hours[..<YearClock.dayStart].reduce(0, +)) / started))
        }
        return traits.sorted { a, b in
            let (x, y) = (a.share / a.needed, b.share / b.needed)
            return x != y ? x > y : Kind.allCases.firstIndex(of: a.kind)! < Kind.allCases.firstIndex(of: b.kind)!
        }
    }
}

import Foundation

// MARK: - Year in review: the words
//
// What each page says. Fixed sentences around the athlete's own names, days and figures; which
// one is said follows from the data. A year that is still running, a single workout and a
// quiet year all have to read true: nothing here says less than before, or why.

/// A page's number between the line that announces it and those that place it.
struct StoryText {
    var kicker: String
    var value = 0.0
    var format: (Double) -> String = { Int($0.rounded()).formatted() }
    var unit = ""
    var caption = ""
}

extension String {
    /// A figure and its unit stay on one line.
    var withBoundUnits: String { replacing(/(\d) (km|m|W|%|\/km)/) { "\($0.1)\u{A0}\($0.2)" } }
}

private extension Date {
    /// "December 20".
    var told: String { formatted(.dateTime.day().month(.wide)).replacing(" ", with: "\u{A0}") }
}

private extension Double {
    /// "2.9", "10".
    var oneDecimal: String { formatted(.number.precision(.fractionLength(0...1))) }
}

private func counted(_ count: Int, _ one: String, _ many: String) -> String { "\(count.formatted()) \(count == 1 ? one : many)" }

private extension SportFamily {
    func sessions(_ count: Int) -> String {
        switch self {
        case .swim: count == 1 ? "swim" : "swims"
        case .bike: count == 1 ? "ride" : "rides"
        case .run: count == 1 ? "run" : "runs"
        case .strength: count == 1 ? "strength workout" : "strength workouts"
        case .other: count == 1 ? "workout" : "workouts"
        }
    }
}

extension YearLandmark {
    /// "The Moon is 3,475 km across. You went 230 km further." `daysLeft` is nil once the year is over.
    static func remark(km: Double, travellers: String = "You", daysLeft: Int?) -> String? {
        guard let landmark = matching(km, in: distances) else { return nil }
        let more = Int(km.rounded()) - Int(landmark.size.rounded())
        if more > 0 { return "\(landmark.fact) \(travellers) went \(more.formatted()) km further." }
        if more == 0 { return "\(landmark.fact) \(travellers) went exactly as far." }
        guard let daysLeft else { return "\(landmark.fact) \(travellers) stopped \((-more).formatted()) km short." }
        return "\(landmark.fact) \(travellers) are \((-more).formatted()) km short" + (daysLeft > 0 ? ", with \(counted(daysLeft, "day", "days")) left." : ".")
    }

    static func remark(climbed meters: Double) -> String? {
        guard let landmark = matching(meters, in: heights) else { return nil }
        if landmark == everest, meters >= 1.1 * everest.size {
            return "\(everest.fact) That makes \((meters / everest.size).oneDecimal) of them, from sea level to the top."
        }
        let more = Int(meters.rounded()) - Int(landmark.size)
        return landmark.fact + (more >= 0 ? " You climbed \(more.formatted()) m more." : " You are \((-more).formatted()) m below the top.")
    }
}

extension YearReview {
    private var year: String { String(season.year) }
    private var yearBefore: String { String(season.year - 1) }

    /// The days of the calendar year after the last one told.
    var daysLeft: Int {
        let end = Calendar.current.date(byAdding: .year, value: 1, to: season.start) ?? season.end
        return Calendar.current.dateComponents([.day], from: season.end, to: end).day ?? 0
    }

    func day(_ index: Int) -> Date { Calendar.current.date(byAdding: .day, value: index, to: season.start) ?? season.start }

    var hoursText: StoryText {
        let sessions = counted(volume.workouts, "workout", "workouts")
        var lines = if volume.workouts == 1, let longest {
            ["One workout, on \(longest.day.told)."]
        } else if volume.trainedDays * 3 >= days.count {
            ["\(sessions) on \(volume.trainedDays) of \(days.count) days."]
        } else {
            ["\(sessions) on \(counted(volume.trainedDays, "day", "days"))."]
        }
        if let previous = comparison.previous, volume.minutes > previous.minutes,
           let more = SeasonComparison.difference(volume.minutes, previous.minutes, durationHM) {
            lines.append("\(more) than \(comparison.previousName).")
        }
        if let longest, volume.workouts > 1, !pages.contains(.longest) {
            lines.append("The longest, \(longest.name), took \(durationHM(longest.minutes)).")
        }
        return StoryText(kicker: "You trained for", value: volume.minutes, format: durationHM, caption: lines.joined(separator: " "))
    }

    var distanceText: StoryText {
        let verbs = distances.map { $0.family == .swim ? "swam" : $0.family == .bike ? "rode" : "ran" }
        let laps = "That makes \(counted(Int((distanceKm / 0.4).rounded()), "lap", "laps")) of a 400 m track."
        return StoryText(kicker: "You " + verbs.formatted(.list(type: .and).locale(Locale(identifier: "en_GB"))), value: distanceKm,
                         format: \.yearKm, unit: "km", caption: YearLandmark.remark(km: distanceKm, daysLeft: isRunning ? daysLeft : nil) ?? laps)
    }

    func clockText(_ clock: YearClock) -> StoryText {
        let weekday = Calendar.current.weekdaySymbols[clock.weekday - 1]
        func time(_ date: Date) -> String { "\(MinuteOfDay.format(MinuteOfDay.of(date))) on \(date.told)" }
        return StoryText(kicker: "Your most common start", value: Double(clock.hour), format: { MinuteOfDay.format(Int($0.rounded()) * 60) },
                         caption: "\(clock.hours[clock.hour]) of \(clock.count) workouts began between \(MinuteOfDay.format(clock.hour * 60)) and \(MinuteOfDay.format((clock.hour + 1) % 24 * 60)). \(weekday) saw the most, \(clock.onWeekday). "
                            + "The earliest start was \(time(clock.earliest)), the latest \(time(clock.latest)).")
    }

    func climbText(_ climb: YearClimb) -> StoryText {
        StoryText(kicker: "You climbed", value: climb.meters, unit: "m", caption: YearLandmark.remark(climbed: climb.meters) ?? "")
    }

    var routesText: StoryText {
        StoryText(kicker: "You recorded", value: Double(routes.count), unit: "routes",
                  caption: "This is where most of them run. The brighter a line, the more often you came along it.")
    }

    func longestText(_ longest: Session) -> StoryText {
        let distance = longest.distanceKm >= 1 ? ", \(longest.family.distanceLabel(longest.distanceKm, decimals: 0))" : ""
        let share = Int((longest.minutes / max(volume.minutes, 1) * 100).rounded())
        return StoryText(kicker: "Your longest workout", value: longest.minutes, format: durationHM,
                         caption: "\(longest.name)\n\(longest.day.told)\(distance)." + (share >= 2 ? " One workout, \(share) % of the year's training." : ""))
    }

    func recordText(_ record: YearRecord) -> StoryText {
        let isSwim = record.family == .swim
        let kicker = "Your longest \(record.family.sessions(1)) \(isRunning ? "yet" : "up to then")"
        return StoryText(kicker: kicker, value: isSwim ? record.km * 1000 : record.km,
                         format: isSwim ? { Int($0.rounded()).formatted() } : { String(format: "%.1f", $0) }, unit: isSwim ? "m" : "km",
                         caption: "\(record.name)\n\(record.day.told). Until then it was \(record.family.distanceLabel(record.before, decimals: 1)), with records going back to \(record.since).")
    }

    func newcomerText(_ sport: YearNewcomer) -> StoryText {
        let before = sport.before == 0 ? "no \(sport.family.sessions(2))" : counted(sport.before, sport.family.sessions(1), sport.family.sessions(2))
        let furthest = sport.furthestKm > 0 ? ", the furthest \(sport.family.distanceLabel(sport.furthestKm, decimals: 1)) long" : ""
        return StoryText(kicker: "\(yearBefore) had \(before). \(year):", value: Double(sport.sessions), unit: sport.family.sessions(sport.sessions),
                         caption: "The first was on \(sport.first.told)\(furthest).")
    }

    func effortText(_ effort: Effort) -> StoryText {
        switch effort {
        case .run(let points, let before):
            let best = points[0]
            let gain = before.map { " \(MMSS.elapsed($0.rounded() - best.seconds.rounded())) faster than the best of \(yearBefore)." } ?? ""
            return StoryText(kicker: "Your fastest \(PaceCurve.distanceLabel(best.meters).lowercasedWord)", value: best.seconds, format: MMSS.elapsed,
                             caption: "\(MMSS.format(best.secondsPerKm)) /km, on \(best.date.told)." + gain)
        case .bike(let points, let before):
            let best = points[0]
            let gain = before.map { " \(Int(best.watts.rounded()) - Int($0.rounded())) W more than the best of \(yearBefore)." } ?? ""
            return StoryText(kicker: "Your best \(best.durationSeconds == 3600 ? "hour" : "\(best.durationSeconds / 60) minutes") on the bike",
                             value: best.watts, unit: "W", caption: "Average power, on \(best.date.told)." + gain)
        }
    }

    func weekText(_ week: YearWeek) -> StoryText {
        let end = Calendar.current.date(byAdding: .day, value: 6, to: week.start) ?? week.start
        let fullest = Calendar.current.weekdaySymbols[(week.fullestDay + 1) % 7]
        let onFullest = week.days[week.fullestDay].reduce(0) { $0 + $1.minutes }
        return StoryText(kicker: "Your biggest week", value: week.minutes, format: durationHM,
                         caption: "\(week.start.told) to \(end.told), \(counted(week.workouts, "workout", "workouts")). \(fullest) alone took \(durationHM(onFullest))."
                            // Of a year with few workouts the average says nothing.
                            + (week.average >= 60 ? " Your average week had \(durationHM(week.average))." : ""))
    }

    var rowText: StoryText {
        let row = rhythm.row, isOpen = row.upperBound == days.count
        let end = isOpen ? (isRunning ? "It is still going." : "It lasted to the end of the year.") : "\(day(row.upperBound).told) was a day off."
        return StoryText(kicker: "You trained", value: Double(row.count), unit: "days in a row",
                         caption: "\(day(row.lowerBound).told) to \(day(row.upperBound - 1).told). " + end)
    }

    func comebackText(_ gap: Range<Int>) -> StoryText {
        StoryText(kicker: "Back on \(day(gap.upperBound).told). Since then", value: Double(rhythm.workoutsSince),
                  unit: rhythm.workoutsSince == 1 ? "workout" : "workouts",
                  caption: "Before that, \(gap.count) days without one." + (comeback.map { " It started again with \($0.name), \(durationHM($0.minutes))." } ?? ""))
    }

    func heartText(_ heart: YearHeart) -> StoryText {
        let isMillions = heart.beats >= 1_000_000
        let calm = heart.beats / 60 / 60
        let resting = calm >= 48 ? counted(Int((calm / 24).rounded()), "day", "days") : counted(Int(calm.rounded()), "hour", "hours")
        let coverage = heart.counted < heart.workouts ? " Counted in \(heart.counted) of \(heart.workouts) workouts." : ""
        return StoryText(kicker: "While you trained, your heart beat", value: isMillions ? heart.beats / 1_000_000 : heart.beats,
                         format: isMillions ? { String(format: "%.2f", $0) } : { Int($0.rounded()).formatted() }, unit: isMillions ? "million times" : "times",
                         caption: "The rings beat at your average, \(Int(heart.perMinute.rounded())) a minute. A heart at 60 a minute needs \(resting) for that." + coverage)
    }

    func economyText(_ row: SeasonTechnique.Row, _ speeds: ClosedRange<Double>) -> StoryText {
        let paces = [speeds.upperBound, speeds.lowerBound].compactMap { MMSS.pace(speed: $0, over: 1000) }.joined(separator: " and ")
        let side = SeasonTechnique.perSide
        return StoryText(kicker: "Each heartbeat now carries you", value: row.change.recent, format: { String(format: "%.2f", $0) }, unit: "m",
                         caption: "The average of your last \(side) runs between \(paces) /km. For the first \(side), from \(row.since.told) on, it was \(String(format: "%.2f", row.change.before)) m.")
    }

    func liftText(_ lift: YearLift) -> StoryText {
        let rest = lift.sessions - lift.counted
        return StoryText(kicker: "You lifted", value: lift.kg / 1000, format: { String(format: "%.1f", $0) }, unit: "t",
                         caption: "\(counted(lift.sets, "set", "sets")) in \(lift.counted) strength workouts, reps times weight."
                            + (rest > 0 ? " \(rest) more recorded no weight." : ""))
    }

    func markerText(_ marker: MarkerMilestone, _ metric: PerformanceMetric) -> StoryText {
        StoryText(kicker: marker.headline(metric), value: marker.to, format: metric.format, unit: metric.unit,
                  caption: "On \(marker.since.told) it was \(metric.format(marker.from)) \(metric.unit).")
    }

    var streakText: StoryText {
        StoryText(kicker: "On plan", value: Double(streak), unit: "weeks", caption: "In a row, your longest stretch of \(year). The squirrel keeps count in acorns.")
    }

    var finaleTitle: String {
        guard isRunning else { return "That was \(year)" }
        return daysLeft == 0 ? "\(year) ends today" : "\(year) has \(counted(daysLeft, "day", "days")) left"
    }

    /// The first and the last workout, by name.
    var finaleLine: String {
        guard let first = ends?.first, let last = ends?.last else { return "" }
        if volume.workouts == 1 { return "\(first.name) on \(first.day.told) was its one workout\(isRunning ? " so far" : "")." }
        if !isRunning, first.name == last.name { return "It began and ended with \(first.name), on \(first.day.told) and \(last.day.told)." }
        return "It began with \(first.name) on \(first.day.told). " + (isRunning ? "The latest was \(last.name) on \(last.day.told)." : "\(last.name) on \(last.day.told) closed it.")
    }
}

extension YearTrait {
    var title: String {
        switch kind {
        case .shortHaul: "Short-Haul Specialist"
        case .longHaul: "Long-Hauler"
        case .early: "Early Bird"
        case .late: "Late Shift"
        case .weekend: "Weekend Shift"
        case .daily: "Daily Regular"
        case .purist:
            switch family {
            case .swim: "Pure Swimmer"
            case .bike: "Pure Cyclist"
            case .run: "Pure Runner"
            default: "Pure Lifter"
            }
        case .allRound: "All-Rounder"
        }
    }

    /// Follows the share: "52 % of your workouts took less than 30 minutes".
    var evidence: String {
        switch kind {
        case .shortHaul: "of your workouts took less than \(Int(Self.shortMinutes)) minutes"
        case .longHaul: "of your hours came in workouts of \(Int(Self.longMinutes / 60)) hours or more"
        case .early: "of your workouts began between \(Self.earlyHours.lowerBound) and \(Self.earlyHours.upperBound) in the morning"
        case .late: "of your workouts began after \(Self.lateHour):00"
        case .weekend: "of your hours fell on a Saturday or Sunday"
        case .daily: "of all days had a workout"
        case .purist:
            switch family {
            case .swim: "of your hours were swimming"
            case .bike: "of your hours were cycling"
            case .run: "of your hours were running"
            default: "of your hours were strength training"
            }
        case .allRound: "of your hours, at least, went to each of swim, bike and run"
        }
    }
}

private extension String {
    /// "Half marathon" inside a sentence; "10 km" stays.
    var lowercasedWord: String { first?.isLetter == true ? prefix(1).lowercased() + dropFirst() : self }
}

import Foundation

// MARK: - Party summary
//
// The one thing a party sends to the other athlete's device: a name, year totals and bests.
// What arrives comes from a stranger's device as far as this app knows, so it is bounded,
// checked field by field and dropped as a whole when anything in it can't be true.

nonisolated struct PartySummary: Codable, Equatable, Sendable {
    /// Raised whenever a summary of the version before would be read wrongly.
    static let version = 1
    static let maxBytes = 8_192

    struct Sport: Codable, Equatable, Identifiable, Sendable {
        let family: SportFamily
        let workouts: Int
        let minutes: Int
        /// In metres; nil for a sport without a distance.
        let meters: Int?
        /// The longest single distance, in metres.
        let longestMeters: Int?
        var id: SportFamily { family }
    }

    struct Run: Codable, Equatable, Identifiable, Sendable {
        let meters: Double
        let seconds: Int
        var id: Double { meters }
    }

    var name: String
    let year: Int
    /// How many days of the year it covers, from January 1 on.
    let days: Int
    /// Whether the records reach back to January 1.
    let isComplete: Bool
    let workouts: Int
    let minutes: Int
    let trainedDays: Int
    let sports: [Sport]
    let runs: [Run]

    static let runDistances: [Double] = [5_000, 10_000, 21_097.5, 42_195]

    // MARK: On the wire

    enum Failure: Error, Equatable {
        /// Written by a version this one can't read.
        case version(Int)
        case unreadable
    }

    private struct Versioned: Codable { let version: Int }
    private struct Envelope: Codable {
        let version: Int
        let summary: PartySummary
    }

    func encoded() throws -> Data { try JSONEncoder().encode(Envelope(version: Self.version, summary: self)) }

    /// The summary in `data`, or why it isn't shown.
    static func read(_ data: Data) throws(Failure) -> PartySummary {
        guard data.count <= maxBytes, let version = try? JSONDecoder().decode(Versioned.self, from: data).version
        else { throw .unreadable }
        guard version == Self.version else { throw .version(version) }
        guard var summary = try? JSONDecoder().decode(Envelope.self, from: data).summary, summary.isPlausible
        else { throw .unreadable }
        summary.name = cleanName(summary.name) ?? "Your friend"
        return summary
    }

    private var isPlausible: Bool {
        guard (1970...2200).contains(year), (1...366).contains(days),
              (0...days * 1440).contains(minutes), (0...days * 50).contains(workouts), (0...min(days, workouts)).contains(trainedDays),
              sports.count <= SportFamily.allCases.count, Set(sports.map(\.family)).count == sports.count,
              runs.count <= Self.runDistances.count, Set(runs.map(\.meters)).count == runs.count else { return false }
        return sports.allSatisfy { sport in
            (1...days * 50).contains(sport.workouts) && (0...days * 1440).contains(sport.minutes)
                && sport.meters.map { (1...days * 1_000_000).contains($0) } ?? true
                && sport.longestMeters.map { $0 >= 1 && $0 <= sport.meters ?? 0 } ?? true
        } && runs.allSatisfy { run in
            // Nobody runs faster than 7 m/s over 5 km.
            Self.runDistances.contains(run.meters) && (Int(run.meters / 7)...7 * 86_400).contains(run.seconds)
        }
    }

    static let longestName = 24

    /// A name on one line without anything invisible, short enough for a page and for a
    /// Bonjour name; nil when nothing is left of it.
    static func cleanName(_ text: String) -> String? {
        let visible = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: scalar == "\u{200D}"
            default: true
            }
        }
        var name = String(String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestName))
        while name.utf8.count > 60 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

extension PartySummary {
    @MainActor
    init(name: String, volume: SeasonVolume, items: [ActivityListItem], season: Season, isComplete: Bool, pace: PaceCurve.Curve) {
        self.name = Self.cleanName(name) ?? ""
        year = season.year
        days = max(Calendar.current.dateComponents([.day], from: season.start, to: season.end).day ?? 0, 1)
        self.isComplete = isComplete
        workouts = volume.workouts
        minutes = Int(volume.minutes.rounded())
        trainedDays = volume.trainedDays
        var longest: [SportFamily: Double] = [:]
        for item in items where season.contains(item.start) {
            for part in item.contributions { longest[part.family] = max(longest[part.family] ?? 0, part.distanceKm) }
        }
        sports = volume.sports.filter { SportFamily.selectable.contains($0.family) }.map { sport in
            func meters(_ km: Double) -> Int? {
                sport.family == .strength || km < 0.001 ? nil : Int((km * 1000).rounded())
            }
            return Sport(family: sport.family, workouts: sport.sessions, minutes: Int(sport.minutes.rounded()),
                         meters: meters(sport.distanceKm), longestMeters: meters(longest[sport.family] ?? 0))
        }
        // While runs are missing their times, nobody knows which was the fastest.
        runs = pace.notLoaded.isEmpty ? pace.points.filter { Self.runDistances.contains($0.meters) }
            .map { Run(meters: $0.meters, seconds: Int($0.seconds.rounded())) } : []
    }
}

// MARK: - Comparison

/// Two summaries of the same days side by side. A value one of them lacks is not recorded:
/// never zero, never behind. Nothing adds up to a winner.
nonisolated struct PartyComparison: Equatable, Sendable {
    /// The host stands on the left on both devices, so two held side by side show the same.
    enum Side: Sendable { case left, right }

    struct Pair: Equatable, Sendable {
        let left: Int?
        let right: Int?
        /// Who is ahead; nil when both are level, one isn't recorded or it can't be said.
        let ahead: Side?
        var difference: Int { abs((left ?? 0) - (right ?? 0)) }
    }

    enum Page: Hashable, CaseIterable, Sendable {
        case opening, hours, days, distances, longest, runs, finale
    }

    let left: PartySummary
    let right: PartySummary

    /// Nil unless both cover the same days.
    init?(left: PartySummary, right: PartySummary) {
        guard left.year == right.year, left.days == right.days else { return nil }
        (self.left, self.right) = (left, right)
    }

    /// With records that begin during the year a total may miss some of it, so nobody is
    /// said to be ahead.
    var isFair: Bool { left.isComplete && right.isComplete }

    private func pair(_ left: Int?, _ right: Int?, lessIsAhead: Bool = false) -> Pair {
        var ahead: Side?
        if isFair, let left, let right, left != right { ahead = (left > right) != lessIsAhead ? .left : .right }
        return Pair(left: left, right: right, ahead: ahead)
    }

    var minutes: Pair { pair(left.minutes, right.minutes) }
    var trainedDays: Pair { pair(left.trainedDays, right.trainedDays) }

    /// A row per sport one of them has it for, in kilometres as they are shown.
    var distances: [(family: SportFamily, pair: Pair)] { sports { $0.meters } }
    /// In metres; the one day someone went furthest.
    var longest: [(family: SportFamily, pair: Pair)] { sports { $0.longestMeters } }

    private func sports(_ value: (PartySummary.Sport) -> Int?) -> [(family: SportFamily, pair: Pair)] {
        SportFamily.triathlon.compactMap { family in
            func km(_ summary: PartySummary) -> Int? {
                summary.sports.first { $0.family == family }.flatMap(value).map { Self.shown($0, family) }
            }
            let (a, b) = (km(left), km(right))
            return a == nil && b == nil ? nil : (family, pair(a, b))
        }
    }

    /// Rounded to the 100 m the pages show, so what reads level is level.
    private static func shown(_ meters: Int, _ family: SportFamily) -> Int {
        Int((Double(meters) / 100).rounded()) * 100
    }

    /// In seconds, a row per distance one of them has run.
    var runs: [(meters: Double, pair: Pair)] {
        PartySummary.runDistances.compactMap { meters in
            func seconds(_ summary: PartySummary) -> Int? { summary.runs.first { $0.meters == meters }?.seconds }
            let (a, b) = (seconds(left), seconds(right))
            return a == nil && b == nil ? nil : (meters, pair(a, b, lessIsAhead: true))
        }
    }

    // MARK: Together

    var togetherMinutes: Int { left.minutes + right.minutes }
    var togetherWorkouts: Int { left.workouts + right.workouts }
    /// In metres, over swimming, cycling and running.
    var togetherMeters: Int {
        (left.sports + right.sports).filter { SportFamily.triathlon.contains($0.family) }.reduce(0) { $0 + ($1.meters ?? 0) }
    }

    /// A page needs a row both have, or it compares nothing.
    var pages: [Page] {
        Page.allCases.filter { page in
            switch page {
            case .opening, .hours, .finale: true
            case .days: left.trainedDays > 0 && right.trainedDays > 0
            case .distances: distances.contains { $0.pair.isBoth }
            case .longest: longest.contains { $0.pair.isBoth }
            case .runs: runs.contains { $0.pair.isBoth }
            }
        }
    }
}

nonisolated extension PartyComparison.Pair {
    var isBoth: Bool { left != nil && right != nil }
}

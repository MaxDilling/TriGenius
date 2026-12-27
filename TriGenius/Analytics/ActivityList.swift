import Foundation

// MARK: - Activity list
//
// Every workout, done or planned, as the calendar's list shows it: each record
// reduced to what its row and its week's totals need, then searched, filtered
// (`ActivityFilter`), split at today and grouped into training weeks. Under a sport
// filter a multisport session is listed whole but its week totals count only that
// sport's legs, as in `TrainingVolume`.

struct ActivityListItem: Identifiable, Sendable {
    struct Amounts: Sendable {
        var load: TrainingLoad
        var distanceKm: Double
        var durationMinutes: Double
    }

    /// What only an open plan has.
    struct Plan: Sendable {
        let isEstimated: Bool
        let isDistanceEstimated: Bool
        let repeats: Bool
        let isLighter: Bool
        /// The session as it will be done (`WorkoutRecord.expected`), which the totals count.
        let expected: Amounts
    }

    let id: String
    /// The effective slot's day plus its start minute — the list's sort key.
    let start: Date
    let name: String
    let family: SportFamily
    let durationMinutes: Double
    let distanceKm: Double
    let load: TrainingLoad
    let contributions: [(family: SportFamily, tss: Double, distanceKm: Double, durationMinutes: Double)]
    let isMultisport: Bool
    /// Nil once the session is done.
    let plan: Plan?
    /// Name, sports and month + year in one string, so a keystroke only runs `contains`.
    let searchText: String

    /// `strengthSets` as in `StrengthPoints.load`, from `TrainingDataStore.performedStrength`.
    init(_ record: WorkoutRecord, strengthSets: [StrengthSets.SetRow]?) {
        id = record.id
        start = record.date.addingTimeInterval(Double(record.startMinute ?? 0) * 60)
        name = record.name
        family = SportFamily(sportKey: record.sport)
        durationMinutes = record.durationMinutes
        distanceKm = record.distanceKm
        load = StrengthPoints.load(tss: record.tss ?? 0, entered: record.hasEnteredTSS, strengthSets: strengthSets)
        contributions = record.sportContributions
        isMultisport = !record.segmentsJSON.isEmpty
        plan = nil
        searchText = Self.searchText(record, sports: contributions.map(\.family) + [family])
    }

    /// An open plan, with its targets through the display bridge.
    @MainActor
    init(plan record: WorkoutRecord, recovery: Set<Date>, thresholds: PerformanceSnapshot) {
        id = record.id
        start = record.date.addingTimeInterval(Double(record.startMinute ?? 0) * 60)
        name = record.name
        family = record.family
        let distance = record.plannedDistance
        durationMinutes = record.plannedDurationMinutes
        distanceKm = (distance?.meters ?? 0) / 1000
        load = record.plannedLoad
        let expected = record.expected(recovery, thresholds: thresholds)
        contributions = expected.plannedContributions
        isMultisport = contributions.count > 1
        plan = Plan(isEstimated: record.isEstimatedTSS, isDistanceEstimated: distance?.source != .fixed,
                    repeats: record.isRecurring, isLighter: record.isLighter(recovery),
                    expected: expected === record
                        ? Amounts(load: load, distanceKm: distanceKm, durationMinutes: durationMinutes)
                        : Amounts(load: expected.plannedLoad, distanceKm: (expected.plannedDistance?.meters ?? 0) / 1000,
                                  durationMinutes: expected.plannedDurationMinutes))
        searchText = Self.searchText(record, sports: contributions.map(\.family) + [family])
    }

    private static func searchText(_ record: WorkoutRecord, sports: [SportFamily]) -> String {
        ([record.name] + Set(sports).map(\.displayName) + [record.date.formatted(.dateTime.month(.wide).year())])
            .joined(separator: " ")
    }

    /// A row's second line: load, duration, distance.
    @MainActor var summary: String {
        var parts: [String] = []
        if let load = load.label(planned: plan != nil, approximate: plan?.isEstimated == true) { parts.append(load) }
        if plan == nil || durationMinutes > 0 { parts.append(durationHM(durationMinutes)) }
        // As on a plan's page, an estimated distance only where it is the session's measure.
        if distanceKm > 0, plan?.isDistanceEstimated != true || family == .run || family == .swim {
            parts.append((plan?.isDistanceEstimated == true ? "~" : "") + family.distanceLabel(distanceKm))
        }
        return parts.joined(separator: " · ")
    }

    /// What the session adds to a total.
    var counted: Amounts {
        plan?.expected ?? Amounts(load: load, distanceKm: distanceKm, durationMinutes: durationMinutes)
    }
}

/// One training week's sessions; the running week comes twice, with what is still planned
/// and with what lies behind.
struct ActivityWeek: Identifiable {
    struct ID: Hashable {
        let weekStart: Date
        let isUpcoming: Bool
    }

    struct Totals {
        var load = TrainingLoad()
        var distanceKm = 0.0
        var durationMinutes = 0.0
        var sessions = 0
    }

    let id: ID
    let items: [ActivityListItem]
    /// Of the plans in an upcoming week, of the sessions done in a past one: never of both.
    let totals: Totals
    var weekStart: Date { id.weekStart }
}

/// The list on both sides of today, each newest first.
struct ActivityTimeline {
    /// The open plans from today on.
    let upcoming: [ActivityWeek]
    /// Everything done, and the plans of past days that weren't.
    let past: [ActivityWeek]
    var isEmpty: Bool { upcoming.isEmpty && past.isEmpty }
}

enum ActivityFilter: Hashable {
    case all, sport(SportFamily), multisport

    static let allCases = [all] + SportFamily.allCases.filter { $0 != .other }.map(sport) + [multisport, sport(.other)]

    var sport: SportFamily? { if case .sport(let s) = self { s } else { nil } }

    var label: String {
        switch self {
        case .all: "All sports"
        case .sport(let s): s.displayName
        case .multisport: "Multisport"
        }
    }

    func matches(_ item: ActivityListItem) -> Bool {
        switch self {
        case .all: true
        case .sport(let s): item.contributions.contains { $0.family == s }
        case .multisport: item.isMultisport
        }
    }
}

enum ActivityList {

    /// The items matching `filter` and every word of `query`, split at `today`.
    /// `items` newest first.
    static func timeline(_ items: [ActivityListItem], filter: ActivityFilter, query: String,
                         today: Date = .now) -> ActivityTimeline {
        let day = Calendar.current.startOfDay(for: today)
        let isUpcoming = { (item: ActivityListItem) in item.plan != nil && item.start >= day }
        return ActivityTimeline(
            upcoming: weeks(items.filter(isUpcoming), isUpcoming: true, filter: filter, query: query),
            past: weeks(items.filter { !isUpcoming($0) }, isUpcoming: false, filter: filter, query: query))
    }

    private static func weeks(_ items: [ActivityListItem], isUpcoming: Bool, filter: ActivityFilter,
                              query: String) -> [ActivityWeek] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var groups: [(weekStart: Date, items: [ActivityListItem])] = []
        for item in items {
            guard filter.matches(item),
                  words.allSatisfy(item.searchText.localizedStandardContains) else { continue }
            let weekStart = TrainingVolume.weekStart(of: item.start)
            if groups.last?.weekStart == weekStart { groups[groups.count - 1].items.append(item) }
            else { groups.append((weekStart, [item])) }
        }
        return groups.map { group in
            ActivityWeek(id: .init(weekStart: group.weekStart, isUpcoming: isUpcoming), items: group.items,
                         totals: totals(group.items.filter { isUpcoming || $0.plan == nil }, sport: filter.sport))
        }
    }

    /// Whole sessions without a sport filter; with one, only that sport's legs.
    static func totals(_ items: [ActivityListItem], sport: SportFamily?) -> ActivityWeek.Totals {
        var t = ActivityWeek.Totals()
        for item in items {
            guard let sport else {
                t.load += item.counted.load
                t.distanceKm += item.counted.distanceKm
                t.durationMinutes += item.counted.durationMinutes
                t.sessions += 1
                continue
            }
            for c in item.contributions where c.family == sport {
                t.load += item.isMultisport ? TrainingLoad(tss: c.tss) : item.counted.load
                t.distanceKm += c.distanceKm
                t.durationMinutes += c.durationMinutes
                t.sessions += 1
            }
        }
        return t
    }
}

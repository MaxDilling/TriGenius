import Foundation

// MARK: - Activity list
//
// The completed-activity history as the Activities screen shows it: each record
// reduced to what its row and its week's totals need, then searched, filtered
// (`ActivityFilter`) and grouped into training weeks. Under a sport filter a
// multisport session is listed whole but its week totals count only that sport's
// legs, as in `TrainingVolume`.

struct ActivityListItem: Identifiable, Sendable {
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
        let sports = Set(contributions.map(\.family) + [family]).map(\.displayName)
        searchText = ([record.name] + sports + [record.date.formatted(.dateTime.month(.wide).year())])
            .joined(separator: " ")
    }
}

struct ActivityWeek: Identifiable {
    struct Totals {
        var load = TrainingLoad()
        var distanceKm = 0.0
        var durationMinutes = 0.0
        var sessions = 0
    }

    let weekStart: Date
    let items: [ActivityListItem]
    let totals: Totals
    var id: Date { weekStart }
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

    /// The items matching `filter` and every word of `query`, grouped by training
    /// week. `items` newest first; weeks come out newest first too.
    static func weeks(_ items: [ActivityListItem], filter: ActivityFilter, query: String) -> [ActivityWeek] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var groups: [(weekStart: Date, items: [ActivityListItem])] = []
        for item in items {
            guard filter.matches(item),
                  words.allSatisfy(item.searchText.localizedStandardContains) else { continue }
            let weekStart = TrainingVolume.weekStart(of: item.start)
            if groups.last?.weekStart == weekStart { groups[groups.count - 1].items.append(item) }
            else { groups.append((weekStart, [item])) }
        }
        return groups.map { ActivityWeek(weekStart: $0.weekStart, items: $0.items, totals: totals($0.items, sport: filter.sport)) }
    }

    /// Whole sessions without a sport filter; with one, only that sport's legs.
    static func totals(_ items: [ActivityListItem], sport: SportFamily?) -> ActivityWeek.Totals {
        var t = ActivityWeek.Totals()
        for item in items {
            guard let sport else {
                t.load += item.load
                t.distanceKm += item.distanceKm
                t.durationMinutes += item.durationMinutes
                t.sessions += 1
                continue
            }
            for c in item.contributions where c.family == sport {
                t.load += item.isMultisport ? TrainingLoad(tss: c.tss) : item.load
                t.distanceKm += c.distanceKm
                t.durationMinutes += c.durationMinutes
                t.sessions += 1
            }
        }
        return t
    }
}

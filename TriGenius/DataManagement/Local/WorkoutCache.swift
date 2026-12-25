import Foundation

// MARK: - Workout cache
//
// What is derived from a completed workout's `streamsData` and too slow to derive on
// every look (tens of ms per session): one JSON file per workout in Caches —
// device-local, outside SwiftData, built whenever a file is missing. A workout that
// yields nothing caches as an empty list. A changed derivation needs a new `folder`,
// or devices keep the files of the old one.

nonisolated struct WorkoutCache<Value: Codable & Sendable>: Sendable {
    /// A workout's streams by sport: its own, or one per leg of a multisport session.
    struct Source: Sendable {
        let family: SportFamily
        let streams: Data
        /// As recorded, before any edit.
        let distanceKm: Double
    }

    let folder: WorkoutCaches.Folder
    /// The sports it derives from; other workouts get no file.
    let families: Set<SportFamily>
    let build: @Sendable (Source, [WorkoutStreams.Metric: [Double?]]) -> Value?

    /// Every completed workout since `since` (nil for all of them) with its values, the
    /// newest first; drops the files of workouts no longer stored.
    @concurrent func entries(since: Date?) async -> [(item: ActivityListItem, values: [Value])] {
        let items = await TrainingDataStore.shared.activityListItems()
            .filter { item in item.contributions.contains { families.contains($0.family) } }
        let directory = folder.url
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cached = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        for orphan in cached.subtracting(items.map { WorkoutCaches.file($0.id) }) { folder.remove(orphan) }

        let wanted = items.filter { item in since.map { item.start >= $0 } ?? true }
        var values: [String: [Value]] = [:]
        for item in wanted where cached.contains(WorkoutCaches.file(item.id)) {
            let file = directory.appending(path: WorkoutCaches.file(item.id))
            values[item.id] = try? JSONDecoder().decode([Value].self, from: Data(contentsOf: file))
        }
        let missing = wanted.map(\.id).filter { values[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 16) where !Task.isCancelled {
            let batch = await Self.sources(Array(missing[start..<min(start + 16, missing.count)]))
            await withTaskGroup(of: (String, [Value]).self) { group in
                for (id, legs) in batch {
                    group.addTask {
                        (id, legs.filter { families.contains($0.family) }
                            .compactMap { build($0, WorkoutStreams.decode($0.streams) ?? [:]) })
                    }
                }
                for await (id, built) in group {
                    try? JSONEncoder().encode(built).write(to: directory.appending(path: WorkoutCaches.file(id)), options: .atomic)
                    values[id] = built
                }
            }
        }
        return wanted.compactMap { item in values[item.id].map { (item, $0) } }
    }

    @MainActor private static func sources(_ ids: [String]) -> [(id: String, legs: [Source])] {
        ids.map { id in
            guard let record = TrainingDataStore.shared.activity(id: id) else { return (id, []) }
            let legs = record.segments
            guard legs.isEmpty else {
                return (id, legs.filter { !$0.isTransition }.map {
                    Source(family: $0.family, streams: $0.streamsData, distanceKm: $0.distanceKm)
                })
            }
            return (id, [Source(family: SportFamily(sportKey: record.sport), streams: record.streamsData,
                                distanceKm: Coerce.double(record.detailsJSON.jsonObject?["distance_km"]) ?? 0)])
        }
    }
}

nonisolated extension WorkoutCache where Value == RouteLine {
    /// The heatmap's lines.
    static let routes = WorkoutCache(folder: .routes, families: Set(SportFamily.allCases)) {
        RouteLine(family: $0.family, streams: $1)
    }
}

nonisolated extension WorkoutCache where Value == PaceCurve.Efforts {
    /// Every run's fastest times.
    static let paceCurve = WorkoutCache(folder: .paceCurve, families: [.run]) {
        PaceCurve.efforts(streams: $1, distanceKm: $0.distanceKm)
    }
}

/// All `WorkoutCache`s at once, for the store.
nonisolated enum WorkoutCaches {
    enum Folder: String, CaseIterable {
        case routes
        case paceCurve = "pace_curve"

        var url: URL { URL.cachesDirectory.appending(path: rawValue) }

        fileprivate func remove(_ file: String) {
            try? FileManager.default.removeItem(at: url.appending(path: file))
        }
    }

    /// Called wherever a workout's streams are rewritten, so its files are rebuilt.
    static func invalidate(_ id: String) {
        for folder in Folder.allCases { folder.remove(file(id)) }
    }

    static func clear() {
        for folder in Folder.allCases { try? FileManager.default.removeItem(at: folder.url) }
    }

    fileprivate static func file(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
    }
}

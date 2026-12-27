import Foundation

// MARK: - Stream cache
//
// What a screen needs of every workout's streams, computed once: one JSON file per workout
// in Caches — device-local, outside SwiftData, built from `streamsData` (tens of ms per
// session) whenever a file is missing.

nonisolated struct StreamCache<Value: Codable & Sendable>: Sendable {
    /// A workout's streams by sport: its own, or one per leg of a multisport session
    /// (transitions aside).
    typealias Legs = [(family: SportFamily, streams: Data)]

    private let directory: URL
    private let build: @Sendable (Legs) -> Value

    /// A changed computation needs a new `name`.
    init(name: String, build: @escaping @Sendable (Legs) -> Value) {
        directory = .cachesDirectory.appending(path: name)
        self.build = build
    }

    /// The value of each workout in `ids`.
    @concurrent func values(of ids: [String]) async -> [String: Value] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values: [String: Value] = [:]
        for id in ids {
            if let data = try? Data(contentsOf: url(id)) { values[id] = try? JSONDecoder().decode(Value.self, from: data) }
        }
        let missing = ids.filter { values[$0] == nil }
        for start in stride(from: 0, to: missing.count, by: 16) where !Task.isCancelled {
            let batch = await Self.sources(Array(missing[start..<min(start + 16, missing.count)]))
            await withTaskGroup(of: (String, Value).self) { group in
                for (id, legs) in batch { group.addTask { (id, build(legs)) } }
                for await (id, value) in group {
                    try? JSONEncoder().encode(value).write(to: url(id), options: .atomic)
                    values[id] = value
                }
            }
        }
        return values
    }

    /// Drops the files of all workouts but `ids`.
    func keepOnly(_ ids: some Sequence<String>) {
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        for orphan in files.subtracting(ids.map(Self.file)) { try? FileManager.default.removeItem(at: directory.appending(path: orphan)) }
    }

    func invalidate(_ id: String) { try? FileManager.default.removeItem(at: url(id)) }
    func clear() { try? FileManager.default.removeItem(at: directory) }

    private func url(_ id: String) -> URL { directory.appending(path: Self.file(id)) }

    private static func file(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
    }

    @MainActor private static func sources(_ ids: [String]) -> [(id: String, legs: Legs)] {
        ids.map { id in
            guard let record = TrainingDataStore.shared.activity(id: id) else { return (id, []) }
            let legs = record.segments
            guard legs.isEmpty else {
                return (id, legs.filter { !$0.isTransition }.map { ($0.family, $0.streamsData) })
            }
            return (id, [(SportFamily(sportKey: record.sport), record.streamsData)])
        }
    }
}

nonisolated enum StreamCaches {
    /// Called wherever a workout's streams are rewritten, so its values are rebuilt.
    static func invalidate(_ id: String) {
        StreamCache.routes.invalidate(id)
        StreamCache.gradeAdjustedPace.invalidate(id)
    }

    static func keepOnly(_ ids: [String]) {
        StreamCache.routes.keepOnly(ids)
        StreamCache.gradeAdjustedPace.keepOnly(ids)
    }

    static func clear() {
        StreamCache.routes.clear()
        StreamCache.gradeAdjustedPace.clear()
    }
}

nonisolated extension StreamCache where Value == [RouteLine] {
    /// Every workout's `RouteLine`s; empty without a GPS track.
    static var routes: StreamCache {
        StreamCache(name: "routes") { legs in
            legs.compactMap { RouteLine(family: $0.family, streams: WorkoutStreams.decode($0.streams) ?? [:]) }
        }
    }

    /// The lines of every completed workout since `since` (nil for all of them) and before
    /// `before`; drops the files of workouts no longer stored.
    @concurrent static func routeLines(since: Date?, before: Date = .distantFuture) async -> [RouteLine] {
        let items = await TrainingDataStore.shared.activityListItems()
        StreamCaches.keepOnly(items.map(\.id))
        let ids = items.filter { $0.start >= since ?? .distantPast && $0.start < before }.map(\.id)
        let lines = await routes.values(of: ids)
        return ids.flatMap { lines[$0] ?? [] }
    }
}

nonisolated extension StreamCache where Value == PaceCurve.Efforts {
    /// A run's fastest times at its grade-adjusted pace, a multisport session's over its run legs.
    static var gradeAdjustedPace: StreamCache {
        StreamCache(name: "grade_adjusted_pace") { legs in
            PaceCurve.merge(legs.filter { $0.family == .run }.map {
                PaceCurve.gradeAdjustedEfforts(WorkoutStreams.decode($0.streams) ?? [:])
            }) ?? PaceCurve.Efforts(leftOut: .noElevation)
        }
    }
}

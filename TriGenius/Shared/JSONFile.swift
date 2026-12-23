import Foundation

// MARK: - JSON file
//
// One device-local JSON file in Application Support. Writes and deletes run in order
// on one queue, so a delete can never be overtaken by a write issued before it.

nonisolated struct JSONFile: Sendable {
    let url: URL

    private static let queue = DispatchQueue(label: "trigenius.json-file", qos: .utility)

    init(_ name: String) {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appending(path: name)
    }

    /// The stored object, nil when there is no file or it isn't JSON.
    func load() -> Any? {
        Self.queue.sync { try? Data(contentsOf: url) }.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    func save(_ object: Any) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return }
        Self.queue.async { [url] in try? data.write(to: url, options: .atomic) }
    }

    func delete() {
        Self.queue.async { [url] in try? FileManager.default.removeItem(at: url) }
    }
}

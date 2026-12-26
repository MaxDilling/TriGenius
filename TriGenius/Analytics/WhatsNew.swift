import Foundation

// MARK: - What's new
//
// Which releases an update brought the athlete (`WhatsNew.releases` holds their content).
// Versions, never build numbers: several builds of one version go to TestFlight.

nonisolated enum WhatsNew {

    struct Release: Equatable, Identifiable, Sendable {
        struct Feature: Equatable, Sendable {
            let icon: String, title: String, text: String
        }
        let version: String
        let features: [Feature]
        var id: String { version }
    }

    /// The releases after `lastSeen` up to `current`, newest first. Without a `lastSeen` the
    /// app was either just installed, which is no news, or it `isUpdate` from a version that
    /// kept none.
    static func unseen(_ releases: [Release], lastSeen: String?, current: String, isUpdate: Bool) -> [Release] {
        guard lastSeen != nil || isUpdate else { return [] }
        return releases
            .filter { release in
                !isNewer(release.version, than: current) && lastSeen.map { isNewer(release.version, than: $0) } ?? true
            }
            .sorted { isNewer($0.version, than: $1.version) }
    }

    /// By number, so 0.10 comes after 0.9, and 1.0 is 1.0.0.
    static func isNewer(_ version: String, than other: String) -> Bool {
        func parts(_ version: String) -> [Int] {
            var parts = version.split(separator: ".").map { Int($0) ?? 0 }
            while parts.last == 0 { parts.removeLast() }
            return parts
        }
        return parts(other).lexicographicallyPrecedes(parts(version))
    }
}

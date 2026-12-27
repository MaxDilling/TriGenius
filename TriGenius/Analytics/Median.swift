import Foundation

extension Sequence where Element == Double {
    /// The middle value, between two the mean of both; nil without any.
    nonisolated var median: Double? {
        let sorted = sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

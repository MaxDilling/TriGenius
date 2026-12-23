import Foundation

// MARK: - Data Source (read) & Write Target

/// A *read* source: where athlete history is pulled from. Multiple can be active
/// at once (parallel read), merged into the local store.
enum DataSource: String, CaseIterable, Identifiable {
    case appleHealth = "Apple Health"
    case garmin = "Garmin"

    var id: String { rawValue }
    var displayName: String { rawValue }
    var icon: String {
        switch self {
        case .garmin: return "antenna.radiowaves.left.and.right"
        case .appleHealth: return "heart.text.square"
        }
    }

    /// The read source behind a stored record's `source` key.
    init?(storedSource: String) {
        switch storedSource {
        case "garmin": self = .garmin
        case "healthkit": self = .appleHealth
        default: return nil
        }
    }
}

/// A *write* target: where the coach's planned workouts are pushed. Exactly one is
/// active at a time; decoupled from the read sources so the athlete can read from
/// Garmin yet schedule onto the Apple Watch (and vice-versa). Extensible — new
/// providers implement `WorkoutSyncTarget` and add a case here.
enum WriteTarget: String, CaseIterable, Identifiable {
    case garmin = "Garmin"
    case appleWatch = "Apple Watch"

    var id: String { rawValue }
    var displayName: String { rawValue }
    /// The token used as the key in `WorkoutRecord.externalRefs`.
    var refKey: String {
        switch self {
        case .garmin: return "garmin"
        case .appleWatch: return "appleWatch"
        }
    }
    /// Apple Watch (WorkoutKit) is iOS/watchOS only.
    var isSupportedOnThisPlatform: Bool {
        switch self {
        case .garmin: return true
        case .appleWatch:
            #if os(iOS)
            return true
            #else
            return false
            #endif
        }
    }
}

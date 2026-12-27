import Foundation

// MARK: - What's new, by version
//
// Written by hand for each version (how: docs/app.md, "What's new").

extension WhatsNew {
    static let releases = [
        Release(version: "0.6.0", features: [
            .init(icon: "repeat", title: "Workouts that repeat",
                  text: "Repeat a workout on fixed weekdays, and keep your favorites in a library."),
            .init(icon: "calendar.badge.plus", title: "Free days, planned with you",
                  text: "Your coach suggests sessions for the next 7 days, and you pick."),
            .init(icon: "dumbbell", title: "Strength counts",
                  text: "Hard sets now add to your Fitness, and Auto weight follows your last sessions."),
            .init(icon: "leaf", title: "Lighter recovery weeks",
                  text: "Sessions in a recovery week of your season plan get lighter on their own."),
            .init(icon: "figure.run", title: "Best running times",
                  text: "Your fastest time for each distance, in Statistics."),
            .init(icon: "rectangle.grid.1x2", title: "Your dashboard, your order",
                  text: "Hold a card to move or remove it. New Trends cards show what has changed."),
            .init(icon: "target", title: "Your week at a glance",
                  text: "One card shows what is done and what is missing. A squirrel counts your weeks on plan."),
        ]),
    ]

    /// What one update brought, newest first.
    struct News: Identifiable {
        let releases: [Release]
        var id: String? { releases.first?.version }
    }

    private static let seenKey = "whats_new_seen_version"
    private static var current: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// What to show at this launch. An accepted disclaimer tells an update from a fresh
    /// install: every version asked for it first.
    static func atLaunch() -> News? {
        let defaults = UserDefaults.standard
        let new = unseen(releases, lastSeen: defaults.string(forKey: seenKey), current: current,
                         isUpdate: defaults.bool(forKey: "medical_disclaimer_accepted"))
        guard !new.isEmpty else {
            markSeen()
            return nil
        }
        return News(releases: new)
    }

    /// An older build never takes the mark back.
    static func markSeen() {
        let seen = UserDefaults.standard.string(forKey: seenKey)
        guard seen.map({ isNewer(current, than: $0) }) ?? true else { return }
        UserDefaults.standard.set(current, forKey: seenKey)
    }
}

import Foundation

// MARK: - Feedback Export
//
// Everything the athlete has given as feedback, and how the last half year's plans were
// followed, bundled into one JSON file for the share sheet. Nothing here leaves the
// device on its own. `FeedbackView` tells the athlete what the file holds: the two
// change together.

@MainActor
enum FeedbackExport {
    /// Writes the export to a temporary file; nil when it could not be written.
    static func file(athleteName: String?) -> URL? {
        var export: [String: Any] = [
            "exported_at": Date().timeIntervalSince1970,
            "app_version": SettingsView.appVersion,
            "reply_ratings": ReplyRatingStore.shared.all(),
            "workout_feedback": TrainingDataStore.shared.workoutFeedback(),
            "pain_reports": PainReportStore.shared.exportRows,
            "plan_adherence": planAdherence,
        ]
        export["athlete_name"] = athleteName
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trigenius-feedback.json")
        guard let data = try? JSONSerialization.data(withJSONObject: export, options: .sortedKeys),
              (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    /// Up to the day the slowest source was read; empty while one never was, because then
    /// nobody knows what was done.
    private static var planAdherence: [[String: Any]] {
        let syncs = AppSettings.storedReadSources().map { DataSyncCoordinator.shared.lastSync(for: $0) }
        guard !syncs.contains(nil), let until = syncs.compactMap({ $0 }).min() else { return [] }
        return TrainingDataStore.shared.planAdherence(until: until).exportRows
    }
}

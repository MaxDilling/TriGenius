import Foundation

// MARK: - Garmin Tool Handler (Garmin-only read extras)
//
// Registered only when Garmin is an active READ source. The source-agnostic reads
// (`get_metric_history`/`get_power_curve` in `ActivityReadToolHandler`,
// `get_workouts` in `WorkoutSchedulingToolHandler`) and planned-workout writes are
// brand-neutral. What's left here is what is genuinely Garmin-specific: the
// settings resync.

@MainActor
final class GarminToolHandler: CoachToolHandler {
    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "sync_user_settings",
                description: "Refresh the athlete's Garmin-derived settings & metrics: wellness (sleep/HRV/resting HR), historical performance (FTP, VO2max, thresholds, CSS, weight) and training zones. Use when the athlete says they updated values in Garmin.",
                parameters: ["type": "object", "properties": [:], "required": []]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard await GarminAuth.shared.isAuthenticated else {
            return "Garmin is not connected. Please sign in under 'Read From → Garmin' in Settings."
        }
        guard name == "sync_user_settings" else { return "Unknown Garmin tool: \(name)" }
        return await DataSyncCoordinator.shared.refreshGarminMetrics()
    }
}

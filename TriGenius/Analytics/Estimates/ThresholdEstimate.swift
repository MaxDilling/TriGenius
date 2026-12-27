import Foundation

/// The markers the app can calculate from the athlete's training. Each is an opt-in: the
/// calculated value replaces the synced one only where it is switched on. The raw value is
/// the switch's `UserDefaults` key (`AppSettings`, `AthleteSettingsSync`).
nonisolated enum ThresholdEstimate: String, CaseIterable, Sendable {
    /// For watches that never compute an FTP (`CriticalPowerEstimate.ftp`).
    case ftp = "estimate_ftp_from_cp"
    /// Critical power and W′ (`CriticalPowerEstimate`), which no source reports.
    case criticalPower = "estimate_cp_from_rides"
    /// Apart from `ftp`: a watch may report a VO₂max worth keeping while its FTP is a
    /// placeholder, or the reverse.
    case cyclingVO2max = "estimate_vo2max_from_rides"
    case runningLTHR = "estimate_lthr_from_hrmax"
    /// Its own value, not a variant of the running one: cycling LTHR runs 5–10 bpm lower in
    /// the same athlete, and no watch publishes it.
    case cyclingLTHR = "estimate_cycling_lthr_from_rides"
    /// Needs max HR and resting HR (`LTPaceEstimate`).
    case thresholdPace = "estimate_lt_pace_from_runs"
    /// The same reconstruction as `thresholdPace` in another unit, apart from it because a
    /// watch may report only one of the two usably.
    case runningVO2max = "estimate_running_vo2max_from_runs"

    /// What the athlete switched on, on any of their devices.
    static var stored: Set<Self> { Set(allCases.filter { UserDefaults.standard.bool(forKey: $0.rawValue) }) }
}

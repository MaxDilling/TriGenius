import Foundation

// MARK: - Threshold-calculation settings, mirrored across the athlete's devices
//
// These describe the *athlete*, not the device: each switch decides which number
// every surface shows for the same stored history, so a phone and a Mac reading one
// CloudKit-mirrored store have to agree or they disagree about the athlete's FTP.
//
// They stay in UserDefaults — `TrainingDataStore` reads them off the main actor while
// resolving thresholds, and they must survive a DB clear — and ride
// `NSUbiquitousKeyValueStore` on top, the same mirror `IgnoredWorkouts` uses. One KVS
// key per setting, so two devices changing different switches both keep their change;
// the same switch is last-writer-wins, which for a boolean is the only merge there is.
//
// The heart-rate zone model rides it too, but moves no threshold and no load.
//
// The dashboard layout, the tab bar and the gamification switch ride the same mirror, so the
// athlete arranges them once. No threshold reads them, so they take their own path past the
// re-resolve.

enum AthleteSettingsSync {
    private static let cloud = NSUbiquitousKeyValueStore.default

    private static let flags = [AppSettings.estimateFTPFromCPKey,
                                AppSettings.estimateCPFromRidesKey,
                                AppSettings.estimateVO2maxFromRidesKey,
                                AppSettings.estimateLTHRFromHRMaxKey,
                                AppSettings.estimateCyclingLTHRFromRidesKey,
                                AppSettings.estimateLTPaceFromRunsKey,
                                AppSettings.estimateRunningVO2maxFromRunsKey]
    private static let numbers = [AppSettings.ltPaceFractionOfMASKey]
    private static let layout = [AppSettings.dashboardSectionsKey, AppSettings.dashboardPinnedKey,
                                 AppSettings.tabBarKey]

    /// Only the changed key: a layout this device never set would erase the cloud's.
    static func layoutDidChange(_ key: String) {
        cloud.set(UserDefaults.standard.object(forKey: key), forKey: key)
    }

    /// One athlete setting changed on this device: mirror it, and re-resolve.
    ///
    /// The re-resolve is the half that is easy to forget. These settings are read-time
    /// inputs to `PerformanceHistory`, not stored values, so flipping one changes every
    /// threshold the app shows without writing a row — and every surface refreshes on
    /// `trainingDataDidChange`, which a defaults write does not post. Only `key` is
    /// uploaded: the others may be older here than in the cloud.
    @MainActor static func didChange(_ key: String) {
        cloud.set(UserDefaults.standard.object(forKey: key), forKey: key)
        // The cards re-resolve; the stored TL was scored against the old thresholds and
        // only a rescore rewrites it. Mark it so the gap is visible instead of silent.
        UserDefaults.standard.set(true, forKey: TrainingDataStore.historyNeedsRescoreKey)
        TrainingDataStore.shared.invalidateResolvedValues()
    }

    /// The heart-rate zone model changed: mirror it and move the history's time in zone onto
    /// it. Load doesn't depend on the model, so nothing needs a rescore.
    @MainActor static func hrZonesDidChange() {
        cloud.set(UserDefaults.standard.string(forKey: HRZones.storageKey), forKey: HRZones.storageKey)
        TrainingDataStore.shared.invalidateResolvedValues()
        Task { await TrainingDataStore.shared.rebucketHeartRateZones() }
    }

    /// Pull the cloud values into `settings` and keep watching for changes pushed from
    /// another device. Call once at launch.
    static func startSync(into settings: AppSettings) {
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud, queue: .main
        ) { _ in MainActor.assumeIsolated { apply(to: settings) } }
        cloud.synchronize()
        apply(to: settings)
    }

    /// Overwrite the local mirror where the cloud disagrees, then let the settings
    /// object and every threshold reader see it. A key the cloud has never held is
    /// left alone — absent is not `false`.
    @MainActor private static func apply(to settings: AppSettings) {
        var layoutChanged = false
        for key in layout {
            guard let value = cloud.string(forKey: key), UserDefaults.standard.string(forKey: key) != value else { continue }
            UserDefaults.standard.set(value, forKey: key)
            layoutChanged = true
        }
        if cloud.object(forKey: AppSettings.gamificationKey) != nil {
            let value = cloud.bool(forKey: AppSettings.gamificationKey)
            if UserDefaults.standard.bool(forKey: AppSettings.gamificationKey) != value {
                UserDefaults.standard.set(value, forKey: AppSettings.gamificationKey)
                layoutChanged = true
            }
        }
        if layoutChanged { settings.reloadLayout() }

        var changed = false
        for key in flags where cloud.object(forKey: key) != nil {
            let value = cloud.bool(forKey: key)
            guard UserDefaults.standard.bool(forKey: key) != value else { continue }
            UserDefaults.standard.set(value, forKey: key)
            changed = true
        }
        for key in numbers where cloud.object(forKey: key) != nil {
            let value = cloud.double(forKey: key)
            guard UserDefaults.standard.double(forKey: key) != value else { continue }
            UserDefaults.standard.set(value, forKey: key)
            changed = true
        }
        if let value = cloud.string(forKey: HRZones.storageKey),
           UserDefaults.standard.string(forKey: HRZones.storageKey) != value {
            UserDefaults.standard.set(value, forKey: HRZones.storageKey)
            changed = true
        }
        guard changed else { return }
        // The setters of the changed values re-enter `didChange(_:)`, which invalidates and
        // notifies; the cloud already holds what they write.
        settings.reloadAthleteSettings()
    }
}

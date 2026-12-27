import AudioToolbox
import HealthKit
import SwiftUI

// MARK: - Live strength controller
//
// Owns the one running `StrengthSession`: every change goes through `update`,
// which writes the session to `live_strength.json` (device-local — a killed app
// resumes where it was), re-arms the next deadline, keeps the display awake
// while a session runs and mirrors it into the Live Activity on iOS. The
// deadlines are the moments the athlete should feel: five seconds before a rest
// ends, its end, and a hold's end — which also logs the hold at its target.
// On iOS a `LiveWorkoutRecorder` runs alongside every session for heart rate and
// background time — a restored one included, backdated to the session's start,
// so readings from before a relaunch can be missing.
// Nothing reaches the store until `save`.

@MainActor
@Observable
final class LiveStrengthController {
    static let shared = LiveStrengthController()

    private(set) var session: StrengthSession?
    /// Full screen, as opposed to collapsed into the mini bar.
    var isPresented = false

    @ObservationIgnored private var deadline: Task<Void, Never>?
    /// Whether the session was begun before this launch.
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var lifted: [String: StrengthProgression.Session?] = [:]
    #if os(iOS)
    @ObservationIgnored private var recorder: LiveWorkoutRecorder?
    #endif
    @ObservationIgnored private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("live_strength.json")
    }()

    private init() {
        session = Self.restored(from: fileURL, store: .shared)
        isRestored = session != nil
        changed()
    }

    /// The session a killed app left behind, to resume or, once ended, to save. The app may
    /// have been killed between storing it and deleting its file: then nothing is left to do.
    static func restored(from file: URL, store: TrainingDataStore) -> StrengthSession? {
        guard let session = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(StrengthSession.self, from: $0) })
        else { return nil }
        guard session.endedAt == nil || store.activity(id: session.activityId) == nil else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return session
    }

    /// Start a session of `plan`, or open the one already running.
    func start(_ plan: WorkoutRecord) {
        if session == nil {
            isRestored = false
            session = StrengthSession(planId: plan.id, planName: plan.name, sport: plan.sport,
                                      plannedMinutes: plan.plannedDurationMinutes,
                                      steps: WorkoutPayloadBuilder.parseSteps(plan.stepsJSON) ?? [], at: .now)
            changed()
        }
        isPresented = true
    }

    func update(_ change: (inout StrengthSession, Date) -> Void) {
        guard var s = session else { return }
        change(&s, .now)
        session = s
        changed()
    }

    /// Write the session to the store as the plan's completed session, with the
    /// heart rate of its Apple Health workout. The view closes at once; the file goes only
    /// when the session is stored, since a running import can hold that up until iOS ends the app.
    func save() async {
        guard let session else { return }
        var workout: HKWorkout?
        #if os(iOS)
        // Taken before `end`, which would discard it.
        let recorder = self.recorder
        self.recorder = nil
        end()
        // A save cut short may have left its workout in Apple Health already.
        if isRestored { workout = await HealthKitService.shared.liveWorkout(startedAt: session.startedAt) }
        if workout == nil {
            workout = await recorder?.finish(at: session.endedAt ?? .now)
        } else {
            recorder?.discard()
        }
        #else
        end()
        #endif
        await DataSyncCoordinator.shared.saveLiveStrength(session, workout: workout)
        // By now the file may hold the next session.
        if self.session == nil { deleteFile() }
    }

    /// Drop the session; the plan stays exactly as it was.
    func close() {
        #if os(iOS)
        // A save cut short may have left its workout in Apple Health already.
        if isRestored, let start = session?.startedAt {
            Task { await HealthKitService.shared.deleteLiveWorkout(startedAt: start) }
        }
        #endif
        end()
        deleteFile()
    }

    private func end() {
        session = nil
        lifted = [:]
        isPresented = false
        changed()
    }

    private func deleteFile() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// The live heart rate, nil without a current reading.
    func heartRate(at date: Date) -> Int? {
        #if os(iOS)
        recorder?.heartRate(at: date)
        #else
        nil
        #endif
    }

    /// What was lifted on this set's exercise last time, read once per session.
    func lastLifted(_ set: StrengthSets.SetRow) -> StrengthProgression.Session? {
        guard let key = set.garminKey else { return nil }
        if let cached = lifted[key] { return cached }
        let last = TrainingDataStore.shared.lastSession(key: key)
        lifted[key] = .some(last)
        return last
    }

    private func changed() {
        if let session, let data = try? JSONEncoder().encode(session) {
            try? data.write(to: fileURL, options: .atomic)
        }
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = session != nil
        LiveStrengthActivity.sync(session)
        if let session, recorder == nil {
            recorder = LiveWorkoutRecorder(start: session.startedAt)
        } else if session == nil {
            recorder?.discard()
            recorder = nil
        }
        #endif
        arm()
    }

    private func arm() {
        deadline?.cancel()
        guard let s = session, s.pausedAt == nil, s.endedAt == nil else { return }
        let now = Date.now
        let fire: Date
        let pulses: Int
        // The stored phase, not `phase(at:)`: a rest that ran out while the app was
        // suspended still needs its deadline to fire, or it is never settled.
        switch s.phase {
        case .resting(_, let until?):
            let warning = until.addingTimeInterval(-5)
            (fire, pulses) = warning > now ? (warning, 1) : (until, 3)
        case .holding(let since):
            guard let seconds = s.current?.seconds else { return }
            (fire, pulses) = (since.addingTimeInterval(seconds), 2)
        default:
            return
        }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, fire.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            Self.vibrate(pulses)
            self?.reach(fire)
        }
    }

    /// Full vibrations, told apart by their count: one before a rest ends, three
    /// at its end, two at a hold's end. The system vibration, not a haptic engine:
    /// Core Haptics stops in the background, and these must reach a locked phone.
    private static func vibrate(_ pulses: Int) {
        #if os(iOS)
        Task {
            for pulse in 0..<pulses {
                if pulse > 0 { try? await Task.sleep(for: .milliseconds(600)) }
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
        #endif
    }

    private func reach(_ date: Date) {
        update { s, now in
            if case .holding = s.phase, var set = s.draft {
                set.seconds = s.current?.seconds
                s.complete(set, at: date)
            } else {
                s.settle(at: now)
            }
        }
    }
}

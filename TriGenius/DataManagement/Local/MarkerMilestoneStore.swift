import Foundation

// MARK: - Marker Milestone Store
//
// The improvements the dashboard is showing and the baselines the next ones are measured
// from (`MarkerMilestone`), as one device-local UserDefaults value. Baselines are days, so
// losing or resetting them costs a celebration, never a wrong one.

@MainActor
@Observable
final class MarkerMilestoneStore {
    static let shared = MarkerMilestoneStore()

    private struct State: Codable {
        var baselines: [String: MarkerMilestone.Baseline] = [:]
        /// The largest improvement first.
        var milestones: [MarkerMilestone] = []
        /// When their moment played; nil while it is still to come.
        var playedAt: Date?
    }

    private static let key = "marker_milestones"
    private var state: State
    @ObservationIgnored private var checking: Task<Void, Never>?

    private init() {
        state = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    /// What the dashboard shows: until opened, and no longer than the day the moment played.
    var milestones: [MarkerMilestone] {
        state.playedAt.map(Calendar.current.isDateInToday) ?? true ? state.milestones : []
    }
    var hasPlayed: Bool { state.playedAt != nil }

    /// `shown` has had its moment. One that a sync added to while it played comes again
    /// with the new improvement in the lead.
    func markPlayed(_ shown: [MarkerMilestone]) {
        guard state.milestones == shown else { return }
        state.playedAt = Date()
        save()
    }

    func remove(_ milestone: MarkerMilestone) {
        state.milestones.removeAll { $0.key == milestone.key }
        save()
    }

    func forgetBaselines() {
        checking?.cancel()
        state.baselines = [:]
        save()
    }

    func deleteAll() {
        checking?.cancel()
        state = State()
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// Look for improvements once the store has been quiet for a moment: a sync writes
    /// several times, and its improvements belong in one moment.
    func check() {
        checking?.cancel()
        checking = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await evaluate()
        }
    }

    private func evaluate() async {
        let store = TrainingDataStore.shared
        let history = store.performanceHistory()
        let baselines = state.baselines
        let now = Date()
        let findings = await Task.detached(priority: .utility) {
            Self.findings(history, baselines: baselines, now: now)
        }.value
        guard !Task.isCancelled, !findings.isEmpty else { return }

        for finding in findings { state.baselines[finding.key] = .init(date: now, basis: finding.basis) }
        let new = findings.compactMap { finding -> MarkerMilestone? in
            guard var milestone = finding.milestone else { return nil }
            milestone.workout = finding.causeID.flatMap { store.activityListItems(ids: [$0]).first?.name }
            return milestone
        }
        if !new.isEmpty {
            let keys = Set(new.map(\.key))
            state.milestones = new.sorted { $0.steps > $1.steps } + milestones.filter { !keys.contains($0.key) }
            state.playedAt = nil
        }
        save()
    }

    /// A marker whose baseline moves to today: with a milestone when it improved.
    private struct Finding: Sendable {
        let key: String
        let basis: MarkerReading.Basis
        var milestone: MarkerMilestone?
        var causeID: String?
    }

    private nonisolated static func findings(
        _ history: PerformanceHistory, baselines: [String: MarkerMilestone.Baseline], now: Date
    ) -> [Finding] {
        var readings: [String: MarkerReading] = [:]
        for key in MarkerMilestone.rules.keys { readings[key] = history.markerReading(key, asOf: now) }
        // Estimated FTP is CP in another unit: one improvement, told once.
        if case .estimate = readings["cycling_ftp"]?.basis, case .estimate = readings["critical_power"]?.basis {
            readings["critical_power"] = nil
        }
        return readings.compactMap { key, reading in
            let baseline = baselines[key]
            let then = baseline.flatMap { history.markerReading(key, asOf: $0.date) }
            switch MarkerMilestone.verdict(key, baseline: baseline, then: then, now: reading) {
            case .wait:
                return nil
            case .rebase:
                return Finding(key: key, basis: reading.basis)
            case .improved(let from, let to):
                let since = baseline?.date ?? now
                var finding = Finding(key: key, basis: reading.basis)
                if case .estimate = reading.basis {
                    guard let cause = MarkerMilestone.cause(history.moves([key], since: since)[key] ?? [])
                    else { return nil }
                    finding.causeID = cause.activityID
                }
                finding.milestone = MarkerMilestone(key: key, from: from, to: to, since: since)
                return finding
            }
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: Self.key)
    }
}

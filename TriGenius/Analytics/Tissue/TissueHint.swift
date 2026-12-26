import Foundation

// MARK: - Tissue hint
//
// The one thing the tissue state may say unasked: a hard session of today or tomorrow
// rests on a group that is still loaded that morning. An estimate worded as a
// suggestion, never a warning about pain or injury: the constants behind it are
// provisional. Loaded, not merely "not clear": Moderate is any morning after training.

nonisolated struct TissueHint: Equatable, Sendable {
    let session: PlannedSession
    let group: TissueGroup
    let message: String
    let followUpPrompt: String
    /// The same session on the same group: said once is enough.
    let key: String

    /// The first of the `hard` sessions (stored ids) that meets a loaded group, with the
    /// most loaded group of it. Nil while the estimates are still thin. When the group
    /// clears is left out: the forecast counts the session itself as done.
    static func make(_ input: TissueCardModel.Input, hard: Set<String>, calendar: Calendar = .current) -> TissueHint? {
        guard input.sessionCount >= TissueConstants.minimumSessionsForAdvice else { return nil }
        for session in input.planned.sorted(by: { $0.date < $1.date }) {
            guard let id = session.recordId, hard.contains(id),
                  let day = calendar.dateComponents([.day], from: calendar.startOfDay(for: input.today),
                                                    to: calendar.startOfDay(for: session.date)).day,
                  day == 0 || day == 1 else { continue }
            let loaded = TissueSession.groups(session.dose, share: TissueConstants.mainShare).compactMap { group in
                input.forecasts.first { $0.group == group }?.ahead.dropFirst(day).first.map { (group: group, state: $0) }
            }.filter { $0.state.governingLevel >= .loaded }
            guard let level = loaded.map(\.state.governingLevel).max(),
                  let worst = loaded.first(where: { $0.state.governingLevel == level }) else { continue }

            let tendon = worst.state.governing == .tendon ? worst.group.tendonLabel.map { " (\($0))" } ?? "" : ""
            let when = day == 0 ? "today" : "tomorrow"
            return TissueHint(
                session: session, group: worst.group,
                message: "\(worst.group.label)\(tendon) still loaded \(when), by the app's estimate. \(session.title) can wait or be easier.",
                followUpPrompt: "The app estimates my \(worst.group.label.lowercased())\(tendon) as still loaded \(when). Suggest an easier version of \(session.title) or a better day for it. Change nothing before I agree.",
                key: "\(id)|\(worst.group.rawValue)")
        }
        return nil
    }
}

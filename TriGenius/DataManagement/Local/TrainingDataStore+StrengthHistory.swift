import Foundation
import SwiftData

// MARK: - Strength history
//
// What the workout editor starts exercises and workouts from, read in one pass
// when it opens: the sessions that can be done again, each exercise's sets of the
// latest session that had it, and what auto weights go by.

struct StrengthHistory {
    /// A completed session with named exercises.
    struct Session: Identifiable {
        let id: String
        let name: String
        let date: Date
        /// The names of its exercises, each once, in the order they were done.
        let exercises: [String]
    }

    /// An exercise as last done, reps and weight set by set — on auto weight, the
    /// reps that were planned.
    struct Last {
        let date: Date
        /// Never empty.
        let sets: [StrengthSets.SetRow]
    }

    /// Latest first; of sessions with the same exercises only the latest.
    var workouts: [Session] = []
    /// By `SetRow.garminKey`.
    var last: [String: Last] = [:]
    /// The weight last planned, by library id (a custom exercise's name).
    var plannedWeightKg: [String: Double] = [:]
    /// Done or planned lately, the latest first.
    var recent: [Exercise] = []
    /// What auto weights go by (`TrainingDataStore.recentSessions`).
    var sessions: [String: [StrengthProgression.Session]] = [:]
}

extension Exercise {
    /// The key its recorded sessions are found by (`SetRow.garminKey`).
    var historyKey: String { garminName ?? name }
}

extension TrainingDataStore {
    private static let recentDays = 90
    private static let recentCount = 8

    /// The strength records, planned and completed, from
    /// `StrengthProgression.historyDays` before `now` up to `to`, latest first.
    func strengthRecords(to: Date, now: Date = .now) -> [WorkoutRecord] {
        let from = Calendar.current.date(byAdding: .day, value: -StrengthProgression.historyDays, to: now) ?? now
        // The two terms of `SportFamily.strength`; a run's details are too costly to load for nothing.
        let records = try? container.mainContext.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate {
                $0.date >= from && $0.date <= to
                    && ($0.sport.localizedStandardContains("strength") || $0.sport.localizedStandardContains("gym"))
            },
            sortBy: [SortDescriptor(\.date, order: .reverse)]))
        return (records ?? []).filter { $0.family == .strength }
    }

    /// The day and sets of every completed strength session, of all time or in `[from, to]`. Fetches only the
    /// details of strength rows, never the streams.
    func performedStrength(from: Date = .distantPast, to: Date = .distantFuture) -> [PersistentIdentifier: (date: Date, sets: [StrengthSets.SetRow])] {
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate {
            $0.isCompleted && $0.date >= from && $0.date <= to
                && ($0.sport.localizedStandardContains("strength") || $0.sport.localizedStandardContains("gym"))
        })
        descriptor.propertiesToFetch = [\.date, \.sport, \.detailsJSON]
        let records = (try? container.mainContext.fetch(descriptor)) ?? []
        return Dictionary(uniqueKeysWithValues: records.filter { $0.family == .strength }
            .map { ($0.persistentModelID, ($0.date, $0.recordedSets)) })
    }

    func muscleVolume(today: Date = .now) -> MuscleVolume? {
        MuscleVolume(sessions: Array(performedStrength(from: MuscleVolume.start(today: today), to: today).values), today: today)
    }

    func strengthHistory(now: Date = .now) -> StrengthHistory {
        let span = Perf.begin("strengthHistory"); defer { Perf.end(span) }
        func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now }
        let recentFrom = day(-Self.recentDays)

        var history = StrengthHistory()
        for record in strengthRecords(to: day(14), now: now) where record.deload != .applied {
            guard let data = WorkoutPayloadBuilder.templateData(from: record) else { continue }
            let rows = StrengthSets.plannedSets(data["steps"] as? [[String: Any]] ?? []).filter { $0.exerciseId != nil || $0.exerciseName != nil }
            var names: [String] = []
            for row in rows where !names.contains(row.title) { names.append(row.title) }
            guard !names.isEmpty else { continue }

            if record.date >= recentFrom {
                for exercise in rows.compactMap({ $0.exerciseId.flatMap(ExerciseLibrary.find(id:)) })
                where history.recent.count < Self.recentCount && !history.recent.contains(exercise) {
                    history.recent.append(exercise)
                }
            }
            if record.isCompleted {
                if !history.workouts.contains(where: { $0.exercises == names }) {
                    history.workouts.append(.init(id: record.id, name: record.name, date: record.date, exercises: names))
                }
                for (key, sets) in Dictionary(grouping: rows, by: { $0.garminKey ?? $0.title }) where history.last[key] == nil {
                    history.last[key] = .init(date: record.date, sets: sets)
                }
            } else if record.date <= now {
                for row in rows {
                    if let kg = row.weightKg, kg != 0, let key = row.exerciseId ?? row.exerciseName, history.plannedWeightKg[key] == nil {
                        history.plannedWeightKg[key] = kg
                    }
                }
            }
        }
        history.sessions = recentSessions(keys: Set(history.last.keys), count: StrengthProgression.sessionsConsidered)
        return history
    }
}

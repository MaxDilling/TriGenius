import Foundation
import SwiftData

// MARK: - Workout templates
//
// The athlete's workout library: a workout without a date, kept as the
// normalized `workout_data` a plan is written from — scheduling one is
// `addPlan` with that dict, and the editor opens it like any plan. Mirrors into
// CloudKit with the rest of the store (`deduplicate()` merges on `id`). Its
// automatic values (`PlanResolution`) are set in each plan made from it. One that
// repeats carries its rule (`Recurrence`), whose days become plans on their own
// (`DataSyncCoordinator.planRecurrences`).

@Model
final class WorkoutTemplate {
    var id: String = ""
    var name: String = ""
    var sport: String = ""
    var workoutDataJSON: String = "{}"
    var updatedAt: Date = Date.distantPast
    /// The days it repeats on (`Recurrence.json`), "" when it doesn't.
    var recurrenceJSON: String = ""

    init() {
        id = UUID().uuidString
    }

    @MainActor var workoutData: [String: Any] { workoutDataJSON.jsonObject ?? [:] }
    var family: SportFamily { SportFamily(sportKey: sport) }

    /// The rule it repeats by; nil when it doesn't, or its last day has passed.
    var recurrence: Recurrence? {
        Recurrence(json: recurrenceJSON).flatMap { $0.next(from: .now) == nil ? nil : $0 }
    }

    /// What a library row carries when dragged onto a calendar day — a workout
    /// chip's drag carries its plan id, so the prefix tells the two apart.
    static let dragPrefix = "template:"
    var dragID: String { Self.dragPrefix + id }
}

extension WorkoutRecord {
    /// The template this plan is a repeating day of, while it still repeats.
    @MainActor var series: WorkoutTemplate? {
        Recurrence.slot(ofPlan: id).flatMap { TrainingDataStore.shared.template(id: $0.template) }
            .flatMap { $0.recurrence == nil ? nil : $0 }
    }

    /// "Every Tue · 18:00 · 6 times", for a day of a series the session's place in it: "Every Tue · 3 of 6".
    @MainActor var recurrenceLabel: String? {
        guard let slot = Recurrence.slot(ofPlan: id), let template = TrainingDataStore.shared.template(id: slot.template),
              let rule = Recurrence(json: template.recurrenceJSON) else { return nil }
        guard let count = rule.count, let position = rule.position(of: slot.day) else { return rule.pattern() }
        return "\(rule.pattern()) · \(position) of \(count)"
    }
}

extension TrainingDataStore {
    func template(dragID: String) -> WorkoutTemplate? {
        guard dragID.hasPrefix(WorkoutTemplate.dragPrefix) else { return nil }
        return template(id: String(dragID.dropFirst(WorkoutTemplate.dragPrefix.count)))
    }

    func template(id: String) -> WorkoutTemplate? {
        try? container.mainContext.fetch(FetchDescriptor<WorkoutTemplate>(predicate: #Predicate { $0.id == id })).first
    }

    func templates() -> [WorkoutTemplate] {
        (try? container.mainContext.fetch(FetchDescriptor<WorkoutTemplate>(sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    /// Store `workoutData` as a template — new, or `template` replaced (inserted
    /// when not stored yet) — after the same normalization and plausibility
    /// check a plan gets. The errors that rejected it; empty when saved.
    func saveTemplate(_ workoutData: [String: Any], replacing template: WorkoutTemplate? = nil) -> [String] {
        let (data, _, errors) = WorkoutNormalizer.normalize(workoutData, thresholds: latestSnapshot())
        guard errors.isEmpty else { return errors }
        let row = template ?? WorkoutTemplate()
        if row.modelContext == nil { container.mainContext.insert(row) }
        row.name = data["name"] as? String ?? ""
        row.sport = data["sport"] as? String ?? ""
        row.workoutDataJSON = WorkoutPayloadBuilder.workoutDataJSON(data)
        row.updatedAt = .now
        try? container.mainContext.save()
        return []
    }

    func setRecurrence(_ rule: Recurrence?, of template: WorkoutTemplate) {
        template.recurrenceJSON = rule?.json ?? ""
        try? container.mainContext.save()
    }

    func deleteTemplate(_ template: WorkoutTemplate) {
        container.mainContext.delete(template)
        try? container.mainContext.save()
    }
}

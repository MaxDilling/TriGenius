import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Calendar menus
//
// The calendar's planning actions, shared by the "+" menu, a day's context menu
// and a workout's. Each menu is its own view, so it observes `viewModel` itself
// and stays current inside the `Equatable` cells that skip re-rendering.

/// One button per sport, in the editor's order.
struct SportMenuItems: View {
    let action: (EditorSport) -> Void

    var body: some View {
        ForEach(EditorSport.allCases) { sport in
            Button(sport.label, systemImage: sport.family.icon) { action(sport) }
        }
    }
}

/// A day's own actions: a new plan per sport, the library, the copied workout.
struct DayMenu: View {
    let viewModel: CalendarViewModel
    let day: Date

    var body: some View {
        Menu("New Workout", systemImage: "plus") {
            SportMenuItems { viewModel.newPlan(on: day, sport: $0) }
        }
        Button("From Library…", systemImage: "square.stack") { viewModel.openLibrary(on: day) }
        Button("Paste", systemImage: "doc.on.clipboard") {
            if let seed = viewModel.copied { viewModel.plan(seed, on: day) }
        }
        .disabled(viewModel.copied == nil)
    }
}

/// A workout's actions. A race slot follows its ATP event, so it has none; an
/// adaptive suggestion can be repeated but not changed.
struct WorkoutMenu: View {
    let viewModel: CalendarViewModel
    let record: WorkoutRecord

    var body: some View {
        if record.source != TrainingDataStore.raceSource {
            let editable = !record.isCompleted && !record.isReadOnly
            if editable {
                Button("Edit", systemImage: "pencil") { viewModel.editor = .edit(record) }
                SeriesMenuItems(record: record) { viewModel.editor = $0 }
            }
            // A plan or a strength session can repeat (`templateData`). The seed is
            // built on use: a completed row's details are too costly to parse per chip.
            if record.isPlanned || SportFamily(sportKey: record.sport) == .strength {
                if !record.isCompleted {
                    Button("Duplicate", systemImage: "plus.square.on.square") {
                        withSeed { viewModel.plan($0, on: record.date) }
                    }
                }
                Button("Copy", systemImage: "doc.on.doc") { withSeed { viewModel.copied = $0 } }
                if SportFamily(sportKey: record.sport) == .strength {
                    Button("Copy with Auto Weights", systemImage: "wand.and.sparkles") {
                        withSeed(autoWeights: true) { viewModel.copied = $0 }
                    }
                }
                Button("Save as Template", systemImage: "square.stack") {
                    withSeed { viewModel.templateSave = TrainingDataStore.shared.saveTemplate($0.workoutData) }
                }
            }
            if editable {
                Divider()
                DeletePlanItems(record: record)
            }
        }
    }

    private func withSeed(autoWeights: Bool = false, _ use: (PlanSeed) -> Void) {
        guard let seed = PlanSeed(record, autoWeights: autoWeights) else {
            viewModel.planRejection = [PlanSeed.unavailable(record)]
            return
        }
        use(seed)
    }
}

/// The series a plan is a day of, or "Repeat" to make it one: on its weekday, for good.
struct SeriesMenuItems: View {
    let record: WorkoutRecord
    let edit: (WorkoutEditorContext) -> Void

    var body: some View {
        if let series = record.series {
            Button("Edit Series", systemImage: "repeat") { edit(.template(series)) }
        } else if record.canRepeat, record.isProvidersPlan {
            // Taking it over needs a word first and can fail: the editor has room for both.
            Button("Repeat…", systemImage: "repeat") { edit(.edit(record)) }
        } else if record.canRepeat {
            Menu("Repeat", systemImage: "repeat") {
                Button("Every Week") { plan(every: 1) }
                Button("Every 2 Weeks") { plan(every: 2) }
            }
        }
    }

    private func plan(every weeks: Int) {
        let rule = Recurrence(weekdays: [Calendar.current.component(.weekday, from: record.date)], intervalWeeks: weeks,
                              start: DateFormatter.ymd.string(from: record.date), startMinute: record.startMinute)
        Task { _ = await DataSyncCoordinator.shared.repeatPlan(id: record.id, rule: rule) }
    }
}

/// Delete a plan; one that repeats asks for this day or the rest of the series too.
struct DeletePlanItems: View {
    let record: WorkoutRecord
    var onDelete: () -> Void = { }

    var body: some View {
        if record.series != nil {
            Menu("Delete", systemImage: "trash") {
                Button("This Workout Only", role: .destructive) {
                    delete { await DataSyncCoordinator.shared.deletePlan(id: $0) }
                }
                Button("This and All Following", role: .destructive) {
                    delete { await DataSyncCoordinator.shared.deleteSeries(from: $0) }
                }
            }
        } else {
            Button("Delete", systemImage: "trash", role: .destructive) {
                delete { await DataSyncCoordinator.shared.deletePlan(id: $0) }
            }
        }
    }

    private func delete(_ action: @escaping (String) async -> Void) {
        let id = record.id
        Task {
            await action(id)
            onDelete()
        }
    }
}

/// ⌥ held as a workout is dropped copies it instead of moving it, as in the Finder.
var dropCopies: Bool {
    #if os(macOS)
    NSEvent.modifierFlags.contains(.option)
    #else
    false
    #endif
}

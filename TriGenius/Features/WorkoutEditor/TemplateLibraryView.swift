import SwiftUI
import SwiftData

// MARK: - Workout library
//
// The athlete's templates by sport: a column beside the calendar on a wide
// layout (the Mac's inspector), a sheet on iPhone. Tapping one
// opens the editor prefilled on `date`; on a wide layout a row can also be
// dragged straight onto a calendar day (`CalendarViewModel.move`).

struct TemplateLibraryView: View {
    let date: Date
    @Binding var isPresented: Bool
    /// Beside the calendar, not a screen of its own.
    var isColumn = false

    @Query(sort: \WorkoutTemplate.name) private var templates: [WorkoutTemplate]
    @State private var editor: WorkoutEditorContext?
    /// The repeating template about to be deleted.
    @State private var deleting: WorkoutTemplate?

    private var groups: [(family: SportFamily, templates: [WorkoutTemplate])] {
        Dictionary(grouping: templates, by: \.family)
            .map { (family: $0.key, templates: $0.value) }
            .sorted { $0.family.displayName < $1.family.displayName }
    }

    var body: some View {
        #if os(macOS)
        column
        #else
        if isColumn {
            column
        } else {
            NavigationStack {
                list
                    .navigationTitle("Library")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItemGroup(placement: .primaryAction) { buttons } }
            }
        }
        #endif
    }

    /// With a header of its own: on the Mac an inspector's toolbar items join the
    /// window's toolbar and its dismiss action closes the window, on iPad the calendar's
    /// navigation bar is hidden.
    private var column: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HStack(spacing: Theme.Spacing.m) {
                Text("Library").font(.headline)
                Spacer()
                buttons
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            list
            #else
            // The calendar header's metrics, so the two rows of buttons are one line.
            ScreenHeader("Library") {
                Group {
                    Button { editor = .template(nil) } label: { Image(systemName: "plus").headerSegment() }
                        .accessibilityLabel("New Template")
                    Button { isPresented = false } label: { Image(systemName: "xmark").headerSegment() }
                        .accessibilityLabel("Close")
                }
                .buttonStyle(.plain)
                .font(.body.weight(.medium))
                .headerPill()
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
            list
                // The list's own margins come from the screen's edges, which the column
                // only touches on one side.
                .contentMargins(.horizontal, Theme.Spacing.l, for: .scrollContent)
                .contentMargins(.top, Theme.Spacing.s, for: .scrollContent)
                .scrollContentBackground(.hidden)
            #endif
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button("New Template", systemImage: "plus") { editor = .template(nil) }
        Button("Close", systemImage: "xmark") { isPresented = false }
    }

    private var list: some View {
        List {
            ForEach(groups, id: \.family) { group in
                // A heading row, not a `Section` header: a Mac list rules its
                // section headers heavier than its row separators.
                Text(group.family.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden, edges: .top)
                ForEach(group.templates) { row($0) }
            }
        }
        .overlay {
            if templates.isEmpty {
                ContentUnavailableView("No Templates", systemImage: "square.stack",
                                       description: Text("Create one here, or save a workout as a template from its editor."))
            }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { template in
            Button("Delete with Upcoming Workouts", role: .destructive) { delete(template, withWorkouts: true) }
            Button("Delete Template Only", role: .destructive) { delete(template, withWorkouts: false) }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("This template repeats. Its workouts already planned can stay in the calendar.")
        }
        // On iPhone the library is a sheet itself, still there when the editor is gone.
        .sheet(item: $editor) { WorkoutEditorSheet(context: $0, offersStart: false) }
    }

    /// Tap plans it, drag drops it on a day — a tap gesture, not a `Button`,
    /// which would swallow the drag.
    private func row(_ template: WorkoutTemplate) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: template.family.icon)
                .foregroundStyle(Theme.Palette.sport(template.family))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(template.name)
                let detail = Self.detail(template.workoutData)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if let rule = template.recurrence {
                    Text("\(Image(systemName: "repeat")) \(rule.summary())")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer(minLength: 0)
            Chevron()
        }
        .contentShape(Rectangle())
        .onTapGesture { editor = .create(PlanSeed(template), date: date) }
        .draggable(template.dragID)
        .contextMenu {
            Button("Edit Template", systemImage: "pencil") { editor = .template(template) }
            Button("Delete", systemImage: "trash", role: .destructive) { delete(template) }
        }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { delete(template) }
            Button("Edit", systemImage: "pencil") { editor = .template(template) }
        }
    }

    private func delete(_ template: WorkoutTemplate, withWorkouts: Bool) {
        Task { await DataSyncCoordinator.shared.deleteTemplate(template, withWorkouts: withWorkouts) }
    }

    private func delete(_ template: WorkoutTemplate) {
        if template.recurrence == nil { TrainingDataStore.shared.deleteTemplate(template) } else { deleting = template }
    }

    /// "6 exercises", else the planned duration ("45 min").
    private static func detail(_ data: [String: Any]) -> String {
        let exercises = StrengthSets.exerciseCount(data["steps"] as? [[String: Any]] ?? [])
        if exercises > 0 { return "\(exercises) exercise\(exercises == 1 ? "" : "s")" }
        return Coerce.int(data["duration_minutes"]).map { "\($0) min" } ?? ""
    }
}

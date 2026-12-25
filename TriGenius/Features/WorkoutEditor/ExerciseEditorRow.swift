import SwiftUI

// MARK: - Exercise row
//
// One planned exercise with every value editable in place: its figure, name and
// when it was last done, then sets, reps (or a hold's time), kg and rest side by
// side — or a line per set where the sets differ — and its note, where it
// has one. A superset's member has no sets
// and no rest of its own. The rest of what can be done with it is in its menu, to
// which the host adds `actions`. On auto weight the kg are the ones its last
// sessions call for today (`StrengthProgression`), set for good 4 days before the
// session (`PlanResolution`). The workout editor and the live "add exercise"
// sheet both list exercises as these rows.

struct ExerciseEditorRow<Actions: View>: View {
    @Binding var step: StepDraft
    let isMember: Bool
    let history: StrengthHistory
    let focus: FocusState<SetField?>.Binding
    let onReplace: () -> Void
    @ViewBuilder let actions: () -> Actions

    /// Keeps an empty note's field open while it is typed.
    @State private var addingNote = false
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header
            if addingNote || !step.note.isEmpty { noteField }
            if step.listsSets { eachSet } else { uniformSets }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        // A form row hands a tap on none of its controls to its menu or picker,
        // which would open the rest menu from anywhere in the row.
        .contentShape(.rect)
        .onTapGesture {
            focus.wrappedValue = nil
            noteFocused = false
        }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.m) {
            ExerciseThumbnail(exercise: step.exercise)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.exerciseTitle)
                Text(lastLine).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 0)
            RowMenu(title: "Options for \(step.exerciseTitle)") { menu }
        }
    }

    /// "Last 16 Dec: 3 × 5 @ 60 kg" — where the sets come from.
    private var lastLine: String {
        if let last = history.last[step.garminKey] {
            return "Last \(last.date.formatted(.dateTime.day().month())): \(ExerciseSetsCard.volume(last.sets))"
        }
        if let kg = history.plannedWeightKg[step.exerciseId ?? step.exerciseName] { return "Last planned: \(LiveFormat.load(kg))" }
        return "First time"
    }

    /// Wraps rather than scrolls, so return ends it instead of breaking the line.
    private var noteField: some View {
        ExerciseNote {
            TextField("Note", text: $step.note, prompt: Text("Seat 4, narrow grip…"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($noteFocused)
                .submitLabel(.done)
        }
        .font(.subheadline)
        .onChange(of: step.note) {
            if step.note.contains(where: \.isNewline) {
                step.note.removeAll(where: \.isNewline)
                noteFocused = false
            }
            step.note = String(step.note.prefix(WorkoutNormalizer.Bounds.exerciseNoteLength))
        }
        .onChange(of: noteFocused) { if !noteFocused { withAnimation { addingNote = false } } }
        .onAppear { if addingNote { noteFocused = true } }
    }

    // MARK: Values

    private var uniformSets: some View {
        HStack(spacing: Theme.Spacing.s) {
            // Typing "12" passes through a single set.
            if !isMember || step.setCount > 1 || focus.wrappedValue == SetField(step: step.id, kind: .sets) {
                PrescriptionField("Sets") { field(.sets) }
            }
            PrescriptionField(workTitle) { field(workKind) }
            PrescriptionField(weightTitle) { field(.weight) }
            if !isMember {
                RestField(rest: $step.setRest, isMixed: step.hasMixedRests)
                    .disabled(step.setCount == 1)
                    .opacity(step.setCount == 1 ? 0.4 : 1)
            }
        }
    }

    private var eachSet: some View {
        VStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                Color.clear.frame(width: Self.numberWidth, height: 0)
                Text(workTitle).frame(maxWidth: .infinity)
                Text(weightTitle).frame(maxWidth: .infinity)
                Color.clear.frame(width: Self.removeWidth, height: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(step.sets.indices, id: \.self) { index in
                HStack(spacing: Theme.Spacing.s) {
                    Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: Self.numberWidth)
                    box(field(workKind, set: index))
                    box(field(.weight, set: index))
                    Button("Remove Set \(index + 1)", systemImage: "minus.circle") {
                        withAnimation { step.removeSet(at: index) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.removeWidth)
                }
            }
            HStack {
                Button("Add Set", systemImage: "plus") { withAnimation { step.setCount += 1 } }
                    .buttonStyle(.borderless)
                    .disabled(step.setCount == StepDraft.setRange.upperBound)
                Spacer()
                if !isMember { RestMenu(title: "Rest", rest: $step.setRest).fixedSize() }
            }
            .font(.subheadline)
        }
    }

    private static var numberWidth: CGFloat { 24 }
    private static var removeWidth: CGFloat { 28 }

    private func box(_ field: some View) -> some View {
        field
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.body.monospacedDigit())
            .labelsHidden()
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity)
            .background(Color.appTertiaryBackground, in: .rect(cornerRadius: Theme.Radius.s))
    }

    private var workKind: SetField.Kind { step.exerciseIsTimeBased ? .time : .reps }
    private var workTitle: String { step.exerciseIsTimeBased ? "Time" : "Reps" }
    private var weightTitle: String { step.autoLoad ? "kg · auto" : "kg" }

    private func field(_ kind: SetField.Kind, set: Int? = nil) -> some View {
        SetValueField(field: SetField(step: step.id, set: set, kind: kind), step: $step, focus: focus)
    }

    // MARK: Menu

    @ViewBuilder
    private var menu: some View {
        Section {
            Button("Replace…", systemImage: "arrow.left.arrow.right", action: onReplace)
            if step.listsSets {
                Button("Same for All Sets", systemImage: "equal") { withAnimation { step.makeUniform() } }
            } else if step.setCount > 1 {
                Button("Vary Sets", systemImage: "list.number") { withAnimation { step.listsSets = true } }
            }
            if step.note.isEmpty {
                Button("Add Note", systemImage: "note.text") { withAnimation { addingNote = true } }
            }
            if step.canAutoLoad { Toggle("Auto Weight", systemImage: "scalemass", isOn: $step.autoLoad) }
            if !isMember {
                RestMenu(title: "Rest After", rest: $step.pauseAfter, allowsNone: true).pickerStyle(.menu)
            }
        }
        actions()
    }
}

/// The "…" of an exercise or superset row.
struct RowMenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            Label(title, systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(width: 36, height: 36)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
    }
}

/// An exercise's animation in a fixed slot, so the names beside it line up —
/// a dumbbell where the exercise has no pose (or is a custom one).
struct ExerciseThumbnail: View {
    let exercise: Exercise?

    var body: some View {
        Color.clear
            .frame(width: 48, height: 36)
            .overlay {
                if let animation = exercise.flatMap(ExerciseAnimation.init(exercise:)) {
                    animation
                } else {
                    Image(systemName: "dumbbell").foregroundStyle(.secondary)
                }
            }
    }
}

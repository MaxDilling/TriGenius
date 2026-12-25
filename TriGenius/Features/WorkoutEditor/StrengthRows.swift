import SwiftUI

// MARK: - Strength rows
//
// The rows of the strength editor: an exercise with what can be done with it in
// its place (`StrengthRow`), and the head of a superset (`SupersetHeader`).

/// A row of the reorderable exercises: an exercise, or a rest step that follows none.
/// It looks its step up in `steps` itself, because a list leaves the row it dropped as
/// it was; and it is one view whatever it shows, because the reorder container never
/// reports the move of a row that is a condition.
struct StrengthRow: View {
    let id: UUID
    @Binding var steps: [StepDraft]
    let history: StrengthHistory
    let focus: FocusState<SetField?>.Binding
    let onReplace: () -> Void

    var body: some View {
        VStack {
            if let step = steps.step(id: id) {
                if step.isExercise {
                    ExerciseEditorRow(step: $steps.step(id), isMember: steps.superset(of: id) != nil,
                                      history: history, focus: focus, onReplace: onReplace) {
                        Section { supersetActions(step) }
                        Section { StepActions(id: id, steps: $steps, focus: focus) }
                    }
                } else {
                    RestMenu(title: "Rest", rest: $steps.step(id).restStepPause)
                }
            }
        }
        .swipeActions { DeleteStepButton(id: id, steps: $steps, focus: focus) }
    }

    @ViewBuilder
    private func supersetActions(_ step: StepDraft) -> some View {
        if steps.superset(of: id) != nil {
            Button("Remove from Superset", systemImage: "rectangle.portrait.and.arrow.right") {
                $steps.change(focus) { $0.leaveSuperset(id) }
            }
        } else {
            let above = steps.neighbour(of: id, -1), below = steps.neighbour(of: id, 1)
            if let below { groupButton(with: below, 1) }
            if let above, above.isRepeat || !(below?.isExercise ?? false) { groupButton(with: above, -1) }
        }
    }

    @ViewBuilder
    private func groupButton(with other: StepDraft, _ offset: Int) -> some View {
        if other.isRepeat || other.isExercise {
            Button(other.isRepeat ? "Add to \(other.supersetTitle) \(offset > 0 ? "Below" : "Above")" : "Superset with \(other.exerciseTitle)",
                   systemImage: "rectangle.stack") { $steps.change(focus) { $0.group(id, with: offset) } }
        }
    }
}

/// A superset's name, rounds and the rest between them.
struct SupersetHeader: View {
    let superset: StepDraft
    @Binding var steps: [StepDraft]
    let focus: FocusState<SetField?>.Binding
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(superset.supersetTitle).font(.headline)
            Spacer(minLength: 0)
            PrescriptionField("Rounds") {
                SetValueField(field: SetField(step: superset.id, kind: .rounds), step: $steps.step(superset.id), focus: focus)
            }
            .frame(width: 72)
            RestField(rest: $steps.step(superset.id).roundRest, allowsLap: false).frame(width: 72)
            RowMenu(title: "\(superset.supersetTitle) Options") {
                Button("Add Exercises", systemImage: "plus", action: onAdd)
                Button("Ungroup", systemImage: "rectangle.split.1x2") { $steps.change(focus) { $0.ungroup(superset.id) } }
                StepActions(id: superset.id, steps: $steps, focus: focus)
            }
        }
        .contentShape(.rect)
        .onTapGesture { focus.wrappedValue = nil }
        .swipeActions { DeleteStepButton(id: superset.id, steps: $steps, focus: focus) }
        .id(superset.id)
    }
}

/// Move up, move down, delete.
private struct StepActions: View {
    let id: UUID
    @Binding var steps: [StepDraft]
    let focus: FocusState<SetField?>.Binding

    var body: some View {
        if steps.neighbour(of: id, -1) != nil {
            Button("Move Up", systemImage: "arrow.up") { $steps.change(focus) { $0.shift(id, by: -1) } }
        }
        if steps.neighbour(of: id, 1) != nil {
            Button("Move Down", systemImage: "arrow.down") { $steps.change(focus) { $0.shift(id, by: 1) } }
        }
        DeleteStepButton(id: id, steps: $steps, focus: focus)
    }
}

private struct DeleteStepButton: View {
    let id: UUID
    @Binding var steps: [StepDraft]
    let focus: FocusState<SetField?>.Binding

    var body: some View {
        Button("Delete", systemImage: "trash", role: .destructive) { $steps.change(focus) { $0.delete(id) } }
    }
}

private extension Binding where Value == [StepDraft] {
    /// The step with `id`, wherever it sits — rows bind by id, never by index, so a
    /// deletion can't leave a row reading past the end.
    func step(_ id: UUID) -> Binding<StepDraft> {
        Binding<StepDraft>(get: { wrappedValue.step(id: id) ?? StepDraft() },
                           set: { new in wrappedValue.update(id: id) { $0 = new } })
    }

    /// A change of the structure ends the entry of a value.
    func change(_ focus: FocusState<SetField?>.Binding, _ change: (inout [StepDraft]) -> Void) {
        focus.wrappedValue = nil
        withAnimation { change(&wrappedValue) }
    }
}

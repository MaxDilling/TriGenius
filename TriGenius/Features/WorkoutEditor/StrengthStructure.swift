import Foundation

// MARK: - Strength structure
//
// How exercises move, join and leave supersets. A superset is a repeat block: a
// member does one set a round, so an exercise that joins gives one set for the
// rounds and gets its sets back when it leaves. A block with a single member left
// is that exercise again.

/// A list a strength step can stand in: a superset's members, or the steps
/// between two supersets.
nonisolated enum StepPlace: Hashable, Sendable {
    case superset(UUID)
    /// The steps that follow this superset, or the workout's first ones.
    case top(after: UUID?)

    var isSuperset: Bool { if case .superset = self { true } else { false } }
}

struct StepGroup: Identifiable {
    let id: StepPlace
    var steps: [StepDraft]
}

extension StepDraft {
    /// "Superset" for two exercises, "Circuit" from three.
    var supersetTitle: String { children.count > 2 ? "Circuit" : "Superset" }

    /// The exercise on its own again, after `rounds` rounds as a member.
    fileprivate func leavingSuperset(_ superset: StepDraft) -> StepDraft {
        guard isExercise, let round = sets.first else { return self }
        var step = self
        if step.sets.count == 1 {
            step.sets = [round]
            // Between a member's sets lay the superset's rest.
            step.setRest = superset.roundRest
            step.setCount = superset.repeatCount
        } else {
            step.sets = Array(Array(repeating: sets, count: superset.repeatCount).joined().prefix(StepDraft.setRange.upperBound))
        }
        return step
    }

    static func superset(_ members: [StepDraft]) -> StepDraft {
        var superset = StepDraft(isRepeat: true)
        superset.repeatCount = min(max(members.map(\.sets.count).max() ?? 0, 2), 50)
        superset.children = members.map { member in
            var member = member
            member.joinCircuit()
            return member
        }
        return superset
    }
}

extension Array where Element == StepDraft {
    /// The workout's steps by where they stand, each superset's members on their own.
    var groups: [StepGroup] {
        reduce(into: []) { groups, step in
            if step.isRepeat {
                groups.append(.init(id: .superset(step.id), steps: step.children))
            } else if case .top? = groups.last?.id {
                groups[groups.count - 1].steps.append(step)
            } else {
                var superset: UUID?
                if case .superset(let id)? = groups.last?.id { superset = id }
                groups.append(.init(id: .top(after: superset), steps: [step]))
            }
        }
    }

    /// The superset `id` is a member of.
    func superset(of id: UUID) -> StepDraft? {
        first { $0.isRepeat && $0.children.contains { $0.id == id } }
    }

    /// The step above or below `id` in its own list.
    func neighbour(of id: UUID, _ offset: Int) -> StepDraft? {
        let list = superset(of: id)?.children ?? self
        guard let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + offset) else { return nil }
        return list[i + offset]
    }

    /// Move a step before another in `place`, or to its end.
    mutating func move(_ id: UUID, to place: StepPlace, before target: UUID? = nil) {
        guard id != target, var step = step(id: id) else { return }
        let source = superset(of: id)
        remove(id: id)
        switch place {
        case .superset(let superset):
            guard let i = firstIndex(where: { $0.id == superset }) else { return }
            if source?.id != superset { step.joinCircuit() }
            let end = self[i].children.count
            self[i].children.insert(step, at: self[i].children.firstIndex { $0.id == target } ?? end)
        case .top(let superset):
            if let source { step = step.leavingSuperset(source) }
            let start = superset.flatMap { id in firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            let end = self[start...].firstIndex(where: \.isRepeat) ?? count
            insert(step, at: firstIndex { $0.id == target } ?? end)
        }
        dissolveSingles()
    }

    /// Swap a step with the one above or below it in its own list.
    mutating func shift(_ id: UUID, by offset: Int) {
        func shifted(_ list: [StepDraft]) -> [StepDraft] {
            guard let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + offset) else { return list }
            var list = list
            list.swapAt(i, i + offset)
            return list
        }
        if let superset = superset(of: id) {
            update(id: superset.id) { $0.children = shifted($0.children) }
        } else {
            self = shifted(self)
        }
    }

    /// Join an exercise with the step above or below it: into a new superset, or the
    /// one that step is.
    mutating func group(_ id: UUID, with offset: Int) {
        guard let other = neighbour(of: id, offset), let step = step(id: id) else { return }
        if other.isRepeat {
            move(id, to: .superset(other.id), before: offset > 0 ? other.children.first?.id : nil)
        } else if let i = firstIndex(where: { $0.id == (offset > 0 ? id : other.id) }) {
            replaceSubrange(i...i + 1, with: [.superset(offset > 0 ? [step, other] : [other, step])])
        }
    }

    /// Take a member out, to stand right after its superset.
    mutating func leaveSuperset(_ id: UUID) {
        guard let superset = superset(of: id), let i = firstIndex(where: { $0.id == superset.id }) else { return }
        let next = indices.contains(i + 1) && !self[i + 1].isRepeat ? self[i + 1].id : nil
        move(id, to: .top(after: superset.id), before: next)
    }

    /// Split a superset into its exercises.
    mutating func ungroup(_ id: UUID) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        let superset = self[i]
        replaceSubrange(i...i, with: superset.children.map { $0.leavingSuperset(superset) })
    }

    /// Delete a step; a superset it leaves with one member is that exercise again.
    mutating func delete(_ id: UUID) {
        remove(id: id)
        dissolveSingles()
    }

    private mutating func dissolveSingles() {
        for step in self where step.isRepeat && step.children.count < 2 { ungroup(step.id) }
    }
}

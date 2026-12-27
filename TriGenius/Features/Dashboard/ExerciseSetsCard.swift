import SwiftUI

// MARK: - Exercise sets card
//
// The one strength table, for a plan and a recorded session alike
// (`StrengthSets.Block`), beside (wide) or under the muscle map of what its sets work:
// a tile per exercise, as many side by side as fit. Sets that are all the same are one
// line of figures, as in the editor (`ExerciseEditorRow`); sets that differ are a line
// each, numbered per exercise within a block. A plan keeps its circuits as sections of
// their own; a recorded session paired with its plan shows the prescription in
// parentheses beside reps, weight and time ("11 (10)").

struct ExerciseSetsCard: View {
    let blocks: [StrengthSets.Block]
    /// Said under an exercise's name, by `SetRow.garminKey`.
    let captions: [String: String]
    let onEdit: () -> Void

    private var wide = WideLayout()

    init(blocks: [StrengthSets.Block], captions: [String: String] = [:], onEdit: @escaping () -> Void) {
        self.blocks = blocks
        self.captions = captions
        self.onEdit = onEdit
    }

    private struct Section: Identifiable {
        let id: Int
        /// Nil for exercises done one after the other.
        let circuit: StrengthSets.Block?
        var entries: [Entry] = []
    }

    private struct Entry: Identifiable {
        let id: Int
        /// Empty for a rest that follows no exercise.
        var sets: [(number: Int, line: StrengthSets.Line)] = []
        /// The rest before the next exercise.
        var after: StrengthSets.Rest?
    }

    private var sections: [Section] {
        var out: [Section] = []
        var nextID = 0
        func id() -> Int { nextID += 1; return nextID }
        for block in blocks {
            let circuit = block.rounds > 1 ? block : nil
            if circuit != nil || out.last.map({ $0.circuit != nil }) ?? true { out.append(Section(id: id(), circuit: circuit)) }
            let section = out.count - 1
            var counts: [String: Int] = [:]
            for item in block.items {
                switch item {
                case .rest(let rest):
                    if let last = out[section].entries.indices.last, out[section].entries[last].after == nil {
                        out[section].entries[last].after = rest
                    } else {
                        out[section].entries.append(Entry(id: id(), after: rest))
                    }
                case .exercise(let lines):
                    for (index, line) in lines.enumerated() {
                        if index == 0 || lines[index - 1].title != line.title { out[section].entries.append(Entry(id: id())) }
                        counts[line.title, default: 0] += 1
                        out[section].entries[out[section].entries.count - 1].sets.append((counts[line.title] ?? 1, line))
                    }
                }
            }
        }
        return out
    }

    var body: some View {
        let lines = blocks.flatMap { $0.items.flatMap(\.lines) }
        let sets = lines.compactMap(\.set)
        let flagged = lines.filter(\.isFlagged).count
        let showPlan = lines.contains { $0.plan != nil }
        // Beside a plan a tile needs more width, so there the map lies above them.
        let besideMap = wide.isWide && !showPlan
        let outer = besideMap ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Spacing.m))
            : AnyLayout(VStackLayout(spacing: Theme.Spacing.m))
        let mapAndText = wide.isWide && showPlan ? AnyLayout(HStackLayout(spacing: Theme.Spacing.l))
            : AnyLayout(VStackLayout(spacing: Theme.Spacing.m))
        outer {
            if let impact = TissueImpact(sets: sets) {
                mapAndText {
                    MuscleMap(targets: TissueSession.targets(sets))
                    Text(impact.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Theme.Spacing.s)
                .frame(width: besideMap ? 260 : nil)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                ForEach(sections) { section in
                    if let circuit = section.circuit {
                        Label(circuit.roundRestSeconds.map { "\(circuit.rounds)× circuit · \(Self.time($0)) rest between rounds" }
                              ?? "\(circuit.rounds)× circuit", systemImage: "repeat")
                            .font(.subheadline.weight(.semibold))
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: showPlan ? 300 : 240), spacing: Theme.Spacing.s, alignment: .top)],
                              spacing: Theme.Spacing.s) {
                        ForEach(section.entries) { tile($0, isMember: section.circuit != nil, showPlan: showPlan) }
                    }
                }
            }
        }
        .cardTitle("Exercises", systemImage: "dumbbell") {
            if flagged > 0 {
                Label("\(flagged) to check", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline).foregroundStyle(.orange)
            }
            Button("Edit", action: onEdit)
                .font(.subheadline)
                .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func tile(_ entry: Entry, isMember: Bool, showPlan: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let first = entry.sets.first?.line, let row = first.set ?? first.plan {
                HStack(spacing: Theme.Spacing.m) {
                    ExerciseThumbnail(exercise: row.exerciseId.flatMap(ExerciseLibrary.find(id:))
                                      ?? row.exerciseName.flatMap(ExerciseLibrary.find(garminName:)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.subheadline.weight(.semibold))
                        if let caption = row.garminKey.flatMap({ captions[$0] }) {
                            Text(caption).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let note = row.note { ExerciseNote(note).font(.subheadline) }
                if !showPlan, let set = Self.uniform(entry.sets.compactMap(\.line.set)) {
                    uniformSets(set, count: entry.sets.count, isMember: isMember, after: entry.after)
                } else {
                    eachSet(entry, showPlan: showPlan)
                }
            } else if let rest = entry.after {
                Label(Self.restLabel(rest), systemImage: "pause.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.appTertiaryBackground, in: .rect(cornerRadius: Theme.Radius.m))
    }

    /// The set all of them are, the last one's rest aside: none follows it.
    private static func uniform(_ sets: [StrengthSets.SetRow]) -> StrengthSets.SetRow? {
        guard let first = sets.first, sets.allSatisfy({ set in
            set.reps == first.reps && set.seconds == first.seconds && set.weightKg == first.weightKg
        }), sets.dropLast().allSatisfy({ $0.rest == first.rest }) else { return nil }
        return first
    }

    private func uniformSets(_ set: StrengthSets.SetRow, count: Int, isMember: Bool, after: StrengthSets.Rest?) -> some View {
        // One set a round, the rest after it is the circuit's.
        let showSets = !isMember || count > 1 || after != nil
        return HStack(alignment: .top, spacing: Theme.Spacing.s) {
            if showSets { figure("Sets", "\(count)") }
            if let reps = set.reps { figure("Reps", "\(reps)") }
            if let seconds = set.seconds { figure("Time", Self.time(seconds)) }
            figure("kg", Self.load(set))
            if showSets {
                figure("Rest", Self.short(count > 1 ? set.rest : nil))
                figure("After", Self.short(after))
            }
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.medium).monospacedDigit())
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private func eachSet(_ entry: Entry, showPlan: Bool) -> some View {
        let sets = entry.sets.compactMap(\.line.set), plans = entry.sets.compactMap(\.line.plan)
        let showReps = (sets + plans).contains { $0.reps != nil }
        let showTime = (sets + plans).contains { $0.seconds != nil }
        let showPlanTime = plans.contains { $0.seconds != nil }
        let showRest = entry.after != nil || sets.contains { $0.rest != nil }
        return Grid(horizontalSpacing: Theme.Spacing.s, verticalSpacing: Theme.Spacing.xs) {
            GridRow {
                Text("Set")
                if showReps { column(showPlan ? "Reps (plan)" : "Reps") }
                column(showPlan ? "kg (plan)" : "kg")
                if showTime { column(showPlanTime ? "Time (plan)" : "Time") }
                if showRest { column("Rest") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(entry.sets, id: \.number) { number, line in
                GridRow {
                    Text("\(number)").foregroundStyle(.secondary)
                    if showReps { reps(line, showPlan: showPlan) }
                    cell(line.set.map(Self.load) ?? "–", plan: line.plan.map(Self.load), showPlan: showPlan)
                    if showTime {
                        cell(Self.time(line.set?.seconds), plan: line.plan?.seconds.map(Self.time), showPlan: showPlanTime)
                    }
                    if showRest { Text(Self.short(line.set?.rest ?? (number == entry.sets.last?.number ? entry.after : nil))) }
                }
                .font(.subheadline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
    }

    /// Flexible header cells spread the value columns across the tile.
    private func column(_ title: String) -> some View {
        Text(title).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
    }

    /// The recorded value, and — beside a plan — the prescription in parentheses
    /// ("–" where this set wasn't prescribed).
    private func cell(_ value: String, plan: String?, showPlan: Bool) -> Text {
        guard showPlan else { return Text(value) }
        return Text("\(value) \(Text("(\(plan ?? "–"))").foregroundStyle(.secondary))")
    }

    @ViewBuilder
    private func reps(_ line: StrengthSets.Line, showPlan: Bool) -> some View {
        let text = cell(line.set?.reps.map(String.init) ?? "–", plan: line.plan?.reps.map(String.init), showPlan: showPlan)
        if line.isFlagged {
            Label { text } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.orange)
        } else {
            text
        }
    }

    /// "3 × 10 @ 20 kg" for uniform sets, "10 / 8 / 8" when the reps vary; the
    /// weight only when every set carries the same one.
    static func volume(_ sets: [StrengthSets.SetRow]) -> String {
        let extents = sets.map { $0.reps.map(String.init) ?? time($0.seconds) }
        let volume = Set(extents).count == 1 ? "\(sets.count) × \(extents[0])" : extents.joined(separator: " / ")
        let loads = Set(sets.map(load))
        return volume + (loads.count == 1 ? loads.first.map { $0 == "BW" ? " · BW" : " @ \($0) kg" } ?? "" : "")
    }

    /// Kilograms without the unit (the column says it), or bodyweight.
    static func load(_ set: StrengthSets.SetRow) -> String {
        set.weightKg.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "BW"
    }

    /// "Rest 1:30", or "Rest until lap".
    static func restLabel(_ rest: StrengthSets.Rest) -> String {
        switch rest {
        case .timed(let seconds): return "Rest \(time(seconds))"
        case .lapButton: return "Rest until lap"
        }
    }

    /// The same under a column that says it is a rest.
    private static func short(_ rest: StrengthSets.Rest?) -> String {
        switch rest {
        case .timed(let seconds): time(seconds)
        case .lapButton: "Lap"
        case nil: "–"
        }
    }

    static func time(_ seconds: Double?) -> String {
        seconds.map { Duration.seconds($0.rounded()).formatted(.time(pattern: .minuteSecond)) } ?? "–"
    }
}

/// The athlete's note on an exercise: `text` is the note, or the field it is typed in.
struct ExerciseNote<Content: View>: View {
    @ViewBuilder let text: Content

    var body: some View {
        // Top, not baseline: an empty multi-line field reports none.
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Text(Image(systemName: "note.text")).foregroundStyle(.secondary).accessibilityLabel("Note")
            text
        }
    }
}

extension ExerciseNote where Content == Text {
    init(_ note: String) { self.init { Text(note) } }
}

import SwiftUI

// MARK: - Exercise picker
//
// One search field over the whole library: typing narrows it by name, muscle or
// equipment, and a name the library lacks is offered at the top as a custom
// exercise, unmapped to any tissue group. Empty, it shows the athlete's recent
// exercises, then the library by the muscle each works first — for a replacement
// the exercises closest to the replaced one — what their `StrengthProfile` allows
// first. With `multiple`, taps collect exercises in the order they will be done,
// shown in a tray at the bottom, and one confirm adds them all — or makes them one
// superset. A new workout can also start from one done before or a template.
// The list never moves under a tap: what a selection adds sits in the tray.

/// A picked exercise: from the library, or a name the athlete typed.
enum ExerciseChoice: Hashable {
    case library(Exercise)
    case custom(String)

    var name: String {
        switch self {
        case .library(let exercise): exercise.name
        case .custom(let name): name
        }
    }
}

struct ExercisePickerOptions {
    /// Collects several exercises, else the first tap picks.
    var multiple = true
    var query = ""
    /// The exercise a pick replaces.
    var replacing: ExerciseChoice?
    /// Whether the picked exercises can be added as one superset.
    var superset = false
    /// Offers workouts to start from; nil where there is already one.
    var onStart: ((PlanSeed) -> Void)?
}

struct ExercisePickerView: View {
    let options: ExercisePickerOptions
    let history: StrengthHistory
    /// The picked exercises, and whether as one superset.
    let onPick: ([ExerciseChoice], Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dismissSearch) private var dismissSearch
    @State private var query: String
    @State private var muscle: TissueGroup?
    @State private var equipment: Exercise.Equipment?
    @State private var selection: [ExerciseChoice] = []
    @State private var templates: [WorkoutTemplate] = []
    private let profile = StrengthProfile.stored

    init(options: ExercisePickerOptions, history: StrengthHistory, onPick: @escaping ([ExerciseChoice], Bool) -> Void) {
        self.options = options
        self.history = history
        self.onPick = onPick
        _query = State(initialValue: options.query)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    private var isUnfiltered: Bool { trimmed.isEmpty && muscle == nil && equipment == nil }

    /// What the filters and every typed word leave, exercises named by them first.
    private var matches: [Exercise] {
        let words = trimmed.split(separator: " ").map(String.init)
        func has(_ exercise: Exercise, _ word: String) -> Bool {
            exercise.name.localizedCaseInsensitiveContains(word) || exercise.equipment.label.localizedCaseInsensitiveContains(word)
                || (exercise.primaryGroups + exercise.secondaryGroups).contains { $0.label.localizedCaseInsensitiveContains(word) }
        }
        let found = profile.ranked(ExerciseLibrary.all.filter { exercise in
            exercise.id != replaced?.id
                && equipment.map { exercise.equipment == $0 } ?? true
                && muscle.map { exercise.primaryGroups.contains($0) } ?? true
                && words.allSatisfy { has(exercise, $0) }
        })
        let named = found.filter { exercise in words.allSatisfy { exercise.name.localizedCaseInsensitiveContains($0) } }
        return named + found.filter { !named.contains($0) }
    }

    private var replaced: Exercise? {
        if case .library(let exercise) = options.replacing { return exercise }
        return nil
    }

    /// The library in sections: by closeness to the replaced exercise, else by the
    /// muscle worked first.
    private func sections(_ exercises: [Exercise]) -> [(title: String, exercises: [Exercise])] {
        if let replaced {
            let groups = Dictionary(grouping: exercises) { $0.similarity(to: replaced) }
            return [(2, "Same Muscles"), (1, "Similar"), (0, "Other")].compactMap { rank, title in groups[rank].map { (title, $0) } }
        }
        let groups = Dictionary(grouping: exercises) { $0.primaryGroups.first }
        return (TissueGroup.allCases.map(Optional.some) + [nil]).compactMap { group in
            groups[group].map { (group?.label ?? "Other", $0) }
        }
    }

    private var custom: ExerciseChoice? {
        guard !trimmed.isEmpty,
              !ExerciseLibrary.all.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return nil }
        return .custom(trimmed)
    }

    var body: some View {
        let matches = matches
        List {
            Group {
                filters.listRowSeparator(.hidden)
                if let custom {
                    Section { row(custom) }
                }
                if isUnfiltered {
                    if let onStart = options.onStart { startSection(onStart) }
                    if !history.recent.isEmpty, replaced == nil {
                        Section("Recent") { ForEach(history.recent) { row(.library($0)) } }
                    }
                }
                if trimmed.isEmpty, muscle == nil {
                    ForEach(sections(matches), id: \.title) { section in
                        Section(section.title) { ForEach(section.exercises) { row(.library($0)) } }
                    }
                } else {
                    Section { ForEach(matches) { row(.library($0)) } }
                }
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .overlay {
            if matches.isEmpty, custom == nil {
                ContentUnavailableView("No Exercises", systemImage: "line.3.horizontal.decrease",
                                       description: Text("Nothing in the library fits both filters."))
            }
        }
        .safeAreaBar(edge: .bottom) {
            if !selection.isEmpty { tray.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.snappy, value: selection)
        .exerciseSearch($query, prompt: "Search or add") {
            if matches.count == 1 { pick(.library(matches[0])) } else if let custom { pick(custom) }
        }
        .navigationTitle(options.replacing.map { "Replace \($0.name)" } ?? (options.multiple ? "Add Exercises" : "Exercise"))
        .pickerTitleDisplay()
        .toolbar {
            if options.multiple {
                ToolbarItem(placement: .confirmationAction) {
                    Button(selection.isEmpty ? "Add" : "Add \(selection.count)") { finish(selection) }
                        .disabled(selection.isEmpty)
                }
            }
        }
        .onAppear {
            if options.onStart != nil { templates = TrainingDataStore.shared.templates().filter { $0.family == .strength } }
        }
    }

    // MARK: Filters

    private var filters: some View {
        HStack(spacing: Theme.Spacing.s) {
            filter("Muscle", selection: $muscle, options: TissueGroup.allCases, label: \.label)
            filter("Equipment", selection: $equipment, options: Exercise.Equipment.allCases, label: \.label)
        }
    }

    private func filter<Value: Hashable>(_ title: String, selection: Binding<Value?>, options: [Value],
                                         label: @escaping (Value) -> String) -> some View {
        Menu {
            Picker(title, selection: selection) {
                Text("Any").tag(Value?.none)
                ForEach(options, id: \.self) { Text(label($0)).tag(Value?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text(selection.wrappedValue.map(label) ?? title)
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .filterChip(isOn: selection.wrappedValue != nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    // MARK: Start from

    private static let startLimit = 5
    private static let sessionLimit = 3

    /// The last different workouts, then the library's strength templates.
    @ViewBuilder
    private func startSection(_ onStart: @escaping (PlanSeed) -> Void) -> some View {
        let sessions = history.workouts.prefix(Self.sessionLimit)
        let shown = templates.prefix(Self.startLimit - sessions.count)
        if !sessions.isEmpty || !shown.isEmpty {
            Section("Start From") {
                ForEach(sessions) { session in
                    startRow(session.name, detail: Self.day(session.date), exercises: session.exercises) {
                        TrainingDataStore.shared.activity(id: session.id).flatMap { PlanSeed($0) }.map { start($0, onStart) }
                    }
                }
                ForEach(shown) { template in
                    startRow(template.name, detail: "Template", exercises: Self.exercises(template)) { start(PlanSeed(template), onStart) }
                }
            }
            // With exercises picked, a tap would drop them.
            .disabled(!selection.isEmpty)
        }
    }

    private static func day(_ date: Date) -> String { date.formatted(.dateTime.weekday().day().month()) }

    private static func exercises(_ template: WorkoutTemplate) -> [String] {
        StrengthSets.plannedSets(template.workoutData["steps"] as? [[String: Any]] ?? []).map(\.title)
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func startRow(_ name: String, detail: String, exercises: [String], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text("\(detail) · \(exercises.count) exercise\(exercises.count == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(exercises.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Chevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func start(_ seed: PlanSeed, _ onStart: (PlanSeed) -> Void) {
        dismissSearch()
        onStart(seed)
        dismiss()
    }

    // MARK: Picking

    private func row(_ choice: ExerciseChoice) -> some View {
        ExerciseChoiceRow(choice: choice, detail: detail(choice), selected: selection.contains(choice),
                          number: selection.firstIndex(of: choice).map { $0 + 1 }) { pick(choice) }
    }

    /// What was done on it last, else what it works and needs.
    private func detail(_ choice: ExerciseChoice) -> String? {
        guard case .library(let exercise) = choice else { return nil }
        if let last = history.last[exercise.historyKey] {
            return "\(last.date.formatted(.dateTime.day().month())): \(ExerciseSetsCard.volume(last.sets))"
        }
        return (exercise.primaryGroups.map(\.label) + [exercise.equipment.label.lowercased()]).joined(separator: " · ")
    }

    private func pick(_ choice: ExerciseChoice) {
        guard options.multiple else { return finish([choice]) }
        if let index = selection.firstIndex(of: choice) { selection.remove(at: index) } else { selection.append(choice) }
        query = ""
    }

    /// The picked exercises in their order, each tapped to drop it again.
    private var tray: some View {
        HStack(spacing: Theme.Spacing.s) {
            ScrollView(.horizontal) {
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(Array(selection.enumerated()), id: \.element) { index, choice in
                        Button { pick(choice) } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit()
                                Text(choice.name).truncationMode(.middle).frame(maxWidth: 200)
                                Image(systemName: "xmark").imageScale(.small).foregroundStyle(.secondary)
                            }
                            .filterChip(isOn: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(choice.name)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            if options.superset, selection.count > 1 {
                Button("Superset", systemImage: "rectangle.stack") { finish(selection, superset: true) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .fixedSize()
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
    }

    /// Ends the search's keyboard session before dismissing: popping this view
    /// while the field still holds the keyboard orphans UIKit's
    /// `_UIRemoteKeyboardPlaceholderView`, and the next field to focus crashes in
    /// CoreAutoLayout ("no common ancestor").
    private func finish(_ choices: [ExerciseChoice], superset: Bool = false) {
        dismissSearch()
        onPick(choices, superset)
        dismiss()
    }
}

/// One exercise to choose: its animation (a "+" for a custom name), name and
/// detail, and a checkmark when chosen.
struct ExerciseChoiceRow: View {
    let choice: ExerciseChoice
    /// Overrides the equipment (or "Custom exercise") line.
    var detail: String?
    let selected: Bool
    /// Its place among several chosen, shown instead of the checkmark.
    var number: Int?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                switch choice {
                case .library(let exercise):
                    ExerciseThumbnail(exercise: exercise)
                case .custom:
                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint).frame(width: 48, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail ?? defaultDetail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let number {
                    Image(systemName: "\(number).circle.fill").font(.title3).foregroundStyle(.white, Color.accentColor)
                } else if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        switch choice {
        case .library(let exercise): return exercise.name
        case .custom(let name): return "Add “\(name)”"
        }
    }

    private var defaultDetail: String {
        if case .library(let exercise) = choice { return exercise.equipment.label }
        return "Custom exercise"
    }
}

extension View {
    /// An exercise sheet's search: the system field on iOS; on the Mac a field
    /// atop the list, since a sheet's toolbar gives the field a row of its own,
    /// set apart from the content.
    @ViewBuilder
    func exerciseSearch(_ text: Binding<String>, prompt: String, onSubmit: @escaping () -> Void = {}) -> some View {
        #if os(iOS)
        searchable(text: text, prompt: prompt).onSubmit(of: .search, onSubmit)
            .searchPresentationToolbarBehavior(.avoidHidingContent)
        #else
        safeAreaInset(edge: .top, spacing: 0) { MacSearchField(text: text, prompt: prompt, onSubmit: onSubmit) }
        #endif
    }

    /// A picker sheet's title: inline on iOS. Removed on the Mac, where a sheet
    /// sets the title on its own row — the search prompt and the confirm button
    /// say what the sheet is for.
    func pickerTitleDisplay() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        toolbar(removing: .title)
        #endif
    }

    /// Presents `ExercisePickerView` the one way each platform survives.
    @ViewBuilder
    func exercisePicker(isPresented: Binding<Bool>, options: ExercisePickerOptions, history: StrengthHistory,
                        onPick: @escaping ([ExerciseChoice], Bool) -> Void) -> some View {
        let picker = ExercisePickerView(options: options, history: history, onPick: onPick)
        #if os(macOS)
        // macOS: a sheet, because a further push from a binding-through-binding
        // chain trips an AppKit "Update Constraints in Window" crash on open.
        sheet(isPresented: isPresented) {
            NavigationStack {
                picker
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { isPresented.wrappedValue = false }
                        }
                    }
            }
            .frame(minWidth: 420, minHeight: 480)
        }
        #else
        // iOS/iPadOS: a push, NOT a sheet. A third presentation level (detail →
        // editor sheet → picker sheet) orphans UIKit's
        // `_UIRemoteKeyboardPlaceholderView`, and the weight field then crashes
        // in CoreAutoLayout ("no common ancestor") when it gains or loses focus.
        navigationDestination(isPresented: isPresented) { picker }
        #endif
    }
}

#if os(macOS)
private struct MacSearchField: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Color.appTertiaryBackground, in: Capsule())
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .onAppear { focused = true }
    }
}
#endif

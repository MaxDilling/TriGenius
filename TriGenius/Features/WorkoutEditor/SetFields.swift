import SwiftUI

// MARK: - Prescription fields
//
// The number fields of an exercise row — sets, reps, a hold's time, kg, a
// superset's rounds — and what the keyboard does with them: a field selects its
// value when it is entered, so typing replaces it, and the bar above the keyboard
// goes to the previous or next field, steps the value and sets auto weight.
// `[StepDraft]` reads and writes a value by its `SetField`, for field and bar alike.

/// One number of a strength draft.
struct SetField: Hashable {
    enum Kind { case sets, reps, time, weight, rounds }

    let step: UUID
    /// The set it belongs to; nil for all of the exercise's.
    var set: Int?
    let kind: Kind
}

extension StepDraft {
    /// The fields the editor shows for this step, in reading order.
    var fields: [SetField] {
        if isRepeat {
            // A member's row names its sets only when a round has several.
            return [SetField(step: id, kind: .rounds)] + children.flatMap { child in
                child.fields.filter { $0.kind != .sets || child.setCount > 1 }
            }
        }
        guard isExercise else { return [] }
        let work: SetField.Kind = exerciseIsTimeBased ? .time : .reps
        if listsSets {
            return sets.indices.flatMap { [SetField(step: id, set: $0, kind: work), SetField(step: id, set: $0, kind: .weight)] }
        }
        return [.sets, work, .weight].map { SetField(step: id, kind: $0) }
    }

    func value(_ field: SetField) -> Double? {
        let index = field.set ?? 0
        switch field.kind {
        case .sets: return Double(setCount)
        case .rounds: return Double(repeatCount)
        case .reps: return sets.indices.contains(index) ? sets[index].reps.map(Double.init) : nil
        case .time: return sets.indices.contains(index) ? sets[index].seconds : nil
        case .weight: return sets.indices.contains(index) ? sets[index].weightKg : nil
        }
    }

    /// Set a value, kept within what a plan may hold. Only a weight can be cleared (bodyweight).
    mutating func setValue(_ value: Double?, _ field: SetField) {
        let indices = field.set.map { sets.indices.contains($0) ? [$0] : [] } ?? Array(sets.indices)
        if field.kind == .weight {
            let kg = value.flatMap { $0 > 0 || ($0 < 0 && allowsAssistance) ? min($0, 500) : nil }
            for i in indices { sets[i].weightKg = kg }
            // Once its sessions give the weight, one of the athlete's own replaces auto.
            if hasAutoWeight { autoLoad = false }
            return
        }
        guard let value else { return }
        switch field.kind {
        case .sets: setCount = Int(value)
        case .rounds: repeatCount = min(max(Int(value), 2), 50)
        case .reps: for i in indices { sets[i].reps = min(max(Int(value), 1), 100) }
        case .time: for i in indices { sets[i].seconds = min(max(value, 1), 3600) }
        case .weight: break
        }
    }

    /// Set a value typed over `opened`, the step as the field was entered: "12" passes
    /// through "1", which must not cost the other sets. An emptied field is as it was.
    mutating func type(_ value: Double?, _ field: SetField, over opened: StepDraft) {
        if field.kind == .sets { sets = opened.sets }
        setValue(field.kind == .weight ? value : value ?? opened.value(field), field)
    }

    /// How far − and + move a value: a weight by what its equipment allows.
    func stepSize(_ field: SetField) -> Double {
        switch field.kind {
        case .sets, .reps, .rounds: 1
        case .time: 5
        case .weight:
            exercise.map { StrengthProgression.weightSteps($0.equipment) }
                .flatMap { $0.isEmpty ? nil : StrengthProgression.step(at: value(field) ?? 0, $0) } ?? 2.5
        }
    }
}

extension SetField.Kind {
    func format(_ value: Double?) -> String {
        guard let value else { return "" }
        return switch self {
        case .time: MMSS.format(value)
        case .weight: value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
        default: String(Int(value))
        }
    }

    /// The typed value, nil for an empty field; `.some(nil)` never stands for text
    /// that is no number yet — that is no result at all.
    func parse(_ text: String) -> Double?? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return .some(nil) }
        switch self {
        case .time: return time(text).map { .some($0) }
        // Both marks: the pad's follows the region, a hardware keyboard's may not.
        case .weight: return Double(text.replacingOccurrences(of: ",", with: ".")).map { .some($0) }
        default: return Int(text).map { .some(Double($0)) }
        }
    }

    /// "1:30", or as typed on a number pad: "45" is 45 s, "130" is 1:30.
    private func time(_ text: String) -> Double? {
        if text.contains(":") { return MMSS.parse(text).map(Double.init) }
        guard let digits = Int(text), digits >= 0 else { return nil }
        return Double(digits < 100 ? digits : digits / 100 * 60 + digits % 100)
    }
}

/// One number, typed or stepped. It writes on every keystroke, so saving needs no
/// leaving it first, and shows its text as typed until it is left or stepped: a value
/// kept within bounds never rewrites the digits before the last one is in.
struct SetValueField: View {
    let field: SetField
    @Binding var step: StepDraft
    let focus: FocusState<SetField?>.Binding

    @State private var text = ""
    @State private var selection: TextSelection?
    /// The step as it was when the field was entered or last stepped.
    @State private var opened: StepDraft?
    /// Whether the value's next change is the typed one.
    @State private var isTyping = false

    private var value: Double? { step.value(field) }
    private var isFocused: Bool { focus.wrappedValue == field }

    var body: some View {
        TextField("", text: $text, selection: $selection, prompt: Text(field.kind == .weight && step.exercise?.equipment ?? .bodyweight == .bodyweight ? "BW" : "–"))
            .focused(focus, equals: field)
            .keyboard(for: field.kind, signed: step.allowsAssistance)
            .onChange(of: value, initial: true) {
                if !isTyping {
                    text = field.kind.format(value)
                    opened = step
                }
                isTyping = false
            }
            .onChange(of: text) {
                guard isFocused, let typed = field.kind.parse(text), typed != value else { return }
                var next = step
                next.type(typed, field, over: opened ?? step)
                guard next.value(field) != value else { return }
                isTyping = true
                step = next
            }
            .onChange(of: isFocused) {
                opened = step
                text = field.kind.format(value)
                if isFocused { selection = TextSelection(range: text.startIndex..<text.endIndex) }
            }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                step.nudge(field, press.key == .upArrow ? 1 : -1)
                return .handled
            }
    }
}

extension StepDraft {
    mutating func nudge(_ field: SetField, _ direction: Double) {
        setValue((value(field) ?? 0) + direction * stepSize(field), field)
    }
}

extension View {
    /// The rows' shared behaviour: today's auto weights whenever what they depend on
    /// changes, and on iOS the bar above the keyboard.
    func strengthFields(_ steps: Binding<[StepDraft]>, history: StrengthHistory, focus: FocusState<SetField?>.Binding) -> some View {
        let form = onChange(of: steps.wrappedValue.autoInput) { steps.wrappedValue.applyAutoWeights(history) }
        #if os(iOS)
        return ScrollViewReader { proxy in
            // Not a keyboard toolbar: a list scrolls the entered field clear of the
            // keyboard and of its safe area, but not of that toolbar.
            form.safeAreaBar(edge: .bottom) {
                if let field = focus.wrappedValue { SetFieldBar(field: field, steps: steps, focus: focus, proxy: proxy) }
            }
        }
        #else
        return form
        #endif
    }

    @ViewBuilder
    fileprivate func keyboard(for kind: SetField.Kind, signed: Bool) -> some View {
        if kind == .weight { decimalPad(signed: signed) } else { numberPad() }
    }
}

#if os(iOS)
private struct SetFieldBar: View {
    let field: SetField
    @Binding var steps: [StepDraft]
    let focus: FocusState<SetField?>.Binding
    let proxy: ScrollViewProxy

    var body: some View {
        let fields = steps.flatMap(\.fields)
        let index = fields.firstIndex(of: field)
        let step = steps.step(id: field.step)
        HStack(spacing: Theme.Spacing.s) {
            group {
                key("Previous Field", icon: "chevron.left") { index.map { enter(fields[$0 - 1]) } }
                    .disabled((index ?? 0) == 0)
                key("Next Field", icon: "chevron.right") { index.map { enter(fields[$0 + 1]) } }
                    .disabled(index.map { $0 + 1 >= fields.count } ?? true)
            }
            if let step {
                let size = field.kind == .time ? "\(Int(step.stepSize(field))) s" : step.stepSize(field).formatted()
                group {
                    key("Decrease by \(size)", text: "−\(size)") { nudge(-1) }
                    key("Increase by \(size)", text: "+\(size)") { nudge(1) }
                }
                if field.kind == .weight, step.canAutoLoad {
                    group {
                        key("Auto Weight", text: "Auto") { steps.update(id: field.step) { $0.autoLoad.toggle() } }
                            .foregroundStyle(step.autoLoad ? Color.accentColor : .primary)
                            .accessibilityAddTraits(step.autoLoad ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: 0)
            group { key("Done", icon: "checkmark") { focus.wrappedValue = nil }.foregroundStyle(Color.accentColor) }
        }
        .padding(.horizontal)
        .padding(.vertical, Theme.Spacing.s)
    }

    private func group(@ViewBuilder _ keys: () -> some View) -> some View {
        HStack(spacing: 0, content: keys).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func key(_ title: String, icon: String? = nil, text: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Image(systemName: icon) } else { Text(text ?? title).monospacedDigit() }
            }
            .fontWeight(.medium)
            .lineLimit(1)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// A field takes the focus only once its row exists, so an exercise beyond the
    /// list's edge is scrolled in first.
    private func enter(_ field: SetField) {
        if field.step != self.field.step { proxy.scrollTo(field.step) }
        Task { focus.wrappedValue = field }
    }

    private func nudge(_ direction: Double) {
        steps.update(id: field.step) { $0.nudge(field, direction) }
    }
}
#endif

/// A titled value box, laid side by side with its siblings.
struct PrescriptionField<Input: View>: View {
    let title: String
    let input: Input

    init(_ title: String, @ViewBuilder input: () -> Input) {
        self.title = title
        self.input = input()
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            input
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit())
                .labelsHidden()
        }
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity)
        .background(Color.appTertiaryBackground, in: .rect(cornerRadius: Theme.Radius.s))
    }
}

/// A rest as one menu: until lap, a preset time, or — where it may — none.
struct RestMenu: View {
    let title: String
    @Binding var rest: StrengthSets.Rest?
    var allowsLap = true
    var allowsNone = false

    private static let presets: [Double] = [30, 45, 60, 90, 120, 150, 180, 240, 300]

    var body: some View {
        Picker(title, selection: $rest) { Self.choices(rest, allowsLap: allowsLap, allowsNone: allowsNone) }
    }

    @ViewBuilder
    static func choices(_ rest: StrengthSets.Rest?, allowsLap: Bool, allowsNone: Bool) -> some View {
        if allowsLap { Text("Until lap").tag(StrengthSets.Rest?.some(.lapButton)) }
        ForEach(times(rest), id: \.self) { Text(ExerciseSetsCard.time($0)).tag(StrengthSets.Rest?.some(.timed(seconds: $0))) }
        if allowsNone { Text("None").tag(StrengthSets.Rest?.none) }
    }

    /// The presets, plus the current time when it is none of them.
    private static func times(_ rest: StrengthSets.Rest?) -> [Double] {
        guard case .timed(let seconds) = rest, !presets.contains(seconds) else { return presets }
        return (presets + [seconds]).sorted()
    }
}

/// A rest as a prescription box: its value, tapped for `RestMenu`'s choices.
struct RestField: View {
    @Binding var rest: StrengthSets.Rest?
    var isMixed = false
    var allowsLap = true

    var body: some View {
        PrescriptionField("Rest") {
            Menu {
                Picker("Rest", selection: $rest) { RestMenu.choices(rest, allowsLap: allowsLap, allowsNone: false) }
                    .pickerStyle(.inline)
            } label: {
                Text(value).frame(maxWidth: .infinity)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    private var value: String {
        if isMixed { return "Mixed" }
        return switch rest {
        case .timed(let seconds): ExerciseSetsCard.time(seconds)
        case .lapButton: "Lap"
        case nil: "–"
        }
    }
}

extension View {
    /// The iOS keyboard for whole numbers; nothing on the Mac.
    func numberPad() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }

    /// The iOS keyboard for decimals; nothing on the Mac. The decimal pad has no
    /// minus, which `signed` input needs.
    func decimalPad(signed: Bool = false) -> some View {
        #if os(iOS)
        keyboardType(signed ? .numbersAndPunctuation : .decimalPad)
        #else
        self
        #endif
    }
}

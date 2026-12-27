import SwiftUI
import UniformTypeIdentifiers

// MARK: - Workout editor sheet
//
// The manual create/edit form for planned workouts and library templates,
// reached from the calendar (its "+", a day's menu, a workout's), the library,
// and a workout page. A full-state form over `WorkoutDraft`; saving a plan routes
// through `DataSyncCoordinator`'s shared plan CRUD — the exact write path the
// coach's scheduling tools use — and a template through `saveTemplate`, the same
// normalization. A strength session puts its exercises first, each a row edited in
// place (`ExerciseEditorRow`), each superset a section of its own; a new one opens
// on the exercise picker, and one for today can start live right away.

/// What the sheet edits.
enum WorkoutEditorContext: Identifiable {
    /// A new plan on `date`.
    case create(PlanSeed, date: Date)
    case edit(WorkoutRecord)
    /// A library template itself; nil for a new one.
    case template(WorkoutTemplate?)

    var id: String {
        switch self {
        case .create(let seed, _): return "create-\(seed.id)"
        case .edit(let record): return "edit-\(record.id)"
        case .template(let template): return "template-\(template?.id ?? "new")"
        }
    }
}

/// What a new plan starts from: a sport, a library template (which the plan stays
/// linked to), or a workout repeated.
struct PlanSeed: Identifiable {
    let id = UUID()
    var workoutData: [String: Any]
    var startMinute: Int?
    var templateId: String?
}

extension PlanSeed {
    init(sport: EditorSport, startMinute: Int? = nil) {
        self.init(workoutData: ["sport": sport.rawValue], startMinute: startMinute)
    }

    init(_ template: WorkoutTemplate) {
        self.init(workoutData: template.workoutData, templateId: template.id)
    }

    /// The workout again, at its start time (`WorkoutPayloadBuilder.templateData`);
    /// an open plan keeps its template link. Nil when there is nothing to repeat.
    init?(_ record: WorkoutRecord, autoWeights: Bool = false) {
        guard let data = WorkoutPayloadBuilder.templateData(from: record, autoWeights: autoWeights) else { return nil }
        self.init(workoutData: data, startMinute: record.startMinute,
                  templateId: record.isCompleted ? nil : record.templateId)
    }

    /// Why `record` gives no seed.
    static func unavailable(_ record: WorkoutRecord) -> String {
        record.deload == .applied
            ? "This workout was lightened and isn’t in your library, so its full version is gone."
            : "This session has no recorded sets to repeat."
    }
}

struct WorkoutEditorSheet: View {
    private let context: WorkoutEditorContext
    /// Whether "Start Workout" may appear: the live workout opens over the root, so
    /// nothing but this sheet may be presented on it.
    private let offersStart: Bool
    @State private var draft: WorkoutDraft
    /// The template a new plan stays linked to.
    @State private var templateId: String?
    /// The days the workout repeats on; nil for once.
    @State private var rule: Recurrence?
    /// The series this edits: the template's own, or the one its plan is a day of.
    private let series: WorkoutTemplate?
    /// The `rule` and content the sheet opened with.
    private let openedRule: Recurrence?
    @State private var openedContent: NSDictionary?
    /// Whether the plan is lightened, and as it was when the sheet opened.
    @State private var deload = Deload.State.season
    private let openedDeload: Deload.State
    /// The season plan's recovery weeks.
    private let recovery: Set<Date>
    /// The draft as it opened, to tell whether there is something to lose.
    @State private var opened: Data?
    @State private var history = StrengthHistory()
    @State private var saving = false
    @State private var confirmsDiscard = false
    @State private var validationError: String?
    @State private var templateSave: [String]?
    @State private var picking: PickTarget?
    /// The stored plan to start live once the sheet is gone.
    @State private var starting: String?
    @FocusState private var focus: SetField?
    @Environment(\.dismiss) private var dismiss

    private enum PickTarget: Equatable {
        /// New exercises, at the end or into the superset with this id.
        case add(into: UUID?)
        case replace(UUID)
    }

    @MainActor
    init(context: WorkoutEditorContext, offersStart: Bool = true) {
        self.context = context
        self.offersStart = offersStart
        var draft = switch context {
        case .create(let seed, let date): WorkoutDraft(workoutData: seed.workoutData, date: date)
        case .edit(let record): WorkoutDraft(record: record)
        case .template(let template?): WorkoutDraft(workoutData: template.workoutData, date: .now)
        case .template(nil): WorkoutDraft(date: .now, sport: .strength)
        }
        if case .create(let seed, _) = context {
            draft.startMinute = seed.startMinute
            _templateId = State(initialValue: seed.templateId)
            if draft.sport == .strength, draft.steps.isEmpty { _picking = State(initialValue: .add(into: nil)) }
        }
        _draft = State(initialValue: draft)
        series = switch context {
        case .create: nil
        case .edit(let record): Recurrence.slot(ofPlan: record.id).flatMap { TrainingDataStore.shared.template(id: $0.template) }
        case .template(let template): template
        }
        openedDeload = if case .edit(let record) = context { record.deload } else { .season }
        _deload = State(initialValue: openedDeload)
        recovery = TrainingDataStore.shared.recoveryWeeks()
        openedRule = series?.recurrence
        _rule = State(initialValue: openedRule)
    }

    private var isTemplate: Bool {
        if case .template = context { return true }
        return false
    }

    private var title: String {
        switch context {
        case .create: return "New Workout"
        case .edit: return "Edit \(draft.sport.label) Workout"
        case .template(let template): return template == nil ? "New Template" : openedRule == nil ? "Edit Template" : "Edit Series"
        }
    }

    /// A strength session's date, exercises and values come first; what is rarely
    /// touched goes below them.
    private var isStrength: Bool { draft.sport == .strength }

    var body: some View {
        NavigationStack {
            EditorForm {
                if isStrength {
                    Section {
                        nameField
                        if !isTemplate { whenRow }
                    }
                    repeatSection
                    deloadSection
                    strengthSections
                    Section("Details") {
                        sportPicker
                        durationField
                        notesField
                    }
                } else {
                    basicsSection
                    repeatSection
                    deloadSection
                    stepsSection
                }
                if !isTemplate, deload != .applied {
                    Section {
                        Button("Save as Template", systemImage: "square.stack") {
                            templateSave = TrainingDataStore.shared.saveTemplate(draft.workoutData())
                        }
                    }
                }
            }
            .reorderContainer(for: StepDraft.self, in: StepPlace.self) { difference in
                focus = nil
                for id in difference.sources {
                    var target: UUID?
                    if case .before(let id) = difference.destination.position { target = id }
                    draft.steps.move(id, to: difference.destination.collectionID, before: target)
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .strengthFields($draft.steps, history: history, focus: $focus)
            .safeAreaBar(edge: .bottom) { if canStart { startButton } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Save") { Task { await save() } }
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmsDiscard = true } else { dismiss() } }
                        .confirmationDialog("Discard your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                            Button("Discard Changes", role: .destructive) { dismiss() }
                        }
                }
            }
            .exercisePicker(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                            options: pickerOptions, history: history, onPick: picked)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
        .interactiveDismissDisabled(hasChanges)
        .onAppear(perform: load)
        .onDisappear {
            if let plan = starting.flatMap(TrainingDataStore.shared.scheduledWorkout(id:)) { LiveStrengthController.shared.start(plan) }
        }
        .alert("Can't Save Workout", isPresented: Binding(get: { validationError != nil }, set: { if !$0 { validationError = nil } })) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(validationError ?? "")
        }
        .templateSaveAlert($templateSave)
    }

    private func load() {
        guard opened == nil else { return }
        history = TrainingDataStore.shared.strengthHistory()
        draft.steps.applyAutoWeights(history)
        opened = draft.fingerprint
        openedContent = draft.workoutData() as NSDictionary
    }

    private var hasChanges: Bool { opened != nil && (draft.fingerprint != opened || rule != openedRule || deload != openedDeload) }

    // MARK: Repeat

    /// Not for a plan that is the provider's to change.
    private var offersRepeat: Bool {
        if case .edit(let record) = context { record.canRepeat } else { true }
    }

    private var provider: String? {
        guard case .edit(let record) = context, record.isProvidersPlan else { return nil }
        return WriteTarget.allCases.first { $0.refKey == record.source }?.displayName
    }

    @ViewBuilder
    private var repeatSection: some View {
        if offersRepeat {
            RepeatSection(rule: $rule, saved: openedRule, day: draft.date, startMinute: isTemplate ? nil : draft.startMinute,
                          place: isTemplate ? .template : series == nil ? .plan : .series, provider: provider)
        }
    }

    /// The rule as it is saved: a new one starts on the plan's own day and time.
    private var savedRule: Recurrence? {
        guard var rule else { return nil }
        guard openedRule == nil else { return openedRule?.changed(to: rule, today: .now, doneToday: series.map { TrainingDataStore.shared.isSlotDone(of: $0.id) } ?? false) }
        if !isTemplate {
            rule.start = DateFormatter.ymd.string(from: draft.date)
            rule.startMinute = draft.startMinute
        }
        return rule
    }

    // MARK: Lighter week

    /// Not for a new series: its days follow the season plan one by one.
    private var offersDeload: Bool {
        guard Deload.covers(draft.sport.family), draft.date >= Calendar.current.startOfDay(for: .now) else { return false }
        return switch context {
        case .create: rule == nil
        case .edit(let record): record.source == "local" && !record.isCompleted
        case .template: false
        }
    }

    /// The library template a lightened plan comes back from.
    private var fullVersion: WorkoutTemplate? {
        if case .edit(let record) = context { record.fullVersion } else { nil }
    }

    private var getsLighter: Bool { Deload.isPending(deload, family: draft.sport.family, date: draft.date, recovery: recovery) }

    @ViewBuilder
    private var deloadSection: some View {
        if offersDeload {
            Section {
                Toggle("Lighter Week", isOn: Binding(get: { deload == .applied || getsLighter }, set: setDeload))
                    .disabled(deload == .applied && fullVersion == nil)
            } footer: {
                Text(deloadFooter)
            }
        }
    }

    private var deloadFooter: String {
        let isRecovery = recovery.contains(TrainingVolume.weekStart(of: draft.date))
        let summary = Deload.summary(draft.steps.map { $0.dict(swim: false) }, family: draft.sport.family)
        if deload == .applied {
            return fullVersion == nil
                ? "Already lighter: \(summary). The full version isn’t kept, so this can’t be turned off. You can still change the workout by hand."
                : "Already lighter: \(summary). Turn it off to bring back the version in your library."
        }
        guard getsLighter else {
            return isRecovery ? "This is a recovery week in your season plan. This workout stays as it is." : "Turn it on to make this workout lighter: \(summary)."
        }
        let when = PlanResolution.isDue(draft.date) ? "when you save"
            : "on \(PlanResolution.freezeDate(for: draft.date).formatted(.dateTime.day().month(.abbreviated)))"
        return "\(isRecovery ? "Recovery week in your season plan" : "Lighter week"): \(summary), set \(when). Enter the full workout here."
    }

    private func setDeload(_ isOn: Bool) {
        if deload == .applied, let full = fullVersion {
            let entered = draft
            draft = WorkoutDraft(workoutData: full.workoutData, date: entered.date)
            draft.name = entered.name
            draft.startMinute = entered.startMinute
            draft.notes = entered.notes
            draft.steps.applyAutoWeights(history)
        }
        deload = .season
        if getsLighter != isOn { deload = isOn ? .on : .off }
    }

    // MARK: Basics

    private var basicsSection: some View {
        Section("Workout") {
            nameField
            sportPicker
            if !isTemplate {
                DatePicker("Date", selection: $draft.date, displayedComponents: .date)
                LabeledContent("Time") {
                    HStack {
                        if draft.startMinute != nil {
                            Button("Clear") { draft.startMinute = nil }.buttonStyle(.borderless)
                        }
                        DatePicker("Time", selection: startTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .opacity(draft.startMinute == nil ? 0.5 : 1)
                    }
                }
            }
            durationField
            // Yoga, cardio and other can carry a distance (e.g. a hike logged as
            // "other"); strength, which has none, never gets here.
            numberField(draft.sport == .swimming ? "Distance (m)" : "Distance (km)", value: distance, format: .number)
            if draft.sport == .swimming {
                numberField("Pool length (m)", value: $draft.poolLength, format: .number, prompt: "50")
            }
            notesField
        }
    }

    private var nameField: some View {
        TextField("Name", text: $draft.name, prompt: Text(WorkoutNormalizer.defaultName(draft.workoutData())))
    }

    private var durationField: some View { numberField("Duration (min)", value: $draft.durationMinutes, format: .number) }

    private var notesField: some View { TextField("Notes", text: $draft.notes, axis: .vertical) }

    /// A plan's sport is fixed once it exists — the title names it.
    @ViewBuilder
    private var sportPicker: some View {
        switch context {
        case .create, .template(nil):
            Picker("Sport", selection: $draft.sport) {
                ForEach(EditorSport.allCases) { sport in
                    Label(sport.label, systemImage: sport.family.icon).tag(sport)
                }
            }
        case .edit, .template:
            EmptyView()
        }
    }

    /// The day, and the time if there is one, in one row.
    private var whenRow: some View {
        HStack {
            DatePicker("Date", selection: $draft.date, displayedComponents: .date).labelsHidden()
            Spacer()
            if draft.startMinute == nil {
                Button("Add Time") { draft.startMinute = min((MinuteOfDay.of(.now) / 15 + 1) * 15, 23 * 60 + 45) }
                    .buttonStyle(.borderless)
            } else {
                DatePicker("Time", selection: startTime, displayedComponents: .hourAndMinute).labelsHidden()
                Button("Remove Time", systemImage: "xmark.circle.fill") { draft.startMinute = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var startTime: Binding<Date> {
        Binding(get: { MinuteOfDay.date(draft.startMinute ?? 0, on: draft.date) },
                set: { draft.startMinute = MinuteOfDay.of($0) })
    }

    /// Distance is stored in meters; the field shows km for land sports, meters
    /// for swims (an exact ×1000, display-only).
    private var distance: Binding<Double?> {
        let isSwim = draft.sport == .swimming
        return Binding(
            get: { draft.distanceMeters.map { isSwim ? $0 : $0 / 1000 } },
            set: { draft.distanceMeters = $0.map { isSwim ? $0 : $0 * 1000 } }
        )
    }

    // MARK: Steps (endurance)

    private var stepsSection: some View {
        Section {
            ForEach($draft.steps) { $step in
                NavigationLink {
                    StepEditorView(step: $step, sport: draft.sport)
                } label: {
                    Text(step.summary(sport: draft.sport))
                        .lineLimit(2)
                }
                .reorderable(step.id, in: $draft.steps)
                // The Mac has no swipe-to-delete, so a right-click deletes. Never a delete
                // button inside the pushed detail view: it crashes AppKit's window layout.
                // Not on iOS: the menu takes the long press that lifts the row, and puts
                // Delete under the dragging finger.
                #if os(macOS)
                .contextMenu {
                    Button("Delete", role: .destructive) {
                        draft.steps.removeAll { $0.id == step.id }
                    }
                }
                #endif
            }
            .onDelete { draft.steps.remove(atOffsets: $0) }
            .movable { draft.steps.move(fromOffsets: $0, toOffset: $1) }
            addButtons {
                Button("Step", systemImage: "plus") { draft.steps.append(StepDraft()) }
                Button("Repeat block", systemImage: "plus") { draft.steps.append(StepDraft(isRepeat: true)) }
            }
        } header: {
            Text("Steps")
        } footer: {
            Text("Leave empty to auto-build a warm-up / main / cool-down structure from the duration or distance goal.")
        }
    }

    // MARK: Exercises (strength)

    @ViewBuilder
    private var strengthSections: some View {
        ForEach(draft.steps.groups) { group in
            Section {
                if case .superset(let id) = group.id, let superset = draft.steps.step(id: id) {
                    SupersetHeader(superset: superset, steps: $draft.steps, focus: $focus) { pick(.add(into: id)) }
                }
                ForEach(group.steps) { step in
                    StrengthRow(id: step.id, steps: $draft.steps, history: history, focus: $focus) { pick(.replace(step.id)) }
                }
                .reorderable(collectionID: group.id)
            }
        }
        Section {
            if draft.steps.isEmpty {
                ContentUnavailableView("No Exercises Yet", systemImage: SportFamily.strength.icon,
                                       description: Text("Pick exercises, or start from a workout you've done."))
            }
            Button("Add Exercises", systemImage: "plus") { pick(.add(into: nil)) }
        } footer: {
            if draft.steps.isEmpty {
                Text("Without exercises this is saved as a duration-only session.")
            } else if draft.steps.contains(where: { $0.autoLoad || $0.children.contains(where: \.autoLoad) }) {
                Text("Auto weights follow your last two sessions of an exercise and are set for good 4 days before the workout.")
            }
        }
    }

    // MARK: Picking

    /// Ends the keyboard session first: the picker's own field follows.
    private func pick(_ target: PickTarget) {
        focus = nil
        picking = target
    }

    private var pickerOptions: ExercisePickerOptions {
        switch picking {
        case .replace(let id):
            return .init(multiple: false, replacing: draft.steps.step(id: id)?.choice)
        case .add(let superset):
            return .init(superset: superset == nil, onStart: draft.steps.isEmpty ? { start(from: $0) } : nil)
        case nil:
            return .init()
        }
    }

    private func picked(_ choices: [ExerciseChoice], asSuperset: Bool) {
        switch picking {
        case .add(let superset):
            var added = choices.map { StepDraft.exercise($0, history: history) }
            if let superset {
                for i in added.indices { added[i].joinCircuit() }
                draft.steps.update(id: superset) { $0.children += added }
            } else {
                draft.steps += asSuperset ? [.superset(added)] : added
            }
        case .replace(let id):
            guard let choice = choices.first else { return }
            let isMember = draft.steps.superset(of: id) != nil
            draft.steps.update(id: id) {
                $0.choose(choice, history: history)
                if isMember { $0.joinCircuit() }
            }
        case nil:
            break
        }
    }

    /// Fill the empty draft from a workout done before or a template; what was entered here stays.
    private func start(from seed: PlanSeed) {
        let entered = draft
        draft = WorkoutDraft(workoutData: seed.workoutData, date: entered.date)
        draft.startMinute = entered.startMinute ?? seed.startMinute
        if !entered.name.isEmpty { draft.name = entered.name }
        if !entered.notes.isEmpty { draft.notes = entered.notes }
        draft.durationMinutes = entered.durationMinutes ?? draft.durationMinutes
        draft.steps.applyAutoWeights(history)
        templateId = seed.templateId
    }

    // MARK: Start

    private var canStart: Bool {
        guard offersStart, case .create = context else { return false }
        return isStrength && draft.steps.contains { $0.isExercise || $0.isRepeat } && focus == nil
            && Calendar.current.isDateInToday(draft.date) && LiveStrengthController.shared.session == nil
    }

    private var startButton: some View {
        Button { Task { await save(startingLive: true) } } label: {
            Label("Start Workout", systemImage: "play.fill")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.extraLarge)
        .disabled(saving)
        .padding(.horizontal)
    }

    // MARK: Save

    /// Local write first (source of truth); a failed target push is non-fatal —
    /// `reconcileWriteTarget` re-pushes, same contract as drag-to-reschedule.
    private func save(startingLive: Bool = false) async {
        focus = nil
        saving = true
        let day = Calendar.current.startOfDay(for: draft.date)
        var errors: [String] = []
        switch context {
        case .edit(let record):
            // Untouched content isn't written: a day of a series would count as changed on its own.
            let content = draft.workoutData()
            let isEdited = content as NSDictionary != openedContent
            if isEdited || deload != openedDeload,
               // A sync may have lightened the stored plan while the sheet was open.
               case .rejected(let rejected) = await DataSyncCoordinator.shared.updatePlan(
                   id: record.id, workoutData: isEdited || record.deload != openedDeload ? content : [:],
                   deload: deload == record.deload ? nil : deload) {
                errors = rejected
            } else {
                if day != Calendar.current.startOfDay(for: record.date) {
                    _ = await DataSyncCoordinator.shared.movePlan(id: record.id, to: day)
                }
                if draft.startMinute != record.startMinute {
                    _ = TrainingDataStore.shared.setScheduledStartMinute(id: record.id, minute: draft.startMinute)
                }
                if rule != openedRule {
                    if let series {
                        await DataSyncCoordinator.shared.setRecurrence(savedRule, of: series, keeping: rule == nil ? record.id : nil)
                    } else if let savedRule {
                        errors = await DataSyncCoordinator.shared.repeatPlan(id: record.id, rule: savedRule)
                    }
                }
            }
        case .create:
            if let savedRule {
                errors = await DataSyncCoordinator.shared.addSeries(workoutData: draft.workoutData(), rule: savedRule, templateId: templateId) { id in
                    if startingLive { starting = id }
                    dismiss()
                }
                if errors.isEmpty { return }
                break
            }
            let result = await DataSyncCoordinator.shared.addPlan(workoutData: draft.workoutData(), date: day,
                                                                  startMinute: draft.startMinute, templateId: templateId, deload: deload) { id in
                if startingLive { starting = id }
                dismiss()
            }
            guard case .rejected(let rejected) = result else { return }
            errors = rejected
        case .template(let template):
            let template = template ?? WorkoutTemplate()
            errors = await DataSyncCoordinator.shared.saveTemplate(draft.workoutData(), replacing: template)
            if errors.isEmpty, rule != openedRule {
                await DataSyncCoordinator.shared.setRecurrence(savedRule, of: template)
            }
        }
        guard errors.isEmpty else {
            validationError = errors.joined(separator: "\n")
            saving = false
            return
        }
        dismiss()
    }
}

/// A grouped form whose rows can be `reorderable`: on iOS only a `List` lifts them,
/// a `Form` doesn't.
private struct EditorForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(iOS)
        List(content: content).listStyle(.insetGrouped)
        #else
        Form(content: content).formStyle(.grouped)
        #endif
    }
}

extension Array where Element == StepDraft {
    /// The step with `id`, at the top level or inside a circuit.
    func step(id: UUID) -> StepDraft? {
        for step in self {
            if step.id == id { return step }
            if let child = step.children.step(id: id) { return child }
        }
        return nil
    }

    mutating func update(id: UUID, _ change: (inout StepDraft) -> Void) {
        for i in indices {
            if self[i].id == id { return change(&self[i]) }
            self[i].children.update(id: id, change)
        }
    }

    mutating func remove(id: UUID) {
        removeAll { $0.id == id }
        for i in indices { self[i].children.remove(id: id) }
    }
}

extension View {
    /// The outcome of a "Save as Template": saved, or the plausibility errors
    /// that rejected it.
    func templateSaveAlert(_ result: Binding<[String]?>) -> some View {
        alert(result.wrappedValue?.isEmpty == false ? "Can't Save Template" : "Saved to Library",
              isPresented: Binding(get: { result.wrappedValue != nil }, set: { if !$0 { result.wrappedValue = nil } })) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(result.wrappedValue.map { $0.isEmpty ? "Plan it from the calendar’s library." : $0.joined(separator: "\n") } ?? "")
        }
    }
}

// MARK: - Shared field helpers

/// An optional numeric form field, right-aligned like the ATP editor's.
/// `LabeledContent`, not a bare `TextField(label, …)`: macOS's `Form` splits
/// any labeled control into "label: value" automatically, but iOS/iPadOS
/// doesn't — there the title reads only as the field's own placeholder-ish
/// text, so once a value exists the leading label disappears. `LabeledContent`
/// renders the label consistently on both.
func numberField<F: ParseableFormatStyle>(_ label: String, value: Binding<F.FormatInput?>, format: F, prompt: String = "optional") -> some View where F.FormatOutput == String {
    LabeledContent(label) {
        TextField("", value: value, format: format, prompt: Text(prompt))
            .multilineTextAlignment(.trailing)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
    }
}

// A form row reorders the native way on each platform: on iOS a long press
// lifts it and the list makes room live (`movable`); macOS's grouped `Form` is
// not a `List`, so `onMove` never gets a drag there — the dragged row moves
// live into each row it passes instead (`reorderable`).

extension View {
    /// On the Mac: drag this row over the other rows of `items` to move it.
    @ViewBuilder
    func reorderable<Item: Identifiable>(_ id: UUID, in items: Binding<[Item]>) -> some View where Item.ID == UUID {
        #if os(macOS)
        onDrag {
            DraggedRow.id = id
            return NSItemProvider(object: id.uuidString as NSString)
        }
        .onDrop(of: [.text], delegate: RowReorder(target: id, items: items))
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Moves the dragged row into the slot of each row it enters, so the form
/// shows the new order while the drag is still on.
private struct RowReorder<Item: Identifiable>: DropDelegate where Item.ID == UUID {
    let target: UUID
    let items: Binding<[Item]>

    func dropEntered(info: DropInfo) {
        let list = items.wrappedValue
        guard let dragging = DraggedRow.id, dragging != target,
              let from = list.firstIndex(where: { $0.id == dragging }),
              let to = list.firstIndex(where: { $0.id == target }) else { return }
        withAnimation { items.wrappedValue.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        DraggedRow.id = nil
        return true
    }
}

/// The row being dragged — one drag at a time app-wide. A drop delegate reads
/// the payload only asynchronously, too late to move rows live.
@MainActor private enum DraggedRow {
    static var id: UUID?
}
#endif

extension DynamicViewContent {
    /// On iOS: long-press and drag to reorder in place.
    func movable(_ move: @escaping (IndexSet, Int) -> Void) -> some DynamicViewContent {
        #if os(iOS)
        onMove(perform: move)
        #else
        self
        #endif
    }
}

/// A form's add row: one borderless "+" button per kind, side by side.
func addButtons<Content: View>(@ViewBuilder _ buttons: () -> Content) -> some View {
    HStack(spacing: Theme.Spacing.l) {
        buttons()
    }
    .labelStyle(.titleAndIcon)
    .buttonStyle(.borderless)
}

/// A labelled "m:ss" field. `LabeledContent` for the same reason as `numberField`.
func mmssField(_ label: String, seconds: Binding<Double?>) -> some View {
    LabeledContent(label) {
        MMSSField(seconds: seconds, prompt: "m:ss")
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
    }
}

/// Optional seconds as "m:ss". It writes on every keystroke, so saving needs no leaving it
/// first, and shows its text as typed until it is left. Unparseable input clears the value.
struct MMSSField: View {
    @Binding var seconds: Double?
    let prompt: String
    var parse: (String) -> Double? = { MMSS.parse($0).map(Double.init) }

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt))
            .focused($isFocused)
            .onChange(of: seconds, initial: true) { if !isFocused { text = formatted } }
            .onChange(of: text) { if isFocused { seconds = parse(text) } }
            .onChange(of: isFocused) { text = formatted }
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
    }

    private var formatted: String { seconds.map { MMSS.format($0) } ?? "" }
}

extension StepDraft {
    /// One-line summary for list rows, e.g. "4× (Interval 400 m @ 1:45–1:55 /100m / Rest 30 s)".
    func summary(sport: EditorSport) -> String {
        if isRepeat {
            let inner = children.map { $0.summary(sport: sport) }.joined(separator: " / ")
            return "\(repeatCount)× (\(inner))"
        }
        var parts = [kind.label]
        switch end {
        case .distance: parts.append(PlannedWorkoutFormat.distance(distanceMeters))
        case .time, .fixedRest: parts.append(PlannedWorkoutFormat.duration(Double(durationSeconds)))
        case .lapButton: parts.append("lap button")
        }
        if let target = targetText(sport: sport) { parts.append("@ \(target)") }
        return parts.joined(separator: " ")
    }

    /// Formatted target range in the type's display unit (raw values are
    /// stored), or the share of the threshold.
    func targetText(sport: EditorSport) -> String? {
        if let targetPercent, targetType != .noTarget { return "\(targetPercent.formatted()) % \(targetType.label)" }
        switch targetType {
        case .noTarget: return nil
        case .power: return PlannedWorkoutFormat.range(targetLow, targetHigh, unit: "W")
        case .heartRate: return PlannedWorkoutFormat.range(targetLow, targetHigh, unit: "bpm")
        case .pace: return PlannedWorkoutFormat.paceRange(targetLow, targetHigh, swim: sport == .swimming)
        case .speed: return PlannedWorkoutFormat.speedRange(targetLow, targetHigh)
        case .cadence: return PlannedWorkoutFormat.range(targetLow, targetHigh, unit: sport.family == .bike ? "rpm" : "spm")
        }
    }
}

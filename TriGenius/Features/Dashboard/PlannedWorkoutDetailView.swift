import SwiftUI

// MARK: - Planned Workout Detail View
//
// Per-planned-workout detail, the scheduled counterpart to `TrainingDetailView`.
// Shows the *target* of a not-yet-completed session (duration, TSS, time of day,
// notes) rather than achieved metrics. Reached by tapping a planned workout in
// the dashboard Agenda or the calendar's day detail / week view.

struct PlannedWorkoutDetailView: View {
    let initialWorkout: WorkoutRecord
    /// Live record, re-fetched on data changes so coach edits to the structure /
    /// targets appear without re-opening the screen (the handed-in record can be
    /// a stale snapshot once a sync replaces it). Falls back to `initialWorkout`.
    @State private var live: WorkoutRecord?
    @State private var editor: WorkoutEditorContext?
    @State private var confirmDelete = false
    @State private var templateSave: [String]?
    /// Holds the display awake while the athlete works through a strength plan
    /// on Apple Watch (the phone is the only place the sets are listed).
    @State private var keepAwake = false
    @Environment(\.dismiss) private var dismiss

    init(workout: WorkoutRecord) {
        self.initialWorkout = workout
    }

    private var workout: WorkoutRecord { live ?? initialWorkout }

    private var family: SportFamily { workout.family }
    private var isEstimatedTSS: Bool { workout.isEstimatedTSS }
    private var targetTSS: Double { workout.resolvedTargetTSS }
    private var structure: PlannedWorkoutStructure? { workout.structure }
    /// A strength plan's exercise list — never through `structure`, which is
    /// endurance-shaped and nil for an exercise list (see `docs/store.md`).
    private var exerciseBlocks: [StrengthSets.Block] {
        StrengthSets.blocks(planned: WorkoutPayloadBuilder.parseSteps(workout.stepsJSON) ?? [])
    }
    /// When each exercise on auto weight was last done: after a long break the
    /// weight may be too heavy.
    private var autoWeightCaptions: [String: String] {
        let keys = StrengthProgression.autoKeys(WorkoutPayloadBuilder.parseSteps(workout.stepsJSON) ?? [], frozen: true)
        guard !keys.isEmpty else { return [:] }
        let sessions = TrainingDataStore.shared.recentSessions(keys: keys, count: 1, deloads: true)
        return Dictionary(uniqueKeysWithValues: keys.map { key in
            let last = sessions[key]?.first.map { "last done \($0.date.formatted(.dateTime.day().month()))" }
            return (key, "Auto weight · \(last ?? "not done in the last \(StrengthProgression.historyDays) days")")
        })
    }
    /// Planned distance, shown only for distance disciplines (run / swim). Prefixed
    /// with "~" unless the distance is exact (summed from distance-prescribed steps).
    private var distanceText: String? {
        guard family == .run || family == .swim,
              let distance = workout.plannedDistance, distance.meters > 0 else { return nil }
        let prefix = distance.source == .fixed ? "" : "~"
        return prefix + PlannedWorkoutFormat.distance(distance.meters)
    }
    /// Planned start time as "07:00", when a time-of-day was assigned.
    private var startTimeText: String? {
        workout.startMinute.map { MinuteOfDay.format($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header
                HeroMetricsRow(metrics: heroMetrics)
                deloadCard
                if let structure, !structure.steps.isEmpty {
                    PlannedStructureCard(structure: structure, accent: family.color)
                } else if !exerciseBlocks.isEmpty {
                    ExerciseSetsCard(blocks: exerciseBlocks, captions: autoWeightCaptions) { editor = .edit(workout) }
                }
                if WeekLayout.isFilled(planId: workout.id) {
                    Label("Added by TriGenius to fill a free day.", systemImage: "calendar.badge.plus")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if workout.hasAutomaticValues {
                    let setAt = PlanResolution.isDue(workout.date) ? "the next sync"
                        : PlanResolution.freezeDate(for: workout.date).formatted(date: .abbreviated, time: .omitted)
                    Label("Automatic weights and targets are estimates until \(setAt), when they are set from your latest sessions and thresholds and sent to \(AppSettings.storedWriteTarget().displayName).",
                          systemImage: "wand.and.stars")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if workout.isHeld {
                    Label("Sent to \(AppSettings.storedWriteTarget().displayName) on \(PlanResolution.freezeDate(for: workout.date).formatted(date: .abbreviated, time: .omitted)).",
                          systemImage: "repeat")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if family == .strength, AppSettings.storedWriteTarget() == .appleWatch {
                    appleWatchCard
                }
                if !workout.notes.isEmpty {
                    notesCard
                }
                if !detailRowList.isEmpty {
                    detailRows
                }
                PreviousRunsCard(workout: workout)
            }
            .padding()
        }
        .background(Color.appBackground)
        .navigationTitle(family.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if family == .strength, !workout.isCompleted, !exerciseBlocks.isEmpty {
                // The Mac draws the prominent glass on the toolbar's shared
                // background too, so there it goes; iOS needs the shared one.
                ToolbarItem(placement: .primaryAction) { startButton }
                    #if os(macOS)
                    .sharedBackgroundVisibility(.hidden)
                    #endif
            }
            if !workout.isReadOnly {
                ToolbarItem(placement: .primaryAction) {
                    Button() { editor = .edit(workout) } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                }
            }
            if workout.source != TrainingDataStore.raceSource {
                ToolbarItem {
                    Menu {
                        if workout.deload != .applied {
                            Button("Save as Template", systemImage: "square.stack") {
                                templateSave = TrainingDataStore.shared.saveTemplate(WorkoutPayloadBuilder.workoutData(from: workout))
                            }
                        }
                        if !workout.isReadOnly {
                            SeriesMenuItems(record: workout) { editor = $0 }
                            if workout.series != nil {
                                DeletePlanItems(record: workout) { dismiss() }
                            } else {
                                Button(role: .destructive) { confirmDelete = true } label: {
                                    Label("Delete workout", systemImage: "trash")
                                }
                            }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(item: $editor) { WorkoutEditorSheet(context: $0) }
        .templateSaveAlert($templateSave)
        .alert("Delete this planned workout?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                Task {
                    await DataSyncCoordinator.shared.deletePlan(id: workout.id)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        #if os(iOS)
        .onChange(of: keepAwake) {
            UIApplication.shared.isIdleTimerDisabled = keepAwake || LiveStrengthController.shared.session != nil
        }
        .onDisappear {
            if keepAwake { UIApplication.shared.isIdleTimerDisabled = LiveStrengthController.shared.session != nil }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in
            // Keep the last known record if the workout was deleted out from under us.
            if let fresh = TrainingDataStore.shared.scheduledWorkout(id: initialWorkout.id) {
                live = fresh
            }
        }
    }

    // MARK: Lighter week

    /// Why the session is, or will be, lighter (`Deload`); a tap leads to the switch.
    @ViewBuilder
    private var deloadCard: some View {
        let recovery = TrainingDataStore.shared.recoveryWeeks()
        let pending = workout.awaitsDeload(recovery)
        if pending || workout.deload == .applied {
            let summary = Deload.summary(WorkoutPayloadBuilder.parseSteps(workout.stepsJSON) ?? [], family: family)
            let target = AppSettings.storedWriteTarget()
            let sentTo = workout.externalId(for: target) == nil ? nil : target.displayName
            let counted = workout.expected(recovery, thresholds: TrainingDataStore.shared.latestSnapshot()).plannedLoad.label(planned: true)
            Button { editor = .edit(workout) } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "arrow.down.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.Palette.recovery)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recovery.contains(TrainingVolume.weekStart(of: workout.date)) ? "Recovery week" : "Lighter week")
                            .font(.subheadline.weight(.semibold))
                        Text(pending ? "\(Deload.when(workout.date, sentTo: sentTo)): \(summary)" : summary.prefix(1).uppercased() + summary.dropFirst())
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if pending, let counted {
                            Text("Your week and form forecast already count the lighter \(counted).")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if !workout.isCompleted { Chevron() }
                }
                .contentCard()
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(workout.isCompleted)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.name).font(.title2.bold())
                HStack(spacing: 4) {
                    Text("Planned")
                    Text("·")
                    Text(workout.date, style: .date)
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            // A strength session's intensity category ("Endurance", "Threshold") names
            // an aerobic zone that says nothing about lifting.
            if family != .strength, let intensity = workout.intensity {
                intensityBadge(intensity)
            }
        }
    }

    private func intensityBadge(_ category: IntensityCategory) -> some View {
        Text(category.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, Theme.Spacing.s)
            .padding(.vertical, 4)
            .background(category.color.opacity(0.18), in: Capsule())
            .foregroundStyle(category.color)
    }

    // MARK: Hero metrics — the planned duration + TSS target

    private var heroMetrics: [HeroMetric] {
        var metrics: [HeroMetric] = []
        // The exercise count is a real, computed number — the hero row of a
        // strength plan, whose steps carry no extent to estimate from.
        let exercises = workout.plannedExerciseCount
        if exercises > 0 {
            metrics.append(HeroMetric(value: "\(exercises)", label: exercises == 1 ? "Exercise" : "Exercises"))
        }
        // `plannedDurationMinutes` prefers the structure estimate, so mixed
        // time+distance sessions count the distance steps too. "~" only when the
        // session carries no explicit duration target (distance-prescribed).
        let planned = workout.plannedDurationMinutes
        if planned > 0 {
            let prefix = workout.targetDurationMinutes > 0 ? "" : "~"
            metrics.append(HeroMetric(value: prefix + durationHM(planned), label: "Duration"))
        }
        if let distanceText {
            metrics.append(HeroMetric(value: distanceText, label: "Distance"))
        }
        // Where the planned TSS came from: a structured session is estimated from
        // its steps' intensity, otherwise from duration × typical intensity (`PlannedTSS`).
        let points = workout.plannedLoad.strengthPoints
        if points > 0 {
            metrics.append(HeroMetric(value: "\(Int(points.rounded()))", label: "Points",
                                      note: "\(Int(StrengthPoints.perHardSet)) points per planned hard set; warm-ups and stretches don't count"))
        } else if targetTSS > 0 {
            let basis = workout.raceLoad != nil
                ? "expected from the race's distances, goal times and effort"
                : isEstimatedTSS
                ? "estimated from duration × typical intensity"
                : "computed from the planned structure & intensity targets"
            metrics.append(HeroMetric(value: "\(isEstimatedTSS ? "~" : "")\(Int(targetTSS.rounded()))", label: "TSS target",
                                      note: "TSS target \(basis)" + (workout.family == .strength
                                          ? ". Without planned sets it counts in the strength part of your Fitness." : "")))
        }
        if metrics.isEmpty {
            metrics.append(HeroMetric(value: "—", label: "No target set"))
        }
        return metrics
    }

    // MARK: Live workout (strength)
    //
    // One live session at a time: while one runs, this opens it rather than
    // starting another.

    private var startButton: some View {
        let running = LiveStrengthController.shared.session
        let title = running == nil ? "Start workout" : running?.planId == workout.id ? "Resume workout" : "Resume running workout"
        return Button { LiveStrengthController.shared.start(workout) } label: {
            Label(title, systemImage: "play.fill")
        }
        .buttonStyle(.glassProminent)
    }

    // MARK: Detail rows

    // Sport and date are already in the title and header and aren't repeated
    // here.
    private var detailRowList: [DetailRow] {
        var rows: [DetailRow] = []
        if family == .swim, let pool = workout.poolLengthMeters, pool > 0 {
            rows.append(.init(label: "Pool", value: PlannedWorkoutFormat.distance(pool), icon: "ruler"))
        }
        if let startTimeText {
            rows.append(.init(label: "Start time", value: startTimeText, icon: "clock"))
        } else if let segment = workout.startMinute.flatMap({ TimeOfDaySegment.containing(minute: $0) }) {
            rows.append(.init(label: "Time of day", value: segment.label, icon: "clock"))
        }
        if let leg = workout.raceLoad?.first(where: { $0.bikeSpeed != nil }), let speed = leg.bikeSpeed {
            rows.append(.init(label: "Bike speed",
                              value: "~\(leg.kilometersPerHour.formatted(.number.precision(.fractionLength(1)))) km/h, \(speed.label)",
                              icon: "bicycle"))
        }
        if let recurrence = workout.recurrenceLabel {
            rows.append(.init(label: "Repeats", value: recurrence, icon: "repeat"))
        }
        if let context = weeklyContext {
            let percent = Int((context.loadShare * 100).rounded())
            rows.append(.init(label: "This week",
                              value: "Session \(context.index) of \(context.count) · \(percent)% load",
                              icon: "calendar.badge.clock"))
        }
        return rows
    }

    /// Where this session sits in its planned week: its order among the week's
    /// sessions and its share of the week's planned load. Nil for a lone session,
    /// where the context adds nothing.
    private var weeklyContext: (index: Int, count: Int, loadShare: Double)? {
        let cal = Calendar.current
        let weekStart = TrainingVolume.weekStart(of: workout.date)
        guard let weekEnd = cal.date(byAdding: .day, value: 6, to: weekStart) else { return nil }
        let store = TrainingDataStore.shared
        let week = store.asExpected(store.scheduledWorkouts(from: weekStart, to: weekEnd))
        guard week.count > 1 else { return nil }
        let ordered = week.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        guard let idx = ordered.firstIndex(where: { $0.id == workout.id }) else { return nil }
        let total = week.reduce(0.0) { $0 + $1.plannedLoad.total }
        let share = total > 0 ? ordered[idx].plannedLoad.total / total : 0
        return (idx + 1, week.count, share)
    }

    private var detailRows: some View {
        DetailRows(rows: detailRowList).cardSurface()
    }

    // MARK: Apple Watch (strength)
    //
    // WorkoutKit carries no sets, reps or weights, so the watch only records the
    // session and the athlete reads the plan here. "Keep plan on screen" holds
    // the display awake for exactly that; it logs nothing.

    private var appleWatchCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Start a Strength workout on the watch. It can't show sets or weights, so read the plan from here.")
                .font(.subheadline).foregroundStyle(.secondary)
            Toggle("Keep plan on screen", isOn: $keepAwake)
                .font(.subheadline)
        }
        .cardTitle("Apple Watch", systemImage: "applewatch")
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    // MARK: Notes

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(workout.notes)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .cardTitle("Notes", systemImage: "text.alignleft")
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

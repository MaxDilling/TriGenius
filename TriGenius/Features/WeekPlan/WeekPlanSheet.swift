import SwiftUI

// MARK: - Week plan sheet: sessions for the free days, to accept
//
// Opening it is the athlete's request to plan, so it asks the coach right away. The free
// days with sport and load are the app's own and stand there at once; the coach's sessions
// fill them in. Every one is selected, a tap takes it out, one button adds the rest.
// Nothing is written before that.

struct WeekPlanSheet: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case planning
        case proposed([WeekPlanner.Proposal])
        case failed(WeekPlanner.Failure)
    }

    @State private var layout: WeekLayout?
    @State private var phase = Phase.planning
    @State private var left: Set<Date> = []
    @State private var isAdding = false
    /// Counts up to ask again.
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.appBackground)
                .navigationTitle("Free Days")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }.disabled(isAdding)
                    }
                }
        }
        .interactiveDismissDisabled(isAdding)
        .task(id: attempt) { await plan() }
        .sensoryFeedback(.selection, trigger: left)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    @ViewBuilder private var content: some View {
        if let layout {
            if case .failed(let failure) = phase {
                ContentUnavailableView {
                    Label("Your Free Days Stay Empty", systemImage: "calendar")
                } description: {
                    Text(failure.localizedDescription)
                } actions: {
                    if case .notSetUp = failure {} else {
                        Button("Try Again") { attempt += 1 }.buttonStyle(.glass)
                    }
                }
            } else if layout.slots.isEmpty {
                ContentUnavailableView("Nothing to Plan", systemImage: "calendar",
                                       description: Text(["Your next 7 days already hold what the week needs.", closedDays(layout)]
                                           .compactMap { $0 }.joined(separator: " ")))
            } else {
                list(layout)
            }
        } else {
            ProgressView()
        }
    }

    private var proposals: [WeekPlanner.Proposal]? {
        if case .proposed(let proposals) = phase { proposals } else { nil }
    }

    private var chosen: [WeekPlanner.Proposal] { (proposals ?? []).filter { !left.contains($0.date) } }

    // MARK: List

    private func list(_ layout: WeekLayout) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(spacing: 0) {
                    if let proposals {
                        ForEach(proposals) { proposal in
                            if proposal.date != proposals.first?.date { divider }
                            row(proposal)
                        }
                    } else {
                        ForEach(layout.slots) { slot in
                            if slot.date != layout.slots.first?.date { divider }
                            WeekPlanRow(date: slot.date, family: slot.family, title: slot.title, summary: slot.summary, reason: nil)
                        }
                    }
                }
                .contentCard(padding: 0)

                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    if let proposals, proposals.count < layout.slots.count {
                        Text("The coach had no fitting session for \(names(layout.slots.map(\.date).filter { date in !proposals.contains { $0.date == date } })).")
                    }
                    if let closed = closedDays(layout) { Text(closed) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Spacing.l)
            }
            .padding(Theme.Spacing.l)
        }
        .safeAreaBar(edge: .bottom) { addButton }
        .animation(.snappy, value: proposals?.count)
    }

    private var divider: some View {
        Divider().padding(.leading, WorkoutRow.dividerInset).padding(.trailing, Theme.Spacing.m)
    }

    private func row(_ proposal: WeekPlanner.Proposal) -> some View {
        let isChosen = !left.contains(proposal.date)
        return Button {
            left.formSymmetricDifference([proposal.date])
        } label: {
            WeekPlanRow(date: proposal.date, family: proposal.family, title: proposal.name,
                        summary: proposal.summary, reason: proposal.reason, isChosen: isChosen)
        }
        .buttonStyle(.plain)
        .disabled(isAdding)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var addButton: some View {
        Button {
            isAdding = true
            Task {
                await WeekPlanner.shared.accept(chosen)
                dismiss()
            }
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                if proposals == nil || isAdding { ProgressView().controlSize(.small) }
                Text(buttonTitle)
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(chosen.isEmpty || isAdding)
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
    }

    private var buttonTitle: String {
        if isAdding { return "Adding…" }
        guard proposals != nil else { return "Your coach is choosing sessions…" }
        return chosen.count == 1 ? "Add 1 Session" : "Add \(chosen.count) Sessions"
    }

    // MARK: Wording

    private func names(_ days: [Date]) -> String {
        days.map { Calendar.current.isDateInToday($0) ? "today" : $0.formatted(.dateTime.weekday(.wide)) }.formatted(.list(type: .and))
    }

    /// Why the days without a session have none, where the reason isn't in plain sight.
    private func closedDays(_ layout: WeekLayout) -> String? {
        /// `names` at the start of a sentence.
        func opening(_ days: [Date]) -> String { names(days).prefix(1).uppercased() + names(days).dropFirst() }
        func days(_ state: WeekLayout.Day) -> [Date] { layout.days.filter { $0.state == state }.map(\.date) }
        let calendar = days(.calendar), rest = days(.restDay)
        let parts = [
            rest.isEmpty ? nil : "\(opening(rest)) is your rest day.",
            calendar.isEmpty ? nil : "\(opening(calendar)) \(calendar.count == 1 ? "has" : "have") an all-day event in your calendar.",
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: Planning

    private func plan() async {
        phase = .planning
        left = []
        // The sheet is up before the system may ask for the calendar.
        await CalendarService.shared.requestAccess()
        let pmc = PMCEngine.current()
        let atpPlan = ATPEngine.current(pmc: pmc)
        let layout = WeekPlanner.layout(weeklyStructure: CoachMemory().weeklyStructure, atpPlan: atpPlan,
                                        tissue: TissueCardModel.Input.live(atpPlan: atpPlan).input, form: pmc.snapshot?.tsb)
        self.layout = layout
        guard !layout.slots.isEmpty else { return }
        do {
            phase = .proposed(try await WeekPlanner.shared.propose(for: layout, settings: settings))
        } catch let failure as WeekPlanner.Failure {
            phase = .failed(failure)
        } catch {
            // Cancelled: the sheet is gone.
        }
    }
}

// MARK: - Row

/// One day of the sheet: the app's slot while the coach is choosing, then its session.
private struct WeekPlanRow: View {
    let date: Date
    let family: SportFamily
    let title: String
    let summary: String
    /// nil while the coach is choosing.
    let reason: String?
    var isChosen: Bool?

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            WorkoutRow.DateColumn(date: date)
            WorkoutRow.SportBadge(family: family)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(isChosen == false ? .secondary : .primary)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
                if let reason, !reason.isEmpty {
                    Text(reason).font(.subheadline).foregroundStyle(isChosen == false ? .secondary : .primary)
                        .padding(.top, 2)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let isChosen {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.appTertiaryLabel))
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .padding(.vertical, Theme.Spacing.m)
        .padding(.horizontal, Theme.Spacing.l)
        .contentShape(.rect)
    }
}

private extension WeekLayout.Slot {
    var title: String {
        switch kind {
        case .easy: "Easy \(family.displayName.lowercased())"
        case .long: "Long \(family.displayName.lowercased())"
        case .quality: "Hard \(family.displayName.lowercased())"
        case .strength: "Strength"
        }
    }

    var summary: String {
        let duration = "~\(durationHM(Double(minutes)))"
        return tss > 0 ? "\(duration)  •  ~\(Int(tss)) TSS" : duration
    }
}

extension WeekPlanner.Proposal {
    /// "0:40h  •  ~45 TSS  •  4×8'", as a planned workout's rows read.
    var summary: String {
        let steps = workoutData["steps"] as? [[String: Any]] ?? []
        guard family != .strength else {
            let exercises = StrengthSets.exerciseCount(steps)
            return [exercises > 0 ? "\(exercises) exercise\(exercises == 1 ? "" : "s")" : nil,
                    Coerce.double(workoutData["duration_minutes"]).map(durationHM)].compactMap { $0 }.joined(separator: "  •  ")
        }
        let structure = PlannedWorkoutStructure.make(stepsJSON: WorkoutPayloadBuilder.stepsJSON(steps), family: family,
                                                     thresholds: TrainingDataStore.shared.latestSnapshot())
        return [structure?.estimatedDurationMinutes.map(durationHM),
                tss > 0 ? "\(structure?.hasIntensityTargets == true ? "" : "~")\(Int(tss)) TSS" : nil,
                structure?.compactHint].compactMap { $0 }.joined(separator: "  •  ")
    }
}

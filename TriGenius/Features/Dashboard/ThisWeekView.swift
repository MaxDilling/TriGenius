import SwiftUI

// MARK: - The week's page
//
// Behind the This Week card: what the week still takes to count, the rings with their
// figures, the seven days, and the weeks before. The tone never scolds: a week that didn't
// work out is an empty circle, never a sentence.

struct ThisWeekView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var memory: CoachMemory
    @State private var content: Content?
    private var wide = WideLayout()

    private struct Day: Identifiable {
        let date: Date
        let entries: [ThisWeek.Entry]
        var id: Date { date }
    }

    private struct Content {
        let week: WeekTargets
        let streak: PlanStreak
        let days: [Day]
        let missed: [Date: [ThisWeek.Session]]
    }

    var body: some View {
        ScrollView {
            if let content {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    readout(content.streak)
                    if wide.isWide {
                        HStack(alignment: .top, spacing: Theme.Spacing.l) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                                rings(content.week)
                                pastWeeks(content)
                            }
                            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                                days(content.days)
                                about(content.streak)
                            }
                        }
                    } else {
                        rings(content.week)
                        days(content.days)
                        pastWeeks(content)
                        about(content.streak)
                    }
                }
                .padding(Theme.Spacing.l)
            }
        }
        .background(Color.appBackground)
        .navigationTitle(DashboardSection.thisWeek.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in load() }
    }

    private func load() {
        let perf = Perf.begin("ThisWeekView.load"); defer { Perf.end(perf) }
        let store = TrainingDataStore.shared, plan = ATPEngine.current()
        let week = WeeklyTargets.thisWeek(weeklyStructure: memory.weeklyStructure, atpPlan: plan,
                                          creditFactor: settings.crossTrainingCreditFactor)
        let entries = Dictionary(grouping: store.weekSessions(of: .now)) { Calendar.current.startOfDay(for: $0.item.start) }
        content = Content(
            week: week,
            streak: store.planStreak(atpPlan: plan, isSynced: DataSyncCoordinator.shared.isLastWeekSynced(settings.readSources)),
            days: (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: week.weekStart) }
                .map { Day(date: $0, entries: entries[$0] ?? []) },
            missed: store.missedSessions())
    }

    // MARK: Readout

    @ViewBuilder private func readout(_ streak: PlanStreak) -> some View {
        if let week = streak.current {
            HStack(spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                        Text(Int(week.done.rounded()), format: .number).font(.largeTitle.bold())
                        Text(week.goal > 0 && !week.isBreak ? "of \(Int(week.goal.rounded())) \(streak.unit)" : streak.unit)
                            .font(.headline).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    Text(state(week, unit: streak.unit)).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if settings.gamification {
                    HStack(spacing: Theme.Spacing.s) {
                        StreakCount(streak: streak)
                        StreakMascot(mood: streak.mood(), width: 76, facesLeft: true)
                    }
                }
            }
        }
    }

    private func state(_ week: PlanStreak.Week, unit: String) -> String {
        switch week.state {
        case .kept: "This week counts."
        case .paused: week.isBreak ? "This week is a break." : "No goal this week."
        case .open, .missed: "Counts from \(Int(week.needed.rounded(.up))) \(unit), \(Int(week.missing.rounded(.up))) to go."
        }
    }

    @ViewBuilder private func rings(_ week: WeekTargets) -> some View {
        if !week.visibleFamilies.isEmpty { WeeklyTargetCard(week: week) }
    }

    // MARK: Days

    private func days(_ days: [Day]) -> some View {
        VStack(spacing: 0) {
            ForEach(days) { day in
                if day.date != days.first?.date { WorkoutRow.Separator() }
                if day.entries.isEmpty {
                    HStack(spacing: Theme.Spacing.m) {
                        WorkoutRow.DateColumn(date: day.date)
                        Text("No session").font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Theme.Spacing.s)
                    .padding(.horizontal, Theme.Spacing.l)
                }
                ForEach(day.entries) { entry in
                    if entry.id != day.entries.first?.id { WorkoutRow.Separator() }
                    row(entry, on: day.date)
                }
            }
        }
        .contentCard(padding: 0)
    }

    private func row(_ entry: ThisWeek.Entry, on date: Date) -> some View {
        let item = entry.item, isDone = entry.state == .done
        return NavigationLink { WorkoutDetailDestination(id: entry.id) } label: {
            WorkoutRow(date: date, family: item.family, title: item.name,
                       summary: entry.state == .missed ? "Missed · \(item.summary)" : item.summary, checkmark: isDone,
                       isFilled: isDone, isLighter: item.plan?.isLighter == true, repeats: item.plan?.repeats == true)
        }
        .buttonStyle(.plain)
    }

    // MARK: Past weeks

    @ViewBuilder private func pastWeeks(_ content: Content) -> some View {
        // A week without a goal has nothing to tell.
        let weeks = content.streak.weeks.dropLast().reversed().filter { $0.goal > 0 || $0.isBreak }
        if !weeks.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                SectionHeading("Past weeks")
                LazyVStack(spacing: 0) {
                    ForEach(weeks) { week in
                        if week != weeks.first { Divider().padding(.leading, 60) }
                        row(week, unit: content.streak.unit, missed: content.missed[week.start] ?? [])
                    }
                }
                .contentCard(padding: 0)
            }
        }
    }

    private func row(_ week: PlanStreak.Week, unit: String, missed: [ThisWeek.Session]) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            WeekMark(week: week)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(Self.range(week.start)).font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    Text(week.isBreak ? "Break" : "\(Int(week.done.rounded())) of \(Int(week.goal.rounded())) \(unit)")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                if !missed.isEmpty, !week.isBreak {
                    Text("Missed: " + missed.map { "\($0.name) \($0.date.formatted(.dateTime.weekday(.abbreviated)))" }.joined(separator: ", "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
    }

    private static func range(_ start: Date) -> String {
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        let days = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        let isThisYear = Calendar.current.isDate(end, equalTo: .now, toGranularity: .year)
        return (start..<end).formatted(isThisYear ? days : days.year())
    }

    // MARK: About

    private func about(_ streak: PlanStreak) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("When a week counts")
            Text("""
                From 80 % of its goal. All your training adds up, whatever the sport\(streak.hasStrength ? ": a TSS is a point, a hard set of strength is three" : ""). A longer ride makes up for a missed run.

                The goal is your season plan's for the week, or comes from your weekly hours when there is no plan. Planning more than that raises it, and a recovery week has a smaller one. Weeks before your season plan are measured by the weekly hours you have set now.

                A week pinned to 0 in the season plan, for an illness or a holiday, is a break. Suggestions from Garmin Coach don't raise the goal, because they change every day.
                """)
                .font(.subheadline).foregroundStyle(.secondary)
                .contentCard()
        }
    }
}

/// A full circle for a week that counts, one filling up for a week still waiting for its sync.
private struct WeekMark: View {
    let week: PlanStreak.Week

    var body: some View {
        ZStack {
            switch week.state {
            case .kept:
                Circle().fill(Theme.Palette.success)
                Image(systemName: "checkmark").foregroundStyle(.white)
            case .open:
                ring
                Circle().inset(by: 1.5)
                    .trim(from: 0, to: week.needed > 0 ? min(week.done / week.needed, 1) : 0)
                    .stroke(Theme.Palette.success, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            case .missed:
                ring
            case .paused:
                Image(systemName: "pause.fill").foregroundStyle(.secondary)
            }
        }
        .font(.footnote.weight(.bold))
        .frame(width: 28, height: 28)
    }

    private var ring: some View { Circle().strokeBorder(Color.appTertiaryBackground, lineWidth: 3) }
}

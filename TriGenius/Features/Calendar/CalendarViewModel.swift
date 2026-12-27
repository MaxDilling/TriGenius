import Foundation

// MARK: - Calendar ViewModel
//
// A Week and a Month view of the athlete's days, each showing
// planned workouts, completed activities and real-world commitments (EventKit), plus
// a per-day time-of-day availability indicator so it's obvious where there is still
// time to train, and a List of every workout, searchable and filterable. Reads the
// local `TrainingDataStore` + `CalendarService`; moves, copies and pastes go through
// `DataSyncCoordinator`'s shared plan CRUD.
//
// Layout mirrors Apple Calendar: the month is a horizontally paged grid; the week is
// a continuously-scrollable multi-day time grid. Both render from a bounded-but-large
// list of days/months (≈1 year / ±2 years) so scrolling feels endless without an
// unbounded view tree; the loaded *data* window slides as the grid scrolls.

enum CalendarMode: String { case week, month, list }

@MainActor
@Observable
final class CalendarViewModel {
    private(set) var mode: CalendarMode {
        didSet { if mode != oldValue { load() } }
    }

    /// Month the month view's header shows (updated as the continuous grid scrolls).
    private(set) var visibleMonth: Date
    /// Week-start the month grid should scroll to (set on drill-out / Today).
    private(set) var monthFocusWeek: Date
    /// Bumped whenever the month grid should programmatically scroll to `monthFocusWeek`.
    private(set) var monthScrollTick = 0
    /// The day the week grid should scroll to (set when drilling in from the month).
    private(set) var weekFocusDay: Date
    /// Bumped whenever the week grid should programmatically scroll to `weekFocusDay`.
    /// A separate trigger (vs. observing `weekFocusDay`) so "Today" still scrolls even
    /// when the focus day is unchanged (e.g. already today after manual scrolling).
    private(set) var weekScrollTick = 0
    /// Leftmost day currently visible in the week grid — drives the title + date
    /// strip. Updated by the grid as it scrolls.
    var firstVisibleDay: Date

    /// Every workout, done or planned, newest first; nil until the list is first shown.
    private(set) var listItems: [ActivityListItem]?
    var listFilter = ActivityFilter.all
    var listQuery = ""
    /// Bumped whenever the list should scroll back to today.
    private(set) var listScrollTick = 0
    /// Month of the list's weeks on screen, which the header shows.
    var listMonth: Date
    private var loadedList: (revision: Int, day: Date)?

    /// Bounded continuous day list backing the week grid (≈ today ± 6 months).
    let weekGridDays: [Date]
    /// Bounded continuous week-start list backing the month grid (≈ today ± 1.5 years).
    let monthScrollWeeks: [Date]

    /// Planned workouts keyed by start-of-day.
    private(set) var plannedByDay: [Date: [WorkoutRecord]] = [:]
    /// The season plan's recovery weeks, whose plans get lighter.
    private var recoveryWeeks: Set<Date> = []
    /// Completed activities keyed by start-of-day.
    private(set) var completedByDay: [Date: [WorkoutRecord]] = [:]
    /// Calendar busy windows keyed by start-of-day.
    private(set) var busyByDay: [Date: DayAvailability] = [:]
    /// Per-segment availability keyed by start-of-day.
    private(set) var segmentsByDay: [Date: [TimeOfDaySegment: SegmentState]] = [:]
    /// Busiest all-day stack (workouts + all-day events) across the loaded window.
    /// Drives a *stable* week-grid all-day band height: recomputed only on load, so
    /// scrolling never resizes the header and re-lays-out the grid. See `WeekTimeGridView`.
    private(set) var loadedMaxAllDayCount: Int = 0
    /// The day range currently loaded into the dictionaries above.
    private var loadedRange: ClosedRange<Date>?
    private var calendarLoad: Task<Void, Never>?

    /// True when calendar access hasn't been granted, so the UI can offer to ask.
    private(set) var needsCalendarAccess: Bool = false

    private static let modeKey = "calendar.mode"
    /// The calendar view the list was opened from, which leaving it returns to.
    private static let gridModeKey = "calendar.grid_mode"
    private let cal = TrainingVolume.weekCalendar()

    init(today: Date = Date()) {
        let day = Calendar.current.startOfDay(for: today)
        let c = Calendar.current
        let weekStartOfDay = TrainingVolume.weekStart(of: day)
        self.visibleMonth = CalendarViewModel.monthStart(of: day)
        self.monthFocusWeek = weekStartOfDay
        self.weekFocusDay = day
        self.firstVisibleDay = day
        self.listMonth = day

        // Bounded-but-large backing ranges so scrolling feels continuous.
        self.weekGridDays = (-182...182).compactMap { c.date(byAdding: .day, value: $0, to: weekStartOfDay) }
        self.monthScrollWeeks = (-78...78).compactMap { c.date(byAdding: .weekOfYear, value: $0, to: weekStartOfDay) }

        let stored = UserDefaults.standard.string(forKey: Self.modeKey)
        self.mode = stored.flatMap(CalendarMode.init(rawValue:)) ?? .week
    }

    // MARK: - Titles & headers

    /// Name of the month on screen.
    var monthLabel: String {
        let day = switch mode {
        case .week: firstVisibleDay
        case .month: visibleMonth
        case .list: listMonth
        }
        return day.formatted(.dateTime.month(.wide))
    }

    /// Monday-first weekday symbols for the month header row.
    var weekdaySymbols: [String] {
        let symbols = cal.shortStandaloneWeekdaySymbols // [Sun, Mon, …]
        return Array(symbols[1...] + symbols[0...0])     // → [Mon, …, Sun]
    }

    /// ISO week number for a day (used by the week grid's gutter, e.g. "W27").
    func weekNumber(for day: Date) -> Int {
        cal.component(.weekOfYear, from: day)
    }

    // MARK: - Per-day accessors

    func planned(on day: Date) -> [WorkoutRecord] {
        plannedByDay[cal.startOfDay(for: day)] ?? []
    }

    func completed(on day: Date) -> [WorkoutRecord] {
        completedByDay[cal.startOfDay(for: day)] ?? []
    }

    /// Timed (non-all-day) calendar commitments — positioned inside the hour grid.
    func busyWindows(on day: Date) -> [BusyWindow] {
        (busyByDay[cal.startOfDay(for: day)]?.windows ?? []).filter { !$0.isAllDay }
    }

    /// All-day calendar commitments — shown in the all-day band with workouts.
    func allDayWindows(on day: Date) -> [BusyWindow] {
        (busyByDay[cal.startOfDay(for: day)]?.windows ?? []).filter { $0.isAllDay }
    }

    func segments(on day: Date) -> [TimeOfDaySegment: SegmentState] {
        segmentsByDay[cal.startOfDay(for: day)] ?? [:]
    }

    // MARK: - Navigation

    /// The athlete's choice, which the screen reopens with.
    private func choose(_ mode: CalendarMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
        if mode != .list { UserDefaults.standard.set(mode.rawValue, forKey: Self.gridModeKey) }
        self.mode = mode
    }

    /// Between the list and the calendar, which comes back as it was left.
    func toggleList() {
        guard mode == .list else { return choose(.list) }
        if UserDefaults.standard.string(forKey: Self.gridModeKey) == CalendarMode.month.rawValue {
            monthFocusWeek = TrainingVolume.weekStart(of: visibleMonthDay)
            choose(.month)
        } else {
            focusWeek(on: firstVisibleDay)
        }
    }

    /// The list with what `filter` matches, for a link from elsewhere in the app.
    func showList(_ filter: ActivityFilter) {
        (listFilter, listQuery) = (filter, "")
        mode = .list
        listScrollTick += 1
    }

    /// The list, for a workout opened from elsewhere.
    func showList() { mode = .list }

    /// Drill from the month into the week grid, scrolled to `day`.
    func focusWeek(on day: Date) {
        let target = cal.startOfDay(for: day)
        weekFocusDay = target
        firstVisibleDay = target
        weekScrollTick += 1
        choose(.week)   // didSet → load() → week window around weekFocusDay
    }

    /// Scroll the week grid to `day` (from a date-strip tap) without changing mode.
    func scrollWeek(to day: Date) {
        let target = cal.startOfDay(for: day)
        weekFocusDay = target
        firstVisibleDay = target   // anchor the strip's circle on the new leftmost day
        weekScrollTick += 1
        ensureWeekLoaded(around: target)
    }

    /// Zoom back out from the week grid to the month containing the visible days.
    func showMonth() {
        visibleMonth = Self.monthStart(of: firstVisibleDay)
        monthFocusWeek = TrainingVolume.weekStart(of: firstVisibleDay)
        monthScrollTick += 1
        choose(.month)   // didSet → load()
    }

    func goToToday() {
        let today = cal.startOfDay(for: Date())
        firstVisibleDay = today
        switch mode {
        case .month:
            visibleMonth = Self.monthStart(of: today)
            monthFocusWeek = TrainingVolume.weekStart(of: today)
            monthScrollTick += 1
            loadWeekWindow(around: today)
        case .week:
            weekFocusDay = today
            weekScrollTick += 1
            loadWeekWindow(around: today)
        case .list:
            listScrollTick += 1
        }
    }

    // MARK: - Loading

    func load() {
        switch mode {
        case .month: loadWeekWindow(around: monthFocusWeek)
        case .week: loadWeekWindow(around: weekFocusDay)
        case .list: loadList()
        }
    }

    /// Only after a change: the screen appears again with every way back from a workout.
    private func loadList() {
        let state = (revision: TrainingDataStore.shared.revision, day: cal.startOfDay(for: Date()))
        if let loadedList, loadedList == state { return }
        loadedList = state
        listItems = TrainingDataStore.shared.workoutListItems()
    }

    /// The 7 Monday-first days of the week starting at `weekStart` (month grid rows).
    func weekDays(for weekStart: Date) -> [Date] {
        (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    /// Update the month header + load window as the continuous month grid scrolls.
    /// The header shows the month of the row's midweek day (its dominant month).
    func updateMonthScroll(centerWeekStart: Date) {
        let midweek = cal.date(byAdding: .day, value: 3, to: centerWeekStart) ?? centerWeekStart
        // Only write on an *actual* month change: this runs on every scroll frame, and
        // `visibleMonth` is observed by every day cell's `isInVisibleMonth` dimming — a
        // same-value assignment would still re-invalidate them all, per frame.
        let month = Self.monthStart(of: midweek)
        if month != visibleMonth { visibleMonth = month }
        ensureWeekLoaded(around: centerWeekStart)
    }

    /// Load a window around `day` for the continuous grids. Skewed forward (8 weeks
    /// back, 12 ahead) because the week grid pins its focus day to the *left*, so the
    /// days visible after it — which the user sees immediately — are in the future and
    /// must already be loaded (otherwise their events pop in only after scrolling).
    func loadWeekWindow(around day: Date) {
        let center = TrainingVolume.weekStart(of: day)
        let start = cal.date(byAdding: .day, value: -8 * 7, to: center) ?? center
        let end = cal.date(byAdding: .day, value: 12 * 7 - 1, to: center) ?? center
        loadData(from: start, to: end)
    }

    /// Called by the week grid as it scrolls. Reloads only when `day` nears the edge
    /// of the loaded window, so most scrolling needs no work.
    func ensureWeekLoaded(around day: Date) {
        if let r = loadedRange,
           let safeLo = cal.date(byAdding: .day, value: 14, to: r.lowerBound),
           let safeHi = cal.date(byAdding: .day, value: -14, to: r.upperBound),
           day >= safeLo, day <= safeHi {
            return
        }
        loadWeekWindow(around: day)
    }

    /// Fill the per-day dictionaries for `[start, end]` from the local store + EventKit.
    private func loadData(from start: Date, to end: Date) {
        let perf = Perf.begin("Calendar.loadData"); defer { Perf.end(perf) }
        let store = TrainingDataStore.shared

        var completed: [Date: [WorkoutRecord]] = [:]
        for r in store.activities(from: start, to: end) {
            completed[cal.startOfDay(for: r.date), default: []].append(r)
        }
        completedByDay = completed

        // `openScheduledWorkouts` drops plans whose completion has landed, so a
        // done session doesn't render twice in the grid / day detail.
        var planned: [Date: [WorkoutRecord]] = [:]
        for w in store.openScheduledWorkouts(from: start, to: end) {
            planned[cal.startOfDay(for: w.date), default: []].append(w)
        }
        plannedByDay = planned
        recoveryWeeks = store.recoveryWeeks()

        loadCalendar(from: start, to: end)
        loadedRange = cal.startOfDay(for: start)...cal.startOfDay(for: end)
        countAllDayRows()
    }

    private func countAllDayRows() {
        let days = Set(completedByDay.keys).union(plannedByDay.keys).union(busyByDay.keys)
        loadedMaxAllDayCount = days.map { day in
            (completedByDay[day]?.count ?? 0) + (plannedByDay[day]?.count ?? 0)
                + (busyByDay[day]?.windows.filter(\.isAllDay).count ?? 0)
        }.max() ?? 0
    }

    /// Load EventKit busy windows + derived segment states for the range, a moment after
    /// the workouts: EventKit answers off the main actor. Skipped (and flagged) when
    /// access hasn't been granted.
    private func loadCalendar(from start: Date, to end: Date) {
        calendarLoad?.cancel()
        let service = CalendarService.shared
        guard service.accessState == .authorized else {
            needsCalendarAccess = true
            busyByDay = [:]
            segmentsByDay = [:]
            return
        }
        needsCalendarAccess = false
        calendarLoad = Task {
            let perf = Perf.begin("Calendar.loadCalendar"); defer { Perf.end(perf) }
            let days = await service.loadAvailability(from: start, to: end)
            guard !Task.isCancelled else { return }
            busyByDay = Dictionary(days.map { (cal.startOfDay(for: $0.date), $0) }) { $1 }
            segmentsByDay = busyByDay.mapValues { DaySegments.states(for: $0, calendar: cal) }
            countAllDayRows()
        }
    }

    /// Request EventKit access from an inline prompt, then reload on success.
    func requestCalendarAccess() async {
        let granted = await CalendarService.shared.requestAccess()
        if granted { load() } else { needsCalendarAccess = true }
    }

    // MARK: - Planning

    /// The editor the calendar presents — from its "+", a day's menu or a workout's.
    var editor: WorkoutEditorContext?
    var showingLibrary = false
    var showingWeekPlan = false
    /// The day a tapped library template is planned on.
    private(set) var libraryDay = Date()
    /// A workout copied from its menu, pasted onto a day from the day's.
    var copied: PlanSeed?
    /// "Save as Template"'s outcome (`templateSaveAlert`).
    var templateSave: [String]?
    /// Why a paste, duplicate or drop was refused.
    var planRejection: [String]?

    /// Today while its month is on screen, else the month's first day.
    private var visibleMonthDay: Date {
        cal.isDate(.now, equalTo: visibleMonth, toGranularity: .month) ? cal.startOfDay(for: .now) : visibleMonth
    }

    /// The day a plan started from the header lands on: today while it is on
    /// screen, else the first day shown.
    func newPlanDay(visibleCount: Int) -> Date {
        let today = cal.startOfDay(for: Date())
        switch mode {
        case .week:
            let end = cal.date(byAdding: .day, value: visibleCount, to: firstVisibleDay) ?? firstVisibleDay
            return (firstVisibleDay..<end).contains(today) ? today : firstVisibleDay
        case .month:
            return visibleMonthDay
        case .list:
            return today
        }
    }

    /// A blank plan opens on running, the editor's first sport.
    func newPlan(on day: Date, sport: EditorSport = .running, startMinute: Int? = nil) {
        editor = .create(PlanSeed(sport: sport, startMinute: startMinute), date: day)
    }

    func openLibrary(on day: Date) {
        libraryDay = cal.startOfDay(for: day)
        showingLibrary = true
    }

    /// Plan `seed` on `day` through the shared `addPlan`, without the editor.
    func plan(_ seed: PlanSeed, on day: Date) {
        let day = cal.startOfDay(for: day)
        Task {
            if case .rejected(let errors) = await DataSyncCoordinator.shared.addPlan(
                workoutData: seed.workoutData, date: day, startMinute: seed.startMinute, templateId: seed.templateId) {
                planRejection = errors
            }
        }
    }

    func isLighter(_ plan: WorkoutRecord) -> Bool { plan.isLighter(recoveryWeeks) }

    /// The plan as it will be done, for the figures on its chip.
    func expected(_ plan: WorkoutRecord) -> WorkoutRecord {
        guard plan.awaitsDeload(recoveryWeeks) else { return plan }
        return plan.expected(recoveryWeeks, thresholds: TrainingDataStore.shared.latestSnapshot())
    }

    // MARK: - Reschedule

    /// Move a planned workout to `newDay` through the shared
    /// `DataSyncCoordinator.movePlan` (local store first, then the active write
    /// target), or plan a copy there when `copying`. The store's
    /// `trainingDataDidChange` triggers the view reload. A dropped library template
    /// (`WorkoutTemplate.dragID`) is planned on `newDay`.
    func move(workoutID: String, to newDay: Date, copying: Bool) {
        if let template = TrainingDataStore.shared.template(dragID: workoutID) {
            plan(PlanSeed(template), on: newDay)
            return
        }
        guard let record = scheduledRecord(id: workoutID), !record.isReadOnly else { return }
        if copying {
            if let seed = PlanSeed(record) { plan(seed, on: newDay) } else { planRejection = [PlanSeed.unavailable(record)] }
            return
        }
        let targetDay = cal.startOfDay(for: newDay)
        guard cal.startOfDay(for: record.date) != targetDay else { return }
        Task { _ = await DataSyncCoordinator.shared.movePlan(id: workoutID, to: targetDay) }
    }

    /// Find a scheduled workout by id within the loaded window (falls back to a wide
    /// store lookup so a drag that crosses the window edge still resolves).
    private func scheduledRecord(id: String) -> WorkoutRecord? {
        if let hit = plannedByDay.values.flatMap({ $0 }).first(where: { $0.id == id }) { return hit }
        guard let r = loadedRange else { return nil }
        return TrainingDataStore.shared.scheduledWorkouts(from: r.lowerBound, to: r.upperBound)
            .first(where: { $0.id == id })
    }

    // MARK: - Date helpers

    private static func monthStart(of date: Date) -> Date {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comps) ?? cal.startOfDay(for: date)
    }
}

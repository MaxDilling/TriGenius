import SwiftUI

// MARK: - Calendar nav chrome (glass)
//
// The floating glass control layer above the calendar, on one row in every view: the
// month on screen as the title, the Week / Month / List switch (its words where there
// is room for them), Today, the "+" menu (a new plan per sport, on today while it is on
// screen; the week's free days) and, on a wide layout, the library toggle; iPhone keeps
// the library in the "+" menu. The row below belongs to the view: a date strip of the
// visible week that highlights the selected day and the columns on screen, the month's
// weekday letters, the list's search and sport filter.

struct CalendarNavBar: View {
    @Bindable var viewModel: CalendarViewModel
    /// Day columns visible in the week grid — used to highlight the on-screen range.
    let visibleCount: Int
    /// Roomy layout (iPad / macOS): the library gets its own toggle.
    let wide: Bool

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            GlassEffectContainer(spacing: Theme.Spacing.s) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(viewModel.monthLabel)
                        .font(wide ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    modeSwitch
                    todayPill
                    if wide { libraryToggle }
                    controls
                }
            }
            switch viewModel.mode {
            case .week: dateStrip
            case .month: monthHeader
            case .list: listControls
            }
        }
    }

    private var modeSwitch: some View {
        SegmentedPicker("View", selection: Binding { viewModel.mode } set: { viewModel.show($0) },
                        options: CalendarMode.allCases, icon: wide ? nil : \.icon, label: \.label)
    }

    // MARK: List controls

    private var listControls: some View {
        HStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Name, sport or month", text: $viewModel.listQuery)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !viewModel.listQuery.isEmpty {
                    Button { viewModel.listQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.Spacing.s)
            .headerPill()
            sportFilter
        }
    }

    private var sportFilter: some View {
        Menu {
            Picker("Sport", selection: $viewModel.listFilter) {
                ForEach(ActivityFilter.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text(viewModel.listFilter.label)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
            .headerSegment()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .headerPill()
    }

    // Month mode: the weekday row, indented to line up with the grid's week-number
    // gutter.
    private var monthHeader: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: CalendarLayout.monthGutter)
            ForEach(viewModel.weekdaySymbols, id: \.self) { symbol in
                Text(symbol)
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // Jump back to today — sits beside the add control.
    private var todayPill: some View {
        Button { viewModel.goToToday() } label: {
            Text("Today").font(.subheadline.weight(.semibold)).headerSegment()
        }
        .buttonStyle(.plain)
        .headerPill()
    }

    private var newPlanDay: Date { viewModel.newPlanDay(visibleCount: visibleCount) }

    private var libraryToggle: some View {
        Button {
            if viewModel.showingLibrary {
                viewModel.showingLibrary = false
            } else {
                viewModel.openLibrary(on: newPlanDay)
            }
        } label: {
            Image(systemName: "square.stack")
                .foregroundStyle(viewModel.showingLibrary ? Color.accentColor : .primary)
                .headerSegment()
        }
        .buttonStyle(.plain)
        .font(.body.weight(.medium))
        .headerPill()
        .help("Library")
    }

    private var controls: some View {
        Menu {
            SportMenuItems { viewModel.newPlan(on: newPlanDay, sport: $0) }
            Divider()
            Button("Plan Free Days", systemImage: "calendar.badge.plus") { viewModel.showingWeekPlan = true }
            if !wide {
                Button("From Library", systemImage: "square.stack") { viewModel.openLibrary(on: newPlanDay) }
            }
        } label: {
            Image(systemName: "plus").headerSegment()
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .font(.body.weight(.medium))
        .headerPill()
    }

    // MARK: Date strip

    // Mirrors Apple: the weekday letters sit on their own row, and only the *numbers*
    // below them get the grey capsule spanning the on-screen range. The leftmost
    // visible day (the "anchor") carries the accent circle; tapping a day makes it the
    // new leftmost day.
    private var dateStrip: some View {
        let cal = Calendar.current
        let weekStart = TrainingVolume.weekStart(of: viewModel.firstVisibleDay)
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
        let leftIndex = days.firstIndex { cal.isDate($0, inSameDayAs: viewModel.firstVisibleDay) } ?? 0
        let span = max(1, min(visibleCount, 7 - leftIndex))
        return GeometryReader { geo in
            let colWidth = geo.size.width / 7
            VStack(spacing: 4) {
                // Weekday letters — outside the capsule, like Apple.
                HStack(spacing: 0) {
                    ForEach(days, id: \.self) { day in
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption2).foregroundStyle(.secondary)
                            .frame(width: colWidth)
                    }
                }
                // Numbers — the grey capsule spans only this row. Its left edge aligns with
                // the anchor day's circle *left edge* and it shares the circle's height, so
                // the capsule's own left semicircle coincides exactly with the accent circle
                // — the circle caps the capsule cleanly (Apple-style) — while the right edge
                // still reaches the end of the on-screen span.
                ZStack(alignment: .leading) {
                    // Center of the anchor day's circle, and where the grey range ends.
                    let anchorCenter = colWidth * CGFloat(leftIndex) + colWidth / 2
                    let capsuleLeft = anchorCenter - Self.circleDiameter / 2
                    let capsuleRight = colWidth * CGFloat(leftIndex + span)
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: capsuleRight - capsuleLeft, height: Self.circleDiameter)
                        .offset(x: capsuleLeft)
                    HStack(spacing: 0) {
                        ForEach(days, id: \.self) { day in
                            numberCell(day: day, calendar: cal, width: colWidth)
                        }
                    }
                }
            }
        }
        .frame(height: 58)
    }

    private func numberCell(day: Date, calendar cal: Calendar, width: CGFloat) -> some View {
        let isAnchor = cal.isDate(day, inSameDayAs: viewModel.firstVisibleDay)
        let isToday = cal.isDateInToday(day)
        return Text("\(cal.component(.day, from: day))")
            .font(.subheadline.weight(isAnchor || isToday ? .bold : .regular))
            .foregroundStyle(isAnchor ? .white : (isToday ? Color.accentColor : .primary))
            .frame(width: Self.circleDiameter, height: Self.circleDiameter)
            .background { if isAnchor { Circle().fill(Color.accentColor) } }
            .frame(width: width, height: Self.circleDiameter)
            .contentShape(Rectangle())
            .onTapGesture { viewModel.scrollWeek(to: day) }
    }

    /// The anchor day's accent circle and the grey range capsule share this diameter so
    /// the circle caps the capsule's left end flush (Apple-style).
    private static let circleDiameter: CGFloat = 30
}

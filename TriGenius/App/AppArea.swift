import Foundation

/// A destination of the app. The first seven can be a tab on the phone; the rest are
/// reached through the More page there.
enum AppArea: String, CaseIterable, Identifiable {
    case dashboard, coach, calendar, statistics
    case seasonPlan = "season_plan"
    case tissueLoad = "tissue_load"
    case settings
    case library, routes, performance
    case yearReview = "year_review"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .coach: "Coach"
        case .calendar: "Calendar"
        case .seasonPlan: "Season Plan"
        case .statistics: "Statistics"
        case .tissueLoad: "Tissue Load"
        case .settings: "Settings"
        case .library: "Workout Library"
        case .routes: "Route Heatmap"
        case .performance: "Thresholds & Zones"
        case .yearReview: "Year in Review"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: "chart.xyaxis.line"
        case .coach: "bubble.left.and.bubble.right.fill"
        case .calendar: "calendar"
        case .seasonPlan: "flag.checkered"
        case .statistics: "chart.bar.xaxis"
        case .tissueLoad: "figure.strengthtraining.traditional"
        case .settings: "gearshape"
        case .library: "books.vertical"
        case .routes: "map"
        case .performance: "gauge.with.dots.needle.67percent"
        case .yearReview: "sparkles.rectangle.stack"
        }
    }

    /// Whether the app has the area at all.
    var isOffered: Bool { self != .tissueLoad || TissueLoad.isShown }

    /// What a stored tab bar may hold, offered or not.
    static let tabs: [AppArea] = [.dashboard, .coach, .calendar, .statistics,
                                  .seasonPlan, .tissueLoad, .settings]

    /// The iPad's and the Mac's, which have no More page. The iPad's top bar shows the first
    /// four before it scrolls. The library is the calendar's inspector there, Thresholds &
    /// Zones a page of Settings.
    static var wideTabs: [AppArea] {
        [.dashboard, .coach, .calendar, .statistics, .seasonPlan, .tissueLoad, .routes, .yearReview, .settings].filter(\.isOffered)
    }

    // MARK: Phone tab bar

    /// Always in the tab bar: notifications and every "Ask coach" lead to the Coach, and
    /// neither screen has a way back if pushed.
    static let fixedTabs: [AppArea] = [.dashboard, .coach]
    static let defaultTabBar: [AppArea] = [.dashboard, .coach, .calendar, .statistics]
    /// Five is the most a phone shows, and More takes the last place.
    static let maxTabBarCount = 4

    /// A stored tab bar made valid: known tabs, each once, the fixed ones among them.
    static func tabBar(stored: String) -> [AppArea] {
        var bar: [AppArea] = []
        for area in stored.split(separator: ",").compactMap({ AppArea(rawValue: String($0)) })
        where tabs.contains(area) && !bar.contains(area) {
            bar.append(area)
        }
        bar = fixedTabs.filter { !bar.contains($0) } + bar
        while bar.count > maxTabBarCount, let extra = bar.lastIndex(where: { !fixedTabs.contains($0) }) {
            bar.remove(at: extra)
        }
        return bar
    }

    // MARK: More page

    static var moreGroups: [(title: String, areas: [AppArea])] {
        [
            ("Training", [.calendar, .seasonPlan, .library]),
            ("Analysis", [.statistics, .performance, .tissueLoad, .routes, .yearReview].filter(\.isOffered)),
            ("App", [.settings]),
        ]
    }
}

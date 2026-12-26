import SwiftUI

// MARK: - Time range
//
// The one set of windows every analysis view offers — the Statistics overview and
// each detail page it opens — so a range picked on one reads the same on the next.

enum TimeRange: String, CaseIterable, Identifiable {
    case oneMonth = "M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "Y"
    case all = "All"

    var id: String { rawValue }

    /// In words, where the range stands alone.
    var title: String {
        switch self {
        case .oneMonth: "1 Month"
        case .threeMonths: "3 Months"
        case .sixMonths: "6 Months"
        case .oneYear: "1 Year"
        case .all: "All Time"
        }
    }

    var months: Int? {
        switch self {
        case .oneMonth: return 1
        case .threeMonths: return 3
        case .sixMonths: return 6
        case .oneYear: return 12
        case .all: return nil
        }
    }

    /// Cut-off date for the window, or nil for `.all`.
    func start(now: Date = Date()) -> Date? {
        months.flatMap { Calendar.current.date(byAdding: .month, value: -$0, to: now) }
    }

    func contains(_ date: Date) -> Bool {
        start().map { date >= $0 } ?? true
    }

    /// Whole weeks back from today the window spans; `.all` reaches back to `first`,
    /// the oldest day of data.
    func weeks(first: Date?) -> Int {
        let now = Date()
        let start = start(now: now) ?? first ?? now
        return max(1, Int((now.timeIntervalSince(start) / (7 * 86_400)).rounded(.up)))
    }

    /// The shortest range that shows `date` with some time around it.
    static func reaching(_ date: Date) -> TimeRange {
        allCases.first { $0 != .oneMonth && $0.contains(date) } ?? .all
    }

    /// The shortest range spanning `months` — the chat's metric token asks in months.
    static func covering(months: Int) -> TimeRange {
        allCases.first { ($0.months ?? .max) >= months } ?? .all
    }
}

/// The range as a menu, for a screen whose segmented control already switches views.
struct RangeMenu: View {
    @Binding var range: TimeRange

    var body: some View {
        Menu {
            Picker("Range", selection: $range) {
                ForEach(TimeRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text(range.title)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
        }
        .menuIndicator(.hidden)
    }
}

extension View {
    /// The screen-wide range, pinned rather than scrolling with the content: it governs
    /// every chart below, and those run far enough that a control scrolling out of reach
    /// is friction. On macOS it sits centred on the title's row, as in Calendar; elsewhere
    /// that row is too narrow, so it runs full width beneath it, as in Apple Health.
    func rangeBar(_ range: Binding<TimeRange>) -> some View {
        #if os(macOS)
        toolbar {
            SegmentedToolbarItem("Range", placement: .principal, selection: range,
                                 options: TimeRange.allCases, label: \.rawValue)
        }
        #else
        safeAreaBar(edge: .top) {
            SegmentedPicker("Range", selection: range, options: TimeRange.allCases, fill: true, label: \.rawValue)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.s)
        }
        #endif
    }
}

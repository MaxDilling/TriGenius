import SwiftUI
import Charts
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Chart scrubbing & tooltip
//
// Shared X-axis scrubbing for every chart (date axes and numeric ones like the
// power curve's log duration), from two inputs at once: long-press-then-drag for
// touch, and pointer hover for the macOS cursor, a trackpad on iPad, and Apple
// Pencil hover. Charts render their own tooltip from the selected value via
// `ChartTooltip`. `horizontalScrubbing` carries the same two inputs to a plain
// (non-Chart) view such as `ProportionBar`.

extension View {
    /// Bind the X value under the finger or pointer — nil when idle.
    /// `snap` quantizes the raw location to the chart's own data grid (nearest
    /// point / containing week); the binding is only written when the snapped
    /// value changes. The scrub rule + tooltip are chart *content*, so every
    /// write re-collects all marks — snapping turns per-pixel pointer events
    /// into one update per data point crossed.
    /// `inFooter`, when bound, reports whether the pointer sits in the bottom
    /// `footer` fraction of the plot — a strip a chart can hand its own meaning,
    /// such as `WorkoutStreamChart`'s zone ribbon. A Bool rather than a position,
    /// so vertical movement re-collects the marks twice, on entry and exit,
    /// instead of on every pixel.
    func chartScrubbing<V: Plottable & Equatable>(
        _ selection: Binding<V?>, footer: Double = 0, inFooter: Binding<Bool>? = nil,
        snap: @escaping (V) -> V?
    ) -> some View {
        let snapped = Binding<V?>(
            get: { selection.wrappedValue },
            set: { raw in
                let value = raw.flatMap(snap)
                if value != selection.wrappedValue { selection.wrappedValue = value }
            }
        )
        func reportFooter(_ y: CGFloat?, in height: CGFloat) {
            guard let inFooter else { return }
            let hit = y.map { $0 > height * (1 - footer) } ?? false
            if hit != inFooter.wrappedValue { inFooter.wrappedValue = hit }
        }
        return chartOverlay { proxy in
            GeometryReader { geo in
                // The overlay spans the whole chart, axes included; the proxy speaks
                // plot coordinates, which a leading axis shifts right.
                let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                scrubSurface { point in
                    snapped.wrappedValue = point.flatMap { proxy.value(atX: $0.x - origin.x, as: V.self) }
                    reportFooter(point.map { $0.y - origin.y }, in: proxy.plotSize.height)
                }
                // Hover never enters the touch stream, so it rides alongside the
                // long-press below it rather than competing with it — a hovering
                // Pencil scrubs, a finger still long-presses.
                .onPointerMove { phase in
                    switch phase {
                    case .active(let location):
                        snapped.wrappedValue = proxy.value(atX: location.x - origin.x, as: V.self)
                        reportFooter(location.y - origin.y, in: proxy.plotSize.height)
                    case .ended:
                        snapped.wrappedValue = nil
                        reportFooter(nil, in: proxy.plotSize.height)
                    }
                }
            }
        }
    }
}

private extension View {
    /// `onContinuousHover` without the hovers scrolling causes on the Mac: every chart that
    /// passes under a resting pointer would show a reading, and each one lays out the
    /// whole page again, which takes longer than a frame.
    func onPointerMove(perform action: @escaping (HoverPhase) -> Void) -> some View {
        onContinuousHover { phase in
            #if os(macOS)
            if case .active = phase {
                guard NSEvent.mouseLocation != PointerRest.location else { return }
                PointerRest.location = NSEvent.mouseLocation
            }
            #endif
            action(phase)
        }
    }
}

#if os(macOS)
/// Where the pointer was at the last hover any chart reacted to.
private enum PointerRest { static var location: CGPoint? }
#endif

/// The rule at the scrubbed value, with its tooltip unless the chart reads the value out
/// elsewhere.
struct ScrubRule<X: Plottable>: ChartContent {
    private let x: PlottableValue<X>
    private let tooltip: ChartTooltip?

    init(_ x: X, tooltip: ChartTooltip? = nil) {
        self.x = .value("Scrub", x)
        self.tooltip = tooltip
    }

    var body: some ChartContent {
        let rule = RuleMark(x: x)
            .foregroundStyle(.secondary.opacity(0.6))
            .lineStyle(StrokeStyle(lineWidth: 1))
        if let tooltip {
            // Anchored to the plot on both axes: a bubble leaving it is clipped by
            // `chartPlotStyle { $0.clipped() }` where a chart sets it.
            rule.annotation(position: .top, spacing: 0,
                            overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) { tooltip }
        } else {
            rule
        }
    }
}

extension ScrubRule where X == Date {
    /// In the middle of the training week starting at `week`.
    init(week: Date, tooltip: ChartTooltip) {
        x = .value("Scrub", week, unit: .weekOfYear, calendar: TrainingVolume.weekCalendar())
        self.tooltip = tooltip
    }
}

extension Sequence {
    /// The element whose `date` lies closest to `target`.
    func nearest(to target: Date, _ date: (Element) -> Date) -> Element? {
        self.min { abs(date($0).timeIntervalSince(target)) < abs(date($1).timeIntervalSince(target)) }
    }
}

/// The plot-covering scrub surface. On iOS a UIKit recognizer, not a SwiftUI
/// gesture: every SwiftUI route (`chartXSelection`, `chartGesture`, a plain overlay
/// `.gesture`) claims the touch ahead of the enclosing ScrollView's pan, so a
/// scroll starting on the plot goes dead. UILongPressGestureRecognizer arbitrates
/// natively with UIScrollView — a swipe cancels it and scrolls; a ~0.2 s hold
/// recognizes, excludes the pan, and tracks the finger to scrub. macOS has no touch
/// to track, so a hit-testable rectangle carries the hover on its own.
@ViewBuilder func scrubSurface(touch: Bool = true, onTouch: @escaping (CGPoint?) -> Void) -> some View {
    #if os(iOS)
    if touch {
        ScrubTouchOverlay(onChange: onTouch)
    } else {
        Rectangle().fill(.clear).contentShape(Rectangle())
    }
    #else
    Rectangle().fill(.clear).contentShape(Rectangle())
    #endif
}

#if os(iOS)
/// Clear plot-covering view whose long-press recognizer reports the finger's
/// plot-local position while active — nil on lift, swipe-cancel, or failure.
private struct ScrubTouchOverlay: UIViewRepresentable {
    let onChange: (CGPoint?) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let press = UILongPressGestureRecognizer(target: context.coordinator,
                                                 action: #selector(Coordinator.handle(_:)))
        press.minimumPressDuration = 0.2
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onChange = onChange
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject {
        var onChange: (CGPoint?) -> Void
        init(onChange: @escaping (CGPoint?) -> Void) { self.onChange = onChange }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed: onChange(recognizer.location(in: recognizer.view))
            default: onChange(nil)
            }
        }
    }
}
#endif

extension View {
    /// Scrubbing for a plain view: reports the pointer/finger X as a 0…1 fraction of
    /// the view's own width, nil when idle. Same two inputs as `chartScrubbing`, so a
    /// bar inside a ScrollView still scrolls on a swipe and scrubs on a hold.
    /// `hitInset` grows the surface vertically past the view's bounds — a 10 pt bar is
    /// a poor finger target — without touching layout or the width the fraction is of.
    /// `touch: false` scrubs on hover only and leaves every touch to the view
    /// underneath — a view inside a link, which a tap has to open.
    func horizontalScrubbing(_ fraction: Binding<Double?>, hitInset: CGFloat = 0, touch: Bool = true) -> some View {
        overlay {
            GeometryReader { geo in
                let width = geo.size.width
                scrubSurface(touch: touch) { point in
                    fraction.wrappedValue = width > 0
                        ? point.map { min(max($0.x / width, 0), 1) }
                        : nil
                }
                .onPointerMove { phase in
                    switch phase {
                    case .active(let location):
                        fraction.wrappedValue = width > 0 ? min(max(location.x / width, 0), 1) : nil
                    case .ended:
                        fraction.wrappedValue = nil
                    }
                }
                .padding(.vertical, -hitInset)
            }
        }
    }
}

/// The floating value readout at the scrubbed value, shown by `ScrubRule`.
struct ChartTooltip: View {
    struct Row: Identifiable {
        let color: Color?
        let label: String
        let value: String
        var id: String { label }
    }

    let title: String
    let rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.bold())
            ForEach(rows) { row in
                HStack(spacing: 4) {
                    if let color = row.color {
                        Circle().fill(color).frame(width: 6, height: 6)
                    }
                    Text(row.label).foregroundStyle(.secondary)
                    Text(row.value).monospacedDigit()
                }
                .font(.caption2)
            }
        }
        // Content layer, never glass/material: dense data stays opaque (docs/design.md §1).
        .padding(Theme.Spacing.s)
        .background(Color.appSecondaryBackground, in: .rect(cornerRadius: Theme.Radius.s, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.s, style: .continuous)
            .strokeBorder(.separator))
    }
}

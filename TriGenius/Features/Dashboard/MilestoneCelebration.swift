import SwiftUI

// MARK: - Milestone celebration
//
// The moment an improved performance marker gets, over the whole app: a ring closes around
// the value counting up to its new figure, sparks leave it as it closes, and fireworks in
// the sport's colour go off over an encouraging line. It plays once (`MarkerMilestoneStore`)
// and stays until it is tapped away; a tap while the value still counts jumps to its end.
// Several improvements share one celebration, led by the largest.

struct MilestoneCelebration: View {
    /// The largest improvement first.
    let milestones: [MarkerMilestone]
    /// The improvement has been told; from here on it does not play again.
    let onPlayed: () -> Void
    let onClose: () -> Void
    let onOpen: (MarkerMilestone) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var valueSize = 68

    @State private var isSkipping = false
    @State private var ring = 0.0
    @State private var shown: Double?
    @State private var isTold = false
    /// Counts the bursts, for their haptics.
    @State private var burst = 0
    /// While set, the fireworks are on screen.
    @State private var zero: Date?
    @State private var ringFrame: CGRect = .zero

    private static let count = 1.5
    private static let ringSize: CGFloat = 236
    private static let ringWidth: CGFloat = 14
    private static let night = Color(red: 0.03, green: 0.03, blue: 0.08)

    var body: some View {
        if let lead = milestones.first, let metric = PerformanceMetric.metric(for: lead.key) {
            stage(lead, metric)
                .onTapGesture(perform: tap)
                .task(id: isSkipping) { try? await play(lead, metric) }
                // Cut short, it plays again from the start.
                .onChange(of: scenePhase) { if scenePhase == .background, !isTold { onClose() } }
                .sensoryFeedback(trigger: shown) { _, value in
                    value == nil || isTold ? nil : .impact(flexibility: .soft, intensity: 0.35 + 0.3 * ring)
                }
                .sensoryFeedback(trigger: burst) { _, burst in
                    .impact(weight: .heavy, intensity: FireworkShow.milestone.shells[burst - 1].force)
                }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, onClose)
                #if os(iOS)
                .statusBarHidden()
                #endif
        }
    }

    private func tap() {
        if isTold { onClose() } else { isSkipping = true }
    }

    private func play(_ lead: MarkerMilestone, _ metric: PerformanceMetric) async throws {
        if reduceMotion {
            shown = lead.to
            ring = 1
            isTold = true
            return onPlayed()
        }
        if !isSkipping {
            try await Task.sleep(for: .seconds(0.55))
            zero = .now + Self.count
            withAnimation(.timingCurve(0.5, 0, 0.25, 1, duration: Self.count)) { ring = 1 }
            let values = lead.countUp(metric)
            for value in values {
                try await Task.sleep(for: .seconds(Self.count * 0.85 / Double(values.count)))
                withAnimation(.snappy(duration: 0.25)) { shown = value }
            }
            try await Task.sleep(for: .seconds(max(0, zero?.timeIntervalSinceNow ?? 0)))
        }
        let closed = Date.now
        zero = closed
        withAnimation(.snappy(duration: 0.25)) {
            ring = 1
            shown = lead.to
        }
        withAnimation(.spring(duration: 0.7, bounce: 0.35)) { isTold = true }
        onPlayed()
        let show = FireworkShow.milestone
        for (index, shell) in show.shells.enumerated() {
            try await Task.sleep(for: .seconds(max(0, shell.burst + closed.timeIntervalSinceNow)))
            burst = index + 1
        }
        try await Task.sleep(for: .seconds(max(0, show.end + closed.timeIntervalSinceNow)))
        zero = nil
    }

    // MARK: Stage

    private func stage(_ lead: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        ZStack {
            sky(metric.accent)
            if let zero {
                FireworksView(show: .milestone, color: metric.accent, zero: zero, ring: ringFrame).ignoresSafeArea()
            }
            VStack(spacing: Theme.Spacing.l) {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: Theme.Spacing.xl) { content(lead, metric) }
                    HStack(spacing: Theme.Spacing.xl * 2) { content(lead, metric) }
                    ScrollView { VStack(spacing: Theme.Spacing.xl) { content(lead, metric) } }
                }
                .frame(maxHeight: .infinity)
                buttons(lead, metric).opacity(isTold ? 1 : 0)
            }
            .padding(Theme.Spacing.xl)
            .frame(maxWidth: 760)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // The sky is dark in both appearances: sparks need it, and so does the text on it.
        .environment(\.colorScheme, .dark)
    }

    /// Dusk in the light appearance, night in the dark one, lit from below in the sport's
    /// colour.
    private func sky(_ accent: Color) -> some View {
        // Mixed with violet rather than black, or the run's orange turns brown.
        let isDusk = colorScheme == .light
        let dark = isDusk ? Color(red: 0.13, green: 0.04, blue: 0.26) : Self.night
        return LinearGradient(stops: [
            .init(color: accent.mix(with: dark, by: isDusk ? 0.88 : 0.97), location: 0),
            .init(color: accent.mix(with: dark, by: isDusk ? 0.68 : 0.93), location: 0.5),
            .init(color: accent.mix(with: dark, by: isDusk ? 0.3 : 0.74), location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }

    @ViewBuilder private func content(_ lead: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        dial(lead, metric)
        VStack(spacing: Theme.Spacing.l) {
            VStack(spacing: Theme.Spacing.s) {
                Text(lead.headline(metric)).font(.headline).foregroundStyle(metric.accent.mix(with: .white, by: 0.45))
                Text(lead.encouragement).font(.largeTitle.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text(lead.origin(metric)).font(.subheadline).foregroundStyle(.white.mix(with: metric.accent, by: 0.25))
            }
            .multilineTextAlignment(.center)
            if milestones.count > 1 { others }
        }
        .shadow(color: .black.opacity(0.35), radius: 8)
        .opacity(isTold ? 1 : 0)
        .offset(y: isTold || reduceMotion ? 0 : 28)
    }

    private func dial(_ lead: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        let light = metric.accent.mix(with: .white, by: 0.45)
        return ZStack {
            // Keeps the sparks behind the value faint.
            Circle().fill(Self.night.opacity(0.6))
            Circle().inset(by: Self.ringWidth / 2).stroke(.white.opacity(0.12), lineWidth: Self.ringWidth)
            Circle().inset(by: Self.ringWidth / 2)
                .trim(from: 0, to: ring)
                .stroke(AngularGradient(colors: [metric.accent, light, metric.accent], center: .center),
                        style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(ring > 0 ? 1 : 0)
                .shadow(color: metric.accent.opacity(isTold ? 0.9 : 0.5), radius: isTold ? 22 : 10)
            VStack(spacing: 0) {
                Image(systemName: lead.family.icon).font(.title2.weight(.semibold)).foregroundStyle(light)
                    .symbolEffect(.bounce, value: isTold)
                Text(metric.format(shown ?? lead.from))
                    .font(.system(size: valueSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: shown ?? lead.from))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(metric.unit).font(.headline).foregroundStyle(light)
            }
            .foregroundStyle(.white)
            .padding(Self.ringWidth * 2)
        }
        .frame(width: Self.ringSize, height: Self.ringSize)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ringFrame = $0 }
        .phaseAnimator([1.0, 1.08, 1.0], trigger: isTold) { dial, scale in
            dial.scaleEffect(reduceMotion ? 1 : scale)
        } animation: { $0 > 1 ? .easeOut(duration: 0.12) : .spring(duration: 0.6, bounce: 0.5) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.format(lead.to)) \(metric.unit)")
    }

    private var others: some View {
        VStack(spacing: 0) {
            ForEach(Array(milestones.dropFirst().enumerated()), id: \.element.id) { index, milestone in
                if let metric = PerformanceMetric.metric(for: milestone.key) {
                    if index > 0 { Divider().padding(.leading, Theme.Spacing.l) }
                    Button { onOpen(milestone) } label: { MilestoneRow(milestone: milestone, metric: metric) }
                        .buttonStyle(.plain)
                }
            }
        }
        .background(.white.opacity(0.12), in: .rect(cornerRadius: Theme.Radius.l))
    }

    private func buttons(_ lead: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { onOpen(lead) } label: { Text("See Trend").foregroundStyle(.white).frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
            Button(action: onClose) { Text("Continue").foregroundStyle(Self.night).frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.cancelAction)
        }
        .fontWeight(.semibold)
        .tint(metric.accent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: 420)
    }
}

// MARK: - Wording

extension MarkerMilestone {
    func headline(_ metric: PerformanceMetric) -> String {
        "\(metric.paceDistanceM == nil ? "Higher" : "Faster") \(metric.title)"
    }

    /// "Up from 250 W", and what is behind it.
    fileprivate func origin(_ metric: PerformanceMetric) -> String {
        "\(metric.paceDistanceM == nil ? "Up" : "Down") from \(metric.format(from)) \(metric.unit)\n\(cause)"
    }

    var cause: String {
        workout.map { "Biggest push: \($0)" } ?? "Since \(since.formatted(.dateTime.day().month(.abbreviated)))"
    }

    var family: SportFamily {
        switch key {
        case "swim_css_speed": .swim
        case "vo2max_running", "running_ftp", "lactate_threshold_speed": .run
        default: .bike
        }
    }

    /// Says only what the marker itself says: no "best ever", no claim about how it was
    /// trained or what comes next. The same improvement always gets the same line.
    fileprivate var encouragement: String {
        let lines = switch key {
        case "vo2max_running":
            ["A bigger engine for every run.", "More air, more room to push.", "Your training is paying off."]
        case "vo2max_cycling":
            ["A bigger engine for every ride.", "More air, more room to push.", "Your training is paying off."]
        case "running_ftp":
            ["More power, stride after stride.", "Stronger where it counts.", "You earned these watts."]
        case "lactate_threshold_speed":
            ["Same effort, faster pace.", "Speed you can hold.", "You earned every second."]
        case "swim_css_speed":
            ["Same effort, faster lengths.", "Speed you can hold.", "You earned every second."]
        default:
            ["More watts you can hold.", "Stronger where it counts.", "You earned these watts."]
        }
        return lines[Int(to * 1000) % lines.count]
    }

    /// The figures the value passes on its way up, each shown differently, ending on `to`.
    fileprivate func countUp(_ metric: PerformanceMetric) -> [Double] {
        let frames = 12
        return (1 ... frames).map { from + (to - from) * Double($0) / Double(frames) }
            .reduce(into: []) { out, value in
                if metric.format(value) == metric.format(out.last ?? from) {
                    if !out.isEmpty { out[out.count - 1] = value }
                } else {
                    out.append(value)
                }
            }
    }
}

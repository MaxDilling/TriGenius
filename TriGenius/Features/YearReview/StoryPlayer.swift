import SwiftUI

// MARK: - Story player
//
// Full-screen pages with a bar each on top: they move on by themselves, a tap on the right
// goes on and one on the left back, a finger held down pauses, a pull down closes. With
// Reduce Motion or VoiceOver nothing moves on by itself.

struct StoryPlayer<Page: Hashable, Content: View>: View {
    let pages: [Page]
    @Binding var index: Int
    /// False while what follows is still being computed: the first page stays.
    var isReady = true
    /// Whether pages change by themselves here; in a party the host's device does it for both.
    var turnsPages = true
    /// A finger is held down on the other device of a party.
    var isHeldElsewhere = false
    var onHold: (Bool) -> Void = { _ in }
    let onClose: () -> Void
    @ViewBuilder let content: (Page) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase

    @State private var isHeld = false
    /// How much of the page's time is over, as the bar shows it.
    @State private var fill = 0.0
    /// The part of it that was over when the page last started running.
    @State private var spent = 0.0
    @State private var startedAt = Date.now
    /// The page the bar's time belongs to.
    @State private var timed: Int?
    @State private var touchedAt: Date?

    private static var seconds: Double { 8 }

    private struct Run: Equatable {
        let index: Int
        let isRunning: Bool
    }

    private var movesByItself: Bool { !reduceMotion && !voiceOver }
    private var run: Run { Run(index: index, isRunning: isReady && movesByItself && !isHeld && !isHeldElsewhere && scenePhase == .active) }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if pages.indices.contains(index) {
                    content(pages[index])
                        .id(pages[index])
                        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.15))))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(touch(width: proxy.size.width))
        }
        .animation(.easeInOut(duration: 0.4), value: index)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(.black)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: run) { await play() }
        .onChange(of: isHeld) { onHold(isHeld) }
        .sensoryFeedback(.selection, trigger: index)
        .accessibilityAction(.escape, onClose)
        .accessibilityScrollAction { edge in step(edge == .leading || edge == .top ? -1 : 1) }
        #if os(iOS)
        .statusBarHidden()
        #endif
    }

    private func play() async {
        if timed != index {
            (timed, spent, startedAt) = (index, 0, .now)
            withTransaction(Transaction(animation: nil)) { fill = 0 }
            // The empty bar has to be on screen before it starts filling.
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return }
        }
        guard run.isRunning else {
            let shown = min(spent + Date.now.timeIntervalSince(startedAt) / Self.seconds, 1)
            guard movesByItself, isReady else { return }
            spent = shown
            withAnimation(.linear(duration: 0.1)) { fill = shown }
            return
        }
        startedAt = .now
        let left = (1 - spent) * Self.seconds
        withAnimation(.linear(duration: left)) { fill = 1 }
        try? await Task.sleep(for: .seconds(left))
        if !Task.isCancelled, turnsPages, index < pages.count - 1 { index += 1 }
    }

    private func step(_ by: Int) {
        guard isReady else { return }
        let next = index + by
        if pages.indices.contains(next) { index = next }
    }

    private func touch(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if touchedAt == nil { touchedAt = .now }
                isHeld = true
            }
            .onEnded { value in
                let held = touchedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                (touchedAt, isHeld) = (nil, false)
                let (x, y) = (value.translation.width, value.translation.height)
                if y > 90, y > abs(x) { onClose() }
                else if abs(x) > 50 { step(x < 0 ? 1 : -1) }
                else if held < 0.35, abs(y) < 20 { step(value.location.x < width * 0.33 ? -1 : 1) }
            }
    }

    private var header: some View {
        VStack(alignment: .trailing, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(pages.indices, id: \.self) { i in
                    Capsule().fill(.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            if i < index || (i == index && !movesByItself) {
                                Capsule().fill(.white)
                            } else if i == index {
                                Capsule().fill(.white).scaleEffect(x: fill, anchor: .leading)
                            }
                        }
                        .animation(nil, value: index)
                        .clipShape(.capsule)
                        .frame(height: 4)
                }
            }
            .opacity(isReady ? 1 : 0)
            .accessibilityElement()
            .accessibilityLabel("Page \(index + 1) of \(pages.count)")
            Button("Close", systemImage: "xmark", action: onClose)
                .labelStyle(.iconOnly)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .opacity(isHeld ? 0 : 1)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .animation(.easeOut(duration: 0.2), value: isHeld)
        .frame(maxWidth: 760)
    }
}

// MARK: - Page building blocks

/// A page: its art fills the screen behind one message.
struct StoryPage<Art: View, Message: View>: View {
    var alignment: Alignment = .bottomLeading
    @ViewBuilder let art: Art
    @ViewBuilder let message: Message

    var body: some View {
        ZStack {
            art.ignoresSafeArea().accessibilityHidden(true)
            GeometryReader { proxy in
                // A phone on its side is lower than a message is tall: drawn at its height, then scaled.
                let scale = min(proxy.size.height / Self.minHeight, 1)
                message
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.3), radius: 10)
                    .padding(.horizontal, Theme.Spacing.xl)
                    .padding(.bottom, Theme.Spacing.xl * 2)
                    .frame(maxWidth: 760, maxHeight: .infinity, alignment: alignment)
                    .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                    .scaleEffect(scale)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }

    private static var minHeight: CGFloat { 640 }
}

/// The page's one number, counting up, between the line that announces it and those that
/// place it.
struct StoryMessage: View {
    let text: StoryText
    var alignment: HorizontalAlignment = .leading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var size = 92
    @State private var shown = 0.0
    @State private var isTold = false

    var body: some View {
        VStack(alignment: alignment, spacing: Theme.Spacing.s) {
            Text(text.kicker).font(.title2.bold())
            ViewThatFits(in: .horizontal) {
                number(size)
                number(size * 0.82)
                number(size * 0.66)
                number(size * 0.5)
            }
            if !text.caption.isEmpty {
                Text(text.caption.withBoundUnits).font(.title3.weight(.medium)).lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(isTold ? 1 : 0)
                    .offset(y: isTold || reduceMotion ? 0 : 14)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text.kicker) \(text.format(text.value)) \(text.unit). \(text.caption)")
        .onAppear {
            guard !reduceMotion else { return (shown, isTold) = (text.value, true) }
            withAnimation(.easeOut(duration: 1.6).delay(0.3)) { shown = text.value }
            withAnimation(.spring(duration: 0.6).delay(1.5)) { isTold = true }
        }
    }

    private func number(_ size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            // The final text holds the space, so nothing shifts or shrinks while it counts.
            Text(text.format(text.value)).hidden()
                .overlay(alignment: alignment == .leading ? .leading : .center) {
                    CountingText(value: shown, format: text.format)
                }
                .font(.system(size: size, weight: .heavy, design: .rounded))
                .tracking(-2)
            if !text.unit.isEmpty { Text(text.unit).font(.title.bold()) }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}

private struct CountingText: View, Animatable {
    var value: Double
    let format: (Double) -> String
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text(format(value)).fixedSize() }
}

/// Art drawn from the seconds since the page came up, off the main thread, and only as long
/// as it moves. With Reduce Motion it is there at its end.
struct StoryCanvas: View {
    /// When it stands still; nil for art that keeps moving.
    let duration: Double?
    let draw: @Sendable (inout GraphicsContext, CGSize, Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var isOver = false

    var body: some View {
        TimelineView(.animation(paused: isOver || reduceMotion)) { timeline in
            let time = isOver || reduceMotion ? duration ?? 2 : timeline.date.timeIntervalSince(start)
            Canvas(rendersAsynchronously: true) { context, size in draw(&context, size, time) }
        }
        .task {
            start = .now
            guard let duration else { return }
            try? await Task.sleep(for: .seconds(duration))
            isOver = true
        }
    }
}

nonisolated enum StoryCurve {
    /// 0 to 1 between `from` and `from + over`, slowing down.
    static func easeOut(_ time: Double, from: Double, over: Double) -> Double {
        let t = min(max((time - from) / over, 0), 1)
        return 1 - pow(1 - t, 3)
    }
}

/// A page's ground: its colour, deep enough for white text.
struct StoryGround: View {
    let color: Color
    var from: UnitPoint = .topLeading
    var to: UnitPoint = .bottomTrailing

    var body: some View {
        LinearGradient(colors: [color.mix(with: StoryGround.night, by: 0.25), color.mix(with: StoryGround.night, by: 0.78)],
                       startPoint: from, endPoint: to)
    }

    nonisolated static let night = Color(red: 0.07, green: 0.03, blue: 0.17)
}

extension Double {
    /// A year's distance: "6,204". Swims too, which only a single session tells in metres.
    var yearKm: String { formatted(.number.precision(.fractionLength(0))) }
}

/// Ends a story's last page.
struct WatchAgainButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text("Watch Again").frame(maxWidth: .infinity) }
            .buttonStyle(.glass)
            .controlSize(.large)
            .fontWeight(.semibold)
            .frame(maxWidth: 420)
    }
}

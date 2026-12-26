import SwiftUI

// MARK: - Mascot (draft)
//
// The tortoise on the Weeks on Plan card: no single day counts, it just keeps going. It
// repeats what the card says and adds nothing, never scolds, and lives on this card only.
// Everything about it is in this file.

struct StreakMascot: View {
    let mood: Mood

    nonisolated enum Mood: CaseIterable {
        /// The week can still be kept.
        case ready
        /// The week counts.
        case proud
        /// A break pinned in the season plan.
        case resting
        /// Nothing to do this week: nothing planned, or the week is out of reach.
        case waiting
    }

    /// A nod and a blink when it appears or its mood changes, then it is still.
    private struct Greeting {
        var nod = 0.0
        var blink = 0.0
    }

    private static let width: CGFloat = 92
    private static let box = CGSize(width: 120, height: 92)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: Greeting(), trigger: isShown) { [mood] view, greeting in
                let tortoise = Tortoise(mood: mood, nod: greeting.nod, blink: greeting.blink, shellColor: Theme.Palette.streak)
                view.overlay {
                    Canvas { context, size in
                        // Drawn facing right, shown facing the count on its left.
                        context.translateBy(x: size.width, y: 0)
                        context.scaleBy(x: -size.width / Self.box.width, y: size.height / Self.box.height)
                        tortoise.draw(in: &context)
                    }
                }
            } keyframes: { _ in
                KeyframeTrack(\.nod) {
                    LinearKeyframe(0, duration: 0.5)
                    SpringKeyframe(1, duration: 0.35)
                    SpringKeyframe(0, duration: 0.6)
                }
                KeyframeTrack(\.blink) {
                    LinearKeyframe(0, duration: 1.3)
                    LinearKeyframe(1, duration: 0.08)
                    LinearKeyframe(0, duration: 0.12)
                }
            }
            .id(mood)
            .transition(.opacity)
            .animation(.snappy, value: mood)
            .frame(width: Self.width, height: Self.width * Self.box.height / Self.box.width)
            .onAppear { if !reduceMotion { isShown = true } }
            .onChange(of: mood) { if !reduceMotion { isShown.toggle() } }
            .accessibilityHidden(true)
    }
}

extension PlanStreak {
    /// Read off the running week, as `thisWeek` words it.
    var mood: StreakMascot.Mood {
        switch current?.state {
        case .kept: .proud
        case .paused where current?.isBreak == true: .resting
        case .open where isInReach: .ready
        default: .waiting
        }
    }
}

// MARK: - Drawing

/// Drawn in a 120 × 92 box, facing right, the ground at y 88.
private nonisolated struct Tortoise {
    let mood: StreakMascot.Mood
    let nod: Double
    let blink: Double
    let shellColor: Color

    private static let skin = Color.appAdaptive(light: 0x6CC39A, dark: 0x74CDA3)
    private static let skinShade = Color.appAdaptive(light: 0x4DA57E, dark: 0x4FA680)
    private static let plate = Color.appAdaptive(light: 0xC93A14, dark: 0xDB5426)
    private static let rim = Color.appAdaptive(light: 0xFFC27A, dark: 0xFFCB8A)
    private static let cap = Color.appAdaptive(light: 0x2F6FED, dark: 0x4C8BFF)
    private static let capShade = Color.appAdaptive(light: 0x1F55C4, dark: 0x356FDB)
    private static let ink = Color.appAdaptive(light: 0x1F2A2E, dark: 0x16201F)
    private static let blush = Color(red: 1, green: 0.45, blue: 0.4).opacity(0.45)

    private var isDown: Bool { mood == .resting || mood == .waiting }
    /// How far the shell sinks when it sits.
    private var drop: Double { isDown ? 13 : 0 }

    private var head: CGPoint {
        switch mood {
        case .ready: CGPoint(x: 94, y: 34)
        case .proud: CGPoint(x: 92, y: 28)
        case .resting: CGPoint(x: 96, y: 71)
        case .waiting: CGPoint(x: 93, y: 45)
        }
    }

    private var tilt: Angle {
        switch mood {
        case .ready: .degrees(2)
        case .proud: .degrees(-10)
        case .resting: .degrees(6)
        case .waiting: .degrees(-5)
        }
    }

    func draw(in context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 12, y: 84, width: 96, height: 7)), with: .color(.primary.opacity(0.08)))
        legs(&context, far: true)
        neck(&context)
        legs(&context, far: false)
        shell(&context)
        var front = context
        front.translateBy(x: head.x, y: head.y - nod * (mood == .resting ? 1 : 3))
        front.rotate(by: tilt)
        face(&front)
        if mood == .resting {
            // Off duty: the cap hangs on the shell.
            var hook = context
            hook.translateBy(x: 53, y: 43.5)
            hook.rotate(by: .degrees(6))
            cap(&hook)
            snooze(&context)
        }
        if mood == .proud { sparkles(&context) }
    }

    private func legs(_ context: inout GraphicsContext, far: Bool) {
        let color = far ? Self.skinShade : Self.skin
        // A sitting tortoise shows its feet, a standing one its legs, `ready` in mid-step.
        let hips: [(x: Double, foot: Double)] = far
            ? [(36, mood == .ready ? 43 : 38), (66, mood == .ready ? 60 : 68)]
            : [(26, mood == .ready ? 20 : 25), (74, mood == .ready ? 83 : 75)]
        for hip in hips {
            var leg = Path()
            leg.move(to: CGPoint(x: hip.x, y: isDown ? 80 : 66))
            leg.addLine(to: CGPoint(x: hip.foot, y: 81))
            context.stroke(leg, with: .color(color), style: StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round))
        }
        if far {
            var tail = Path()
            tail.move(to: CGPoint(x: 16, y: 60 + drop))
            tail.addQuadCurve(to: CGPoint(x: 5, y: 70 + drop), control: CGPoint(x: 8, y: 63 + drop))
            tail.addQuadCurve(to: CGPoint(x: 20, y: 70 + drop), control: CGPoint(x: 12, y: 72 + drop))
            context.fill(tail, with: .color(color))
        }
    }

    private func neck(_ context: inout GraphicsContext) {
        var neck = Path()
        neck.move(to: CGPoint(x: 66, y: 62 + drop))
        neck.addQuadCurve(to: CGPoint(x: head.x - 1, y: head.y + 6), control: CGPoint(x: 86, y: 62 + drop))
        context.stroke(neck, with: .color(Self.skinShade), style: StrokeStyle(lineWidth: 15, lineCap: .round))
    }

    private func shell(_ context: inout GraphicsContext) {
        var c = context
        c.translateBy(x: 0, y: drop)
        var dome = Path()
        dome.move(to: CGPoint(x: 13, y: 64))
        dome.addCurve(to: CGPoint(x: 48, y: 19), control1: CGPoint(x: 13, y: 38), control2: CGPoint(x: 27, y: 19))
        dome.addCurve(to: CGPoint(x: 83, y: 64), control1: CGPoint(x: 69, y: 19), control2: CGPoint(x: 83, y: 38))
        dome.closeSubpath()
        c.fill(dome, with: .color(shellColor))

        var plates = c
        plates.clip(to: dome)
        var middle = Path()
        middle.addLines([CGPoint(x: 38, y: 31), CGPoint(x: 58, y: 31), CGPoint(x: 66, y: 44), CGPoint(x: 58, y: 57),
                         CGPoint(x: 38, y: 57), CGPoint(x: 30, y: 44)])
        middle.closeSubpath()
        plates.fill(middle, with: .color(Self.plate))
        plates.stroke(middle, with: .color(Self.plate), style: StrokeStyle(lineWidth: 5, lineJoin: .round))
        for side in [-1.0, 1.0] {
            var edge = Path()
            edge.addLines([CGPoint(x: 48 + side * 29, y: 34), CGPoint(x: 48 + side * 25, y: 44), CGPoint(x: 48 + side * 31, y: 56),
                           CGPoint(x: 48 + side * 45, y: 56), CGPoint(x: 48 + side * 45, y: 34)])
            edge.closeSubpath()
            plates.fill(edge, with: .color(Self.plate))
            plates.stroke(edge, with: .color(Self.plate), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
        }
        var shine = Path()
        shine.move(to: CGPoint(x: 24, y: 40))
        shine.addQuadCurve(to: CGPoint(x: 40, y: 24.5), control: CGPoint(x: 28, y: 28))
        c.stroke(shine, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineCap: .round))

        c.fill(Path(roundedRect: CGRect(x: 8, y: 59, width: 80, height: 11), cornerRadius: 5.5), with: .color(Self.rim))
    }

    // MARK: Face, around (0, 0)

    private func face(_ c: inout GraphicsContext) {
        let skull = Path(roundedRect: CGRect(x: -17, y: -16, width: 36, height: 32), cornerRadius: 15.5, style: .continuous)
        c.fill(skull, with: .color(Self.skin))
        if mood != .resting { cap(&c) }
        for x in [-9.0, 14] { c.fill(Path(ellipseIn: CGRect(x: x - 3, y: 4, width: 6, height: 4)), with: .color(Self.blush)) }
        for x in [-4.0, 9] { eye(&c, x: x) }
        mouth(&c)
    }

    /// A cyclist's cap, its peak over the eyes.
    private func cap(_ c: inout GraphicsContext) {
        var crown = c
        crown.clip(to: Path(CGRect(x: -24, y: -24, width: 48, height: 17)))
        let dome = Path(ellipseIn: CGRect(x: -18.5, y: -20, width: 38, height: 30))
        crown.fill(dome, with: .color(Self.cap))
        crown.clip(to: dome)
        crown.fill(Path(CGRect(x: 1, y: -24, width: 6, height: 20)), with: .color(Self.rim))
        var peak = Path()
        peak.move(to: CGPoint(x: -3, y: -9))
        peak.addQuadCurve(to: CGPoint(x: 26, y: -8.5), control: CGPoint(x: 15, y: -13))
        peak.addQuadCurve(to: CGPoint(x: -3, y: -6), control: CGPoint(x: 14, y: -5.5))
        peak.closeSubpath()
        c.fill(peak, with: .color(Self.capShade))
        c.stroke(peak, with: .color(Self.capShade), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
    }

    private func eye(_ c: inout GraphicsContext, x: Double) {
        let line = StrokeStyle(lineWidth: 2.4, lineCap: .round)
        switch mood {
        case .proud, .resting:
            // Closed: an arch when it smiles, a bow when it sleeps.
            let bend = mood == .proud ? -4.5 : 3.5
            var lid = Path()
            lid.move(to: CGPoint(x: x - 3.4, y: 0.5))
            lid.addQuadCurve(to: CGPoint(x: x + 3.4, y: 0.5), control: CGPoint(x: x, y: 0.5 + bend))
            c.stroke(lid, with: .color(Self.ink), style: line)
        case .ready, .waiting:
            let height = max(8.4 * (1 - blink), 1.6)
            c.fill(Path(ellipseIn: CGRect(x: x - 3.4, y: -height / 2, width: 6.8, height: height)), with: .color(Self.ink))
            guard blink < 0.5 else { return }
            let glint = mood == .waiting ? CGPoint(x: x - 1.2, y: -3.2) : CGPoint(x: x + 0.2, y: -2.8)
            c.fill(Path(ellipseIn: CGRect(x: glint.x, y: glint.y, width: 2.6, height: 2.6)), with: .color(.white))
        }
    }

    private func mouth(_ c: inout GraphicsContext) {
        var smile = Path()
        if mood == .proud {
            smile.move(to: CGPoint(x: -2, y: 5))
            smile.addLine(to: CGPoint(x: 7, y: 5))
            smile.addQuadCurve(to: CGPoint(x: -2, y: 5), control: CGPoint(x: 2.5, y: 14))
            c.fill(smile, with: .color(Self.ink))
            c.stroke(smile, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        } else {
            let half = mood == .ready ? 4.0 : 2.6
            smile.move(to: CGPoint(x: 2.5 - half, y: 6.5))
            smile.addQuadCurve(to: CGPoint(x: 2.5 + half, y: 6.5), control: CGPoint(x: 2.5, y: mood == .ready ? 11 : 9))
            c.stroke(smile, with: .color(Self.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    // MARK: Around it

    private func snooze(_ context: inout GraphicsContext) {
        for (x, y, size) in [(98.0, 44.0, 6.0), (107, 30, 8.5)] {
            // Mirrored like everything else, so the z is drawn the other way round.
            var z = Path()
            z.addLines([CGPoint(x: x + size, y: y), CGPoint(x: x, y: y), CGPoint(x: x + size, y: y + size), CGPoint(x: x, y: y + size)])
            context.stroke(z, with: .color(.secondary.opacity(0.7)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
    }

    private func sparkles(_ context: inout GraphicsContext) {
        for (x, y, r) in [(64.0, 9.0, 5.0), (52, 6, 3), (113, 52, 3.5)] {
            var star = Path()
            star.move(to: CGPoint(x: x, y: y - r))
            for (dx, dy) in [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)] {
                star.addQuadCurve(to: CGPoint(x: x + dx * r, y: y + dy * r), control: CGPoint(x: x, y: y))
            }
            context.fill(star, with: .color(Self.rim))
        }
    }
}

import SwiftUI

// MARK: - Mascot (draft)
//
// The squirrel on the Weeks on Plan card: it gathers one week after the other. It repeats
// what stands beside it and adds nothing, never scolds, and lives on this card and in the
// year in review only.
// Everything about it is in this file.

struct StreakMascot: View {
    let mood: Mood
    var width: CGFloat = 92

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

    /// A nod, a flick of the tail and a blink when it appears or its mood changes, then it is still.
    private struct Greeting {
        var nod = 0.0
        var blink = 0.0
    }

    private static let box = CGSize(width: 120, height: 92)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: Greeting(), trigger: isShown) { [mood] view, greeting in
                let squirrel = Squirrel(mood: mood, nod: greeting.nod, blink: greeting.blink)
                view.overlay {
                    Canvas { context, size in
                        // Drawn facing right, shown facing the count on its left.
                        context.translateBy(x: size.width, y: 0)
                        context.scaleBy(x: -size.width / Self.box.width, y: size.height / Self.box.height)
                        squirrel.draw(in: &context)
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
            .frame(width: width, height: width * Self.box.height / Self.box.width)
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
private nonisolated struct Squirrel {
    let mood: StreakMascot.Mood
    let nod: Double
    let blink: Double

    private static let fur = Color.appAdaptive(light: 0xD0703A, dark: 0xDE7F48)
    private static let furShade = Color.appAdaptive(light: 0xA9532A, dark: 0xB86236)
    private static let cream = Color.appAdaptive(light: 0xFFE6C9, dark: 0xFFE3C2)
    private static let earInside = Color.appAdaptive(light: 0xF2B496, dark: 0xF0AE8E)
    private static let band = Color.appAdaptive(light: 0x2F6FED, dark: 0x4C8BFF)
    private static let nut = Color.appAdaptive(light: 0xE8AE55, dark: 0xF0BA66)
    private static let nutCap = Color.appAdaptive(light: 0x7A4A24, dark: 0x8F5A30)
    private static let ink = Color.appAdaptive(light: 0x2B1D17, dark: 0x21150F)
    private static let blush = Color(red: 1, green: 0.42, blue: 0.36).opacity(0.4)

    private var head: CGPoint {
        switch mood {
        case .ready: CGPoint(x: 74, y: 35)
        case .proud: CGPoint(x: 70, y: 36)
        case .resting: CGPoint(x: 86, y: 68)
        case .waiting: CGPoint(x: 72, y: 39)
        }
    }

    private var tilt: Angle {
        switch mood {
        case .ready: .degrees(3)
        case .proud: .degrees(-7)
        case .resting: .degrees(8)
        case .waiting: .degrees(-4)
        }
    }

    func draw(in context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 14, y: 84, width: 94, height: 7)), with: .color(.primary.opacity(0.08)))
        if mood == .resting {
            curledUp(&context)
        } else {
            tail(&context, along: Self.raisedTail, pivot: CGPoint(x: 50, y: 82))
            sitting(&context)
        }
    }

    private func sitting(_ context: inout GraphicsContext) {
        if mood == .proud { arm(&context, [CGPoint(x: 60, y: 60), CGPoint(x: 46, y: 54), CGPoint(x: 41, y: 42)]) }

        var body = Path()
        body.move(to: CGPoint(x: 68, y: 44))
        body.addCurve(to: CGPoint(x: 87, y: 87), control1: CGPoint(x: 86, y: 48), control2: CGPoint(x: 92, y: 72))
        body.addLine(to: CGPoint(x: 50, y: 87))
        body.addCurve(to: CGPoint(x: 68, y: 44), control1: CGPoint(x: 42, y: 70), control2: CGPoint(x: 52, y: 47))
        context.fill(body, with: .color(Self.fur))
        var belly = context
        belly.clip(to: body)
        belly.fill(Path(ellipseIn: CGRect(x: 65, y: 46, width: 23, height: 44)), with: .color(Self.cream))

        for (x, y, color) in [(75.0, 82.0, Self.furShade), (54, 82, Self.furShade)] {
            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: 21, height: 7), cornerRadius: 3.5), with: .color(color))
        }
        // The thigh, the squirrel's own silhouette in front of the belly.
        context.fill(Path(ellipseIn: CGRect(x: 45, y: 62, width: 25, height: 24)), with: .color(Self.furShade))
        context.fill(Path(ellipseIn: CGRect(x: 44, y: 61, width: 25, height: 24)), with: .color(Self.fur))

        face(&context)

        switch mood {
        case .ready:
            acorn(&context, at: CGPoint(x: 86, y: 65), size: 1, angle: .degrees(-8))
            arm(&context, [CGPoint(x: 65, y: 60), CGPoint(x: 70, y: 70), CGPoint(x: 80, y: 68)])
            arm(&context, [CGPoint(x: 88, y: 59), CGPoint(x: 95, y: 63), CGPoint(x: 93, y: 68)])
        case .proud:
            acorn(&context, at: CGPoint(x: 103, y: 32), size: 1.1, angle: .degrees(14))
            arm(&context, [CGPoint(x: 81, y: 60), CGPoint(x: 95, y: 55), CGPoint(x: 100, y: 41)])
            sparkles(&context)
        case .waiting:
            acorn(&context, at: CGPoint(x: 104, y: 80), size: 1, angle: .degrees(62))
            arm(&context, [CGPoint(x: 64, y: 61), CGPoint(x: 67, y: 71), CGPoint(x: 75, y: 73)])
            arm(&context, [CGPoint(x: 86, y: 61), CGPoint(x: 87, y: 70), CGPoint(x: 80, y: 74)])
        case .resting: break
        }
    }

    /// Off duty: rolled up, its tail for a blanket.
    private func curledUp(_ context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 20, y: 44, width: 70, height: 45)), with: .color(Self.fur))
        face(&context)
        context.fill(Path(roundedRect: CGRect(x: 72, y: 81, width: 22, height: 7), cornerRadius: 3.5), with: .color(Self.furShade))
        tail(&context, along: Self.blanketTail, pivot: CGPoint(x: 18, y: 80))
        for (x, y, size) in [(84.0, 37.0, 5.5), (93, 22, 8)] {
            // Mirrored like everything else, so the z is drawn the other way round.
            var z = Path()
            z.addLines([CGPoint(x: x + size, y: y), CGPoint(x: x, y: y), CGPoint(x: x + size, y: y + size), CGPoint(x: x, y: y + size)])
            context.stroke(z, with: .color(.secondary.opacity(0.7)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: Tail

    private typealias Knot = (x: Double, y: Double, radius: Double)
    private static let raisedTail: [Knot] = [(54, 82, 5), (39, 79, 10), (26, 65, 15), (23, 45, 17.5), (28, 26, 16), (21, 14, 10.5), (10, 18, 5.5)]
    private static let blanketTail: [Knot] = [(30, 82, 5), (18, 74, 9), (20, 58, 13), (36, 50, 15), (54, 55, 14.5), (66, 68, 11), (68, 80, 6)]

    /// A plume as wide as its knots say, with a lighter streak along it.
    private func tail(_ context: inout GraphicsContext, along knots: [Knot], pivot: CGPoint) {
        var c = context
        c.translateBy(x: pivot.x, y: pivot.y)
        c.rotate(by: .degrees(mood == .resting ? 0 : -5 * nod))
        c.translateBy(x: -pivot.x, y: -pivot.y)
        c.fill(Self.plume(knots, width: 1), with: .color(Self.furShade))
        c.fill(Self.plume(Array(knots.dropFirst(2)), width: 0.5), with: .color(Self.fur))
        c.fill(Self.plume(Array(knots.suffix(3)), width: 0.42), with: .color(Self.cream))
    }

    /// Circles along a Catmull-Rom curve through the knots.
    private static func plume(_ knots: [Knot], width: Double) -> Path {
        var path = Path()
        for i in 0..<(knots.count - 1) {
            let k = [knots[max(i - 1, 0)], knots[i], knots[i + 1], knots[min(i + 2, knots.count - 1)]]
            for step in 0...14 {
                let t = Double(step) / 14
                func at(_ value: (Knot) -> Double) -> Double {
                    let v = k.map(value)
                    return 0.5 * (2 * v[1] + (v[2] - v[0]) * t + (2 * v[0] - 5 * v[1] + 4 * v[2] - v[3]) * t * t
                        + (3 * v[1] - v[0] - 3 * v[2] + v[3]) * t * t * t)
                }
                let r = at(\.radius) * width
                path.addEllipse(in: CGRect(x: at(\.x) - r, y: at(\.y) - r, width: 2 * r, height: 2 * r))
            }
        }
        return path
    }

    // MARK: Head

    private func face(_ context: inout GraphicsContext) {
        var c = context
        c.translateBy(x: head.x, y: head.y - nod * (mood == .resting ? 1 : 3))
        c.rotate(by: tilt)
        ear(&c, base: CGPoint(x: -11, y: -9), lean: -5, color: Self.furShade)
        ear(&c, base: CGPoint(x: 13, y: -10), lean: 4, color: Self.fur)
        let skull = Path(roundedRect: CGRect(x: -20, y: -17, width: 42, height: 34), cornerRadius: 16.5, style: .continuous)
        c.fill(skull, with: .color(Self.fur))

        var inside = c
        inside.clip(to: skull)
        inside.fill(Path(ellipseIn: CGRect(x: -8, y: 2, width: 26, height: 20)), with: .color(Self.cream))
        // A runner's headband.
        var band = Path()
        band.move(to: CGPoint(x: -22, y: -7))
        band.addQuadCurve(to: CGPoint(x: 24, y: -8), control: CGPoint(x: 2, y: -14))
        inside.stroke(band, with: .color(Self.band), lineWidth: 6)
        inside.fill(Path(ellipseIn: CGRect(x: 2.5, y: -13.5, width: 5, height: 5)), with: .color(Self.cream))

        for x in [-15.0, 14.5] { c.fill(Path(ellipseIn: CGRect(x: x, y: 4, width: 6.5, height: 4.4)), with: .color(Self.blush)) }
        for x in [-6.0, 14] { eye(&c, x: x) }
        mouth(&c)
    }

    /// A pointed ear with the tuft of a red squirrel.
    private func ear(_ c: inout GraphicsContext, base: CGPoint, lean: Double, color: Color) {
        func shape(_ scale: Double) -> Path {
            var ear = Path()
            ear.move(to: CGPoint(x: base.x - 7 * scale, y: base.y))
            ear.addQuadCurve(to: CGPoint(x: base.x + lean, y: base.y - 18 * scale), control: CGPoint(x: base.x - 8 * scale, y: base.y - 11 * scale))
            ear.addQuadCurve(to: CGPoint(x: base.x + 7 * scale, y: base.y), control: CGPoint(x: base.x + 9 * scale, y: base.y - 11 * scale))
            ear.closeSubpath()
            return ear
        }
        c.fill(shape(1), with: .color(color))
        // The tuft: one long hair over two short ones.
        for (side, length) in [(-1.6, 5.0), (0, 8), (1.6, 5)] {
            var hair = Path()
            hair.move(to: CGPoint(x: base.x + lean * 0.9, y: base.y - 13))
            hair.addLine(to: CGPoint(x: base.x + lean * 1.25 + side, y: base.y - 14.5 - length))
            c.stroke(hair, with: .color(Self.furShade), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        }
        c.fill(shape(0.58), with: .color(Self.earInside))
    }

    private func eye(_ c: inout GraphicsContext, x: Double) {
        let line = StrokeStyle(lineWidth: 2.5, lineCap: .round)
        switch mood {
        case .proud, .resting:
            // Closed: an arch when it smiles, a bow when it sleeps.
            let bend = mood == .proud ? -5.0 : 4
            var lid = Path()
            lid.move(to: CGPoint(x: x - 3.8, y: 1))
            lid.addQuadCurve(to: CGPoint(x: x + 3.8, y: 1), control: CGPoint(x: x, y: 1 + bend))
            c.stroke(lid, with: .color(Self.ink), style: line)
        case .ready, .waiting:
            let height = max(9.4 * (1 - blink), 1.6)
            c.fill(Path(ellipseIn: CGRect(x: x - 3.7, y: 0.4 - height / 2, width: 7.4, height: height)), with: .color(Self.ink))
            guard blink < 0.5 else { return }
            let glint = mood == .waiting ? CGPoint(x: x - 1.6, y: -3.2) : CGPoint(x: x + 0.2, y: -3)
            c.fill(Path(ellipseIn: CGRect(x: glint.x, y: glint.y, width: 3, height: 3)), with: .color(.white))
        }
    }

    private func mouth(_ c: inout GraphicsContext) {
        c.fill(Path(roundedRect: CGRect(x: 2, y: 3.6, width: 5.4, height: 3.8), cornerRadius: 1.9), with: .color(Self.ink))
        let line = StrokeStyle(lineWidth: 1.8, lineCap: .round)
        if mood == .proud {
            var laugh = Path()
            laugh.move(to: CGPoint(x: -0.5, y: 9))
            laugh.addLine(to: CGPoint(x: 10, y: 9))
            laugh.addQuadCurve(to: CGPoint(x: -0.5, y: 9), control: CGPoint(x: 4.7, y: 19))
            c.fill(laugh, with: .color(Self.ink))
            c.stroke(laugh, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        }
        if mood == .proud || mood == .ready {
            c.fill(Path(roundedRect: CGRect(x: 2.5, y: 9.2, width: 4.4, height: 3.8), cornerRadius: 1.2), with: .color(.white))
        }
        guard mood != .proud else { return }
        let half = mood == .resting ? 2.6 : 3.4
        for side in [-1.0, 1] {
            var smile = Path()
            smile.move(to: CGPoint(x: 4.7, y: 8.6))
            smile.addQuadCurve(to: CGPoint(x: 4.7 + side * half * 1.3, y: 8.4), control: CGPoint(x: 4.7 + side * half * 0.8, y: 11.4))
            c.stroke(smile, with: .color(Self.ink), style: line)
        }
    }

    // MARK: Around it

    private func arm(_ c: inout GraphicsContext, _ points: [CGPoint]) {
        var arm = Path()
        arm.move(to: points[0])
        arm.addQuadCurve(to: points[2], control: points[1])
        c.stroke(arm, with: .color(Self.furShade), style: StrokeStyle(lineWidth: 7, lineCap: .round))
    }

    private func acorn(_ context: inout GraphicsContext, at point: CGPoint, size: Double, angle: Angle) {
        var c = context
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: angle)
        c.scaleBy(x: size, y: size)
        var nut = Path()
        nut.move(to: CGPoint(x: -6, y: -2))
        nut.addCurve(to: CGPoint(x: 0, y: 10), control1: CGPoint(x: -6.5, y: 5), control2: CGPoint(x: -2.5, y: 8))
        nut.addCurve(to: CGPoint(x: 6, y: -2), control1: CGPoint(x: 2.5, y: 8), control2: CGPoint(x: 6.5, y: 5))
        c.fill(nut, with: .color(Self.nut))
        var stem = Path()
        stem.move(to: CGPoint(x: 0, y: -7))
        stem.addLine(to: CGPoint(x: 1, y: -10.5))
        c.stroke(stem, with: .color(Self.nutCap), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        c.fill(Path(roundedRect: CGRect(x: -7.6, y: -8, width: 15.2, height: 7.4), cornerRadii: .init(topLeading: 6, bottomLeading: 3, bottomTrailing: 3, topTrailing: 6)), with: .color(Self.nutCap))
        var shine = Path()
        shine.move(to: CGPoint(x: -3, y: 1.5))
        shine.addLine(to: CGPoint(x: -2.2, y: 4.5))
        c.stroke(shine, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }

    private func sparkles(_ context: inout GraphicsContext) {
        for (x, y, r) in [(113.0, 14.0, 5.0), (92, 12, 3), (115, 48, 3.5)] {
            var star = Path()
            star.move(to: CGPoint(x: x, y: y - r))
            for (dx, dy) in [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)] {
                star.addQuadCurve(to: CGPoint(x: x + dx * r, y: y + dy * r), control: CGPoint(x: x, y: y))
            }
            context.fill(star, with: .color(Self.nut))
        }
    }
}

import SwiftUI

// MARK: - Mascot
//
// The `Squirrel` beside the streak on the This Week card and its page: it gathers one week
// after the other. It repeats what stands beside it and adds nothing, never scolds, and lives
// there and in the year in review only.

struct StreakMascot: View {
    let mood: Mood
    let width: CGFloat
    /// It looks at the text beside it.
    let facesLeft: Bool

    nonisolated enum Mood: CaseIterable {
        /// The week can still be kept.
        case ready
        /// The week counts.
        case proud
        /// A break pinned in the season plan.
        case resting
        /// Nothing to hold on to: no goal, or not enough planned with days left to change that.
        case waiting
        /// The weekend has come and what is planned no longer reaches the goal.
        case sad
    }

    /// A nod, a flick of the tail and a blink when it appears or its mood changes, then it is still.
    private struct Greeting {
        var nod = 0.0
        var blink = 0.0
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: Greeting(), trigger: isShown) { [mood, facesLeft] view, greeting in
                view.overlay {
                    Canvas { context, size in
                        let scale = size.width / Squirrel.box.width
                        var around = context
                        around.scaleBy(x: scale, y: scale)
                        around.translateBy(x: facesLeft ? Squirrel.box.maxX : -Squirrel.box.minX, y: -Squirrel.box.minY)
                        around.fill(Path(ellipseIn: CGRect(x: facesLeft ? -40 : -48, y: -3, width: 88, height: 7)), with: .color(.primary.opacity(0.08)))
                        Squirrel(pose: mood.pose.greeting(nod: greeting.nod, blink: greeting.blink))
                            .draw(in: context, rect: CGRect(origin: .zero, size: size), facesLeft: facesLeft)
                        mood.drawExtras(in: around, facesLeft: facesLeft)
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
            .frame(width: width, height: width * Squirrel.box.height / Squirrel.box.width)
            .onAppear { if !reduceMotion { isShown = true } }
            .onChange(of: mood) { if !reduceMotion { isShown.toggle() } }
            .accessibilityHidden(true)
    }
}

extension PlanStreak {
    /// Read off the running week, as `ThisWeek.message` words it. An unplanned week starts
    /// out of reach, so it takes the weekend to be sad about it.
    func mood(today: Date = .now) -> StreakMascot.Mood {
        let isWeekend = current.flatMap { Calendar.current.date(byAdding: .day, value: 5, to: $0.start) }.map { today >= $0 } ?? false
        return switch current?.state {
        case .kept: .proud
        case .paused where current?.isBreak == true: .resting
        case .open where isInReach: .ready
        case .open where isWeekend: .sad
        default: .waiting
        }
    }
}

private nonisolated extension StreakMascot.Mood {
    var pose: SquirrelPose {
        switch self {
        case .ready: .ready
        case .proud: .proud
        case .resting: .resting
        case .waiting: .waiting
        case .sad: .sad
        }
    }

    /// Sparkles around the acorn held up, and the z of a sleeper; x runs from the squirrel's middle towards its back.
    func drawExtras(in context: GraphicsContext, facesLeft: Bool) {
        switch self {
        case .proud:
            for (x, y, r) in [(-51.0, -77.0, 5.0), (-30, -76, 3), (-52, -42, 3.5)] {
                let x = facesLeft ? x : -x
                let star = Path { path in
                    path.move(to: CGPoint(x: x, y: y - r))
                    for (dx, dy) in [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)] {
                        path.addQuadCurve(to: CGPoint(x: x + dx * r, y: y + dy * r), control: CGPoint(x: x, y: y))
                    }
                }
                context.fill(star, with: .color(Squirrel.nut))
            }
        case .resting:
            for (x, y, size) in [(-36.0, -59.0, 5.5), (-46, -74, 8)] {
                let x = facesLeft ? x : -x - size
                let z = Path { $0.addLines([CGPoint(x: x, y: y), CGPoint(x: x + size, y: y), CGPoint(x: x, y: y + size), CGPoint(x: x + size, y: y + size)]) }
                context.stroke(z, with: .color(.secondary.opacity(0.7)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
        case .ready, .waiting, .sad: break
        }
    }
}

private nonisolated extension SquirrelPose {
    /// A nod, the raised tail swinging out from its root, the eyes shut for a moment.
    func greeting(nod: Double, blink: Double) -> SquirrelPose {
        var pose = self
        pose.tilt += 6 * nod
        pose.head.y += nod
        pose.lid = max(lid, blink)
        guard !isCurledUp else { return pose }
        pose.tail = tail.enumerated().map { i, knot in
            (knot.x - 5 * nod * Double(i * i) / Double(tail.count * tail.count), knot.y, knot.r)
        }
        return pose
    }
}

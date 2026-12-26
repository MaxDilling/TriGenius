import SwiftUI

// MARK: - Mascot
//
// The `Squirrel` on the Weeks on Plan card: it gathers one week after the other. It repeats
// what stands beside it and adds nothing, never scolds, and lives on this card and in the
// year in review only.

struct StreakMascot: View {
    let mood: Mood
    private static let width: CGFloat = 92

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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: Greeting(), trigger: isShown) { [mood] view, greeting in
                view.overlay {
                    Canvas { context, size in
                        // Facing the count on its left.
                        Squirrel(pose: mood.pose.greeting(nod: greeting.nod, blink: greeting.blink))
                            .draw(in: context, rect: CGRect(origin: .zero, size: size), facesLeft: true)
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
            .frame(width: Self.width, height: Self.width * Squirrel.box.height / Squirrel.box.width)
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

private nonisolated extension StreakMascot.Mood {
    var pose: SquirrelPose {
        switch self {
        case .ready: .ready
        case .proud: .proud
        case .resting: .resting
        case .waiting: .waiting
        }
    }
}

private nonisolated extension SquirrelPose {
    /// The nose down, the tail swinging out from its root, the eye shut for a moment.
    func greeting(nod: Double, blink: Double) -> SquirrelPose {
        var pose = self
        pose.tilt += 7 * nod
        pose.lid = max(lid, blink)
        pose.tail = tail.enumerated().map { i, knot in
            (knot.x - 9 * nod * Double(i * i) / Double(tail.count * tail.count), knot.y, knot.r)
        }
        return pose
    }
}

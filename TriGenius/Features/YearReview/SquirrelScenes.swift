import SwiftUI

// MARK: - The squirrel in the story
//
// One small scene per page it is on; without gamification there is none.

private nonisolated extension Squirrel {
    /// Where to draw it so that its box is as wide as `width`, its ground at `ground`.
    static func rect(x: Double, ground: Double, width: Double) -> CGRect {
        let scale = width / box.width
        return CGRect(x: x, y: ground - (200 - box.minY) * scale, width: width, height: box.height * scale)
    }

    /// A point of a pose where it lands in such a rect.
    static func place(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        let scale = rect.width / box.width
        return CGPoint(x: rect.minX + (point.x - box.minX) * scale, y: rect.minY + (point.y - box.minY) * scale)
    }
}

private nonisolated extension GraphicsContext {
    func shadow(under rect: CGRect, ground: Double) {
        fill(Path(ellipseIn: CGRect(x: rect.minX + rect.width * 0.2, y: ground - 3, width: rect.width * 0.6, height: 8)), with: .color(.black.opacity(0.22)))
    }
}

/// An acorn per week, the last one set down by the squirrel.
struct AcornScene: View {
    let weeks: Int
    private static nonisolated let perRow = 7

    var body: some View {
        StoryCanvas(duration: 2.7) { [weeks] context, size, time in
            let ground = size.height - 8, width = min(size.width * 0.52, 200)
            // The squirrel and the row beside it, in the middle together.
            let scale = width / Squirrel.box.width, pitch = 32 * scale
            let home = Squirrel.rect(x: (size.width - 0.9 * width - Double(Self.perRow + 1) * pitch) / 2, ground: ground, width: width)
            let last = SquirrelPose.placing.acorn.map { Squirrel.place(CGPoint(x: $0.x, y: $0.y), in: home) } ?? .zero

            // The oldest weeks fill the upper rows, clear of its head; the last row grows towards it.
            let running = (weeks - 1) % Self.perRow
            for i in 0..<(weeks - 1) {
                let fromEnd = weeks - 2 - i
                let (row, column) = fromEnd < running ? (0, fromEnd + 1) : ((fromEnd - running) / Self.perRow + 1, (fromEnd - running) % Self.perRow + 1)
                let grown = StoryCurve.easeOut(time, from: 0.2 + Double(i) / Double(weeks), over: 0.35)
                if grown > 0 {
                    Squirrel.acorn(in: context, at: CGPoint(x: last.x + Double(column) * pitch, y: last.y - Double(row) * 50 * scale), scale: scale * grown)
                }
            }

            let arrived = min(max((time - 0.4) / 1.5, 0), 1), placed = StoryCurve.easeOut(time, from: 1.95, over: 0.6)
            let hop = abs(sin(arrived * 4 * .pi)) * 14 * scale
            let rect = home.offsetBy(dx: -(1 - arrived) * (home.maxX + 60), dy: -hop)
            context.shadow(under: rect.offsetBy(dx: 0, dy: hop), ground: ground)
            Squirrel(pose: .carrying.blended(to: .placing, by: placed)).draw(in: context, rect: rect)
        }
        .accessibilityHidden(true)
    }
}

/// Through the tape with both arms up.
struct FinishScene: View {
    var body: some View {
        StoryCanvas(duration: 2.4) { context, size, time in
            let ground = size.height - 8, width = size.height / Squirrel.box.height * Squirrel.box.width
            let scale = width / Squirrel.box.width
            let home = Squirrel.rect(x: (size.width - width) / 2, ground: ground - 10 * scale, width: width)
            let chest = Squirrel.place(CGPoint(x: 165, y: 98), in: home), line = chest.x - 168 * scale
            let gold = Color.appAdaptive(light: 0xF2B632, dark: 0xF7C24A)

            // At one speed over the line; behind it the leap.
            let way = home.maxX + 60, speed = way / 1.5
            let ahead = max(way - speed * max(time - 0.2, 0), 0)
            let through = StoryCurve.easeOut(time, from: 0.2 + (way - 168 * scale) / speed, over: 0.4)
            func post(_ x: Double, _ foot: Double, _ opacity: Double) {
                let pole = Path(roundedRect: CGRect(x: x - 3 * scale, y: chest.y - 26 * scale, width: 6 * scale, height: foot - chest.y + 26 * scale), cornerRadius: 3 * scale)
                context.fill(pole, with: .color(.white.opacity(opacity)))
            }
            func tape(_ path: Path, _ color: Color) {
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 8 * scale, lineCap: .butt, lineJoin: .round))
            }
            /// An end of the torn tape, blown back from the chest.
            func streamer(_ x: Double, _ y: Double, _ bend: Double) -> Path {
                Path { path in
                    path.move(to: chest)
                    path.addCurve(to: CGPoint(x: chest.x - x * scale * through, y: chest.y + y * scale * through),
                                  control1: CGPoint(x: chest.x - x * 0.35 * scale * through, y: chest.y + (y + bend) * scale * through),
                                  control2: CGPoint(x: chest.x - x * 0.65 * scale * through, y: chest.y + (y - bend) * scale * through))
                }
            }

            post(line + 14 * scale, ground - 10 * scale, 0.45)
            if through <= 0 { tape(Path { $0.addLines([CGPoint(x: line + 14 * scale, y: chest.y - 6 * scale), CGPoint(x: line - 14 * scale, y: chest.y + 4 * scale)]) }, gold) }
            post(line - 14 * scale, ground + 4 * scale, 0.95)

            context.shadow(under: home.offsetBy(dx: -ahead, dy: 0), ground: ground)
            // The torn tape goes with the squirrel.
            context.translateBy(x: -ahead, y: 0)
            let hop = abs(sin(ahead / way * 4 * .pi)) * 16 * scale * (1 - through)
            let rect = home.offsetBy(dx: 0, dy: 10 * scale * (1 - through) - hop)
            if through > 0 { tape(streamer(196, -34, 26), gold.mix(with: .black, by: 0.25)) }
            Squirrel(pose: .ready.blended(to: .finish, by: through)).draw(in: context, rect: rect)
            if through > 0 {
                let back = Squirrel.place(CGPoint(x: 126, y: 104), in: home)
                tape(Path { $0.move(to: chest); $0.addQuadCurve(to: back, control: CGPoint(x: (chest.x + back.x) / 2 + 4 * scale, y: chest.y + 12 * scale)) }, gold)
                tape(Path { path in
                    path.move(to: back)
                    path.addCurve(to: CGPoint(x: back.x - 150 * scale * through, y: back.y + 34 * scale * through),
                                  control1: CGPoint(x: back.x - 46 * scale * through, y: back.y - 24 * scale * through),
                                  control2: CGPoint(x: back.x - 96 * scale * through, y: back.y + 66 * scale * through))
                }, gold)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The left one passes its acorn on, each in its athlete's colour.
struct HandoverScene: View {
    let left: Color, right: Color

    var body: some View {
        StoryCanvas(duration: 1.6) { [left, right] context, size, time in
            let ground = size.height - 8
            let width = min(size.height / Squirrel.box.height * Squirrel.box.width, size.width / 1.86)
            let far = (1 - StoryCurve.easeOut(time, from: 0.2, over: 1.2)) * size.width / 2
            // Close enough for the hands to meet at the acorn.
            let start = (size.width - 1.82 * width) / 2
            let giver = Squirrel.rect(x: start - far, ground: ground, width: width)
            let taker = Squirrel.rect(x: start + 0.82 * width + far, ground: ground, width: width)
            context.shadow(under: giver, ground: ground)
            context.shadow(under: taker, ground: ground)
            Squirrel(pose: .receiving, coat: .brown, singlet: Self.singlet(right)).draw(in: context, rect: taker, facesLeft: true)
            Squirrel(pose: .giving, singlet: Self.singlet(left)).draw(in: context, rect: giver)
        }
        .accessibilityHidden(true)
    }

    private static nonisolated func singlet(_ color: Color) -> Squirrel.Singlet {
        .init(cloth: color, shade: color.mix(with: .black, by: 0.3), hem: .white)
    }
}

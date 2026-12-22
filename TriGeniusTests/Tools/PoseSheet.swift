import CoreGraphics
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import TriGenius

// Not a test: renders exercise animations as one contact sheet to review by eye —
// a row per exercise, the rep at evenly spaced stills. Driven by `Scripts/pose-sheet.sh`,
// which sets POSE_SHEET (comma-separated exercise ids); skipped in a normal test run.
// The PNG leaves as a test attachment: the host app is sandboxed, and its container
// is off limits to other apps. Also prints each exercise's joint bends, the share of its
// worked muscles its camera shows, and the GPU time per still.

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["POSE_SHEET"] != nil))
func renderPoseSheet() async throws {
    let env = ProcessInfo.processInfo.environment
    let ids = (env["POSE_SHEET"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let frames = max(Int(env["POSE_SHEET_FRAMES"] ?? "") ?? 4, 2)
    var environment = EnvironmentValues()
    environment.colorScheme = env["POSE_SHEET_LIGHT"] == nil ? .dark : .light
    let colors = FigureScene.Colors(in: environment), renderer = try #require(FigureRenderer.shared)

    var rows: [(name: String, stills: [CGImage])] = [], report = ""
    for id in ids {
        let exercise = try #require(ExerciseLibrary.find(id: id), "No library exercise \"\(id)\"")
        let pose = try #require(ExercisePoses.all[id], "No pose for \"\(id)\"")
        let scene = try #require(FigureScene(pose: pose, muscles: ExerciseMuscles(exercise), colors: colors, size: CGSize(width: 260, height: 220), scale: 2))
        var stills: [CGImage] = [], seconds = 0.0
        for i in 0..<frames {
            let still = try #require(await renderer.render(scene, at: Double(i) / Double(frames - 1)))
            stills.append(still.image)
            seconds += still.seconds
        }
        rows.append((exercise.name, stills))
        let views = try await PoseCamera.views(pose, exercise)
        report += "\(id): \(PoseCheck.bends(of: pose)); yaw \(Int(pose.yaw)) shows \(Int(views.share * 100)) %, best \(Int(views.best)); "
            + String(format: "%.1f ms for %d × %d\n", seconds / Double(frames) * 1000, scene.width, scene.height)
    }
    Attachment.record(report, named: "pose-report.txt")

    let sheet = VStack(alignment: .leading, spacing: 8) {
        ForEach(rows, id: \.name) { row in
            HStack(spacing: 8) {
                Text(row.name).font(.headline).frame(width: 150, alignment: .leading)
                ForEach(row.stills.indices, id: \.self) { i in
                    VStack(spacing: 2) {
                        Image(decorative: row.stills[i], scale: 2).resizable().scaledToFit().frame(width: 260, height: 220)
                        Text("\(i * 100 / (frames - 1)) %").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .background(Color.appSecondaryBackground, in: .rect(cornerRadius: 10))
                }
            }
        }
    }
    .padding(12)
    .background(Color.appBackground)
    .environment(\.colorScheme, environment.colorScheme)

    let image = ImageRenderer(content: sheet)
    image.scale = min(2, 16_000 / (Double(rows.count) * 270 + 24)) // Taller than 16384 pixels it renders nothing.
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(image.cgImage), nil)
    try #require(CGImageDestinationFinalize(destination))
    Attachment.record(png as Data, named: "pose-sheet.png")
}

/// How much of an exercise's primary muscles a camera shows over the rep.
enum PoseCamera {
    /// `share`: what the pose's own yaw shows of what the best one would. Up to 50°
    /// from the side: further round, a movement forward no longer reads.
    static func views(_ pose: ExercisePose, _ exercise: Exercise) async throws -> (share: Double, best: Double) {
        var scores: [Double: Double] = [:]
        for yaw in [pose.yaw, -50, -40, -30, -20, 20, 30, 40, 50] where scores[yaw] == nil {
            scores[yaw] = try await redPixels(pose, exercise, yaw)
        }
        let best = scores.max { $0.value < $1.value }!
        return (best.value > 0 ? scores[pose.yaw]! / best.value : 1, best.key)
    }

    private static func redPixels(_ pose: ExercisePose, _ exercise: Exercise, _ yaw: Double) async throws -> Double {
        var muscles = ExerciseMuscles(exercise)
        muscles.secondary = []
        let black = [SIMD4<Float>](repeating: [0, 0, 0, 1], count: 11), renderer = try #require(FigureRenderer.shared)
        // At one scale, so a view is not favoured for being cropped tighter.
        let scene = try #require(FigureScene(pose: pose, muscles: muscles, colors: .init(values: black + [[1, 0, 0, 1]]),
                                             size: CGSize(width: 1e6, height: 1e6), scale: 0, yaw: yaw, pixelsPerMetre: 60))
        var red = 0
        for at in [0, 0.5, 1] {
            let pixels = try #require(await renderer.image(of: scene, at: at)?.dataProvider?.data as Data?)
            red += stride(from: 0, to: pixels.count, by: 4).count { pixels[$0] > 128 }
        }
        return Double(red)
    }
}

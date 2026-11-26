import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import TriGenius

// Not a test: renders exercise animations as one contact sheet to review by eye —
// a row per exercise, the rep at evenly spaced stills. Driven by `Scripts/pose-sheet.sh`,
// which sets POSE_SHEET (comma-separated exercise ids); skipped in a normal test run.
// The PNG leaves as a test attachment: the host app is sandboxed, and its container
// is off limits to other apps.

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["POSE_SHEET"] != nil))
func renderPoseSheet() throws {
    let env = ProcessInfo.processInfo.environment
    let ids = (env["POSE_SHEET"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let frames = max(Int(env["POSE_SHEET_FRAMES"] ?? "") ?? 4, 2)
    let dark = env["POSE_SHEET_LIGHT"] == nil
    let rows = try ids.map { id in
        (exercise: try #require(ExerciseLibrary.find(id: id), "No library exercise \"\(id)\""),
         pose: try #require(ExercisePoses.all[id], "No pose for \"\(id)\""))
    }
    let sheet = VStack(alignment: .leading, spacing: 8) {
        ForEach(rows, id: \.exercise.id) { row in
            HStack(spacing: 8) {
                Text(row.exercise.name).font(.headline).frame(width: 150, alignment: .leading)
                ForEach(0..<frames, id: \.self) { i in
                    let still = Double(i) / Double(frames - 1)
                    VStack(spacing: 2) {
                        ExerciseAnimation(pose: row.pose, muscles: ExerciseMuscles(row.exercise), still: still)
                        Text("\(Int((still * 100).rounded())) %").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .frame(width: 260, height: 240)
                    .background(Color.appSecondaryBackground, in: .rect(cornerRadius: 10))
                }
            }
        }
    }
    .padding(12)
    .background(Color.appBackground)
    .environment(\.colorScheme, dark ? .dark : .light)

    let renderer = ImageRenderer(content: sheet)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    Attachment.record(png as Data, named: "pose-sheet.png")
}

#if DEBUG
import SwiftUI

/// Every exercise that has an animation, to page through: hold the rep at any point,
/// drag to turn the figure, see it at the size of the live set page or as large as fits.
/// Each still is rendered anew, so the GPU time shown is what one costs on this device.
struct ExerciseGalleryView: View {
    private static let exercises = ExerciseLibrary.all.filter { ExercisePoses.all[$0.id] != nil }

    @State private var index = 0
    @State private var progress = 0.0
    @State private var isPlaying = true
    @State private var isLarge = true
    @State private var angle = Angle(yaw: 0, pitch: 16)
    @State private var dragStart: Angle?
    @State private var still: (image: CGImage, seconds: Double)?
    @Environment(\.self) private var environment

    private struct Angle: Equatable { var yaw, pitch: Double }
    /// What a still is rendered from; an unchanged one is not rendered again.
    private struct Input: Equatable {
        var index: Int
        var progress: Double
        var angle: Angle
        var size: CGSize
        var scheme: ColorScheme
    }

    private var exercise: Exercise { Self.exercises[index] }

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Picker("Exercise", selection: $index) {
                ForEach(Self.exercises.indices, id: \.self) { Text(Self.exercises[$0].name).tag($0) }
            }
            GeometryReader { geometry in
                Color.clear.overlay {
                    if let still { Image(decorative: still.image, scale: 1).resizable().scaledToFit() }
                }
                .contentShape(.rect)
                .gesture(turn)
                .task(id: Input(index: index, progress: 0, angle: .init(yaw: 0, pitch: 0), size: geometry.size, scheme: environment.colorScheme)) {
                    await play(in: geometry.size)
                }
            }
            .frame(maxHeight: isLarge ? .infinity : 220)
            .contentCard(padding: Theme.Spacing.s)
            if !isLarge { Spacer(minLength: 0) }
            Text("\(Int(progress * 100)) % · turned \(Int(angle.yaw))° / \(Int(angle.pitch))° · GPU \((still?.seconds ?? 0) * 1000, format: .number.precision(.fractionLength(1))) ms")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Slider(value: Binding(get: { progress }, set: { (progress, isPlaying) = ($0, false) }))
            HStack {
                Button("Previous", systemImage: "chevron.left") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") { isPlaying.toggle() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Next", systemImage: "chevron.right") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Spacer()
                Button("Reset View", systemImage: "arrow.counterclockwise") { resetAngle() }
                Button("Size", systemImage: isLarge ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { isLarge.toggle() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
        }
        .padding()
        .navigationTitle("Exercise Animations")
        .onAppear(perform: resetAngle)
        .onChange(of: index, resetAngle)
    }

    private var turn: some Gesture {
        DragGesture()
            .onChanged { drag in
                let start = dragStart ?? angle
                dragStart = start
                angle = Angle(yaw: start.yaw - drag.translation.width * 0.5, pitch: min(80, max(2, start.pitch + drag.translation.height * 0.4)))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func step(_ by: Int) { index = (index + by + Self.exercises.count) % Self.exercises.count }

    private func resetAngle() { angle = Angle(yaw: ExercisePoses.all[exercise.id]?.yaw ?? 0, pitch: 16) }

    private func play(in size: CGSize) async {
        guard let pose = ExercisePoses.all[exercise.id] else { return }
        let muscles = ExerciseMuscles(exercise), colors = FigureScene.Colors(in: environment), extent = FigureScene.extent(of: pose)
        var clock = 0.0, last = Date.now, rendered: Input?
        while !Task.isCancelled {
            let next = ContinuousClock.now + .seconds(1.0 / 30)
            if isPlaying {
                clock += Date.now.timeIntervalSince(last)
                progress = pose.progress(at: clock)
            }
            last = .now
            let input = Input(index: index, progress: progress, angle: angle, size: size, scheme: environment.colorScheme)
            if input != rendered,
               let scene = FigureScene(pose: pose, muscles: muscles, colors: colors, size: size, scale: environment.displayScale,
                                        yaw: angle.yaw, pitch: angle.pitch, extent: extent),
               let new = await FigureRenderer.shared?.render(scene, at: progress), !Task.isCancelled {
                (still, rendered) = (new, input)
            }
            try? await Task.sleep(until: next)
        }
    }
}
#endif

import Metal
import simd
import SwiftUI

// MARK: - Exercise animation
//
// One exercise's rep, looped at its tempo: the skeleton of `ExercisePose` as a figure
// with the worked muscles in the Tissue Load reds, drawn by `ExerciseFigure.metal`
// (`FigureRenderer`). A rep is a fixed set of stills, each rendered once and kept while
// the view is on screen, so after the first rep the GPU draws no figure at all.

struct ExerciseAnimation: View {
    private let id: String
    private let pose: ExercisePose
    private let muscles: ExerciseMuscles
    @State private var image: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.self) private var environment

    /// Stills from the first keyframe to the last; the way back shows the same ones.
    private static let stills = 60

    /// Nil for an exercise that has no pose yet.
    init?(exercise: Exercise) {
        guard let pose = ExercisePoses.all[exercise.id] else { return nil }
        id = exercise.id
        self.pose = pose
        muscles = ExerciseMuscles(exercise)
    }

    /// Everything that makes the rendered stills obsolete.
    private struct Loop: Equatable {
        var id: String
        var size: CGSize
        var scheme: ColorScheme
        var scale: CGFloat
        var isStill, isActive: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            // Not a `Group`: empty until the first still, it would never start the task.
            Color.clear.overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            }
            // iOS refuses GPU work in the background, where a live workout keeps the app running.
            .task(id: Loop(id: id, size: geometry.size, scheme: environment.colorScheme, scale: environment.displayScale,
                           isStill: reduceMotion, isActive: scenePhase != .background)) {
                if scenePhase != .background { await play(in: geometry.size) }
            }
        }
        .accessibilityHidden(true)
    }

    private func play(in size: CGSize) async {
        guard let scene = FigureScene(pose: pose, muscles: muscles, colors: .init(in: environment), size: size, scale: environment.displayScale) else { return }
        var frames = [CGImage?](repeating: nil, count: Self.stills + 1), shown: Int?
        while !Task.isCancelled {
            let next = ContinuousClock.now + .seconds(1.0 / 30)
            let progress = reduceMotion ? 1 : pose.progress(at: Date.now.timeIntervalSinceReferenceDate)
            let n = Int((progress * Double(Self.stills)).rounded())
            if n != shown {
                if frames[n] == nil { frames[n] = await FigureRenderer.shared?.image(of: scene, at: Double(n) / Double(Self.stills)) }
                if let frame = frames[n], !Task.isCancelled { (image, shown) = (frame, n) }
            }
            if reduceMotion, shown != nil { return }
            try? await Task.sleep(until: next)
        }
    }
}

// MARK: - Scene

/// A pose seen by its camera and fitted into a view.
nonisolated struct FigureScene: Sendable {
    struct Colors: Sendable {
        /// In the order of `Uniforms`: outline … heavy.
        var values: [SIMD4<Float>]

        init(values: [SIMD4<Float>]) { self.values = values }

        @MainActor init(in environment: EnvironmentValues) {
            typealias F = Theme.Palette.Figure
            values = [F.outline, F.skin, F.shirt, F.shorts, F.sock, F.shoe, F.hair, F.metal, F.plate, F.pad, F.floor, Theme.Palette.Tissue.heavy].map {
                let c = $0.resolve(in: environment)
                return [c.red, c.green, c.blue, 1]
            }
        }
    }

    private typealias Point = ExercisePose.Point

    let pose: ExercisePose
    let muscles: ExerciseMuscles
    let colors: Colors
    /// In pixels.
    let width, height: Int
    private let metresPerPixel: Double
    private let right, up, toward: Point
    private let center: SIMD2<Double>
    private let floor: SIMD4<Double>

    /// Bounds the memory of one exercise's stills to about 60 MB.
    private static let maxPixels = 250_000.0

    /// Nil when the view has no room yet. `yaw` replaces the pose's own camera; `extent`
    /// saves measuring the rep again for another camera.
    init?(pose: ExercisePose, muscles: ExerciseMuscles, colors: Colors, size: CGSize, scale: CGFloat, yaw: Double? = nil, pitch: Double = 16,
          extent: Extent? = nil, pixelsPerMetre: Double? = nil) {
        (self.pose, self.muscles, self.colors) = (pose, muscles, colors)
        let yaw = (yaw ?? pose.yaw) * .pi / 180, pitch = pitch * .pi / 180
        right = [cos(yaw), 0, sin(yaw)]
        up = [sin(yaw) * sin(pitch), cos(pitch), -cos(yaw) * sin(pitch)]
        toward = [-sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)]

        // Everything the rep touches: in the world for the floor's oval, on screen for the frame.
        var low = Point(repeating: 9), high = Point(repeating: -9), screenLow = SIMD2<Double>(9, 9), screenHigh = SIMD2<Double>(-9, -9)
        for (p, r) in extent ?? Self.extent(of: pose) {
            (low, high) = (simd_min(low, p - r), simd_max(high, p + r))
            let s = SIMD2(dot(p, right), dot(p, up))
            (screenLow, screenHigh) = (simd_min(screenLow, s - r), simd_max(screenHigh, s + r))
        }
        floor = [(low.x + high.x) / 2, (low.z + high.z) / 2, (high.x - low.x) / 2 + 0.05, min((high.z - low.z) / 2 + 0.08, 1.2)]
        let at = SIMD2(floor.x * right.x + floor.y * right.z, floor.x * up.x + floor.y * up.z)
        let radius = SIMD2(hypot(floor.z * right.x, floor.w * right.z), hypot(floor.z * up.x, floor.w * up.z))
        (screenLow, screenHigh) = (simd_min(screenLow, at - radius) - 0.02, simd_max(screenHigh, at + radius) + 0.02)

        let frame = screenHigh - screenLow, fit = min(size.width / frame.x, size.height / frame.y)
        guard fit > 0, fit.isFinite else { return nil }
        let pixels = pixelsPerMetre ?? min(fit * scale, (Self.maxPixels / (frame.x * frame.y)).squareRoot())
        center = (screenLow + screenHigh) / 2
        metresPerPixel = 1 / pixels
        (width, height) = (max(1, Int(frame.x * pixels)), max(1, Int(frame.y * pixels)))
    }

    /// Points of everything drawn, each with a radius around it.
    typealias Extent = [(ExercisePose.Point, Double)]

    /// Over the whole rep.
    static func extent(of pose: ExercisePose) -> Extent { (0...20).flatMap { extent(pose.skeleton(at: Double($0) / 20)) } }

    private static func extent(_ s: ExercisePose.Skeleton) -> Extent {
        var points: [(Point, Double)] = [(s.head, 0.13), (s.trunk.pelvis, 0.15), (s.shoulders, 0.12)]
        for i in s.sides {
            points += [(i.shoulder, 0.07), (i.elbow, 0.06), (i.hand, 0.08), (i.knee, 0.07), (i.ankle, 0.09), (i.ankle + i.toes * 0.15, 0.05)]
        }
        for bell in s.bells { points += [(bell.center - bell.axis * 0.11, 0.07), (bell.center + bell.axis * 0.11, 0.07)] }
        if let bar = s.bar { points += [(bar - [0, 0, 1], 0.03), (bar + [0, 0, 1], 0.03)] }
        for rod in s.rods { points += [(rod.a, rod.r), (rod.b, rod.r)] }
        for block in s.blocks {
            let x = ExercisePose.direction(block.angle * 180 / .pi) * block.half.x
            let y = ExercisePose.direction(block.angle * 180 / .pi + 90) * block.half.y
            for corner in [x + y, x - y, -x + y, -x - y] {
                points += [(block.center + corner + [0, 0, block.half.z], 0), (block.center + corner - [0, 0, block.half.z], 0)]
            }
        }
        return points
    }

    /// `Uniforms` of `ExerciseFigure.metal`, field by field.
    func uniforms(at progress: Double) -> [SIMD4<Float>] {
        let s = pose.skeleton(at: progress)
        func pack(_ p: Point, _ w: Double = 0) -> SIMD4<Float> { SIMD4<Float>(SIMD4(p, w)) }
        func padded(_ values: [SIMD4<Float>], to count: Int) -> [SIMD4<Float>] { values + Array(repeating: .zero, count: max(0, count - values.count)) }
        var u = [pack(right), pack(up), pack(toward), pack([center.x, center.y, metresPerPixel]), SIMD4<Float>(floor)]
        u.append([Float(s.bells.count), Float(s.blocks.count), Float(s.rods.count), s.bar == nil ? 0 : 1])
        u += colors.values
        u += GarminMuscle.allCases.map { [Float(muscles.level([$0])), 0, 0, 0] }
        u += [pack(s.trunk.pelvis, s.trunk.twist), pack(s.trunk.up, s.trunk.flex), pack(s.trunk.front, s.trunk.bend.x), pack(s.trunk.side, s.trunk.bend.y),
              pack(s.shoulders, s.trunk.shrug), pack(s.chestUp),
              pack(s.head), pack(s.headFront), pack(s.headUp), pack(s.bar ?? .zero)]
        for i in s.sides {
            u += [pack(i.shoulder), pack(i.elbow), pack(i.hand, i.isPalm ? 1 : 0), pack(i.hip), pack(i.knee), pack(i.ankle),
                  pack(i.upperArmFront), pack(i.forearmBack), pack(i.thighFront), pack(i.shinFront), pack(i.toes), pack(i.instep),
                  pack(i.grip), pack(i.knuckles), pack(i.deltoidTop), pack(i.deltoidEnd)]
        }
        u += padded(s.bells.flatMap { [pack($0.center), pack($0.axis)] }, to: 4)
        u += padded(s.blocks.flatMap { [pack($0.center, $0.isMetal ? 1 : 0), pack($0.half, $0.angle)] }, to: 2 * Self.maxBlocks)
        u += padded(s.rods.flatMap { [pack($0.a, $0.r), pack($0.b, $0.isDark ? 1 : 0)] }, to: 2 * Self.maxRods)
        return u
    }

    /// The array sizes in `Uniforms`; `ExercisePoseTests` holds every pose to them.
    static let maxBlocks = 12, maxRods = 16
}

// MARK: - Renderer

/// Renders stills off screen, straight into the memory of the image it returns.
nonisolated struct FigureRenderer: Sendable {
    /// Nil only without a Metal device.
    static let shared = FigureRenderer()

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let function = device.makeDefaultLibrary()?.makeFunction(name: "exerciseFigure"),
              let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
        (self.device, self.queue, self.pipeline) = (device, queue, pipeline)
    }

    /// Nil when the GPU refused the work.
    @concurrent func image(of scene: FigureScene, at progress: Double) async -> CGImage? {
        await render(scene, at: progress)?.image
    }

    /// The still and the seconds the GPU took for it.
    @concurrent func render(_ scene: FigureScene, at progress: Double) async -> (image: CGImage, seconds: Double)? {
        let uniforms = scene.uniforms(at: progress), length = scene.width * scene.height * 4
        guard let pixels = device.makeBuffer(length: length, options: .storageModeShared),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(uniforms, length: uniforms.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setBuffer(pixels, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: scene.width, height: scene.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        await commands.completed()
        guard commands.status == .completed, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytesNoCopy: pixels.contents(), count: length, deallocator: .custom { _, _ in _ = pixels }) as CFData),
              let image = CGImage(width: scene.width, height: scene.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: scene.width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return (image, commands.gpuEndTime - commands.gpuStartTime)
    }
}

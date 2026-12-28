import HandsaloudMac
import MetalKit
import MetalPerformanceShaders
import simd

/// What the orb is showing. The renderer moves smoothly from one to the next.
struct OrbLook: Equatable {
    var phase = Phase.resting
    /// Direction of the current target, y up. Zero when not reaching.
    var aim = SIMD2<Float>.zero
    /// Small, dim and slow until it is needed.
    var isAsleep = false
    /// Keeps the glow close, for a resting place with an edge.
    var isContained = false

    var colors: (SIMD3<Float>, SIMD3<Float>) {
        switch phase {
        case .resting: (Theme.rgb(0x3C6DF0), Theme.rgb(0x3FB6FF))
        case .listening: (Theme.rgb(0x54D8FF), Theme.rgb(0x2F7BFF))
        case .thinking: (Theme.rgb(0x8A6BFF), Theme.rgb(0xC58CFF))
        case .acting: (Theme.rgb(0xFFA63D), Theme.rgb(0xFF6A3D))
        case .speaking: (Theme.rgb(0x54D8FF), Theme.rgb(0x7A6BFF))
        case .asking, .failed: (Theme.rgb(0xFF4A66), Theme.rgb(0xFF8A5C))
        }
    }
    var energy: Float {
        switch phase {
        case .resting: isAsleep ? 0.03 : 0.12
        case .listening: 0.55
        case .thinking: 0.75
        case .speaking: 0.6
        case .acting: 0.9
        case .asking: 0.65
        case .failed: 0.3
        }
    }
}

/// The weight of the orb. Every syllable strikes it: it is thrown outwards, overshoots, and springs back.
struct OrbImpact {
    /// How far the surface is thrown out. Below zero while it recoils.
    private(set) var push: Float = 0
    /// Jumps with a strike and fades within a fifth of a second.
    private(set) var tension: Float = 0
    private(set) var flash: Float = 0
    /// Runs faster the louder the voice is, so the surface churns instead of drifting.
    private(set) var flow: Float = 0
    private(set) var shake = SIMD2<Float>.zero
    private(set) var count = 0
    /// Four shockwaves, from 0 (just struck) to 1 (gone).
    private(set) var waveAge = SIMD4<Float>(repeating: 1), wavePower = SIMD4<Float>.zero

    private var speed: Float = 0, shakeSpeed = SIMD2<Float>.zero
    private var average: Float = 0, sinceStrike: Float = 1

    mutating func advance(by time: Float, level: Float) {
        // Small steps keep the springs steady when a frame is late.
        let steps = max(Int((time * 240).rounded(.up)), 1), step = time / Float(steps)
        for _ in 0..<steps {
            sinceStrike += step
            let jump = level - average
            average += jump * (1 - exp(-step * (jump > 0 ? 14 : 22)))
            if jump > 0.17, level > 0.28, sinceStrike > 0.10 { strike(min(0.45 + jump * 0.9, 1)) }

            speed += (-push * 1_050 - speed * 15 + level * 55) * step
            push += speed * step
            shakeSpeed += (-shake * 2_600 - shakeSpeed * 22) * step
            shake += shakeSpeed * step
            tension *= exp(-step * 9)
            flash *= exp(-step * 15)
            flow += step * (0.5 + 3.4 * level + 4 * tension)
            for index in 0..<4 { waveAge[index] = min(waveAge[index] + step / 0.6, 1) }
        }
        if flow > 1_000 { flow -= 1_000 }
    }

    private mutating func strike(_ power: Float) {
        count += 1
        sinceStrike = 0
        speed += 4.6 * power
        tension = max(tension, power)
        flash = max(flash, power)
        let angle = Float(count) * 2.4
        shakeSpeed += SIMD2(cos(angle), sin(angle)) * 0.75 * power
        waveAge[count % 4] = 0
        wavePower[count % 4] = power
    }
}

final class OrbRenderer: NSObject, MTKViewDelegate {
    var look = OrbLook()
    var sound: () -> Sound = { Sound() }
    var reducesMotion = false
    /// Radius compared with half the height of the view.
    var radius: Float = 0.42

    private struct Uniforms { var primary, secondary, sound, motion, shape, aim, view, impact, waveAge, wavePower, shake: SIMD4<Float> }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let orb, dots, blend: MTLRenderPipelineState
    private let tightBlur, wideBlur: MPSImageGaussianBlur
    private let shrink: MPSImageBilinearScale
    private var scene, small, tight, wide: MTLTexture?

    // Smoothed values, advanced once per frame.
    private var primary = Theme.rgb(0x3C6DF0), secondary = Theme.rgb(0x54D8FF)
    private var shape = SIMD4<Float>.zero, aim = SIMD3<Float>.zero, heard = SIMD4<Float>.zero
    private var energy: Float = 0.12, time: Float = 0, turn: Float = 0
    private var size: Float?
    private var impact = OrbImpact()
    private var asleep: Float = 0, contained: Float = 0
    private var lastFrame: CFTimeInterval?

    static let shared = MTLCreateSystemDefaultDevice()

    init?(device: MTLDevice? = OrbRenderer.shared) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: OrbShader.source, options: nil)
            func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, additive: Bool? = nil) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                let target = descriptor.colorAttachments[0]!
                target.pixelFormat = format
                if let additive {
                    target.isBlendingEnabled = true
                    target.sourceRGBBlendFactor = .one
                    target.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
                    target.sourceAlphaBlendFactor = .one
                    target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            orb = try pipeline("quadVertex", "orbFragment", .rgba16Float)
            dots = try pipeline("dotVertex", "dotFragment", .rgba16Float, additive: true)
            blend = try pipeline("quadVertex", "blendFragment", .bgra8Unorm)
        } catch {
            NSLog("Handsaloud: the orb could not be prepared: %@", "\(error)")
            return nil
        }
        shrink = MPSImageBilinearScale(device: device)
        tightBlur = MPSImageGaussianBlur(device: device, sigma: 3)
        wideBlur = MPSImageGaussianBlur(device: device, sigma: 14)
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        advance(by: Float(min(now - (lastFrame ?? now), 0.1)))
        lastFrame = now
        guard let drawable = view.currentDrawable, let commands = queue.makeCommandBuffer() else { return }
        encode(into: drawable.texture, commands: commands)
        commands.present(drawable)
        commands.commit()
    }

    /// A made-up voice for still images, 60 steps a second. It ends just after a syllable of a three-second picture.
    static func syllables() -> () -> Sound {
        var step = 0
        return {
            step += 1
            let beat = Float(step - 175 + 1_300).truncatingRemainder(dividingBy: 13) / 13
            let level = max(0, 0.95 - beat * 1.25)
            return Sound(level: level, low: level * 0.8, mid: level * 0.85, high: level * 0.55)
        }
    }

    /// Draws one still image after letting the look settle, for documentation and tests.
    func still(size: Int, seconds: Float = 3) -> CGImage? {
        for _ in 0..<max(Int((seconds * 60).rounded()), 1) { advance(by: 1 / 60) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let commands = queue.makeCommandBuffer() else { return nil }
        encode(into: texture, commands: commands)
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        texture.getBytes(&bytes, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGDataProvider(data: Data(bytes) as CFData).flatMap {
            CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: info), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    private func advance(by step: Float) {
        func ease(_ rate: Float) -> Float { 1 - exp(-step * rate) }
        let (a, b) = look.colors
        primary += (a - primary) * ease(5)
        secondary += (b - secondary) * ease(5)
        energy += (look.energy - energy) * ease(4)
        let wanted = SIMD4<Float>(look.phase == .listening ? 1 : 0, look.phase == .thinking ? 1 : 0, look.phase == .speaking ? 1 : 0, look.phase == .asking ? 1 : 0)
        shape += (wanted - shape) * ease(3.5)
        asleep += ((look.isAsleep ? 1 : 0) - asleep) * ease(3)
        contained += ((look.isContained ? 1 : 0) - contained) * ease(look.isContained ? 6 : 16)

        let shown = size ?? radius
        size = reducesMotion ? radius : shown + (radius - shown) * ease(7)

        let strength = simd_length(look.aim)
        let direction = strength > 0.01 ? look.aim / strength : SIMD2(aim.x, aim.y)
        aim += (SIMD3(direction, min(strength, 1)) - aim) * ease(9)

        // Rise fast and fall slowly, the way a meter should.
        let now = sound()
        let target = SIMD4(now.level, now.low, now.mid, now.high)
        let isSpeaking = look.phase == .speaking
        let rise: Float = isSpeaking ? 75 : 26, fall: Float = isSpeaking ? 17 : 8
        for index in 0..<4 { heard[index] += (target[index] - heard[index]) * ease(target[index] > heard[index] ? rise : fall) }
        impact.advance(by: step, level: isSpeaking && !reducesMotion ? now.level : 0)

        let pace: Float = reducesMotion ? 0.15 : look.isAsleep ? 0.45 : 1
        time += step * pace
        turn += step * pace * (0.10 + 0.34 * energy + 0.35 * heard.x)
        if time > 3_600 { time -= 3_600 }
    }

    private func encode(into target: MTLTexture, commands: MTLCommandBuffer) {
        prepare(width: target.width, height: target.height)
        guard let scene, let small, let tight, let wide else { return }
        let height = Float(target.height), radius = size ?? radius
        var uniforms = Uniforms(
            primary: SIMD4(primary, 1), secondary: SIMD4(secondary, 1), sound: heard,
            motion: SIMD4(time, turn, energy, reducesMotion ? 1 : 0), shape: shape,
            aim: SIMD4(aim.x, aim.y, aim.z, radius),
            view: SIMD4(Float(target.width), height, max(height * radius / 95, 1.6), 0.6),
            impact: SIMD4(impact.push, impact.tension, Float(impact.count % 512), impact.flash),
            waveAge: impact.waveAge, wavePower: impact.wavePower, shake: SIMD4(impact.shake.x, impact.shake.y, impact.flow, asleep)
        )

        if let pass = commands.makeRenderCommandEncoder(descriptor: Self.pass(scene)) {
            pass.setRenderPipelineState(orb)
            if max(asleep, contained) > 0.98, radius < 0.2 {
                // Small and always moving, so nothing is drawn where nothing can be seen.
                let half = Int(height * 0.18), middle = (target.width / 2, target.height / 2)
                let left = max(middle.0 - half, 0), top = max(middle.1 - half, 0)
                pass.setScissorRect(MTLScissorRect(x: left, y: top, width: min(half * 2, target.width - left), height: min(half * 2, target.height - top)))
            }
            pass.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            pass.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            var count = min(max(height * 7, 1_600), 6_000)
            pass.setRenderPipelineState(dots)
            pass.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            pass.setVertexBytes(&count, length: 4, index: 1)
            pass.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Int(count))
            pass.endEncoding()
        }
        shrink.encode(commandBuffer: commands, sourceTexture: scene, destinationTexture: small)
        tightBlur.encode(commandBuffer: commands, sourceTexture: small, destinationTexture: tight)
        wideBlur.encode(commandBuffer: commands, sourceTexture: small, destinationTexture: wide)
        if let pass = commands.makeRenderCommandEncoder(descriptor: Self.pass(target)) {
            pass.setRenderPipelineState(blend)
            pass.setFragmentTexture(scene, index: 0)
            pass.setFragmentTexture(tight, index: 1)
            pass.setFragmentTexture(wide, index: 2)
            pass.setFragmentBytes(&contained, length: 4, index: 0)
            pass.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            pass.endEncoding()
        }
    }

    private func prepare(width: Int, height: Int) {
        guard scene?.width != width || scene?.height != height else { return }
        func make(_ width: Int, _ height: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(width, 1), height: max(height, 1), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        scene = make(width, height)
        // The glow is soft, so a quarter of the size is plenty.
        small = make(width / 4, height / 4)
        tight = make(width / 4, height / 4)
        wide = make(width / 4, height / 4)
    }

    private static func pass(_ texture: MTLTexture) -> MTLRenderPassDescriptor {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.colorAttachments[0].storeAction = .store
        return descriptor
    }
}

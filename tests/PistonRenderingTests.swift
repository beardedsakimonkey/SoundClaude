import Foundation
import Metal

@main struct PistonRenderingTests {
    static func testAccentTransition() {
        let red = PistonAccent(sRGB: SIMD3(1, 0, 0))
        let blue = PistonAccent(sRGB: SIMD3(0, 0, 1))
        let black = PistonAccent(sRGB: .zero)
        let midpoint = red.interpolated(to: blue, fraction: 0.5)
        // OKLab midpoint in linear sRGB, normalized to the sky's peak.
        let expected = SIMD3<Float>(0.263734, 0.086572, 0.362824) / 0.362824
        precondition(abs(midpoint.sky.x - expected.x) < 0.0001)
        precondition(abs(midpoint.sky.y - expected.y) < 0.0001)
        precondition(midpoint.sky.z == 1 && midpoint.strength == 1)
        precondition(midpoint.interpolated(to: black, fraction: 0) == midpoint)
        precondition(midpoint.interpolated(to: black, fraction: 0.5).sky == midpoint.sky * 0.5)
        precondition(midpoint.interpolated(to: black, fraction: 1).sky == .zero)
    }

    static func main() throws {
        testAccentTransition()
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Piston rendering tests require scenePixels Metal device")
        }
        let source = try String(
            contentsOfFile: "SoundClaude/SoundClaude/Shaders/PistonVisualizer.metal", encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = library.makeFunction(name: "pistonVisualizerVertex")
        pipelineDescriptor.fragmentFunction = library.makeFunction(name: "pistonVisualizerFragment")
        pipelineDescriptor.colorAttachments[0].pixelFormat = .rgba32Float
        pipelineDescriptor.depthAttachmentPixelFormat = .depth32Float
        pipelineDescriptor.rasterSampleCount = 4
        let pipeline = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        func texture(_ format: MTLPixelFormat, samples: Int) -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: 256, height: 256, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = samples > 1 || format == .depth32Float ? .private : .shared
            if samples > 1 {
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = samples
            }
            return device.makeTexture(descriptor: descriptor)!
        }
        let scene = texture(.rgba32Float, samples: 1)
        let glow = texture(.rgba32Float, samples: 1)
        let multisampleColor = texture(.rgba32Float, samples: 4)
        let depth = texture(.depth32Float, samples: 4)
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        let solidDepth = device.makeDepthStencilState(descriptor: depthDescriptor)!
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = false
        let glowDepth = device.makeDepthStencilState(descriptor: depthDescriptor)!
        let fallbackDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        fallbackDescriptor.usage = .shaderRead
        let fallback = device.makeTexture(descriptor: fallbackDescriptor)!
        let queue = device.makeCommandQueue()!
        var missing = 0
        var covered = 0
        func renderRope(level: Float = 0.12, opening: Float = 1,
                        drift: Float = 0, occluded: Bool = false) -> Float {
            var points = [SIMD4<Float>](repeating: SIMD4(0.4, 0.2, 0.8, 0), count: 21)
            points[0] = SIMD4(-0.4 + drift, 1.8, -0.8, 0)
            let buffer = points.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)!
            }
            var uniforms = [SIMD4<Float>](repeating: .zero, count: 19)
            uniforms[15] = SIMD4(0, 0.8, -1, 0) // Light direction.
            uniforms[16] = SIMD4(0, 1, 0, 0) // Orbit target.
            uniforms[0] = SIMD4(1, 0.3, 0.4, 3)
            uniforms[1] = SIMD4(repeating: 0.8 + level * 2.7)
            uniforms[2] = uniforms[1]
            uniforms[3] = SIMD4(0.02, 24, -1.65, 0)
            uniforms[4] = SIMD4(256, 256, 1, 0.25)
            uniforms[5].w = 2.7
            uniforms[9] = SIMD4(0.42, 0.05, 1, 1.5)
            uniforms[12] = SIMD4(1, 1, 1, opening)
            let commandBuffer = queue.makeCommandBuffer()!
            for passIndex in 0..<2 {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = multisampleColor
                pass.colorAttachments[0].resolveTexture = passIndex == 0 ? scene : glow
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .multisampleResolve
                pass.depthAttachment.texture = depth
                pass.depthAttachment.loadAction = passIndex == 0 ? .clear : .load
                pass.depthAttachment.storeAction = .store
                pass.depthAttachment.clearDepth = occluded ? 0.5 : 1
                let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)!
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(passIndex == 0 ? solidDepth : glowDepth)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.setFragmentBuffer(buffer, offset: 0, index: 6)
                uniforms[3].w = passIndex == 0 ? 0 : 4
                uniforms.withUnsafeBytes {
                    encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1)
                    encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 4)
                }
                for i in 0..<4 { encoder.setFragmentTexture(fallback, index: i) }
                encoder.drawPrimitives(type: .triangle, vertexStart: 32 * 12 * 3, vertexCount: 6)
                encoder.endEncoding()
            }
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            precondition(commandBuffer.status == .completed, "GPU failed: \(String(describing:commandBuffer.error))")
            var scenePixels = [Float](repeating: 0, count: 256 * 256 * 4)
            var glowPixels = scenePixels
            scene.getBytes(
                &scenePixels, bytesPerRow: 256 * 16, from: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0)
            glow.getBytes(
                &glowPixels, bytesPerRow: 256 * 16, from: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0)
            precondition(scenePixels.allSatisfy(\.isFinite) && glowPixels.allSatisfy(\.isFinite))
            if occluded {
                precondition(glowPixels.allSatisfy { $0 == 0 }, "Glow must remain hidden behind foreground geometry")
            }
            if level == 0 {
                precondition(scenePixels.contains { $0 > 0 }, "Resting ropes must stay visible")
            }
            if level >= 0.1 && opening == 1 && !occluded {
                for pixel in 0..<256 * 256 where scenePixels[pixel * 4 + 3] > 0.99 {
                    covered += 1
                    // Idle brightness and the halo profile give at least 0.05 alpha here.
                    if glowPixels[pixel * 4 + 3] < 0.04 { missing += 1 }
                }
            }
            return glowPixels.reduce(0, +)
        }

        // Tiny position changes reproduce idle simulation drift.
        let raisedGlow = renderRope()
        for frame in 1..<32 {
            _ = renderRope(drift: Float(frame) * 0.00001)
        }
        _ = renderRope(occluded: true)
        let restingGlow = renderRope(level: 0)
        precondition(restingGlow > 0 && restingGlow < raisedGlow * 0.3,
                     "Resting ropes must keep only a faint glow")
        // Opening progress spans the first 10% of piston travel.
        for progress: Float in [0, 0.25, 0.5, 0.75, 1] {
            let expected = renderRope(level: progress * 0.1)
            let actual = renderRope(opening: progress)
            precondition(abs(actual / expected - 1) < 0.001,
                         "Opening glow must match the piston lift curve")
        }
        precondition(covered > 0, "Fixture must draw scenePixels visible rope")
        precondition(
            missing == 0, "Glow failed its own rope depth test at \(missing) of \(covered) pixels")
        // Move only the bob, holding piston height and strand nodes fixed.
        let lightDescriptor = MTLRenderPipelineDescriptor()
        lightDescriptor.vertexFunction = library.makeFunction(name: "pistonFloorLightVertex")
        lightDescriptor.fragmentFunction = library.makeFunction(name: "pistonFloorLightFragment")
        lightDescriptor.colorAttachments[0].pixelFormat = .rgba32Float
        let lightPipeline = try device.makeRenderPipelineState(descriptor: lightDescriptor)
        func tipLight(x: Float, height: Float, opening: Float = 1) -> (left: Float, right: Float) {
            var points = [SIMD4<Float>](repeating: .zero, count: 21)
            points[20] = SIMD4(x, height, 0, 0)
            var uniforms = [SIMD4<Float>](repeating: .zero, count: 19)
            uniforms[1].x = 1.5
            uniforms[3].y = 1
            uniforms[5].w = 2.7
            uniforms[12] = SIMD4(1, 1, 1, opening)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = scene
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let command = queue.makeCommandBuffer()!
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(lightPipeline)
            encoder.setVertexBytes(points, length: points.count * 16, index: 0)
            encoder.setVertexBytes(uniforms, length: uniforms.count * 16, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 24, vertexCount: 6)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed)
            var row = [SIMD4<Float>](repeating: .zero, count: 256)
            scene.getBytes(&row, bytesPerRow: 256 * 16,
                           from: MTLRegionMake2D(0, 128, 256, 1), mipmapLevel: 0)
            return (row[120].x, row[136].x)
        }
        let left = tipLight(x: -0.75, height: 0)
        let right = tipLight(x: 0.75, height: 0)
        let high = tipLight(x: 0.75, height: 1)
        precondition(left.left > left.right && right.right > right.left, "Floor light must follow the tip")
        precondition(high.right < right.right && high.left > right.left, "Raised tips spread weaker light")
        precondition(tipLight(x: 0.75, height: 0, opening: 0).right == 0, "Resting tips must stay dark")

        // A disabled sky stays transparent at normal, horizontal, and vertical views.
        let cases: [(Float, Float, Float)] = [
            (0.5, 0.8, 2.7), (0, 3.5, 2.7),
            (1.56, 0.8, 2.7)
        ]
        // Horizontal views expose the floor/sky boundary. Compare fog on/off
        // with a nonblack sky to catch mismatched color or alpha at the horizon.
        let fogCases: [(Float, Float, Float)] = [
            (0, 0.8, 2.7), (0, 0.8, 2.7)
        ]
        // The night sky is drawn by its own pass and again as the floor's fog
        // color. Render the fogged floor, then the sky, at the same horizon.
        let skyCases: [(Float, Float, Float)] = [
            (0, 0.8, 2.7), (0, 0.8, 2.7)
        ]
        var floorFrames: [[Float]] = []
        var skyFrame: [Float] = []
        for (index, fixture) in (cases + fogCases + skyCases).enumerated() {
            let (pitch, height, travel) = fixture
            let skyCase = index >= cases.count + fogCases.count
            let floorCase = index >= cases.count && index <= cases.count + fogCases.count
            var uniforms = [SIMD4<Float>](repeating: .zero, count: 19)
            uniforms[15] = SIMD4(0, 0.8, -1, 0) // Light direction.
            uniforms[16] = SIMD4(0, 1, 0, 0) // Orbit target.
            uniforms[0] = SIMD4(1, 0.3, pitch, 20)
            uniforms[1] = SIMD4(repeating: height)
            uniforms[2] = SIMD4(repeating: height)
            uniforms[3] = SIMD4(0.02, 24, -1.65, 5)
            uniforms[4] = SIMD4(256, 256, 1, 0.25)
            uniforms[5].w = travel
            uniforms[11] = SIMD4(0.52, 0.72, 1.0, 0)
            uniforms[12] = SIMD4(1, 1, 1, 1)
            if floorCase {
                uniforms[3].w = 2
                uniforms[10] = SIMD4(0.23, 0.28, 0.31, 0)
                uniforms[13] = SIMD4(0.08, 0.85, 35, index == cases.count ? 0.045 : 0)
                uniforms[14] = SIMD4(0.02, 0.03, 0.04, 0)
            }
            if skyCase {
                uniforms[13].w = 0.045
                uniforms[14] = SIMD4(0.02, 0.03, 0.04, 0)
                uniforms[17] = SIMD4(1, 1, 1, 12) // Glow, stars, clouds, time.
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = multisampleColor
            pass.colorAttachments[0].resolveTexture = scene
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth = 1
            let command = queue.makeCommandBuffer()!
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(glowDepth)
            let dummy = device.makeBuffer(length: 16)!
            encoder.setVertexBuffer(dummy, offset: 0, index: 0)
            encoder.setFragmentBuffer(dummy, offset: 0, index: 6)
            uniforms.withUnsafeBytes {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1)
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 4)
            }
            for i in 0..<4 { encoder.setFragmentTexture(fallback, index: i) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: floorCase ? 6 : 3)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            precondition(command.status == .completed, "Sky pass GPU failure")
            var pixels = [Float](repeating: 0, count: 256 * 256 * 4)
            scene.getBytes(&pixels, bytesPerRow: 256 * 16,
                           from: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0)
            precondition(pixels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            if floorCase {
                floorFrames.append(pixels)
                continue
            }
            if skyCase {
                skyFrame = pixels
                continue
            }
            precondition(pixels.allSatisfy { $0 == 0 }, "A disabled sky must remain transparent")
        }
        let horizonPixel = (129 * 256 + 128) * 4
        let nearPixel = (250 * 256 + 128) * 4
        for channel in 0..<4 {
            let expected: Float = [0.02, 0.03, 0.04, 1][channel]
            precondition(abs(floorFrames[0][horizonPixel + channel] - expected) < 0.0001,
                         "Distant floor fog must converge to the sky color and full opacity")
            precondition(floorFrames[0][nearPixel + channel] == floorFrames[1][nearPixel + channel],
                         "Fog must preserve nearby ground")
        }
        precondition(floorFrames[0] != floorFrames[1], "Fog density must affect distant ground")
        let skyPixel = (126 * 256 + 128) * 4
        precondition(skyFrame[skyPixel + 3] == 1, "An enabled sky must cover the backdrop")
        precondition(skyFrame[skyPixel] > 0.05, "The horizon must glow in the sky accent color")
        for channel in 0..<4 {
            precondition(abs(skyFrame[skyPixel + channel] - floorFrames[2][horizonPixel + channel]) < 0.03,
                         "Distant floor fog must meet the sky at the horizon")
        }
        precondition((0..<126 * 256).contains { skyFrame[$0 * 4 + 3] != 1 } == false,
                     "The sky must stay opaque up to the zenith")
        print("Piston rendering tests passed (\(covered) rope pixels, plus foreground occlusion, floor fog and the night sky)")
    }
}

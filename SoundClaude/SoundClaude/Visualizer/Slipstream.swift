import MetalKit
import SwiftUI

struct SlipstreamSettings {
    var speed: Float = 3.2
    var bassSpeed: Float = 5
    var pulseResponse: Float = 18
    var spectrumResponse: Float = 22
    var tunnel = SlipstreamTunnel()
}

// Keep the float fields in the same order as SlipstreamTunnel in Slipstream.metal.
struct SlipstreamTunnel {
    var bendAmount: Float = 1
    var twist: Float = 1
    var zoom: Float = 1.24
    var radius: Float = 3
    var contraction: Float = 0.95
    var displacement: Float = 1.2
    var bassGain: Float = 2
    var trebleGain: Float = 5
    var lineWidth: Float = 0.022
    var railWidth: Float = 0.105
    var rails: Float = 1
    var stars: Float = 1
    var exposure: Float = 1.55
    var fogDistance: Float = 9
}

struct SlipstreamView: NSViewRepresentable {
    let spectrumBuffer: OpaquePointer
    let settings: SlipstreamSettings

    func makeCoordinator() -> SlipstreamRenderer? {
        SlipstreamRenderer(spectrumBuffer: spectrumBuffer)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator?.device)
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.preferredFramesPerSecond = 60
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator?.settings = settings
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MTKView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
}

final class SlipstreamRenderer: NSObject, MTKViewDelegate {
    var settings = SlipstreamSettings()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let tunnel: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let spectrumBuffer: OpaquePointer
    private var bands = [Float](repeating: 0, count: Int(SCSpectrumBandCount))
    private static let columns = Int(SCSpectrumBandCount) / 2
    private static let subdivisions = 8
    private var levels = [Float](repeating: 0, count: columns)
    private var contour = [Float](repeating: 0, count: columns * subdivisions + 1)
    private var pulse = SIMD2<Float>.zero
    private var lastTime = CACurrentMediaTime()
    private var distance = 0.0

    init?(spectrumBuffer: OpaquePointer) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Slipstream"
        descriptor.vertexFunction = library.makeFunction(name: "slipstreamVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "slipstreamFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        do {
            tunnel = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Slipstream pipeline failed: %@", error.localizedDescription)
            return nil
        }
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depth) else { return nil }
        self.depthState = depthState
        self.device = device
        self.queue = queue
        self.spectrumBuffer = spectrumBuffer
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func advance() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTime, 0.1)
        lastTime = now
        var bass: Float = 0
        var treble: Float = 0
        _ = bands.withUnsafeMutableBufferPointer {
            SCSpectrumBufferRead(spectrumBuffer, $0.baseAddress, nil, &bass, &treble)
        }
        pulse += (SIMD2(bass, treble) - pulse) * Float(1 - exp(-dt * Double(settings.pulseResponse)))

        let response = Float(1 - exp(-dt * Double(settings.spectrumResponse)))
        for i in levels.indices {
            let level = (bands[2 * i] + bands[2 * i + 1]) * 0.5
            levels[i] += (level - levels[i]) * response
        }
        updateContour()
        distance += dt * (Double(settings.speed) + Double(settings.bassSpeed) * Double(pulse.x))
    }

    // Sample the cubic B-spline once per frame for all tunnel rows.
    private func updateContour() {
        let last = levels.count - 1
        for i in contour.indices {
            let x = Float(i) * Float(last) / Float(contour.count - 1)
            let j = Int(x)
            let t = x - Float(j)
            let s = 1 - t
            // Reflect the end samples so the mirrored halves meet with zero slope.
            let a = levels[abs(j - 1)]
            let b = levels[j]
            let c = levels[last - abs(last - j - 1)]
            let d = levels[last - abs(last - j - 2)]
            let left = a * s*s*s + b * (4 - 6*t*t + 3*t*t*t)
            let right = c * (4 - 6*s*s + 3*s*s*s) + d * t*t*t
            contour[i] = (left + right) / 6
        }
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        advance()
        var frame = SIMD4(Float(drawable.texture.width), Float(drawable.texture.height),
                          Float(distance), Float(contour.count - 1))
        encoder.setRenderPipelineState(tunnel)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        var parameters = settings.tunnel
        let size = MemoryLayout<SlipstreamTunnel>.size
        encoder.setVertexBytes(&parameters, length: size, index: 2)
        encoder.setFragmentBytes(&parameters, length: size, index: 1)
        contour.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1)
        }
        encoder.setFragmentBytes(&pulse, length: MemoryLayout.size(ofValue: pulse), index: 0)
        // One strip per half unit of depth, with a mirrored spectrum around each ring.
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0,
                               vertexCount: 2 * (2 * (contour.count - 1) + 1), instanceCount: 128)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

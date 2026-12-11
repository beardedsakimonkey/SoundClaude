import MetalKit
import SwiftUI

struct AfterglowView: NSViewRepresentable {
    let spectrumBuffer: OpaquePointer

    func makeCoordinator() -> AfterglowRenderer? {
        AfterglowRenderer(spectrumBuffer: spectrumBuffer)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator?.device)
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 60
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MTKView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
}

final class AfterglowRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let sky: MTLRenderPipelineState
    private let ridges: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let spectrumBuffer: OpaquePointer
    private var bands = [Float](repeating: 0, count: Int(SCSpectrumBandCount))
    private var pulse = SIMD2<Float>.zero
    private var lastTime = CACurrentMediaTime()
    private var phase = 0.0
    private var elapsed = 0.0

    // Pair adjacent bands to keep the live spectrum and history under Metal's 4 KB inline limit.
    private static let columns = Int(SCSpectrumBandCount) / 2
    private static let rows = 30
    private static let terrainRows = 128
    private var history = [Float](repeating: 0, count: columns * rows)

    init?(spectrumBuffer: OpaquePointer) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }

        func pipeline(_ name: String) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = name
            descriptor.vertexFunction = library.makeFunction(name: name + "Vertex")
            descriptor.fragmentFunction = library.makeFunction(name: name + "Fragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.depthAttachmentPixelFormat = .depth32Float
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        do {
            sky = try pipeline("afterglowSky")
            ridges = try pipeline("afterglowRidge")
        } catch {
            NSLog("Afterglow pipeline failed: %@", error.localizedDescription)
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
        elapsed += dt
        var bass: Float = 0
        var treble: Float = 0
        _ = bands.withUnsafeMutableBufferPointer {
            SCSpectrumBufferRead(spectrumBuffer, $0.baseAddress, nil, &bass, &treble)
        }
        pulse += (SIMD2(bass, treble) - pulse) * Float(1 - exp(-dt * 18))

        // Move one sample into the distance every 1/10 s, independent of display refresh.
        phase += dt * 10
        if phase >= 1 {
            phase -= 1
            for i in (Self.columns..<history.count).reversed() {
                history[i] = history[i - Self.columns]
            }
        }
        let response = Float(1 - exp(-dt * 22))
        for i in 0..<Self.columns {
            let level = (bands[2 * i] + bands[2 * i + 1]) * 0.5
            history[i] += (level - history[i]) * response
        }
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        advance()
        var frame = SIMD4(Float(drawable.texture.width), Float(drawable.texture.height),
                          Float(elapsed), Float(phase))
        encoder.setRenderPipelineState(sky)
        encoder.setFragmentBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        encoder.setFragmentBytes(&pulse, length: MemoryLayout.size(ofValue: pulse), index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(ridges)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        history.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1)
        }
        var grid = SIMD2(UInt32(Self.columns), UInt32(Self.rows))
        encoder.setVertexBytes(&grid, length: MemoryLayout.size(ofValue: grid), index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0,
                               vertexCount: 2 * (Self.columns * 8 + 1), instanceCount: Self.terrainRows)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

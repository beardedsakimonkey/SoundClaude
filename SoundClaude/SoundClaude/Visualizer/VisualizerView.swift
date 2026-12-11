import SwiftUI

struct VisualizerView: View {
    let playback: PlaybackController
    let spectrumBuffer: OpaquePointer
    let artworkLoader: ArtworkLoader
    let onClose: () -> Void

    private enum Scene: String {
        case pistons = "Pistons"
        case afterglow = "Afterglow"
        case slipstream = "Slipstream"
    }

    @AppStorage("visualizerScene") private var scene = Scene.pistons
    @State private var slipstreamSettings = SlipstreamSettings()
    @State private var pistonSettings = PistonSettings()
    @State private var pistonCamera = PistonCameraProjection.defaultCamera
    @State private var orbitTranslation = CGSize.zero
    @GestureState private var isOrbiting = false
    @State private var orbitCoast: Task<Void, Never>?
    @State private var isShowingControls = false
    @State private var viewportSize = CGSize.zero

    var body: some View {
        Group {
            switch scene {
            case .pistons:
                pistons
            case .slipstream:
                SlipstreamView(spectrumBuffer: spectrumBuffer, settings: slipstreamSettings)
                    .background(.black)
            case .afterglow:
                AfterglowView(spectrumBuffer: spectrumBuffer)
                    .background(.black)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack {
                Picker("Visualizer", selection: $scene) {
                    Text("Pistons").tag(Scene.pistons)
                    Text("Afterglow").tag(Scene.afterglow)
                    Text("Slipstream").tag(Scene.slipstream)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                #if DEBUG
                if scene == .pistons || scene == .slipstream {
                    Button {
                        isShowingControls.toggle()
                    } label: {
                        Label("\(scene.rawValue) controls", systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .popover(isPresented: $isShowingControls, arrowEdge: .bottom) {
                        if scene == .slipstream {
                            slipstreamControls
                        } else {
                            pistonControls
                        }
                    }
                }
                #endif
                Button(action: onClose) {
                    Label("Close visualizer", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .help("Close visualizer (Escape)")
            }
            // The scene is always dark, so match the buttons to it in light mode.
            .environment(\.colorScheme, .dark)
            .padding(20)
        }
        .accessibilityLabel("Audio visualizer")
        .accessibilityValue(scene.rawValue)
        .background {
            Button("Dismiss visualizer controls or close visualizer") {
                if isShowingControls {
                    isShowingControls = false
                } else {
                    onClose()
                }
            }
            .keyboardShortcut(.cancelAction)
            .hidden()
            .accessibilityHidden(true)
        }
        .accessibilityActions {
            if playback.currentTrack != nil {
                Button(playback.isPlaying ? "Pause" : "Play") { playback.togglePlayPause() }
                Button("Previous track") { playback.previous() }
                Button("Next track") { playback.next() }
            }
        }
        #if DEBUG
        .debugViewUpdates("VisualizerView")
        #endif
    }

    private var pistons: some View {
        ArtworkVisualizerView(
            pistonSettings: pistonSettings,
            pistonCamera: $pistonCamera,
            spectrumBuffer: spectrumBuffer,
            artworkURL: playback.currentTrack?.displayArtworkURL,
            artworkLoader: artworkLoader
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($isOrbiting) { _, active, _ in active = true }
                .onChanged { value in
                    guard !movesWindow(value) else { return }
                    orbitCoast?.cancel()
                    let delta = CGSize(width: value.translation.width - orbitTranslation.width,
                                       height: value.translation.height - orbitTranslation.height)
                    orbitTranslation = value.translation
                    orbit(by: delta)
                }
                .onEnded { value in
                    orbitTranslation = .zero
                    guard !movesWindow(value) else { return }
                    coastOrbit(velocity: value.velocity)
                }
        )
        .onChange(of: isOrbiting) { _, active in
            if !active { orbitTranslation = .zero }
        }
        .onDisappear { orbitCoast?.cancel() }
    }

    /// The scene extends under the hidden title bar, where a drag moves the window.
    private func movesWindow(_ drag: DragGesture.Value) -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        return drag.startLocation.y < window.frame.height - window.contentLayoutRect.height
    }

    private func orbit(by delta: CGSize) {
        pistonCamera.orbit(
            delta: SIMD2(Float(delta.width), Float(delta.height)),
            viewport: SIMD2(Float(viewportSize.width), Float(viewportSize.height)),
            pitchRange: PistonCameraProjection.orbitPitchRange(
                size: viewportSize, zoom: pistonCamera.zoom, targetHeight: pistonCamera.target.y))
    }

    /// Keeps the orbit turning after a drag is released, slowing to a stop.
    private func coastOrbit(velocity: CGSize) {
        orbitCoast?.cancel()
        // A flick can report extreme speeds; cap it at a brisk spin.
        let speed = hypot(velocity.width, velocity.height)
        guard speed > 40 else { return }
        let limit = min(1, 3000 / speed)
        var velocity = CGSize(width: velocity.width * limit, height: velocity.height * limit)
        orbitCoast = Task { @MainActor in
            var last = ContinuousClock.now
            var expected = pistonCamera
            while hypot(velocity.width, velocity.height) > 8 {
                try? await Task.sleep(for: .milliseconds(8))
                // Stop if a camera reset or another change moved the orbit meanwhile.
                guard !Task.isCancelled, pistonCamera.yaw == expected.yaw,
                      pistonCamera.pitch == expected.pitch else { return }
                let now = ContinuousClock.now
                let elapsed = min(0.05, (now - last) / .seconds(1))
                last = now
                orbit(by: CGSize(width: velocity.width * elapsed, height: velocity.height * elapsed))
                expected = pistonCamera
                // Lose about 95% of the speed each second.
                let decay = exp(-3 * elapsed)
                velocity = CGSize(width: velocity.width * decay, height: velocity.height * decay)
            }
        }
    }

    #if DEBUG
    private var slipstreamControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Slipstream").font(.headline)
                Spacer()
                Button("Reset") {
                    slipstreamSettings = SlipstreamSettings()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Motion").font(.subheadline.bold())
                    tuningSlider("Base speed", value: $slipstreamSettings.speed, range: 0...12)
                    tuningSlider("Bass speed boost", value: $slipstreamSettings.bassSpeed, range: 0...20)
                    tuningSlider("Bass and treble response rate", value: $slipstreamSettings.pulseResponse, range: 1...60)
                    tuningSlider("Spectrum response rate", value: $slipstreamSettings.spectrumResponse, range: 1...60)
                    Divider()
                    Text("Tunnel").font(.subheadline.bold())
                    tuningSlider("Bend", value: $slipstreamSettings.tunnel.bendAmount, range: 0...2)
                    tuningSlider("Twist", value: $slipstreamSettings.tunnel.twist, range: 0...4)
                    tuningSlider("Zoom", value: $slipstreamSettings.tunnel.zoom, range: 0.5...3)
                    tuningSlider("Radius", value: $slipstreamSettings.tunnel.radius, range: 1.5...6)
                    tuningSlider("Wall contraction", value: $slipstreamSettings.tunnel.contraction, range: 0...3)
                    tuningSlider("Contour displacement", value: $slipstreamSettings.tunnel.displacement, range: 0...5)
                    Divider()
                    Text("Lighting").font(.subheadline.bold())
                    tuningSlider("Bass brightness gain", value: $slipstreamSettings.tunnel.bassGain, range: 0...8)
                    tuningSlider("Treble brightness gain", value: $slipstreamSettings.tunnel.trebleGain, range: 0...20)
                    tuningSlider("Contour width", value: $slipstreamSettings.tunnel.lineWidth, range: 0.002...0.1, format: "%.3f")
                    tuningSlider("Rail width", value: $slipstreamSettings.tunnel.railWidth, range: 0.005...0.5, format: "%.3f")
                    tuningSlider("Rail brightness", value: $slipstreamSettings.tunnel.rails, range: 0...3)
                    tuningSlider("Star brightness", value: $slipstreamSettings.tunnel.stars, range: 0...5)
                    tuningSlider("Exposure", value: $slipstreamSettings.tunnel.exposure, range: 0.1...5)
                    tuningSlider("Fog distance", value: $slipstreamSettings.tunnel.fogDistance, range: 1...24)
                }
            }
            .frame(maxHeight: 520)
        }
        .padding(20)
        .frame(width: 320)
    }

    private var pistonControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Pistons").font(.headline)
                Spacer()
                Button("Reset") {
                    pistonSettings = PistonSettings()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    tuningSlider("Ropes per piston", value: $pistonSettings.stringsPerPiston, range: 4...64, step: 2)
                    tuningSlider("Rope length", value: $pistonSettings.ropeLength, range: 0.5...5)
                    tuningSlider("Rope stretchiness", value: $pistonSettings.ropeStretchiness, range: 0...1)
                    tuningSlider("Rope thickness", value: $pistonSettings.ropeThickness, range: 0.004...0.08, format: "%.3f")
                    tuningSlider("Neutral rope glow", value: $pistonSettings.neutralRopeGlow, range: 0...1)
                    tuningSlider("Resting rope brightness", value: $pistonSettings.restingRopeBrightness, range: 0...1)
                        .help("Rope brightness while a piston rests at the bottom. Ropes fade to full brightness over the first 10% of its travel.")
                    tuningSlider("Resting rope glow", value: $pistonSettings.restingRopeGlow, range: 0...1)
                        .help("Rope halo strength while a piston rests at the bottom. The halo fades to full strength over the first 10% of its travel.")
                    tuningSlider("Bloom strength", value: $pistonSettings.bloomStrength, range: 0...3)
                    tuningSlider("Light tint", value: $pistonSettings.lightTint, range: 0...1)
                        .help("How strongly the artwork accent tints the scene lighting. 0 keeps it white.")
                    tuningSlider("Light Y offset", value: $pistonSettings.lightYOffset, range: -0.6...3)
                        .help("Raises or lowers the scene light. Lower lights rake across the pistons and cast longer shadows.")
                    tuningSlider("Light Z offset", value: $pistonSettings.lightZOffset, range: -3...3)
                        .help("Moves the scene light toward the default view (positive) or further behind the pistons (negative).")
                    tuningSlider("Damping", value: $pistonSettings.damping, range: 0.001...0.08, format: "%.3f")
                    tuningSlider("Gravity", value: $pistonSettings.gravity, range: 0...20)
                    Divider()
                    tuningSlider("Piston travel", value: $pistonSettings.travel, range: 0...5)
                    tuningSlider("Sudden-change smoothing", value: $pistonSettings.suddenChangeSmoothing, range: 0...10, format: "%.2f×")
                        .help("Softens sudden large amplitude changes. This control adds no delay to small and gradual changes. 0 disables it; higher values soften large changes more.")
                    tuningSlider("Motion smoothing", value: $pistonSettings.motionSmoothing, range: 0...1, format: "%.2f×")
                        .help("Smooths every piston movement, with faster rises and slower falls. 0 disables it; 1× uses the original smoothing rates. Works together with sudden-change smoothing.")
                    tuningSlider("Head twist", value: $pistonSettings.headTwist, range: -360...360, format: "%.0f°")
                    Divider()
                    Text("Cylinder stripes").font(.subheadline.bold())
                    tuningSlider("Stripe thickness", value: $pistonSettings.stripeThickness, range: 0...0.08, format: "%.3f")
                    tuningSlider("Stripe frequency", value: $pistonSettings.stripeFrequency, range: 1...12)
                    ColorPicker("Stripe color", selection: pistonColor(\.stripeColor), supportsOpacity: false)
                    Divider()
                    Text("Scene colors").font(.subheadline.bold())
                    ColorPicker("Ground color", selection: pistonColor(\.groundColor), supportsOpacity: false)
                    ColorPicker("Background color", selection: pistonColor(\.backgroundColor), supportsOpacity: false)
                    Divider()
                    Text("Environment").font(.subheadline.bold())
                    tuningSlider("Sky glow", value: $pistonSettings.skyGlow, range: 0...2)
                        .help("Afterglow along the horizon in the artwork's color. It brightens with the music.")
                    tuningSlider("Stars", value: $pistonSettings.skyStars, range: 0...2)
                    tuningSlider("Nebula", value: $pistonSettings.skyNebula, range: 0...2)
                        .help("Overall nebula strength. The bass response below scales it.")
                    Divider()
                    Text("Nebula bass response").font(.subheadline.bold())
                    tuningSlider("Resting brightness", value: $pistonSettings.nebulaRestingBrightness, range: 0...2)
                        .help("Nebula brightness with no recent bass jumps. Set to 1 with zero boost for a steady nebula.")
                    tuningSlider("Bass boost", value: $pistonSettings.nebulaBassBoost, range: 0...4)
                        .help("Brightness a full-strength bass jump adds on top of the resting brightness. 0 disables the response.")
                    tuningSlider("Jump sensitivity", value: $pistonSettings.nebulaJumpSensitivity, range: 0.5...10, format: "%.2f×")
                        .help("How large a jump in bass level reaches the full boost. Higher values react to smaller jumps.")
                    tuningSlider("Attack", value: $pistonSettings.nebulaAttack, range: 0...0.5, format: "%.2f s")
                        .help("Time to brighten toward a jump. Longer softens each flash.")
                    tuningSlider("Decay", value: $pistonSettings.nebulaDecay, range: 0.05...4, format: "%.2f s")
                        .help("Time to fade back after a jump while the bass holds steady or falls.")
                    tuningSlider("Steady time", value: $pistonSettings.nebulaSteadyTime, range: 0.05...3, format: "%.2f s")
                        .help("How quickly a sustained bass level stops counting as a jump. Longer lets slow swells brighten the nebula too.")
                    tuningSlider("Bass cutoff", value: $pistonSettings.nebulaBassCutoff, range: 60...500, format: "%.0f Hz")
                        .help("Highest frequency that drives the nebula, from 30 Hz up. 60 Hz is sub-bass only; 250 Hz includes bass.")
                    Divider()
                    tuningSlider("Floor reflection", value: $pistonSettings.groundReflection, range: 0...1)
                    tuningSlider("Floor rope light", value: $pistonSettings.groundRopeLight, range: 0...2)
                        .help("Colored light the glowing ropes cast on the floor.")
                    tuningSlider("Floor tile seams", value: $pistonSettings.groundTileSeams, range: 0...1)
                    Divider()
                    Text("Cylinder material").font(.subheadline.bold())
                    ColorPicker("Steel color", selection: pistonColor(\.metalColor), supportsOpacity: false)
                    ColorPicker("Base color", selection: pistonColor(\.baseColor), supportsOpacity: false)
                    tuningSlider("Roughness", value: $pistonSettings.roughness, range: 0.08...0.8)
                    tuningSlider("Metallic", value: $pistonSettings.metallic, range: 0...1)
                    tuningSlider("Reflections", value: $pistonSettings.reflectionStrength, range: 0...3)
                    tuningSlider("Edge softness", value: $pistonSettings.edgeSoftness, range: 0...0.05, format: "%.3f")
                    Divider()
                    gradeControls($pistonSettings.grade)
                }
            }
            .frame(maxHeight: 520)
        }
        .padding(20)
        .frame(width: 320)
    }

    private func pistonColor(_ keyPath: WritableKeyPath<PistonSettings, SIMD3<Float>>) -> Binding<Color> {
        linearColor($pistonSettings[dynamicMember: keyPath])
    }

    private func linearColor(_ value: Binding<SIMD3<Float>>) -> Binding<Color> {
        Binding(
            get: {
                let rgb = value.wrappedValue
                return Color(.sRGBLinear, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
            },
            set: { color in
                guard let cgSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
                      let space = NSColorSpace(cgColorSpace: cgSpace),
                      let rgb = NSColor(color).usingColorSpace(space) else { return }
                value.wrappedValue = SIMD3(Float(rgb.redComponent), Float(rgb.greenComponent), Float(rgb.blueComponent))
            }
        )
    }

    @ViewBuilder
    private func gradeControls(_ grade: Binding<VisualizerGrade>) -> some View {
        Text("Color grading").font(.subheadline.bold())
        tuningSlider("Amount", value: grade.amount, range: 0...1)
            .help("Blend between the original and graded frame. 0 turns grading off.")
        tuningSlider("Contrast", value: grade.contrast, range: 0.5...2)
        tuningSlider("Saturation", value: grade.saturation, range: 0...2)
        ColorPicker("Shadow tint", selection: linearColor(grade.shadowTint), supportsOpacity: false)
            .help("Hue for dark areas. White is neutral; tints keep brightness unchanged.")
        ColorPicker("Highlight tint", selection: linearColor(grade.highlightTint), supportsOpacity: false)
            .help("Hue for bright areas. White is neutral; tints keep brightness unchanged.")
    }

    private func tuningSlider(
        _ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            ) { Text(title) }
            .labelsHidden()
        }
    }

    private func tuningSlider(
        _ title: String, value: Binding<Float>, range: ClosedRange<Float>, format: String = "%.2f"
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range) { Text(title) }
                .labelsHidden()
        }
    }
    #endif
}

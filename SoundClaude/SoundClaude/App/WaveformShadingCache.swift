import AppKit

struct WaveformShadingStyle: Equatable {
    // Scales how far the profile darkens toward the bar base.
    var depth: Double
    // Scales the white crest near the bar top.
    var crest: Double
    // Darken lightness only, so the base stays a deeper accent instead of
    // turning muddy against light backgrounds.
    var preservesChroma: Bool

    static let dark = WaveformShadingStyle(depth: 1, crest: 1, preservesChroma: false)
    static let light = WaveformShadingStyle(depth: 0.4, crest: 0.4, preservesChroma: true)
}

// Each view retains a small palette across animation frames. Key by resolved
// CGColor and style so color and highlight changes get fresh shading.
final class WaveformShadingCache {
    private var entries: [(color: CGColor, style: WaveformShadingStyle, image: CGImage)] = []

    func image(for color: CGColor, style: WaveformShadingStyle) -> CGImage? {
        if let entry = entries.first(where: { $0.color == color && $0.style == style }) {
            return entry.image
        }
        guard let gradient = makeGradient(for: color, style: style),
              let context = CGContext(
                data: nil, width: 1, height: 256,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.linearSRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        // Match the bottom-up bar coordinates. The strip has enough samples
        // for Retina detail bars and is independent of their animated heights.
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 256),
            end: .zero,
            options: []
        )
        guard let image = context.makeImage() else { return nil }
        if entries.count == 8 {
            entries.removeFirst()
        }
        entries.append((color, style, image))
        return image
    }

    private func makeGradient(for color: CGColor, style: WaveformShadingStyle) -> CGGradient? {
        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        guard let components = color.converted(
            to: colorSpace, intent: .relativeColorimetric, options: nil
        )?.components, components.count == 4 else { return nil }

        let base = OKLab(linearRGB: SIMD3(
            Double(components[0]), Double(components[1]), Double(components[2])
        )).value
        // Build the shaded stops and interpolate them in OKLab, including
        // the white crest. Keep alpha constant throughout the surface.
        let profile: [(location: CGFloat, brightness: CGFloat, highlight: CGFloat)] = [
            (0,    0.97, 0.10),
            (0.1,  1,    0.34),
            (0.26, 1,    0.12),
            (0.55, 0.95, 0.03),
            (1,    0.82, 0)
        ]
        let stops = profile.map { stop in
            let highlight = Double(stop.highlight) * style.crest
            let brightness = 1 - (1 - Double(stop.brightness)) * style.depth
            let shaded = style.preservesChroma
                ? SIMD3(base.x * brightness, base.y, base.z)
                : base * brightness
            return shaded * (1 - highlight) + SIMD3<Double>(highlight, 0, 0)
        }
        // Core Graphics interpolates in RGB. Sample the OKLab curve densely
        // and include the exact profile stops to preserve each crest.
        let locations = Array(Set((0...64).map { CGFloat($0) / 64 }
            + profile.map(\.location))).sorted()
        let colors = locations.map { fraction in
            let upperIndex = profile.firstIndex { $0.location > fraction }
                ?? (profile.count - 1)
            let lower = profile[upperIndex - 1]
            let upper = profile[upperIndex]
            let t = (fraction - lower.location) / (upper.location - lower.location)
            let eased = t * t * (3 - 2 * t)
            let lab = stops[upperIndex - 1]
                + (stops[upperIndex] - stops[upperIndex - 1]) * Double(eased)
            let rgb = OKLab(value: lab).linearRGB
            return CGColor(colorSpace: colorSpace, components: [
                CGFloat(min(max(rgb.x, 0), 1)),
                CGFloat(min(max(rgb.y, 0), 1)),
                CGFloat(min(max(rgb.z, 0), 1)),
                components[3]
            ])!
        }
        return CGGradient(
            colorsSpace: colorSpace, colors: colors as CFArray, locations: locations
        )

    }
}

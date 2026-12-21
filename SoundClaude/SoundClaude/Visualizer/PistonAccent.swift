import Foundation
import simd

struct PistonAccent: Equatable {
    private let lab: SIMD3<Double>
    let strength: Float

    init(sRGB: SIMD3<Double>) {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        lab = OKLab(linearRGB: SIMD3(linear(sRGB.x), linear(sRGB.y), linear(sRGB.z))).value
        // Fade to black for missing artwork without dimming muted midpoints.
        strength = Float(min(1, max(0, sRGB.max() / 0.75)))
    }

    private init(lab: SIMD3<Double>, strength: Float) {
        self.lab = lab
        self.strength = strength
    }

    func interpolated(to target: Self, fraction: Float) -> Self {
        if fraction == 1 { return target }
        return Self(lab: lab + (target.lab - lab) * Double(fraction),
                    strength: strength + (target.strength - strength) * fraction)
    }

    var sky: SIMD3<Float> {
        let color = simd_clamp(OKLab(value: lab).linearRGB, .zero, .one)
        guard color.max() > 0 else { return .zero }
        return SIMD3<Float>(color / color.max()) * strength
    }
}

import Foundation

// OKLab conversion matrices:
// https://bottosson.github.io/posts/oklab/#converting-from-linear-srgb-to-oklab
struct OKLab {
    let value: SIMD3<Double>

    init(value: SIMD3<Double>) {
        self.value = value
    }

    init(linearRGB rgb: SIMD3<Double>) {
        let l = cbrt(0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z)
        let m = cbrt(0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z)
        let s = cbrt(0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z)
        value = SIMD3(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    var linearRGB: SIMD3<Double> {
        let roots = SIMD3(
            value.x + 0.3963377774 * value.y + 0.2158037573 * value.z,
            value.x - 0.1055613458 * value.y - 0.0638541728 * value.z,
            value.x - 0.0894841775 * value.y - 1.2914855480 * value.z
        )
        let cubes = roots * roots * roots
        return SIMD3(
            4.0767416621 * cubes.x - 3.3077115913 * cubes.y + 0.2309699292 * cubes.z,
            -1.2684380046 * cubes.x + 2.6097574011 * cubes.y - 0.3413193965 * cubes.z,
            -0.0041960863 * cubes.x - 0.7034186147 * cubes.y + 1.7076147010 * cubes.z
        )
    }
}

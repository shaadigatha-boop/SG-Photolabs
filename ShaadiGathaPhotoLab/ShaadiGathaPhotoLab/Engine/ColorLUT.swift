import Foundation
import CoreGraphics

/// Monotone cubic interpolation through curve points (no overshoot between points).
enum CurveMath {
    static func table(_ points: [CGPoint], count: Int = 256) -> [Double] {
        let sorted = points.sorted { $0.x < $1.x }
        guard sorted.count >= 2 else { return (0..<count).map { Double($0) / Double(count - 1) } }
        let xs = sorted.map { Double($0.x) }
        let ys = sorted.map { Double($0.y) }
        let n = xs.count

        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = xs[i + 1] - xs[i]
            slopes[i] = dx > 0 ? (ys[i + 1] - ys[i]) / dx : 0
        }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
            }
        }
        for i in 0..<(n - 1) {
            if slopes[i] == 0 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let a = tangents[i] / slopes[i]
                let b = tangents[i + 1] / slopes[i]
                let s = a * a + b * b
                if s > 9 {
                    let t = 3 / s.squareRoot()
                    tangents[i] = t * a * slopes[i]
                    tangents[i + 1] = t * b * slopes[i]
                }
            }
        }

        var result = [Double](repeating: 0, count: count)
        var segment = 0
        for k in 0..<count {
            let x = Double(k) / Double(count - 1)
            if x <= xs[0] { result[k] = ys[0]; continue }
            if x >= xs[n - 1] { result[k] = ys[n - 1]; continue }
            while segment < n - 2 && x > xs[segment + 1] { segment += 1 }
            let h = xs[segment + 1] - xs[segment]
            guard h > 0 else { result[k] = ys[segment]; continue }
            let t = (x - xs[segment]) / h
            let t2 = t * t, t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * ys[segment]
                + (t3 - 2 * t2 + t) * h * tangents[segment]
                + (-2 * t3 + 3 * t2) * ys[segment + 1]
                + (t3 - t2) * h * tangents[segment + 1]
            result[k] = min(max(y, 0), 1)
        }
        return result
    }

    static func lookup(_ table: [Double], _ value: Double) -> Double {
        let position = min(max(value, 0), 1) * Double(table.count - 1)
        let i = Int(position)
        if i >= table.count - 1 { return table[table.count - 1] }
        let f = position - Double(i)
        return table[i] * (1 - f) + table[i + 1] * f
    }
}

/// Builds a 3D color lookup table that holds the tone curve, color mixer, point colors and color grading.
/// All of these are pure "color in -> color out" functions, so one cube applies them in a single pass.
enum ColorLUT {
    static let dimension = 32
    static let colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func isIdentity(curve: ToneCurve, mixer: ColorMixer, points: [PointColor], grading: ColorGrading) -> Bool {
        curve.isIdentity && mixer.isIdentity && grading.isIdentity && points.allSatisfy(\.isIdentity)
    }

    static func make(curve: ToneCurve, mixer: ColorMixer, points: [PointColor], grading: ColorGrading) -> Data {
        let n = dimension
        let activePoints = points.filter { !$0.isIdentity }
        let mixerActive = !mixer.isIdentity
        let gradingActive = !grading.isIdentity
        let hslActive = mixerActive || !activePoints.isEmpty
        let curveActive = !curve.isIdentity
        let master = CurveMath.table(curve.rgb)
        let redTable = CurveMath.table(curve.red)
        let greenTable = CurveMath.table(curve.green)
        let blueTable = CurveMath.table(curve.blue)

        var cube = [Float](repeating: 0, count: n * n * n * 4)
        var index = 0
        let step = 1.0 / Double(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    var rgb = SIMD3<Double>(Double(r) * step, Double(g) * step, Double(b) * step)
                    if curveActive {
                        rgb = SIMD3<Double>(
                            CurveMath.lookup(redTable, CurveMath.lookup(master, rgb.x)),
                            CurveMath.lookup(greenTable, CurveMath.lookup(master, rgb.y)),
                            CurveMath.lookup(blueTable, CurveMath.lookup(master, rgb.z)))
                    }
                    if hslActive {
                        rgb = applyHSL(rgb, mixer: mixer, mixerActive: mixerActive, points: activePoints)
                    }
                    if gradingActive {
                        rgb = applyGrading(rgb, grading)
                    }
                    cube[index] = Float(min(max(rgb.x, 0), 1))
                    cube[index + 1] = Float(min(max(rgb.y, 0), 1))
                    cube[index + 2] = Float(min(max(rgb.z, 0), 1))
                    cube[index + 3] = 1
                    index += 4
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: Color mixer + point color

    private static func applyHSL(_ rgb: SIMD3<Double>, mixer: ColorMixer, mixerActive: Bool, points: [PointColor]) -> SIMD3<Double> {
        let hsl = rgbToHSL(rgb)
        guard hsl.s > 0.001 else { return rgb }   // grays are untouched

        var hueShift = 0.0, satShift = 0.0, lumShift = 0.0

        if mixerActive {
            for (band, weight) in bandWeights(hue: hsl.h) {
                let adjust = mixer.bands[band]
                hueShift += weight * adjust.hue
                satShift += weight * adjust.saturation
                lumShift += weight * adjust.luminance
            }
        }

        for point in points {
            let hueTolerance = 12 + point.range * 0.5                 // 12°...62°
            var distance = abs(hsl.h - point.hue).truncatingRemainder(dividingBy: 360)
            if distance > 180 { distance = 360 - distance }
            let hueWeight = smooth(max(0, 1 - distance / hueTolerance))
            let satTolerance = 0.15 + point.range / 100 * 0.6
            let satWeight = smooth(max(0, 1 - abs(hsl.s - point.saturation) / satTolerance))
            let weight = hueWeight * satWeight
            hueShift += weight * point.hueShift
            satShift += weight * point.saturationShift
            lumShift += weight * point.luminanceShift
        }

        var h = (hsl.h + hueShift * 0.3).truncatingRemainder(dividingBy: 360)   // up to ±30°
        if h < 0 { h += 360 }
        let s = min(1, max(0, hsl.s * (1 + satShift / 100)))
        let colorfulness = min(1, hsl.s * 1.5)
        let l = min(1, max(0, hsl.l + lumShift / 100 * 0.25 * colorfulness))
        return hslToRGB(h: h, s: s, l: l)
    }

    /// Splits a hue between its two neighbouring mixer bands with a smooth falloff.
    private static func bandWeights(hue: Double) -> [(Int, Double)] {
        let centers = MixerBand.allCases.map(\.centerHue)
        for i in 0..<centers.count {
            let start = centers[i]
            let end = i == centers.count - 1 ? 360 : centers[i + 1]
            if hue >= start && hue < end {
                let t = smooth((hue - start) / (end - start))
                return [(i, 1 - t), ((i + 1) % centers.count, t)]
            }
        }
        return [(0, 1)]
    }

    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    // MARK: Color grading

    private static func applyGrading(_ rgb: SIMD3<Double>, _ grading: ColorGrading) -> SIMD3<Double> {
        let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
        let y = min(1, max(0, luma + grading.balance / 100 * 0.3))
        let power = 1.5 + (1 - grading.blending / 100) * 2.5
        let shadowWeight = pow(1 - y, power)
        let highlightWeight = pow(y, power)
        let midWeight = max(0, 1 - shadowWeight - highlightWeight)

        var out = rgb
        out += offset(for: grading.shadows) * shadowWeight
        out += offset(for: grading.midtones) * midWeight
        out += offset(for: grading.highlights) * highlightWeight
        out += offset(for: grading.global)
        return out
    }

    private static func offset(for wheel: GradeWheel) -> SIMD3<Double> {
        guard !wheel.isIdentity else { return .zero }
        let tint = hslToRGB(h: wheel.hue, s: 1, l: 0.5)
        let mean = (tint.x + tint.y + tint.z) / 3
        let chroma = (tint - SIMD3<Double>(repeating: mean)) * (wheel.saturation / 100 * 0.22)
        return chroma + SIMD3<Double>(repeating: wheel.luminance / 100 * 0.2)
    }

    // MARK: HSL helpers

    static func rgbToHSL(_ c: SIMD3<Double>) -> (h: Double, s: Double, l: Double) {
        let maxV = max(c.x, c.y, c.z)
        let minV = min(c.x, c.y, c.z)
        let l = (maxV + minV) / 2
        let d = maxV - minV
        if d < 1e-6 { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
        var h: Double
        if maxV == c.x {
            h = (c.y - c.z) / d + (c.y < c.z ? 6 : 0)
        } else if maxV == c.y {
            h = (c.z - c.x) / d + 2
        } else {
            h = (c.x - c.y) / d + 4
        }
        h *= 60
        return (h, s, l)
    }

    static func hslToRGB(h: Double, s: Double, l: Double) -> SIMD3<Double> {
        if s <= 0 { return SIMD3<Double>(repeating: l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        let hk = h / 360
        func channel(_ value: Double) -> Double {
            var t = value
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return SIMD3<Double>(channel(hk + 1.0 / 3), channel(hk), channel(hk - 1.0 / 3))
    }
}

import Foundation

/// One-tap "Auto": looks at the photo's brightness distribution and suggests Light settings
/// plus a little vibrance for flat photos.
enum AutoTone {
    struct Suggestion {
        var light: LightSettings
        var vibrance: Double
    }

    static func suggest(from sampler: PixelSampler) -> Suggestion {
        var histogram = [Double](repeating: 0, count: 256)
        var lumaSum = 0.0, lumaSquares = 0.0, saturationSum = 0.0, count = 0.0
        let step = max(1, Int((Double(sampler.width * sampler.height) / 60_000).squareRoot()))

        var y = 0
        while y < sampler.height {
            var x = 0
            while x < sampler.width {
                let c = sampler.color(x: x, y: y)
                let luma = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
                let maxC = max(c.x, c.y, c.z), minC = min(c.x, c.y, c.z)
                histogram[min(255, Int(luma * 255))] += 1
                lumaSum += luma
                lumaSquares += luma * luma
                saturationSum += maxC > 0 ? (maxC - minC) / maxC : 0
                count += 1
                x += step
            }
            y += step
        }
        guard count > 0 else { return Suggestion(light: LightSettings(), vibrance: 0) }

        func percentile(_ p: Double) -> Double {
            let target = p * count
            var running = 0.0
            for (i, value) in histogram.enumerated() {
                running += value
                if running >= target { return Double(i) / 255 }
            }
            return 1
        }

        let mean = lumaSum / count
        let spread = max(0, lumaSquares / count - mean * mean).squareRoot()
        let meanSaturation = saturationSum / count

        // Exposure: bring the average toward a mid tone (gamma space, so scale by 2.2).
        var exposure = 2.2 * log2(0.46 / max(mean, 0.02)) * 0.6
        exposure = (min(max(exposure, -2), 2) * 20).rounded() / 20
        let gain = pow(2, exposure / 2.2)

        let low = percentile(0.01) * gain
        let low5 = percentile(0.05) * gain
        let high = min(1, percentile(0.99) * gain)

        var light = LightSettings()
        light.exposure = exposure
        light.highlights = high > 0.92 ? -min(70, (high - 0.92) * 500) : 0
        light.shadows = low5 < 0.12 ? min(60, (0.12 - low5) * 400) : 0
        light.whites = min(max((0.96 - high) * 120, -30), 40)
        light.blacks = min(max(-(low - 0.02) * 200, -40), 20)
        light.contrast = min(max((0.21 - spread) * 150, -20), 30)

        light.highlights = light.highlights.rounded()
        light.shadows = light.shadows.rounded()
        light.whites = light.whites.rounded()
        light.blacks = light.blacks.rounded()
        light.contrast = light.contrast.rounded()

        let vibrance = meanSaturation < 0.35 ? min(25, (0.35 - meanSaturation) * 80).rounded() : 5
        return Suggestion(light: light, vibrance: vibrance)
    }
}

import CoreGraphics
import Foundation

/// 8-bit RGBA copy of the editing proxy, for the eyedropper and for choosing healing sources.
struct PixelSampler {
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        pixels = buffer
    }

    /// Color at pixel (x, y), top-left origin, as 0...1 sRGB.
    func color(x: Int, y: Int) -> SIMD3<Double> {
        let cx = min(max(x, 0), width - 1)
        let cy = min(max(y, 0), height - 1)
        let i = (cy * width + cx) * 4
        return SIMD3<Double>(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255
    }

    /// Average color in a small square around a normalized point.
    func averageColor(at point: CGPoint, radius: Int = 3) -> SIMD3<Double> {
        let x = Int(point.x * CGFloat(width)), y = Int(point.y * CGFloat(height))
        var sum = SIMD3<Double>.zero
        var count = 0.0
        for dy in -radius...radius {
            for dx in -radius...radius {
                sum += color(x: x + dx, y: y + dy)
                count += 1
            }
        }
        return sum / count
    }

    /// Mean color and brightness spread of the pixels in a ring (or disk when inner == 0).
    func stats(center: CGPoint, inner: Double, outer: Double) -> (mean: SIMD3<Double>, spread: Double) {
        let cx = Double(center.x), cy = Double(center.y)
        let step = max(1, Int(outer / 8))
        let minX = Int(cx - outer), maxX = Int(cx + outer)
        let minY = Int(cy - outer), maxY = Int(cy + outer)
        var sum = SIMD3<Double>.zero
        var lumaSum = 0.0, lumaSquares = 0.0, count = 0.0
        var y = minY
        while y <= maxY {
            var x = minX
            while x <= maxX {
                let d = hypot(Double(x) - cx, Double(y) - cy)
                if d >= inner && d <= outer {
                    let c = color(x: x, y: y)
                    let luma = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
                    sum += c
                    lumaSum += luma
                    lumaSquares += luma * luma
                    count += 1
                }
                x += step
            }
            y += step
        }
        guard count > 0 else { return (.zero, 1) }
        let meanLuma = lumaSum / count
        let variance = max(0, lumaSquares / count - meanLuma * meanLuma)
        return (sum / count, variance.squareRoot())
    }
}

enum HealingSourceFinder {
    /// Picks a nearby patch whose color matches the area around the blemish and that has
    /// little texture of its own. Returns the normalized offset from the spot center.
    static func findOffset(center: CGPoint, radius: Double, sampler: PixelSampler) -> CGPoint {
        let w = Double(sampler.width), h = Double(sampler.height)
        let cx = Double(center.x) * w, cy = Double(center.y) * h
        let r = max(2, radius * w)
        let surroundings = sampler.stats(center: CGPoint(x: cx, y: cy), inner: r * 1.05, outer: r * 1.8)

        var bestScore = Double.greatestFiniteMagnitude
        // Fallback when no candidate fits inside the photo: toward the middle of the photo.
        let toMiddleX = w / 2 - cx, toMiddleY = h / 2 - cy
        let toMiddle = max(1, hypot(toMiddleX, toMiddleY))
        var bestDX = toMiddleX / toMiddle * r * 2.2, bestDY = toMiddleY / toMiddle * r * 2.2
        for distance in [2.1, 2.6, 3.2] {
            for k in 0..<12 {
                let angle = Double(k) / 12 * 2 * .pi
                let px = cx + cos(angle) * r * distance
                let py = cy + sin(angle) * r * distance
                guard px - r >= 0, py - r >= 0, px + r < w, py + r < h else { continue }
                let patch = sampler.stats(center: CGPoint(x: px, y: py), inner: 0, outer: r)
                let diff = patch.mean - surroundings.mean
                let colorDistance = (diff * diff).sum().squareRoot()
                let score = colorDistance + patch.spread * 0.6 + distance * 0.01
                if score < bestScore {
                    bestScore = score
                    bestDX = px - cx
                    bestDY = py - cy
                }
            }
        }
        return CGPoint(x: bestDX / w, y: bestDY / h)
    }
}

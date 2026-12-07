import CoreGraphics
import Foundation

/// Red, green, blue and luminance histograms of the rendered preview, normalized to 0...1.
struct Histogram: Equatable {
    static let binCount = 64

    var red: [Double]
    var green: [Double]
    var blue: [Double]
    var luma: [Double]
    /// Fraction of pixels with a channel at pure white / all channels at pure black.
    var highlightClipping: Double
    var shadowClipping: Double

    static func compute(from image: CGImage) -> Histogram? {
        let scale = min(1, 200 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale))
        let h = max(1, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let bins = binCount
        var r = [Double](repeating: 0, count: bins)
        var g = [Double](repeating: 0, count: bins)
        var b = [Double](repeating: 0, count: bins)
        var l = [Double](repeating: 0, count: bins)
        var highClipped = 0, lowClipped = 0
        var i = 0
        while i < buffer.count {
            let rv = Int(buffer[i]), gv = Int(buffer[i + 1]), bv = Int(buffer[i + 2])
            let lv = (2126 * rv + 7152 * gv + 722 * bv) / 10000
            r[rv * bins / 256] += 1
            g[gv * bins / 256] += 1
            b[bv * bins / 256] += 1
            l[min(255, lv) * bins / 256] += 1
            if rv >= 254 || gv >= 254 || bv >= 254 { highClipped += 1 }
            if rv <= 1 && gv <= 1 && bv <= 1 { lowClipped += 1 }
            i += 4
        }

        // Scale by the tallest bar, ignoring the end bins so clipping spikes don't flatten the rest.
        let inner = 1..<(bins - 1)
        let rMax: Double = r[inner].max() ?? 0
        let gMax: Double = g[inner].max() ?? 0
        let bMax: Double = b[inner].max() ?? 0
        let lMax: Double = l[inner].max() ?? 0
        let peak = max(max(rMax, gMax), max(bMax, lMax)) * 1.05
        guard peak > 0 else { return nil }
        func normalize(_ values: [Double]) -> [Double] { values.map { min(1, $0 / peak) } }
        let total = Double(w * h)
        return Histogram(red: normalize(r), green: normalize(g), blue: normalize(b), luma: normalize(l),
                         highlightClipping: Double(highClipped) / total,
                         shadowClipping: Double(lowClipped) / total)
    }
}

import CoreGraphics
import Foundation

/// Finds the sky without a trained model: smooth areas that are blue, bright gray or a soft
/// gradient, grown outward from the top edge of the photo. Returns a grayscale mask, or nil
/// when there is too little sky.
enum SkyDetector {
    static func mask(from image: CGImage) -> CGImage? {
        let scale = min(1, 400 / Double(max(image.width, image.height)))
        let w = max(8, Int(Double(image.width) * scale))
        let h = max(8, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let n = w * h
        var r = [Float](repeating: 0, count: n)
        var g = [Float](repeating: 0, count: n)
        var b = [Float](repeating: 0, count: n)
        var lum = [Float](repeating: 0, count: n)
        for i in 0..<n {
            r[i] = Float(rgba[i * 4]) / 255
            g[i] = Float(rgba[i * 4 + 1]) / 255
            b[i] = Float(rgba[i * 4 + 2]) / 255
            lum[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]
        }

        // Texture: brightness change to the neighbors. Border pixels copy their inner neighbor.
        var grad = [Float](repeating: 0, count: n)
        for y in 0..<h {
            for x in 0..<w {
                let cx = min(max(x, 1), w - 2), cy = min(max(y, 1), h - 2)
                let i = cy * w + cx
                grad[y * w + x] = abs(lum[i + 1] - lum[i - 1]) + abs(lum[i + w] - lum[i - w])
            }
        }

        var candidate = [Bool](repeating: false, count: n)
        let upperLimit = Float(h) * 0.6
        for i in 0..<n {
            let y = Float(i / w)
            let maxC = max(r[i], g[i], b[i]), minC = min(r[i], g[i], b[i])
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            let blue = b[i] > r[i] + 0.03 && b[i] >= g[i] - 0.02 && lum[i] > 0.25
            let overcast = lum[i] > 0.6 && saturation < 0.25
            let softGradient = y < upperLimit && grad[i] < 0.035 && lum[i] > 0.3
            candidate[i] = grad[i] < 0.07 && (blue || overcast || softGradient)
        }

        // Grow from the top rows through similar neighboring colors.
        var sky = [UInt8](repeating: 0, count: n)
        var queue: [Int] = []
        queue.reserveCapacity(n)
        let seedRows = max(1, h / 15)
        for y in 0..<seedRows {
            for x in 0..<w where candidate[y * w + x] {
                sky[y * w + x] = 255
                queue.append(y * w + x)
            }
        }
        var head = 0
        while head < queue.count {
            let i = queue[head]
            head += 1
            let x = i % w, y = i / w
            for k in 0..<4 {
                let nx = k == 0 ? x - 1 : (k == 1 ? x + 1 : x)
                let ny = k == 2 ? y - 1 : (k == 3 ? y + 1 : y)
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let j = ny * w + nx
                guard sky[j] == 0, candidate[j] else { continue }
                let difference = abs(r[i] - r[j]) + abs(g[i] - g[j]) + abs(b[i] - b[j])
                guard difference < 0.12 else { continue }
                sky[j] = 255
                queue.append(j)
            }
        }
        guard Double(queue.count) / Double(n) > 0.02 else { return nil }

        // Close small gaps (clouds with texture, birds, wires) in columns, then in rows.
        let columnGap = max(2, h / 12)
        for x in 0..<w {
            var last = -1
            for y in 0..<h where sky[y * w + x] != 0 {
                if last >= 0, y - last > 1, y - last - 1 <= columnGap {
                    for fill in (last + 1)..<y { sky[fill * w + x] = 255 }
                }
                last = y
            }
        }
        let rowGap = max(2, w / 16)
        for y in 0..<h {
            var last = -1
            for x in 0..<w where sky[y * w + x] != 0 {
                if last >= 0, x - last > 1, x - last - 1 <= rowGap {
                    for fill in (last + 1)..<x { sky[y * w + fill] = 255 }
                }
                last = x
            }
        }

        return sky.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .makeImage()
        }
    }
}

import CoreGraphics
import CoreImage
import Foundation

/// Turns brush strokes into grayscale Core Image masks (white = painted).
/// Strokes are drawn at up to 1024 px on the long side, cached, then scaled to the image and feathered.
enum StrokeRasterizer {
    private static let maxSide: CGFloat = 1024
    private static let lock = NSLock()
    private static var cache: [(strokes: [BrushStroke], width: Int, height: Int, image: CGImage)] = []

    /// Paints `strokes` onto `base` in order: normal strokes add, erase strokes remove.
    static func apply(_ strokes: [BrushStroke], to base: CIImage, extent: CGRect) -> CIImage {
        var result = base
        var start = 0
        while start < strokes.count {
            // Draw runs of strokes that share erase and feather in one pass.
            var end = start
            while end + 1 < strokes.count,
                  strokes[end + 1].erase == strokes[start].erase,
                  strokes[end + 1].feather == strokes[start].feather {
                end += 1
            }
            let group = Array(strokes[start...end])
            if let painted = mask(for: group, extent: extent) {
                if strokes[start].erase {
                    let keep = painted.applyingFilter("CIColorInvert")
                    result = keep.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: result])
                } else {
                    result = painted.applyingFilter("CILightenBlendMode", parameters: [kCIInputBackgroundImageKey: result])
                }
            }
            start = end + 1
        }
        return result.cropped(to: extent)
    }

    /// One soft mask for a group of strokes, sized to `extent`.
    static func mask(for strokes: [BrushStroke], extent: CGRect) -> CIImage? {
        guard !strokes.isEmpty, extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1, maxSide / max(extent.width, extent.height))
        let w = max(1, Int((extent.width * scale).rounded()))
        let h = max(1, Int((extent.height * scale).rounded()))
        guard let hard = rasterize(strokes, width: w, height: h) else { return nil }

        var image = CIImage(cgImage: hard)
        let feather = strokes[0].feather
        let radiusPixels = strokes[0].radius * Double(w)
        let sigma = feather / 100 * radiusPixels * 0.6
        if sigma > 0.3 {
            let bounds = image.extent
            image = image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: bounds)
        }
        return image
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(w), y: extent.height / CGFloat(h)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    private static func rasterize(_ strokes: [BrushStroke], width w: Int, height h: Int) -> CGImage? {
        lock.lock()
        if let hit = cache.first(where: { $0.width == w && $0.height == h && $0.strokes == strokes }) {
            lock.unlock()
            return hit.image
        }
        lock.unlock()

        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setFillColor(gray: 1, alpha: 1)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let W = CGFloat(w), H = CGFloat(h)
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * W, y: (1 - p.y) * H) }
        for stroke in strokes where !stroke.points.isEmpty {
            let radius = max(0.5, CGFloat(stroke.radius) * W)
            if stroke.points.count == 1 {
                let c = point(stroke.points[0])
                context.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            } else {
                context.setLineWidth(radius * 2)
                context.beginPath()
                context.move(to: point(stroke.points[0]))
                for p in stroke.points.dropFirst() { context.addLine(to: point(p)) }
                context.strokePath()
            }
        }
        guard let image = context.makeImage() else { return nil }

        lock.lock()
        cache.insert((strokes, w, h, image), at: 0)
        if cache.count > 12 { cache.removeLast() }
        lock.unlock()
        return image
    }
}

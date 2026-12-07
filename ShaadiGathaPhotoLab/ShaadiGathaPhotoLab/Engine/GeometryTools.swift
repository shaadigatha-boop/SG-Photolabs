import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Lens corrections, perspective (keystone) correction and horizon detection.
enum GeometryTools {

    // MARK: Lens: vignetting and color fringing (applied first, on the original framing)

    static func lensColor(_ input: CIImage, _ lens: LensSettings) -> CIImage {
        var image = input
        let extent = input.extent
        if lens.chromaticAberration != 0 {
            image = fixChromaticAberration(image, amount: lens.chromaticAberration / 100, extent: extent)
        }
        if lens.vignetting != 0 {
            let filter = CIFilter.vignetteEffect()
            filter.inputImage = image
            filter.center = CGPoint(x: extent.midX, y: extent.midY)
            filter.radius = Float(hypot(extent.width, extent.height) * 0.5 * 0.7)
            // Positive intensity darkens the edges, so brightening the corners needs a negative value.
            filter.intensity = Float(-lens.vignetting / 100 * 0.8)
            filter.falloff = 0.5
            image = (filter.outputImage ?? image).cropped(to: extent)
        }
        return image
    }

    /// Scales the red and blue channels slightly about the center so their edges line up with green.
    private static func fixChromaticAberration(_ image: CIImage, amount: Double, extent: CGRect) -> CIImage {
        let k = amount * 0.003
        // Each channel on its own, opaque, with the other two at zero; a per-component maximum joins them again.
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
            image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        func scaled(_ channelImage: CIImage, by s: Double) -> CIImage {
            let transform = CGAffineTransform(translationX: extent.midX, y: extent.midY)
                .scaledBy(x: s, y: s)
                .translatedBy(x: -extent.midX, y: -extent.midY)
            return channelImage.clampedToExtent().transformed(by: transform).cropped(to: extent)
        }
        let red = scaled(channel(1, 0, 0), by: 1 + k)
        let green = channel(0, 1, 0)
        let blue = scaled(channel(0, 0, 1), by: 1 - k)
        return red
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
            .cropped(to: extent)
    }

    // MARK: Lens: distortion (part of the geometry stage)

    private static let distortionKernel: CIWarpKernel? = CIWarpKernel(source: """
        kernel vec2 lensDistortion(vec2 center, float k, float norm, float zoom) {
            vec2 d = (destCoord() - center) / norm;
            float r2 = dot(d, d);
            return center + d * zoom * (1.0 + k * r2) * norm;
        }
        """)

    static func distortion(_ input: CIImage, amount: Double) -> CIImage {
        guard amount != 0, let kernel = distortionKernel else { return input }
        let extent = input.extent
        let norm = hypot(extent.width, extent.height) / 2
        // Positive amount removes barrel distortion: sample closer to the center toward the edges.
        let k = -amount / 100 * 0.25
        // Pincushion fix samples past the corners, so zoom in just enough to keep them filled.
        let zoom = k > 0 ? 1 / (1 + k) : 1
        let margin = norm * 0.3
        let output = kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect.insetBy(dx: -margin, dy: -margin) },
            image: input.clampedToExtent(),
            arguments: [CIVector(x: extent.midX, y: extent.midY), k, norm, zoom]
        )
        return output?.cropped(to: extent) ?? input
    }

    // MARK: Perspective

    static func perspective(_ input: CIImage, vertical: Double, horizontal: Double) -> CIImage {
        guard vertical != 0 || horizontal != 0 else { return input }
        let e = input.extent
        let v = min(max(vertical, -100), 100) / 100 * 0.3
        let hz = min(max(horizontal, -100), 100) / 100 * 0.3
        // Core Image coordinates: y points up.
        var topLeft = CGPoint(x: e.minX, y: e.maxY)
        var topRight = CGPoint(x: e.maxX, y: e.maxY)
        var bottomLeft = CGPoint(x: e.minX, y: e.minY)
        var bottomRight = CGPoint(x: e.maxX, y: e.minY)

        let insetX = abs(v) * e.width / 2
        if v > 0 {
            bottomLeft.x += insetX
            bottomRight.x -= insetX
        } else if v < 0 {
            topLeft.x += insetX
            topRight.x -= insetX
        }
        let insetY = abs(hz) * e.height / 2
        if hz > 0 {
            topRight.y -= insetY
            bottomRight.y += insetY
        } else if hz < 0 {
            topLeft.y -= insetY
            bottomLeft.y += insetY
        }

        let transformed = input.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(cgPoint: topLeft),
            "inputTopRight": CIVector(cgPoint: topRight),
            "inputBottomLeft": CIVector(cgPoint: bottomLeft),
            "inputBottomRight": CIVector(cgPoint: bottomRight),
        ])
        // Scale up about the center until the corrected shape covers the whole frame.
        let quad = [bottomLeft, bottomRight, topRight, topLeft]
        let s = fillScale(quad: quad, covering: e)
        let center = CGPoint(x: e.midX, y: e.midY)
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: s, y: s)
            .translatedBy(x: -center.x, y: -center.y)
        return transformed.transformed(by: transform).cropped(to: e)
    }

    /// Smallest scale (about the rect's center) at which the convex quad contains the rect.
    private static func fillScale(quad: [CGPoint], covering rect: CGRect) -> CGFloat {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        func contains(_ scale: CGFloat) -> Bool {
            let q = quad.map { CGPoint(x: center.x + ($0.x - center.x) * scale, y: center.y + ($0.y - center.y) * scale) }
            for p in corners {
                for i in 0..<q.count {
                    let a = q[i], b = q[(i + 1) % q.count]
                    // Counter-clockwise quad: every corner must be on the left of each edge.
                    let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
                    if cross < -0.5 { return false }
                }
            }
            return true
        }
        var low: CGFloat = 1, high: CGFloat = 4
        if contains(low) { return 1 }
        for _ in 0..<30 {
            let mid = (low + high) / 2
            if contains(mid) { high = mid } else { low = mid }
        }
        return high
    }

    // MARK: Horizon

    /// Tilt of the horizon in degrees (counter-clockwise positive), or nil if none is found.
    static func horizonAngle(in image: CGImage) -> Double? {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let horizon = request.results?.first else { return nil }
        return Double(horizon.angle) * 180 / .pi
    }
}

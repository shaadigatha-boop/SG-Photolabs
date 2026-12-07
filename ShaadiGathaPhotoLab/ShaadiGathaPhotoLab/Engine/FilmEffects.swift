import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import UIKit

/// Creative finishing: imported LUTs, film effects, borders and export watermarks.
enum FilmEffects {

    // MARK: LUT

    static func look(_ input: CIImage, _ look: LookSettings) -> CIImage {
        guard let id = look.lutID, look.lutAmount > 0, let lut = CubeLUT.load(id: id) else { return input }
        let graded = input.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": lut.dimension,
            "inputCubeData": lut.data,
            "inputColorSpace": ColorLUT.colorSpace,
        ])
        let amount = min(look.lutAmount, 100) / 100
        guard amount < 1 else { return graded }
        return input.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: graded,
            kCIInputTimeKey: amount,
        ])
    }

    // MARK: Film

    static func film(_ input: CIImage, _ f: FilmSettings) -> CIImage {
        guard !f.isIdentity else { return input }
        let extent = input.extent
        let longSide = max(extent.width, extent.height)
        var image = input

        if f.halation > 0 {
            // Red-orange glow spreading out of the brightest areas, like light scattering in film.
            let glow = highlightGlow(image, threshold: 0.7, tint: (1, 0.32, 0.12),
                                     sigma: Double(longSide * 0.012), strength: f.halation / 100 * 0.9)
            image = glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        if f.bloom > 0 {
            let glow = highlightGlow(image, threshold: 0.55, tint: (1, 0.97, 0.92),
                                     sigma: Double(longSide * 0.025), strength: f.bloom / 100 * 0.6)
            image = glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        if f.lightLeak > 0 {
            image = lightLeak(image, amount: f.lightLeak / 100, position: f.leakPosition / 100)
        }
        if f.fade > 0 {
            let k = f.fade / 100
            image = image
                .applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0.18 * k),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25 + 0.08 * k),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5 + 0.02 * k),
                    "inputPoint3": CIVector(x: 0.75, y: 0.75 - 0.02 * k),
                    "inputPoint4": CIVector(x: 1, y: 1 - 0.06 * k),
                ])
                .applyingFilter("CISRGBToneCurveToLinear")
        }
        return image.cropped(to: extent)
    }

    /// Bright parts above `threshold`, tinted and blurred. Opaque, black where there is no glow.
    private static func highlightGlow(_ image: CIImage, threshold: Double, tint: (Double, Double, Double),
                                      sigma: Double, strength: Double) -> CIImage {
        let extent = image.extent
        let gain = 1 / max(0.05, 1 - threshold)
        func row(_ t: Double) -> CIVector {
            CIVector(x: 0.2126 * gain * t, y: 0.7152 * gain * t, z: 0.0722 * gain * t, w: 0)
        }
        let bias = -threshold * gain
        let highlights = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row(tint.0),
            "inputGVector": row(tint.1),
            "inputBVector": row(tint.2),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: bias * tint.0, y: bias * tint.1, z: bias * tint.2, w: 1),
        ]).applyingFilter("CIColorClamp")
        let blurred = highlights.clampedToExtent().applyingGaussianBlur(sigma: max(1, sigma)).cropped(to: extent)
        return blurred.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: strength, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: strength, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: strength, w: 0),
        ])
    }

    /// Warm glow coming in from the right edge.
    private static func lightLeak(_ image: CIImage, amount: Double, position: Double) -> CIImage {
        let extent = image.extent
        let longSide = max(extent.width, extent.height)
        let center = CGPoint(x: extent.maxX, y: extent.maxY - CGFloat(position) * extent.height)
        func gradient(_ color: CIColor, radius: CGFloat) -> CIImage? {
            let filter = CIFilter.radialGradient()
            filter.center = center
            filter.radius0 = 0
            filter.radius1 = Float(radius)
            filter.color0 = color
            filter.color1 = CIColor.black
            return filter.outputImage?.cropped(to: extent)
        }
        let a = CGFloat(amount)
        var result = image
        if let wide = gradient(CIColor(red: 1 * a, green: 0.38 * a, blue: 0.12 * a), radius: longSide * 0.65) {
            result = wide.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: result])
        }
        if let hot = gradient(CIColor(red: 1 * a, green: 0.8 * a, blue: 0.45 * a), radius: longSide * 0.25) {
            result = hot.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: result])
        }
        return result.cropped(to: extent)
    }

    // MARK: Border

    static func border(_ input: CIImage, _ b: BorderSettings) -> CIImage {
        guard b.style != .none else { return input }
        let e = input.extent
        let w = e.width, h = e.height
        let t = (max(0, min(b.width, 40)) / 100 * Double(min(w, h))).rounded()
        var left = t, right = t, top = t, bottom = t
        switch b.style {
        case .none, .even:
            break
        case .polaroid:
            bottom = (max(t, Double(min(w, h)) * 0.03) * 3.5).rounded()
        case .square:
            let side = Double(max(w, h)) + 2 * t
            left = ((side - Double(w)) / 2).rounded()
            right = left
            top = ((side - Double(h)) / 2).rounded()
            bottom = top
        case .portrait:
            var outerW = Double(w) + 2 * t, outerH = Double(h) + 2 * t
            if outerW / outerH > 0.8 { outerH = outerW / 0.8 } else { outerW = outerH * 0.8 }
            left = ((outerW - Double(w)) / 2).rounded()
            right = left
            top = ((outerH - Double(h)) / 2).rounded()
            bottom = top
        }
        let canvas = CGRect(x: 0, y: 0, width: Double(w) + left + right, height: Double(h) + top + bottom)
        let background = CIImage(color: CIColor(red: CGFloat(b.red), green: CGFloat(b.green), blue: CGFloat(b.blue)))
            .cropped(to: canvas)
        let moved = input.transformed(by: CGAffineTransform(translationX: CGFloat(left) - e.minX,
                                                            y: CGFloat(bottom) - e.minY))
        return moved.composited(over: background).cropped(to: canvas)
    }

    // MARK: Watermark (export only)

    static var logoURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("watermark-logo.png")
    }

    static func watermark(_ input: CIImage, _ settings: WatermarkSettings) -> CIImage {
        guard settings.enabled else { return input }
        let e = input.extent
        let shortSide = min(e.width, e.height)
        let height = max(8, shortSide * CGFloat(settings.size) / 100)

        var mark: CIImage?
        if settings.useLogo, let logo = loadLogo() {
            let image = CIImage(cgImage: logo)
            let scale = height / max(1, image.extent.height)
            mark = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else if !settings.text.trimmingCharacters(in: .whitespaces).isEmpty,
                  let text = renderText(settings.text, fontSize: height, dark: settings.darkText) {
            mark = CIImage(cgImage: text)
        }
        guard var watermark = mark.map(ImageLoader.normalized) else { return input }

        let opacity = CGFloat(min(max(settings.opacity, 0), 100) / 100)
        watermark = watermark.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity),
        ])

        let mw = watermark.extent.width, mh = watermark.extent.height
        let margin = shortSide * 0.03
        let x: CGFloat, y: CGFloat
        switch settings.position {
        case .bottomRight: x = e.maxX - mw - margin; y = e.minY + margin
        case .bottomLeft: x = e.minX + margin; y = e.minY + margin
        case .bottomCenter: x = e.midX - mw / 2; y = e.minY + margin
        case .topRight: x = e.maxX - mw - margin; y = e.maxY - mh - margin
        case .topLeft: x = e.minX + margin; y = e.maxY - mh - margin
        case .center: x = e.midX - mw / 2; y = e.midY - mh / 2
        }
        let placed = watermark.transformed(by: CGAffineTransform(translationX: x, y: y))
        return placed.composited(over: input).cropped(to: e)
    }

    private static func loadLogo() -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(logoURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Draws the text with Core Text (safe off the main thread) with a soft shadow for legibility.
    private static func renderText(_ text: String, fontSize: CGFloat, dark: Bool) -> CGImage? {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pad = ceil(fontSize * 0.3)
        let width = Int(ceil(lineWidth + pad * 2)), height = Int(ceil(ascent + descent + pad * 2))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let shadow = dark ? CGColor(gray: 1, alpha: 0.45) : CGColor(gray: 0, alpha: 0.5)
        context.setShadow(offset: .zero, blur: fontSize * 0.15, color: shadow)
        context.setFillColor(dark ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1))
        context.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}

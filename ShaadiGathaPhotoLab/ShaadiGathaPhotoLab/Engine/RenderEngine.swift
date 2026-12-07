import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Returns a grayscale mask (white = selected) for an AI mask kind, sized to the analysis proxy.
typealias MaskProvider = (MaskKind) -> CIImage?

enum GeometryMode {
    /// Crop, straighten, rotate, then vignette and grain. What you export.
    case full
    /// Rotate/flip/straighten but no crop: what the crop tool shows.
    case uncropped
    /// The original framing: used by the healing, masking and eyedropper tools so taps map 1:1.
    case none
}

/// The edit pipeline. Order:
/// lens vignetting/fringing → heal/clone/remove → light → color → curve/mixer/point color/grading (LUT)
/// → imported LUT → effects → detail → masks → geometry (rotate, flip, distortion, perspective, straighten, crop)
/// → vignette → film (halation, bloom, light leak, fade) → grain → border
final class RenderEngine: @unchecked Sendable {
    static let shared = RenderEngine()

    let context: CIContext
    private let lutLock = NSLock()
    private var lutCache: [(key: LUTKey, data: Data)] = []

    private struct LUTKey: Equatable {
        let curve: ToneCurve
        let mixer: ColorMixer
        let points: [PointColor]
        let grading: ColorGrading
    }

    private init() {
        context = CIContext(options: [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ])
    }

    // MARK: Public API

    func process(_ input: CIImage, settings s: EditSettings, masks: MaskProvider?, geometry: GeometryMode = .full) -> CIImage {
        let extent = input.extent
        var image = input

        if s.lens.vignetting != 0 || s.lens.chromaticAberration != 0 {
            image = GeometryTools.lensColor(image, s.lens)
        }
        if !s.healing.isEmpty { image = Self.heal(image, spots: s.healing) }
        image = Self.light(image, s.light)
        image = Self.color(image, s.color)
        if let lut = lutData(for: s) {
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": ColorLUT.dimension,
                "inputCubeData": lut,
                "inputColorSpace": ColorLUT.colorSpace,
            ])
        }
        if !s.look.isIdentity { image = FilmEffects.look(image, s.look) }
        image = Self.effects(image, s.effects, extent: extent)
        image = Self.detail(image, s.detail, extent: extent)

        for layer in s.masks where layer.isVisible && !layer.adjustments.isIdentity {
            guard let mask = maskImage(for: layer, extent: extent, provider: masks) else { continue }
            let adjusted = Self.local(image, layer.adjustments, extent: extent)
            image = adjusted.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image,
                kCIInputMaskImageKey: mask,
            ])
        }
        image = image.cropped(to: extent)

        switch geometry {
        case .none:
            break
        case .uncropped:
            image = Self.geometry(image, s.crop, lens: s.lens, applyCrop: false)
        case .full:
            image = Self.geometry(image, s.crop, lens: s.lens, applyCrop: true)
            image = Self.vignette(image, s.effects.vignette)
            image = FilmEffects.film(image, s.film)
            image = Self.grain(image, s.effects.grain, size: s.film.grainSize)
            image = FilmEffects.border(image, s.border)
        }
        return image
    }

    func makeCGImage(_ image: CIImage, colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.displayP3)) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
    }

    /// Mask for a layer, scaled to `extent`. White = adjusted.
    /// Order: main shape → added / subtracted shapes → invert → brush strokes.
    func maskImage(for layer: MaskLayer, extent: CGRect, provider: MaskProvider?) -> CIImage? {
        guard var result = shapeMask(layer.kind, extent: extent, provider: provider) else { return nil }
        for component in layer.components {
            guard let part = shapeMask(component.kind, extent: extent, provider: provider) else { continue }
            switch component.mode {
            case .add:
                result = part.applyingFilter("CILightenBlendMode", parameters: [kCIInputBackgroundImageKey: result])
            case .subtract:
                result = part.applyingFilter("CIColorInvert")
                    .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: result])
            }
        }
        result = result.cropped(to: extent)
        if layer.inverted { result = result.applyingFilter("CIColorInvert").cropped(to: extent) }
        if !layer.strokes.isEmpty {
            result = StrokeRasterizer.apply(layer.strokes, to: result, extent: extent)
        }
        return result
    }

    /// Grayscale mask for one shape, cropped to `extent`.
    private func shapeMask(_ kind: MaskKind, extent: CGRect, provider: MaskProvider?) -> CIImage? {
        var mask: CIImage?
        switch kind {
        case .brush:
            mask = CIImage(color: CIColor.black)

        case .subject, .object, .sky, .skin:
            guard let raw = provider?(kind), raw.extent.width > 0, raw.extent.height > 0 else { return nil }
            let scale = CGAffineTransform(scaleX: extent.width / raw.extent.width, y: extent.height / raw.extent.height)
            mask = ImageLoader.normalized(raw).transformed(by: scale)
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))

        case let .radial(center, radius, feather):
            let c = Self.pixelPoint(center, in: extent)
            let outer = max(1, radius * min(extent.width, extent.height))
            let inner = outer * (1 - min(max(feather, 0), 100) / 100 * 0.95)
            let filter = CIFilter.radialGradient()
            filter.center = c
            filter.radius0 = Float(inner)
            filter.radius1 = Float(outer)
            filter.color0 = CIColor.white
            filter.color1 = CIColor.black
            mask = filter.outputImage

        case let .linear(start, end):
            let filter = CIFilter.linearGradient()
            filter.point0 = Self.pixelPoint(start, in: extent)
            filter.point1 = Self.pixelPoint(end, in: extent)
            filter.color0 = CIColor.white
            filter.color1 = CIColor.black
            mask = filter.outputImage
        }
        return mask?.cropped(to: extent)
    }

    /// Tints the masked area red so the user can see what a mask covers.
    func overlay(_ image: CIImage, mask: CIImage) -> CIImage {
        let extent = image.extent
        let red = CIImage(color: CIColor(red: 1, green: 0.15, blue: 0.2, alpha: 0.5)).cropped(to: extent)
        let tinted = red.composited(over: image)
        return tinted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: extent)
    }

    /// Paints clipped highlights red and crushed shadows blue.
    func clippingOverlay(_ image: CIImage) -> CIImage {
        let extent = image.extent
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        // Highlights: any channel at the top of the range.
        let highChannels = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 400, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 400, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 400, w: 0),
            "inputAVector": zero,
            "inputBiasVector": CIVector(x: -394, y: -394, z: -394, w: 1),
        ]).applyingFilter("CIColorClamp")
        let highMask = highChannels.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 1, z: 1, w: 0),
            "inputGVector": CIVector(x: 1, y: 1, z: 1, w: 0),
            "inputBVector": CIVector(x: 1, y: 1, z: 1, w: 0),
            "inputAVector": zero,
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).applyingFilter("CIColorClamp")
        // Shadows: all channels at the bottom of the range.
        let lowChannels = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -1000, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: -1000, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -1000, w: 0),
            "inputAVector": zero,
            "inputBiasVector": CIVector(x: 2, y: 2, z: 2, w: 1),
        ]).applyingFilter("CIColorClamp")
        let third = 20.0 / 3.0
        let lowMask = lowChannels.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: third, y: third, z: third, w: 0),
            "inputGVector": CIVector(x: third, y: third, z: third, w: 0),
            "inputBVector": CIVector(x: third, y: third, z: third, w: 0),
            "inputAVector": zero,
            "inputBiasVector": CIVector(x: -19, y: -19, z: -19, w: 1),
        ]).applyingFilter("CIColorClamp")

        let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.1)).cropped(to: extent)
        let blue = CIImage(color: CIColor(red: 0.1, green: 0.35, blue: 1)).cropped(to: extent)
        let withHighs = red.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: highMask,
        ])
        return blue.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: withHighs,
            kCIInputMaskImageKey: lowMask,
        ]).cropped(to: extent)
    }

    // MARK: LUT cache

    private func lutData(for s: EditSettings) -> Data? {
        guard !ColorLUT.isIdentity(curve: s.curve, mixer: s.mixer, points: s.pointColors, grading: s.grading) else { return nil }
        let key = LUTKey(curve: s.curve, mixer: s.mixer, points: s.pointColors, grading: s.grading)
        lutLock.lock()
        if let hit = lutCache.first(where: { $0.key == key }) {
            lutLock.unlock()
            return hit.data
        }
        lutLock.unlock()

        let data = ColorLUT.make(curve: s.curve, mixer: s.mixer, points: s.pointColors, grading: s.grading)

        lutLock.lock()
        lutCache.insert((key, data), at: 0)
        if lutCache.count > 24 { lutCache.removeLast() }
        lutLock.unlock()
        return data
    }

    // MARK: Stages

    static func pixelPoint(_ normalized: CGPoint, in extent: CGRect) -> CGPoint {
        CGPoint(x: extent.minX + normalized.x * extent.width,
                y: extent.minY + (1 - normalized.y) * extent.height)
    }

    /// Heal, clone and remove.
    /// Heal / Remove: copy a nearby patch, then match its low-frequency color and brightness to the
    /// area around the spot (ignoring the spot itself) so it blends in. Clone copies the patch as is.
    static func heal(_ input: CIImage, spots: [HealSpot]) -> CIImage {
        let extent = input.extent
        var current = input
        let epsilon = CIVector(x: 0.003, y: 0.003, z: 0.003, w: 0)
        for spot in spots {
            let center = pixelPoint(spot.center, in: extent)
            let radius: CGFloat = max(2, CGFloat(spot.radius) * extent.width)
            let dx = spot.sourceOffset.x * extent.width
            let dy = -spot.sourceOffset.y * extent.height

            // Where the patch goes.
            let mask: CIImage
            var regionRadius: CGFloat = radius
            if spot.path.isEmpty && spot.extraPaths.isEmpty {
                let gradient = CIFilter.radialGradient()
                gradient.center = center
                gradient.radius0 = Float(radius * (spot.mode == .clone ? 0.75 : 0.55))
                gradient.radius1 = Float(radius)
                gradient.color0 = CIColor.white
                gradient.color1 = CIColor.black
                guard let output = gradient.outputImage?.cropped(to: extent) else { continue }
                mask = output
            } else {
                let allPaths = ([spot.path] + spot.extraPaths).filter { !$0.isEmpty }
                let strokes = allPaths.map { BrushStroke(points: $0, radius: spot.radius, feather: 35) }
                guard let output = StrokeRasterizer.mask(for: strokes, extent: extent) else { continue }
                mask = output
                let allPoints = allPaths.flatMap { $0 }
                let farthest: CGFloat = allPoints.map { p -> CGFloat in
                    hypot((p.x - spot.center.x) * extent.width, (p.y - spot.center.y) * extent.height)
                }.max() ?? 0
                regionRadius = farthest + radius
            }

            let base = current.clampedToExtent()
            let shifted = base.transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
            let patch: CIImage
            if spot.mode == .clone {
                patch = shifted
            } else {
                let sigma = Double(max(1.0, max(radius * 0.45, regionRadius * 0.6)))
                // Average color around the spot, leaving out the spot itself:
                // blur(image × outside) / blur(outside).
                let outside = mask.applyingFilter("CIColorInvert").clampedToExtent()
                let outsideImage = outside.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: base])
                let blurOutside = outside.applyingGaussianBlur(sigma: sigma)
                    .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": epsilon])
                let blurDestination = blurOutside
                    .applyingFilter("CIDivideBlendMode", parameters: [
                        kCIInputBackgroundImageKey: outsideImage.applyingGaussianBlur(sigma: sigma)
                            .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": epsilon]),
                    ])
                let blurSource = shifted.applyingGaussianBlur(sigma: sigma)
                    .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": epsilon])
                // ratio = blurDestination / blurSource
                let ratio = blurSource
                    .applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: blurDestination])
                    .applyingFilter("CIColorClamp", parameters: [
                        "inputMinComponents": CIVector(x: 0.25, y: 0.25, z: 0.25, w: 1),
                        "inputMaxComponents": CIVector(x: 4, y: 4, z: 4, w: 1),
                    ])
                patch = ratio.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: shifted])
            }

            current = patch.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: current,
                kCIInputMaskImageKey: mask,
            ]).cropped(to: extent)
        }
        return current
    }

    static func light(_ input: CIImage, _ l: LightSettings) -> CIImage {
        guard l != LightSettings() else { return input }
        var image = input
        if l.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: l.exposure])
        }

        // Local tone mapping for pulling highlights down and lifting shadows.
        let recover = max(0, -l.highlights) / 100
        let lift = max(0, l.shadows) / 100
        if recover > 0 || lift > 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 - recover * 0.85,
                "inputShadowAmount": lift * 0.8,
            ])
        }

        // Global tone curve, built in gamma space so the midpoint behaves as expected.
        let c = l.contrast / 100, h = l.highlights / 100, sh = l.shadows / 100
        let w = l.whites / 100, b = l.blacks / 100
        if c != 0 || h != 0 || sh != 0 || w != 0 || b != 0 {
            let x0 = max(0, -b) * 0.08
            let y0 = max(0, b) * 0.12
            let y1 = 0.25 + (sh > 0 ? sh * 0.05 : sh * 0.10) + min(0, b) * 0.04 - c * 0.07
            let y3 = 0.75 + (h > 0 ? h * 0.10 : h * 0.05) + max(0, w) * 0.05 + c * 0.07
            let x4 = 1 - max(0, w) * 0.10
            let y4 = 1 + min(0, w) * 0.15
            image = image
                .applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: x0, y: y0),
                    "inputPoint1": CIVector(x: 0.25, y: y1),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5),
                    "inputPoint3": CIVector(x: 0.75, y: y3),
                    "inputPoint4": CIVector(x: x4, y: y4),
                ])
                .applyingFilter("CISRGBToneCurveToLinear")
        }
        return image
    }

    static func color(_ input: CIImage, _ c: ColorSettings) -> CIImage {
        var image = input
        if c.temperature != 0 || c.tint != 0 {
            // White balance as per-channel gains in linear light.
            let t = c.temperature / 100, g = c.tint / 100
            let red = 1 + 0.18 * t + 0.05 * g
            let green = 1 - 0.12 * g
            let blue = 1 - 0.22 * t + 0.05 * g
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0),
            ])
        }
        if c.vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": c.vibrance / 100])
        }
        if c.saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1 + c.saturation / 100,
                kCIInputBrightnessKey: 0,
                kCIInputContrastKey: 1,
            ])
        }
        return image
    }

    static func effects(_ input: CIImage, _ e: EffectsSettings, extent: CGRect) -> CIImage {
        var image = input
        let longSide = max(extent.width, extent.height)
        if e.dehaze != 0 {
            let d = e.dehaze / 100
            let gain = 1 + 0.10 * d
            let bias = -0.025 * d
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
            ])
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1 + 0.2 * d,
                kCIInputContrastKey: 1 + 0.08 * d,
                kCIInputBrightnessKey: 0,
            ])
        }
        if e.clarity != 0 {
            image = localContrast(image, amount: e.clarity / 100, radius: longSide * 0.02, strength: 0.6, extent: extent)
        }
        if e.texture != 0 {
            image = localContrast(image, amount: e.texture / 100, radius: longSide * 0.003, strength: 0.9, extent: extent)
        }
        return image
    }

    /// Positive: unsharp mask at the given radius. Negative: blend toward a blur.
    static func localContrast(_ image: CIImage, amount: Double, radius: CGFloat, strength: Double, extent: CGRect) -> CIImage {
        if amount > 0 {
            return image.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: max(0.5, radius),
                    kCIInputIntensityKey: amount * strength,
                ])
                .cropped(to: extent)
        } else {
            let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: Double(max(0.5, radius * 0.5))).cropped(to: extent)
            return image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: blurred,
                kCIInputTimeKey: min(1, -amount * 0.7),
            ]).cropped(to: extent)
        }
    }

    static func detail(_ input: CIImage, _ d: DetailSettings, extent: CGRect) -> CIImage {
        var image = input
        let scale = max(0.35, max(extent.width, extent.height) / 4000)
        if d.noiseReduction > 0 {
            image = image.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": d.noiseReduction / 100 * 0.05,
                "inputSharpness": 0.3,
            ])
        }
        if d.sharpening > 0 {
            image = image.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: [
                    kCIInputSharpnessKey: d.sharpening / 100 * 1.2,
                    kCIInputRadiusKey: 1.6 * scale,
                ])
                .cropped(to: extent)
        }
        return image
    }

    static func local(_ input: CIImage, _ a: LocalAdjustments, extent: CGRect) -> CIImage {
        var image = light(input, LightSettings(exposure: a.exposure, contrast: a.contrast,
                                               highlights: a.highlights, shadows: a.shadows))
        image = color(image, ColorSettings(temperature: a.temperature, tint: a.tint, saturation: a.saturation))
        let longSide = max(extent.width, extent.height)
        if a.clarity != 0 {
            image = localContrast(image, amount: a.clarity / 100, radius: longSide * 0.02, strength: 0.6, extent: extent)
        }
        if a.sharpness != 0 {
            image = localContrast(image, amount: a.sharpness / 100, radius: longSide * 0.0015, strength: 1.2, extent: extent)
        }
        return image
    }

    static func geometry(_ input: CIImage, _ crop: CropSettings, lens: LensSettings, applyCrop: Bool) -> CIImage {
        var image = input
        let turns = ((crop.quarterTurns % 4) + 4) % 4
        if turns != 0 {
            let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
            image = ImageLoader.normalized(image.oriented(orientations[turns]))
        }
        if crop.flipHorizontal {
            image = ImageLoader.normalized(image.oriented(.upMirrored))
        }
        if lens.distortion != 0 {
            image = GeometryTools.distortion(image, amount: lens.distortion)
        }
        if crop.hasPerspective {
            image = GeometryTools.perspective(image, vertical: crop.perspectiveVertical,
                                              horizontal: crop.perspectiveHorizontal)
        }
        let extent = image.extent
        if crop.straighten != 0 {
            // Rotate about the center and scale up just enough that no empty corners show.
            let angle = crop.straighten * .pi / 180
            let w = extent.width, h = extent.height
            let cosA = abs(cos(angle)), sinA = abs(sin(angle))
            let scale = max((w * cosA + h * sinA) / w, (w * sinA + h * cosA) / h)
            let transform = CGAffineTransform(translationX: extent.midX, y: extent.midY)
                .rotated(by: -angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -extent.midX, y: -extent.midY)
            image = image.clampedToExtent().transformed(by: transform).cropped(to: extent)
        }
        if applyCrop && crop.rect != CropSettings.fullRect {
            let r = crop.rect
            let rect = CGRect(x: extent.minX + r.minX * extent.width,
                              y: extent.minY + (1 - r.maxY) * extent.height,
                              width: r.width * extent.width,
                              height: r.height * extent.height).integral.intersection(extent)
            if !rect.isEmpty {
                image = ImageLoader.normalized(image.cropped(to: rect))
            }
        }
        return image
    }

    static func vignette(_ input: CIImage, _ amount: Double) -> CIImage {
        guard amount != 0 else { return input }
        let extent = input.extent
        let filter = CIFilter.vignetteEffect()
        filter.inputImage = input
        filter.center = CGPoint(x: extent.midX, y: extent.midY)
        filter.radius = Float(hypot(extent.width, extent.height) * 0.5 * 0.55)
        filter.intensity = Float(-amount / 100)
        filter.falloff = 0.65
        return (filter.outputImage ?? input).cropped(to: extent)
    }

    static func grain(_ input: CIImage, _ amount: Double, size: Double = 25) -> CIImage {
        guard amount > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return input }
        let extent = input.extent
        // Keep the grain size consistent between the small preview and the full-size export.
        // Size 25 (the default) keeps the original grain size.
        let sizeFactor = CGFloat(0.5 + min(max(size, 0), 100) / 100 * 2)
        let scale = max(1, max(extent.width, extent.height) / 1800 * sizeFactor)
        let k = amount / 100 * 0.35
        let gray = noise
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - k / 2, y: 0.5 - k / 2, z: 0.5 - k / 2, w: 1),
            ])
            .cropped(to: extent)
        return gray.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: input])
            .cropped(to: extent)
    }
}

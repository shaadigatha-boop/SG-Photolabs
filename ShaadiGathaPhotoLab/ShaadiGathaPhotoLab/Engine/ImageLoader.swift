import CoreImage
import ImageIO

/// Loads originals (RAW or JPEG/HEIC/PNG) into Core Image, always upright and with the origin at (0, 0).
enum ImageLoader {
    /// Size of the working proxy used for on-screen editing and subject detection.
    static let proxyDimension: CGFloat = 1600

    static func normalized(_ image: CIImage) -> CIImage {
        let origin = image.extent.origin
        guard origin != .zero else { return image }
        return image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
    }

    /// Full-quality image for export. `maxDimension` limits the longest side.
    static func loadFull(url: URL, isRAW: Bool, maxDimension: CGFloat?) -> CIImage? {
        if isRAW, let raw = decodeRAW(url: url, maxDimension: maxDimension, draft: false) {
            return raw
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        return downscaled(normalized(image), maxDimension: maxDimension)
    }

    /// Smaller image used while editing. RAW files are decoded once and kept in a float
    /// buffer so highlight detail beyond white survives for the Highlights slider.
    static func loadProxy(url: URL, isRAW: Bool, maxDimension: CGFloat = proxyDimension) -> CIImage? {
        if isRAW, let raw = decodeRAW(url: url, maxDimension: maxDimension, draft: true) {
            let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            if let baked = RenderEngine.shared.context.createCGImage(raw, from: raw.extent, format: .RGBAh, colorSpace: space) {
                return CIImage(cgImage: baked)
            }
            return raw
        }
        guard let thumb = thumbnail(url: url, maxDimension: maxDimension) else { return nil }
        return CIImage(cgImage: thumb)
    }

    private static func decodeRAW(url: URL, maxDimension: CGFloat?, draft: Bool) -> CIImage? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        let native = filter.nativeSize
        let longSide = max(native.width, native.height)
        if let maxDimension, longSide > maxDimension, longSide > 0 {
            filter.scaleFactor = Float(maxDimension / longSide)
        }
        filter.isDraftModeEnabled = draft
        guard let output = filter.outputImage else { return nil }
        return normalized(output)
    }

    private static func thumbnail(url: URL, maxDimension: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func downscaled(_ image: CIImage, maxDimension: CGFloat?) -> CIImage {
        let longSide = max(image.extent.width, image.extent.height)
        guard let maxDimension, longSide > maxDimension else { return image }
        let scale = maxDimension / longSide
        let scaled = normalized(image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale,
            kCIInputAspectRatioKey: 1.0,
        ]))
        let size = CGSize(width: floor(scaled.extent.width), height: floor(scaled.extent.height))
        return scaled.cropped(to: CGRect(origin: .zero, size: size))
    }
}

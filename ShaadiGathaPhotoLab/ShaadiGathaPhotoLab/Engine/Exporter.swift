import CoreImage
import ImageIO
import Photos
import UIKit

enum ExportError: LocalizedError {
    case loadFailed, encodeFailed, notAuthorized
    var errorDescription: String? {
        switch self {
        case .loadFailed: return "The original photo could not be read."
        case .encodeFailed: return "The edited photo could not be encoded."
        case .notAuthorized: return "ShaadiGatha PhotoLab isn't allowed to add photos. Turn it on in Settings › Privacy › Photos."
        }
    }
}

/// Renders a full-quality copy. The original in the library is never changed.
enum Exporter {
    static func render(item: PhotoItem, originalURL: URL, options: ExportOptions) throws -> URL {
        guard let full = ImageLoader.loadFull(url: originalURL, isRAW: item.isRAW, maxDimension: options.size.maxDimension) else {
            throw ExportError.loadFailed
        }
        let masks = MaskService.shared.provider(photoID: item.id, url: originalURL, isRAW: item.isRAW)
        var output = RenderEngine.shared.process(full, settings: item.settings, masks: masks)
        output = FilmEffects.watermark(output, options.watermark)
        let context = RenderEngine.shared.context
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let representationOptions: [CIImageRepresentationOption: Any] = [quality: options.quality]

        let encoded: Data?
        switch options.format {
        case .jpeg:
            encoded = context.jpegRepresentation(of: output, colorSpace: colorSpace, options: representationOptions)
        case .heic:
            encoded = context.heifRepresentation(of: output, format: .RGBA8, colorSpace: colorSpace, options: representationOptions)
        }
        guard let encoded else { throw ExportError.encodeFailed }
        let data = options.keepMetadata
            ? withMetadata(encoded, from: originalURL, options: options, size: output.extent.size)
            : encoded

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "ShaadiGatha_\(item.id.uuidString.prefix(8)).\(options.format.fileExtension)"
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Copies camera details (EXIF, TIFF, IPTC and optionally GPS) from the original into the export.
    /// Orientation is reset because the pixels are already upright. Falls back to `encoded` on any failure.
    static func withMetadata(_ encoded: Data, from originalURL: URL, options: ExportOptions, size: CGSize) -> Data {
        guard let original = CGImageSourceCreateWithURL(originalURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any],
              let encodedSource = CGImageSourceCreateWithData(encoded as CFData, nil),
              let type = CGImageSourceGetType(encodedSource)
        else { return encoded }

        var metadata: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary,
                    kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = properties[key] { metadata[key] = value }
        }
        if !options.removeLocation, let gps = properties[kCGImagePropertyGPSDictionary] {
            metadata[kCGImagePropertyGPSDictionary] = gps
        }
        if var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(size.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(size.height)
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        var tiff = (metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFSoftware] = "ShaadiGatha PhotoLab"
        metadata[kCGImagePropertyTIFFDictionary] = tiff
        metadata[kCGImagePropertyOrientation] = 1
        metadata[kCGImageDestinationLossyCompressionQuality] = options.quality

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type, 1, nil) else { return encoded }
        CGImageDestinationAddImageFromSource(destination, encodedSource, 0, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return encoded }
        return output as Data
    }

    static func saveToPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ExportError.notAuthorized }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: url, options: nil)
            }
        }
    }
}

enum ThumbnailRenderer {
    static func render(item: PhotoItem, originalURL: URL, maxDimension: CGFloat, writeTo destination: URL?) -> UIImage? {
        guard let proxy = ImageLoader.loadProxy(url: originalURL, isRAW: item.isRAW, maxDimension: maxDimension) else { return nil }
        let masks = MaskService.shared.provider(photoID: item.id, url: originalURL, isRAW: item.isRAW)
        let output = RenderEngine.shared.process(proxy, settings: item.settings, masks: masks)
        guard let cg = RenderEngine.shared.makeCGImage(output) else { return nil }
        let image = UIImage(cgImage: cg)
        if let destination, let data = image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: destination, options: .atomic)
        }
        return image
    }
}

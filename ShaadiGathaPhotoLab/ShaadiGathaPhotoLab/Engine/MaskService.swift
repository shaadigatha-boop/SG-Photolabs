import CoreImage
import Vision

/// Runs Apple's on-device subject detection (iOS 17 `VNGenerateForegroundInstanceMaskRequest`)
/// on one photo and hands out masks for "all subjects" or "the object under this point".
final class SubjectAnalyzer: @unchecked Sendable {
    let cgImage: CGImage
    private var observation: VNInstanceMaskObservation?
    private var handler: VNImageRequestHandler?
    private var fallbackSubjectMask: CIImage?
    private var analyzed = false
    private var cache: [String: CIImage] = [:]
    private let lock = NSLock()

    init(cgImage: CGImage) {
        self.cgImage = cgImage
    }

    func mask(for kind: MaskKind) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        if case .sky = kind { return skyMask() }
        if case .skin = kind { return skinMask() }
        analyzeIfNeeded()

        switch kind {
        case .subject:
            if let observation, !observation.allInstances.isEmpty,
               let mask = instanceMask(observation.allInstances, key: "subject") {
                return mask
            }
            return fallbackSubjectMask
        case let .object(point):
            if let observation, let index = instanceIndex(at: point, in: observation),
               let mask = instanceMask(IndexSet(integer: index), key: "object-\(index)") {
                return mask
            }
            return fallbackSubjectMask
        default:
            return nil
        }
    }

    /// Sky from `SkyDetector`, with any detected subjects (people, animals…) cut out of it.
    private func skyMask() -> CIImage? {
        if let cached = cache["sky"] { return cached }
        guard let skyImage = SkyDetector.mask(from: cgImage) else { return nil }
        var sky = CIImage(cgImage: skyImage)
        let bounds = sky.extent
        sky = sky.clampedToExtent().applyingGaussianBlur(sigma: 1.2).cropped(to: bounds)

        analyzeIfNeeded()
        let subject: CIImage? = {
            if let observation, !observation.allInstances.isEmpty {
                return instanceMask(observation.allInstances, key: "subject")
            }
            return fallbackSubjectMask
        }()
        if let subject, subject.extent.width > 0, subject.extent.height > 0 {
            let scale = CGAffineTransform(scaleX: bounds.width / subject.extent.width,
                                          y: bounds.height / subject.extent.height)
            let notSubject = subject.transformed(by: scale).applyingFilter("CIColorInvert")
            sky = notSubject
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: sky])
                .cropped(to: bounds)
        }
        let baked = bake(sky)
        cache["sky"] = baked
        return baked
    }

    /// Selects facial and body skin by combining person/subject segmentation with a YCbCr skin-tone model.
    private func skinMask() -> CIImage? {
        if let cached = cache["skin"] { return cached }
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        // 1. Get person/subject mask so background warm tones (wood, walls) are excluded.
        analyzeIfNeeded()
        var personMask: CIImage?
        let personReq = VNGeneratePersonSegmentationRequest()
        personReq.qualityLevel = .balanced
        personReq.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let vnHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        if (try? vnHandler.perform([personReq])) != nil,
           let pBuf = personReq.results?.first?.pixelBuffer,
           hasForegroundPixels(pBuf) {
            let raw = bakeMaskBuffer(pBuf)
            let scale = CGAffineTransform(scaleX: CGFloat(w) / max(1, raw.extent.width),
                                          y: CGFloat(h) / max(1, raw.extent.height))
            personMask = raw.transformed(by: scale).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        } else if let observation, !observation.allInstances.isEmpty {
            personMask = instanceMask(observation.allInstances, key: "subject")
        }

        // 2. Build YCbCr skin-tone mask from cgImage.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var skin = [UInt8](repeating: 0, count: w * h)
        var skinHits = 0
        for i in 0..<(w * h) {
            let r = Float(rgba[i * 4])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            let y  = 0.299 * r + 0.587 * g + 0.114 * b
            let cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            if y > 28 && r > g && r > b && cb >= 76 && cb <= 129 && cr >= 132 && cr <= 182 {
                // Soft confidence falloff near the color box edges
                let dCb = min(cb - 76, 129 - cb) / 10
                let dCr = min(cr - 132, 182 - cr) / 10
                let conf = min(1, min(dCb, dCr))
                skin[i] = UInt8(max(0, min(255, conf * 255)))
                if conf > 0.35 { skinHits += 1 }
            }
        }
        guard skinHits > max(16, (w * h) / 1000) else { return nil }

        guard let skinCG = skin.withUnsafeMutableBytes({ raw -> CGImage? in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .makeImage()
        }) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        var result = CIImage(cgImage: skinCG)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 1.5)
            .cropped(to: bounds)

        if let personMask, personMask.extent.width > 0, personMask.extent.height > 0 {
            let scale = CGAffineTransform(scaleX: bounds.width / personMask.extent.width,
                                          y: bounds.height / personMask.extent.height)
            let aligned = personMask.transformed(by: scale).cropped(to: bounds)
            result = aligned
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: result])
                .cropped(to: bounds)
        }

        let baked = bake(result)
        cache["skin"] = baked
        return baked
    }

    /// Mask for some instances of the subject detection. Call with the lock held.
    private func instanceMask(_ instances: IndexSet, key: String) -> CIImage? {
        if let cached = cache[key] { return cached }
        guard let observation, let handler, !instances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: instances, from: handler)
        else { return nil }

        let baked = bakeMaskBuffer(buffer)
        cache[key] = baked
        return baked
    }

    private func bakeMaskBuffer(_ buffer: CVPixelBuffer) -> CIImage {
        let raw = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        // Copy the single mask channel into R, G and B so every Core Image blend reads it the same way.
        let gray = raw.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).cropped(to: raw.extent)
        return bake(gray)
    }

    private func bake(_ image: CIImage) -> CIImage {
        if let cg = RenderEngine.shared.context.createCGImage(image, from: image.extent, format: .RGBA8,
                                                              colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
            return CIImage(cgImage: cg)
        }
        return ImageLoader.normalized(image)
    }

    private func analyzeIfNeeded() {
        guard !analyzed else { return }
        analyzed = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            if let result = request.results?.first, !result.allInstances.isEmpty {
                observation = result
                self.handler = handler
                return
            }
        } catch {
            print("Foreground instance mask failed: \(error)")
        }

        // Fallback 1: Person segmentation (reliable for portraits/weddings).
        let personRequest = VNGeneratePersonSegmentationRequest()
        personRequest.qualityLevel = .balanced
        personRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8
        if (try? handler.perform([personRequest])) != nil,
           let personBuffer = personRequest.results?.first?.pixelBuffer,
           hasForegroundPixels(personBuffer) {
            let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
            let raw = bakeMaskBuffer(personBuffer)
            let scale = CGAffineTransform(scaleX: extent.width / max(1, raw.extent.width),
                                          y: extent.height / max(1, raw.extent.height))
            fallbackSubjectMask = bake(raw.transformed(by: scale).cropped(to: extent))
            return
        }

        // Fallback 2: Attention-based saliency for general subjects.
        let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        if (try? handler.perform([saliencyRequest])) != nil,
           let saliencyBuffer = saliencyRequest.results?.first?.pixelBuffer {
            let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
            let raw = CIImage(cvPixelBuffer: saliencyBuffer, options: [.colorSpace: NSNull()])
            let boosted = raw.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 3.5, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 3.5, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 3.5, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -1.3, y: -1.3, z: -1.3, w: 1),
            ]).applyingFilter("CIColorClamp").cropped(to: raw.extent)
            let scale = CGAffineTransform(scaleX: extent.width / max(1, boosted.extent.width),
                                          y: extent.height / max(1, boosted.extent.height))
            fallbackSubjectMask = bake(boosted.transformed(by: scale).cropped(to: extent))
        }
    }

    private func hasForegroundPixels(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var hits = 0
        let stepY = max(1, height / 32)
        let stepX = max(1, width / 32)
        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                if pixels[y * bytesPerRow + x] > 128 { hits += 1 }
            }
        }
        return hits >= 4
    }

    /// Finds the instance label at a normalized point (top-left origin), searching a little
    /// around the tap so a near miss still selects the object.
    private func instanceIndex(at point: CGPoint, in observation: VNInstanceMaskObservation) -> Int? {
        let buffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)

        let cx = Int(point.x * CGFloat(width))
        let cy = Int(point.y * CGFloat(height))
        let maxRadius = max(width, height) / 20
        var radius = 0
        while radius <= maxRadius {
            for dy in -radius...radius {
                for dx in -radius...radius where radius == 0 || abs(dx) == radius || abs(dy) == radius {
                    let x = cx + dx, y = cy + dy
                    guard x >= 0, y >= 0, x < width, y < height else { continue }
                    let label = pixels[y * bytesPerRow + x]
                    if label != 0 { return Int(label) }
                }
            }
            radius += 2
        }
        return nil
    }
}

/// Keeps one analyzer per photo (a few at a time) so masks are computed once and reused.
final class MaskService: @unchecked Sendable {
    static let shared = MaskService()

    private var analyzers: [UUID: SubjectAnalyzer] = [:]
    private var order: [UUID] = []
    private let lock = NSLock()
    private let capacity = 6

    /// The editor registers its already-loaded proxy so detection doesn't load the file again.
    func register(photoID: UUID, cgImage: CGImage) {
        lock.lock()
        defer { lock.unlock() }
        if analyzers[photoID] == nil { store(SubjectAnalyzer(cgImage: cgImage), for: photoID) }
    }

    func analyzer(photoID: UUID, url: URL, isRAW: Bool) -> SubjectAnalyzer? {
        lock.lock()
        if let existing = analyzers[photoID] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        // Always analyze the same proxy size so tapped points resolve identically everywhere.
        guard let proxy = ImageLoader.loadProxy(url: url, isRAW: isRAW),
              let cg = RenderEngine.shared.makeCGImage(proxy, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { return nil }

        lock.lock()
        defer { lock.unlock() }
        if let existing = analyzers[photoID] { return existing }
        let analyzer = SubjectAnalyzer(cgImage: cg)
        store(analyzer, for: photoID)
        return analyzer
    }

    func provider(photoID: UUID, url: URL, isRAW: Bool) -> MaskProvider {
        { [weak self] kind in
            guard kind.usesSubjectDetection else { return nil }
            return self?.analyzer(photoID: photoID, url: url, isRAW: isRAW)?.mask(for: kind)
        }
    }

    func forget(photoID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        analyzers[photoID] = nil
        order.removeAll { $0 == photoID }
    }

    private func store(_ analyzer: SubjectAnalyzer, for id: UUID) {
        analyzers[id] = analyzer
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > capacity {
            let evicted = order.removeFirst()
            analyzers[evicted] = nil
        }
    }
}

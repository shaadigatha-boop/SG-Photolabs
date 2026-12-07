import CoreImage
import Vision

/// Runs Apple's on-device subject detection (iOS 17 `VNGenerateForegroundInstanceMaskRequest`)
/// on one photo and hands out masks for "all subjects" or "the object under this point".
final class SubjectAnalyzer: @unchecked Sendable {
    let cgImage: CGImage
    private var observation: VNInstanceMaskObservation?
    private var handler: VNImageRequestHandler?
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
        analyzeIfNeeded()
        guard let observation else { return nil }

        switch kind {
        case .subject:
            return instanceMask(observation.allInstances, key: "subject")
        case let .object(point):
            guard let index = instanceIndex(at: point, in: observation) else { return nil }
            return instanceMask(IndexSet(integer: index), key: "object-\(index)")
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
        if let observation, !observation.allInstances.isEmpty,
           let subject = instanceMask(observation.allInstances, key: "subject"),
           subject.extent.width > 0, subject.extent.height > 0 {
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

    /// Mask for some instances of the subject detection. Call with the lock held.
    private func instanceMask(_ instances: IndexSet, key: String) -> CIImage? {
        if let cached = cache[key] { return cached }
        guard let observation, let handler, !instances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: instances, from: handler)
        else { return nil }

        // Copy the single mask channel into R, G and B so every Core Image blend reads it the same way.
        let gray = CIImage(cvPixelBuffer: buffer).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        // Bake it so later renders don't depend on the pixel buffer.
        let baked = bake(gray)
        cache[key] = baked
        return baked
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
            observation = request.results?.first
            self.handler = handler
        } catch {
            print("Subject detection failed: \(error)")
        }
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

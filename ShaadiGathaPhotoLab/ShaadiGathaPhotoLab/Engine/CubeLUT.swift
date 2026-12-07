import Foundation

/// A 3D color lookup table read from an Adobe/Resolve `.cube` file, ready for CIColorCube.
struct CubeLUT {
    let dimension: Int
    /// Float32 RGBA values, red changing fastest (the order both .cube and Core Image use).
    let data: Data

    enum ParseError: LocalizedError {
        case notText, oneDimensional, missingSize, unsupportedSize(Int), wrongCount(expected: Int, found: Int)

        var errorDescription: String? {
            switch self {
            case .notText: return "The file isn't a readable .cube text file."
            case .oneDimensional: return "1D LUTs aren't supported. Use a 3D .cube LUT."
            case .missingSize: return "The file has no LUT_3D_SIZE line."
            case let .unsupportedSize(size): return "LUT size \(size) isn't supported (2–64)."
            case let .wrongCount(expected, found): return "The LUT should have \(expected) entries but has \(found)."
            }
        }
    }

    static func parse(_ data: Data) throws -> CubeLUT {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ParseError.notText
        }
        var size = 0
        var domainMin: [Float] = [0, 0, 0]
        var domainMax: [Float] = [1, 1, 1]
        var values: [Float] = []

        func numbers(_ parts: ArraySlice<Substring>) -> [Float] { parts.compactMap { Float($0) } }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            switch first.uppercased() {
            case "TITLE":
                continue
            case "LUT_1D_SIZE":
                throw ParseError.oneDimensional
            case "LUT_3D_SIZE":
                size = Int(parts.dropFirst().first ?? "") ?? 0
                guard (2...64).contains(size) else { throw ParseError.unsupportedSize(size) }
                values.reserveCapacity(size * size * size * 4)
            case "DOMAIN_MIN":
                let n = numbers(parts.dropFirst())
                if n.count == 3 { domainMin = n }
            case "DOMAIN_MAX":
                let n = numbers(parts.dropFirst())
                if n.count == 3 { domainMax = n }
            default:
                let n = numbers(parts[...])
                guard n.count >= 3 else { continue }
                for c in 0..<3 {
                    let span = max(domainMax[c] - domainMin[c], 0.0001)
                    values.append(min(max((n[c] - domainMin[c]) / span, 0), 1))
                }
                values.append(1)
            }
        }
        guard size > 0 else { throw ParseError.missingSize }
        let expected = size * size * size
        guard values.count == expected * 4 else {
            throw ParseError.wrongCount(expected: expected, found: values.count / 4)
        }
        let bytes = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUT(dimension: size, data: bytes)
    }

    // MARK: Storage

    static var directory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("LUTs", isDirectory: true)
    }

    static func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).cube")
    }

    private static let lock = NSLock()
    private static var cache: [UUID: CubeLUT] = [:]

    /// Loads (and caches) an imported LUT. Safe to call from any thread.
    static func load(id: UUID) -> CubeLUT? {
        lock.lock()
        if let hit = cache[id] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        guard let data = try? Data(contentsOf: fileURL(for: id)), let lut = try? parse(data) else { return nil }
        lock.lock()
        cache[id] = lut
        lock.unlock()
        return lut
    }

    static func forget(id: UUID) {
        lock.lock()
        cache[id] = nil
        lock.unlock()
    }
}

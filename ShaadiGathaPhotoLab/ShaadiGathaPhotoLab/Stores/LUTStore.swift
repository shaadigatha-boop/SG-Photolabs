import Foundation
import Observation

struct LUTItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var size: Int
}

/// Imported .cube LUTs, kept in Application Support/LUTs.
@MainActor
@Observable
final class LUTStore {
    private(set) var luts: [LUTItem] = []
    private var indexURL: URL { CubeLUT.directory.appendingPathComponent("luts.json") }

    init() {
        try? FileManager.default.createDirectory(at: CubeLUT.directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? LenientJSON.decodeArray(LUTItem.self, from: data, elementDefault: LUTItem(name: "", size: 0)) {
            luts = decoded
        }
    }

    /// Checks and copies a .cube file picked in the Files app. Throws a readable error for bad files.
    func importLUT(from url: URL) throws -> LUTItem {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let lut = try CubeLUT.parse(data)
        let item = LUTItem(name: url.deletingPathExtension().lastPathComponent, size: lut.dimension)
        try data.write(to: CubeLUT.fileURL(for: item.id), options: .atomic)
        luts.append(item)
        luts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
        return item
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: CubeLUT.fileURL(for: id))
        CubeLUT.forget(id: id)
        luts.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(luts) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

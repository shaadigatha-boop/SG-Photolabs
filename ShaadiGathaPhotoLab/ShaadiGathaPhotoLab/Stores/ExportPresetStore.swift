import Foundation
import Observation
import UIKit

/// Saved export settings: the user's export presets, the last-used options and the watermark logo.
@MainActor
@Observable
final class ExportPresetStore {
    private(set) var userPresets: [ExportPreset] = []
    var lastOptions = ExportOptions() { didSet { save() } }
    private(set) var hasLogo = false

    private struct Stored: Codable {
        var presets: [ExportPreset]
        var last: ExportOptions
    }

    private let fileURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        fileURL = support.appendingPathComponent("export-presets.json")
        if let data = try? Data(contentsOf: fileURL),
           let object = try? JSONSerialization.jsonObject(with: data),
           let template = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Stored(presets: [], last: ExportOptions()))),
           let mergedData = try? JSONSerialization.data(withJSONObject: LenientJSON.merge(template, object)),
           let stored = try? JSONDecoder().decode(Stored.self, from: mergedData) {
            userPresets = stored.presets
            lastOptions = stored.last
        }
        hasLogo = FileManager.default.fileExists(atPath: FilmEffects.logoURL.path)
    }

    var all: [ExportPreset] { ExportPreset.builtIns + userPresets }

    func add(name: String, options: ExportOptions) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        userPresets.append(ExportPreset(name: trimmed.isEmpty ? "Export Preset" : trimmed, options: options))
        save()
    }

    func delete(_ id: UUID) {
        userPresets.removeAll { $0.id == id }
        save()
    }

    /// Stores the logo as PNG so its transparency is kept.
    func setLogo(_ data: Data) -> Bool {
        guard let image = UIImage(data: data), let png = image.pngData() else { return false }
        do {
            try png.write(to: FilmEffects.logoURL, options: .atomic)
            hasLogo = true
            return true
        } catch {
            return false
        }
    }

    func removeLogo() {
        try? FileManager.default.removeItem(at: FilmEffects.logoURL)
        hasLogo = false
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Stored(presets: userPresets, last: lastOptions)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

import Foundation
import Observation

@MainActor
@Observable
final class PresetStore {
    private(set) var userPresets: [Preset] = []
    private let fileURL: URL

    static let userCategory = "My Presets"

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        fileURL = support.appendingPathComponent("presets.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? LenientJSON.decodeArray(Preset.self, from: data,
                                                      elementDefault: Preset(name: "", category: "", settings: EditSettings(), groups: [])) {
            userPresets = decoded
        }
    }

    var all: [Preset] { userPresets + Preset.builtIns }

    var categories: [String] {
        var seen = Set<String>()
        return all.map(\.category).filter { seen.insert($0).inserted }
    }

    func presets(in category: String?) -> [Preset] {
        guard let category else { return all }
        return all.filter { $0.category == category }
    }

    func add(_ preset: Preset) {
        userPresets.insert(preset, at: 0)
        save()
    }

    func delete(_ preset: Preset) {
        userPresets.removeAll { $0.id == preset.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(userPresets) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

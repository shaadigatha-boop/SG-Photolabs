import SwiftUI

@main
struct ShaadiGathaPhotoLabApp: App {
    @State private var library = LibraryStore()
    @State private var presets = PresetStore()
    @State private var luts = LUTStore()
    @State private var exportPresets = ExportPresetStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(presets)
                .environment(luts)
                .environment(exportPresets)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.4, green: 0.65, blue: 1.0))
        }
    }
}

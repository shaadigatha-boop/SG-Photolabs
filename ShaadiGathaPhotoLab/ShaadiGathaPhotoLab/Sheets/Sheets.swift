import SwiftUI
import UIKit
import PhotosUI

// MARK: - Copy edits

/// Choose which groups of edits to copy. Paste them in the editor or onto many photos in the library.
struct CopyEditsSheet: View {
    let settings: EditSettings
    var onCopy: (EditClipboard) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var groups: Set<EditGroup> = EditGroup.defaultCopy

    var body: some View {
        NavigationStack {
            List {
                Section {
                    GroupToggles(groups: $groups)
                } footer: {
                    Text("Paste them from the editor's ••• menu, or select several photos in the library and tap Paste.")
                }
            }
            .navigationTitle("Copy Edits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Copy") {
                        onCopy(EditClipboard(settings: settings, groups: groups))
                        dismiss()
                    }
                    .disabled(groups.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct GroupToggles: View {
    @Binding var groups: Set<EditGroup>

    var body: some View {
        HStack {
            Button("Select All") { groups = Set(EditGroup.allCases) }
            Spacer()
            Button("Select None") { groups = [] }
        }
        .buttonStyle(.borderless)
        .font(.footnote)
        ForEach(EditGroup.allCases) { group in
            Toggle(isOn: Binding(
                get: { groups.contains(group) },
                set: { isOn in
                    if isOn { groups.insert(group) } else { groups.remove(group) }
                })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                    Text(group.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Save preset

struct SavePresetSheet: View {
    let settings: EditSettings
    @Environment(PresetStore.self) private var presets
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var category = PresetStore.userCategory
    @State private var groups: Set<EditGroup> = EditGroup.defaultCopy

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("My preset", text: $name)
                    TextField("Group", text: $category)
                }
                Section("Include") {
                    GroupToggles(groups: $groups)
                }
            }
            .navigationTitle("New Preset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        let group = category.trimmingCharacters(in: .whitespaces)
                        presets.add(Preset(name: trimmed,
                                           category: group.isEmpty ? PresetStore.userCategory : group,
                                           settings: settings,
                                           groups: groups))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || groups.isEmpty)
                }
            }
        }
    }
}

// MARK: - Preset picker (batch)

struct PresetPickerSheet: View {
    var onPick: (Preset) -> Void
    @Environment(PresetStore.self) private var presets
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(presets.categories, id: \.self) { category in
                    Section(category) {
                        ForEach(presets.presets(in: category)) { preset in
                            Button(preset.name) {
                                onPick(preset)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Apply Preset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

// MARK: - Export

struct ExportSheet: View {
    let photoIDs: [UUID]
    @Environment(LibraryStore.self) private var library
    @Environment(ExportPresetStore.self) private var exportPresets
    @Environment(\.dismiss) private var dismiss

    @State private var options = ExportOptions()
    @State private var loaded = false
    @State private var working = false
    @State private var progress = 0.0
    @State private var message: String?
    @State private var shareItems: ShareItems?
    @State private var showSavePreset = false
    @State private var presetName = ""
    @State private var logoItem: PhotosPickerItem?

    private enum Destination { case photos, share }

    var body: some View {
        NavigationStack {
            Form {
                presetsSection
                fileSection
                metadataSection
                watermarkSection
                actionsSection

                if working {
                    Section {
                        ProgressView(value: progress) {
                            Text("Exporting…")
                        }
                    }
                }
                if let message {
                    Section { Text(message) }
                }
            }
            .navigationTitle(photoIDs.count == 1 ? "Export" : "Export \(photoIDs.count) Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Save Export Preset", isPresented: $showSavePreset) {
                TextField("Name", text: $presetName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { exportPresets.add(name: presetName, options: options) }
            }
        }
        .onAppear {
            guard !loaded else { return }
            options = exportPresets.lastOptions
            loaded = true
        }
        .onChange(of: options) { _, newValue in
            if loaded { exportPresets.lastOptions = newValue }
        }
        .onChange(of: logoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), exportPresets.setLogo(data) {
                    options.watermark.useLogo = true
                } else {
                    message = "That image couldn't be used as a logo."
                }
                logoItem = nil
            }
        }
        .sheet(item: $shareItems) { items in
            ShareSheet(items: items.urls)
        }
    }

    // MARK: Sections

    private var presetsSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(exportPresets.all) { preset in
                        Button {
                            options = preset.options
                        } label: {
                            Text(preset.name)
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(options == preset.options ? Color.accentColor : Color.secondary.opacity(0.2)))
                                .foregroundStyle(options == preset.options ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !preset.isBuiltIn {
                                Button(role: .destructive) { exportPresets.delete(preset.id) } label: {
                                    Label("Delete Preset", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                presetName = ""
                showSavePreset = true
            } label: {
                Label("Save Current Settings as Preset…", systemImage: "plus")
            }
        } header: {
            Text("Presets")
        } footer: {
            Text("Touch and hold one of your presets to delete it.")
        }
    }

    private var fileSection: some View {
        Section("File") {
            Picker("Format", selection: $options.format) {
                ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
            }
            VStack(alignment: .leading) {
                Text("Quality \(Int((options.quality * 100).rounded()))%")
                Slider(value: $options.quality, in: 0.5...1.0, step: 0.01)
            }
            Picker("Size", selection: $options.size) {
                ForEach(ExportSize.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }

    private var metadataSection: some View {
        Section {
            Toggle("Keep Camera Info", isOn: $options.keepMetadata)
            Toggle("Remove Location", isOn: $options.removeLocation)
                .disabled(!options.keepMetadata)
        } header: {
            Text("Metadata")
        } footer: {
            Text(options.keepMetadata
                 ? "Camera, lens, exposure and date are copied from the original."
                 : "No camera details or location are included.")
        }
    }

    private var watermarkSection: some View {
        Section("Watermark") {
            Toggle("Add Watermark", isOn: $options.watermark.enabled)
            if options.watermark.enabled {
                Picker("Type", selection: $options.watermark.useLogo) {
                    Text("Text").tag(false)
                    Text("Logo").tag(true)
                }
                .pickerStyle(.segmented)

                if options.watermark.useLogo {
                    PhotosPicker(selection: $logoItem, matching: .images) {
                        Label(exportPresets.hasLogo ? "Change Logo…" : "Choose Logo…", systemImage: "photo")
                    }
                    if exportPresets.hasLogo {
                        Button("Remove Logo", role: .destructive) {
                            exportPresets.removeLogo()
                            options.watermark.useLogo = false
                        }
                    } else {
                        Text("Pick a PNG with a transparent background for the best result.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TextField("Watermark text", text: $options.watermark.text)
                    Toggle("Dark Text", isOn: $options.watermark.darkText)
                }
                Picker("Position", selection: $options.watermark.position) {
                    ForEach(WatermarkPosition.allCases) { Text($0.title).tag($0) }
                }
                VStack(alignment: .leading) {
                    Text("Size \(Int(options.watermark.size.rounded()))%")
                    Slider(value: $options.watermark.size, in: 1...15, step: 0.5)
                }
                VStack(alignment: .leading) {
                    Text("Opacity \(Int(options.watermark.opacity.rounded()))%")
                    Slider(value: $options.watermark.opacity, in: 10...100, step: 1)
                }
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                Task { await run(.photos) }
            } label: {
                Label(photoIDs.count == 1 ? "Save Copy to Photos" : "Save \(photoIDs.count) Copies to Photos",
                      systemImage: "photo.badge.plus")
            }
            Button {
                Task { await run(.share) }
            } label: {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        } footer: {
            Text("Your original stays untouched; a new edited copy is created.")
        }
        .disabled(working)
    }

    // MARK: Export

    private func run(_ destination: Destination) async {
        working = true
        progress = 0
        message = nil
        defer { working = false }

        let exportOptions = options
        var urls: [URL] = []
        var failures = 0
        for (index, id) in photoIDs.enumerated() {
            guard let item = library.item(with: id) else { continue }
            let source = library.originalURL(for: item)
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try Exporter.render(item: item, originalURL: source, options: exportOptions)
                }.value
                urls.append(url)
            } catch {
                failures += 1
                message = error.localizedDescription
            }
            progress = Double(index + 1) / Double(max(photoIDs.count, 1))
        }
        guard !urls.isEmpty else { return }

        switch destination {
        case .photos:
            do {
                try await Exporter.saveToPhotos(urls)
                let saved = urls.count == 1 ? "Saved to Photos." : "Saved \(urls.count) photos to Photos."
                message = failures > 0 ? "\(saved) \(failures) failed." : saved
                for url in urls { try? FileManager.default.removeItem(at: url) }
            } catch {
                message = error.localizedDescription
            }
        case .share:
            shareItems = ShareItems(urls: urls)
        }
    }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

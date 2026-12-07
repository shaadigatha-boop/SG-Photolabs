import SwiftUI
import UniformTypeIdentifiers

/// Looks tool: imported LUTs, film effects and borders.
struct LooksPanel: View {
    @Bindable var model: EditorModel
    @State private var section: LooksSection = .lut

    enum LooksSection: String, CaseIterable, Identifiable {
        case lut = "LUT", film = "Film", border = "Border"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("Section", selection: $section) {
                ForEach(LooksSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            switch section {
            case .lut: LUTSection(model: model)
            case .film: FilmSection(model: model)
            case .border: BorderSection(model: model)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - LUT

private struct LUTSection: View {
    @Bindable var model: EditorModel
    @Environment(LUTStore.self) private var luts
    @State private var showImporter = false
    @State private var thumbnails: [UUID: UIImage] = [:]

    private static let cubeType = UTType(filenameExtension: "cube") ?? .data

    var body: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tile(title: "None", image: model.originalPreview, selected: model.settings.look.lutID == nil) {
                        model.setLUT(nil)
                    }
                    ForEach(luts.luts) { lut in
                        tile(title: lut.name, image: thumbnails[lut.id], selected: model.settings.look.lutID == lut.id) {
                            model.setLUT(lut)
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                if model.settings.look.lutID == lut.id { model.setLUT(nil) }
                                luts.delete(lut.id)
                            } label: { Label("Delete LUT", systemImage: "trash") }
                        }
                        .task(id: lut.id) { await loadThumbnail(lut) }
                    }
                    Button {
                        showImporter = true
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.down").font(.title3)
                            Text("Import .cube").font(.caption2)
                        }
                        .frame(width: 76, height: 96)
                        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }

            if model.settings.look.lutID != nil {
                AdjustmentSlider("Amount", value: $model.settings.look.lutAmount, range: 0...100,
                                 defaultValue: 100, format: .integer, onCommit: model.commit)
            } else if luts.luts.isEmpty {
                PanelHint(text: "Import 3D LUTs (.cube files) from the Files app to use them as looks.")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [Self.cubeType, .data],
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            var lastImported: LUTItem?
            var errors: [String] = []
            for url in urls {
                do {
                    lastImported = try luts.importLUT(from: url)
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if let lastImported { model.setLUT(lastImported) }
            if let first = errors.first { model.statusMessage = first }
        }
    }

    private func loadThumbnail(_ lut: LUTItem) async {
        guard thumbnails[lut.id] == nil else { return }
        var preview = EditSettings()
        preview.look = LookSettings(lutID: lut.id, lutName: lut.name, lutAmount: 100)
        if let image = await model.renderThumbnail(preview) { thumbnails[lut.id] = image }
    }

    private func tile(title: String, image: UIImage?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Color(white: 0.15)
                    .frame(width: 76, height: 76)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.white : Color.clear, lineWidth: 2))
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .frame(width: 76)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Film

private struct FilmSection: View {
    @Bindable var model: EditorModel

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                AdjustmentSlider("Fade", value: $model.settings.film.fade, range: 0...100, format: .integer, onCommit: model.commit)
                AdjustmentSlider("Halation", value: $model.settings.film.halation, range: 0...100, format: .integer, onCommit: model.commit)
                AdjustmentSlider("Bloom", value: $model.settings.film.bloom, range: 0...100, format: .integer, onCommit: model.commit)
                AdjustmentSlider("Light Leak", value: $model.settings.film.lightLeak, range: 0...100, format: .integer, onCommit: model.commit)
                if model.settings.film.lightLeak > 0 {
                    AdjustmentSlider("Leak Position", value: $model.settings.film.leakPosition, range: 0...100,
                                     defaultValue: 30, format: .integer, onCommit: model.commit)
                }
                AdjustmentSlider("Grain", value: $model.settings.effects.grain, range: 0...100, format: .integer, onCommit: model.commit)
                AdjustmentSlider("Grain Size", value: $model.settings.film.grainSize, range: 0...100,
                                 defaultValue: 25, format: .integer, onCommit: model.commit)
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Border

private struct BorderSection: View {
    @Bindable var model: EditorModel

    private struct Swatch: Identifiable {
        let name: String, r: Double, g: Double, b: Double
        var id: String { name }
    }

    private static let swatches: [Swatch] = [
        Swatch(name: "White", r: 1, g: 1, b: 1), Swatch(name: "Cream", r: 0.96, g: 0.93, b: 0.86),
        Swatch(name: "Gray", r: 0.55, g: 0.55, b: 0.55), Swatch(name: "Black", r: 0, g: 0, b: 0),
        Swatch(name: "Maroon", r: 0.45, g: 0.06, b: 0.12),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BorderStyle.allCases) { style in
                            Chip(title: style.title, selected: model.settings.border.style == style) {
                                model.settings.border.style = style
                                model.commit()
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                if model.settings.border.style != .none {
                    AdjustmentSlider("Width", value: $model.settings.border.width, range: 0...25,
                                     defaultValue: 5, format: .integer, onCommit: model.commit)
                    HStack(spacing: 12) {
                        ForEach(Self.swatches) { swatch in
                            Circle()
                                .fill(Color(red: swatch.r, green: swatch.g, blue: swatch.b))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().stroke(isSelected(swatch) ? Color.accentColor : Color.white.opacity(0.4),
                                                         lineWidth: isSelected(swatch) ? 3 : 1))
                                .onTapGesture {
                                    model.settings.border.red = swatch.r
                                    model.settings.border.green = swatch.g
                                    model.settings.border.blue = swatch.b
                                    model.commit()
                                }
                                .accessibilityLabel(swatch.name)
                        }
                        ColorPicker("Custom", selection: customColor, supportsOpacity: false)
                            .labelsHidden()
                        Spacer()
                    }
                } else {
                    PanelHint(text: "Add a frame: even, instant-photo style, or padded to 1:1 or 4:5 for social posts.")
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func isSelected(_ swatch: Swatch) -> Bool {
        let b = model.settings.border
        return abs(b.red - swatch.r) < 0.01 && abs(b.green - swatch.g) < 0.01 && abs(b.blue - swatch.b) < 0.01
    }

    private var customColor: Binding<Color> {
        Binding(
            get: {
                let b = model.settings.border
                return Color(red: b.red, green: b.green, blue: b.blue)
            },
            set: { color in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
                model.settings.border.red = min(max(Double(r), 0), 1)
                model.settings.border.green = min(max(Double(g), 0), 1)
                model.settings.border.blue = min(max(Double(b), 0), 1)
                model.commit()
            }
        )
    }
}

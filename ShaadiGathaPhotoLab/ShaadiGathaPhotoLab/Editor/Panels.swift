import SwiftUI

// MARK: - Shared bits

struct Chip: View {
    let title: String
    var systemImage: String? = nil
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.12)))
            .foregroundStyle(selected ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
    }
}

struct PanelHint: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension MixerBand {
    var swatch: Color { Color(hue: centerHue / 360, saturation: 0.85, brightness: 0.95) }
}

private func hueColor(_ degrees: Double, saturation: Double = 0.85, brightness: Double = 0.95) -> Color {
    var h = degrees.truncatingRemainder(dividingBy: 360)
    if h < 0 { h += 360 }
    return Color(hue: h / 360, saturation: saturation, brightness: brightness)
}

// MARK: - Presets

struct PresetsPanel: View {
    @Bindable var model: EditorModel
    @Environment(PresetStore.self) private var presets
    @Environment(LibraryStore.self) private var library
    @State private var category: String?
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var showSaveSheet = false

    private var visible: [Preset] { presets.presets(in: category) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let active = model.activePreset {
                AdjustmentSlider("\(active.name) Amount", value: Binding(
                    get: { model.presetAmount },
                    set: { model.setPresetAmount($0) }),
                    range: 0...150, defaultValue: 100, format: .integer,
                    onCommit: model.commitPresetAmount)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Chip(title: "Previous", systemImage: "arrow.uturn.backward") { model.copyFromPrevious() }
                    if library.clipboard != nil {
                        Chip(title: "Paste", systemImage: "doc.on.clipboard") { model.pasteEdits() }
                    }
                    Chip(title: "All", selected: category == nil) { category = nil }
                    ForEach(presets.categories, id: \.self) { name in
                        Chip(title: name, selected: category == name) { category = name }
                    }
                }
                .padding(.horizontal, 2)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    Button { showSaveSheet = true } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .frame(width: 76, height: 76)
                                .overlay(Image(systemName: "plus").font(.title2))
                            Text("Save new").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)

                    ForEach(visible) { preset in
                        VStack(spacing: 6) {
                            ZStack {
                                Color.white.opacity(0.08)
                                if let image = thumbnails[preset.id] {
                                    Image(uiImage: image).resizable().scaledToFill()
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.accentColor, lineWidth: model.activePreset?.id == preset.id ? 2 : 0)
                            )
                            Text(preset.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(width: 76)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.applyPreset(preset) }
                        .contextMenu {
                            if !preset.isBuiltIn {
                                Button(role: .destructive) { presets.delete(preset) } label: {
                                    Label("Delete Preset", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 102)
        }
        .task(id: visible.map(\.id)) { await renderThumbnails() }
        .sheet(isPresented: $showSaveSheet) {
            SavePresetSheet(settings: model.settings)
                .environment(presets)
        }
    }

    private func renderThumbnails() async {
        for preset in visible where thumbnails[preset.id] == nil {
            if Task.isCancelled { return }
            if let image = await model.renderPresetThumbnail(preset) {
                thumbnails[preset.id] = image
            }
        }
    }
}

// MARK: - Crop

struct CropPanel: View {
    @Bindable var model: EditorModel
    @State private var section: CropSection = .crop

    enum CropSection: String, CaseIterable, Identifiable {
        case crop = "Crop", perspective = "Perspective", lens = "Lens"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Section", selection: $section) {
                ForEach(CropSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            switch section {
            case .crop: crop
            case .perspective: perspective
            case .lens: lens
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var crop: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CropAspect.allCases) { aspect in
                    Chip(title: aspect.rawValue, selected: model.cropAspect == aspect) {
                        model.setCropAspect(aspect)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        straightenSlider
        HStack(spacing: 0) {
            toolButton("Rotate", "rotate.right") { model.rotateCrop() }
            toolButton("Flip", "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flipCrop() }
            toolButton(model.cropLandscape ? "Landscape" : "Portrait",
                       model.cropLandscape ? "rectangle" : "rectangle.portrait") { model.toggleCropOrientation() }
                .disabled(model.cropAspect == .free || model.cropAspect == .square)
            toolButton("Reset", "arrow.counterclockwise") { model.resetCrop() }
        }
    }

    private var straightenSlider: some View {
        HStack(alignment: .bottom, spacing: 10) {
            AdjustmentSlider("Straighten", value: $model.settings.crop.straighten, range: -45...45,
                             format: .degrees, onCommit: model.commit)
            Button {
                model.autoStraighten()
            } label: {
                if model.isFindingHorizon {
                    ProgressView().frame(width: 44)
                } else {
                    Label("Auto", systemImage: "level")
                        .font(.caption.weight(.medium))
                }
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
    }

    @ViewBuilder private var perspective: some View {
        ScrollView {
            VStack(spacing: 14) {
                AdjustmentSlider("Vertical", value: $model.settings.crop.perspectiveVertical, onCommit: model.commit)
                AdjustmentSlider("Horizontal", value: $model.settings.crop.perspectiveHorizontal, onCommit: model.commit)
                straightenSlider
                HStack {
                    PanelHint(text: "Vertical fixes buildings that lean back. Use the grid to line up edges.")
                    Button("Reset") { model.resetPerspective() }
                        .font(.footnote)
                        .disabled(!model.settings.crop.hasPerspective)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder private var lens: some View {
        ScrollView {
            VStack(spacing: 14) {
                AdjustmentSlider("Distortion", value: $model.settings.lens.distortion, onCommit: model.commit)
                AdjustmentSlider("Vignetting", value: $model.settings.lens.vignetting, onCommit: model.commit)
                AdjustmentSlider("Chromatic Aberration", value: $model.settings.lens.chromaticAberration,
                                 gradient: [Color(red: 0.3, green: 0.9, blue: 0.9), Color(red: 1, green: 0.3, blue: 0.3)],
                                 onCommit: model.commit)
                HStack {
                    PanelHint(text: "Distortion + straightens bulging lines; Vignetting + brightens dark corners.")
                    Button("Reset") { model.resetLens() }
                        .font(.footnote)
                        .disabled(model.settings.lens.isIdentity)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func toolButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Basic edit

struct EditPanel: View {
    @Bindable var model: EditorModel
    @State private var section: EditSection = .light

    enum EditSection: String, CaseIterable, Identifiable {
        case light = "Light", color = "Color", effects = "Effects", detail = "Detail"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("Section", selection: $section) {
                ForEach(EditSection.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Chip(title: "Auto", systemImage: "wand.and.stars") { model.autoTone() }
                Chip(title: model.pickingWhiteBalance ? "Tap a gray area…" : "White Balance",
                     systemImage: "eyedropper", selected: model.pickingWhiteBalance) {
                    model.pickingWhiteBalance.toggle()
                }
                Spacer()
            }

            ScrollView {
                VStack(spacing: 14) {
                    switch section {
                    case .light: light
                    case .color: color
                    case .effects: effects
                    case .detail: detail
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder private var light: some View {
        AdjustmentSlider("Exposure", value: $model.settings.light.exposure, range: -5...5, format: .ev, onCommit: model.commit)
        AdjustmentSlider("Contrast", value: $model.settings.light.contrast, onCommit: model.commit)
        AdjustmentSlider("Highlights", value: $model.settings.light.highlights, onCommit: model.commit)
        AdjustmentSlider("Shadows", value: $model.settings.light.shadows, onCommit: model.commit)
        AdjustmentSlider("Whites", value: $model.settings.light.whites, onCommit: model.commit)
        AdjustmentSlider("Blacks", value: $model.settings.light.blacks, onCommit: model.commit)
    }

    @ViewBuilder private var color: some View {
        AdjustmentSlider("Temperature", value: $model.settings.color.temperature,
                         gradient: [Color(red: 0.3, green: 0.55, blue: 1), Color(red: 1, green: 0.8, blue: 0.3)],
                         onCommit: model.commit)
        AdjustmentSlider("Tint", value: $model.settings.color.tint,
                         gradient: [Color(red: 0.3, green: 0.85, blue: 0.35), Color(red: 0.9, green: 0.3, blue: 0.85)],
                         onCommit: model.commit)
        AdjustmentSlider("Vibrance", value: $model.settings.color.vibrance, onCommit: model.commit)
        AdjustmentSlider("Saturation", value: $model.settings.color.saturation, onCommit: model.commit)
    }

    @ViewBuilder private var effects: some View {
        AdjustmentSlider("Texture", value: $model.settings.effects.texture, onCommit: model.commit)
        AdjustmentSlider("Clarity", value: $model.settings.effects.clarity, onCommit: model.commit)
        AdjustmentSlider("Dehaze", value: $model.settings.effects.dehaze, onCommit: model.commit)
        AdjustmentSlider("Vignette", value: $model.settings.effects.vignette, onCommit: model.commit)
        AdjustmentSlider("Grain", value: $model.settings.effects.grain, range: 0...100, format: .integer, onCommit: model.commit)
    }

    @ViewBuilder private var detail: some View {
        AdjustmentSlider("Sharpening", value: $model.settings.detail.sharpening, range: 0...100, format: .integer, onCommit: model.commit)
        AdjustmentSlider("Noise Reduction", value: $model.settings.detail.noiseReduction, range: 0...100, format: .integer, onCommit: model.commit)
    }
}

// MARK: - Tone curve

extension CurveChannel {
    var tint: Color {
        switch self {
        case .rgb: return .white
        case .red: return Color(red: 1, green: 0.35, blue: 0.35)
        case .green: return Color(red: 0.35, green: 0.9, blue: 0.4)
        case .blue: return Color(red: 0.4, green: 0.6, blue: 1)
        }
    }
}

struct CurvePanel: View {
    @Bindable var model: EditorModel
    @State private var channel: CurveChannel = .rgb
    @State private var selectedPointIndex: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            CurveEditor(points: $model.settings.curve[channel],
                        color: channel.tint,
                        histogram: model.histogram?.luma,
                        selectedIndex: $selectedPointIndex,
                        onCommit: model.commit)
                .frame(width: 200, height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 8) {
                ForEach(CurveChannel.allCases) { item in
                    Chip(title: item.rawValue, selected: channel == item) {
                        channel = item
                        selectedPointIndex = nil
                    }
                }
                if let idx = selectedPointIndex,
                   idx > 0, idx < model.settings.curve[channel].count - 1 {
                    Button("Delete Point", role: .destructive) {
                        model.settings.curve[channel].remove(at: idx)
                        selectedPointIndex = nil
                        model.commit()
                    }
                    .font(.caption)
                }
                Button("Reset \(channel.rawValue)") {
                    model.settings.curve[channel] = ToneCurve.identity
                    selectedPointIndex = nil
                    model.commit()
                }
                .font(.caption)
                .disabled(ToneCurve.isIdentity(model.settings.curve[channel]))
                Text("Tap anywhere on the graph to add multiple points. Drag off-graph or tap Delete Point to remove.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Color mixer + point color

struct MixerPanel: View {
    @Bindable var model: EditorModel
    @State private var mode = 0
    @State private var band: MixerBand = .red

    var body: some View {
        VStack(spacing: 12) {
            Picker("Mode", selection: $mode) {
                Text("Color Mixer").tag(0)
                Text("Point Color").tag(1)
            }
            .pickerStyle(.segmented)

            if mode == 0 { mixer } else { pointColor }
            Spacer(minLength: 0)
        }
        .onChange(of: mode) { _, newMode in
            if newMode == 0 { model.pickingPointColor = false }
        }
    }

    private var mixer: some View {
        VStack(spacing: 12) {
            HStack {
                ForEach(MixerBand.allCases) { item in
                    Circle()
                        .fill(item.swatch)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.white, lineWidth: band == item ? 2 : 0).padding(-4))
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { band = item }
                        .accessibilityLabel(item.name)
                }
            }
            AdjustmentSlider("\(band.name) Hue", value: $model.settings.mixer[band].hue,
                             gradient: [hueColor(band.centerHue - 30), hueColor(band.centerHue), hueColor(band.centerHue + 30)],
                             onCommit: model.commit)
            AdjustmentSlider("\(band.name) Saturation", value: $model.settings.mixer[band].saturation,
                             gradient: [hueColor(band.centerHue, saturation: 0), hueColor(band.centerHue)],
                             onCommit: model.commit)
            AdjustmentSlider("\(band.name) Luminance", value: $model.settings.mixer[band].luminance,
                             gradient: [hueColor(band.centerHue, brightness: 0.25), hueColor(band.centerHue), hueColor(band.centerHue, saturation: 0.3, brightness: 1)],
                             onCommit: model.commit)
        }
    }

    private var pointColor: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Chip(title: model.pickingPointColor ? "Tap the photo…" : "Pick color",
                     systemImage: "eyedropper", selected: model.pickingPointColor) {
                    model.pickingPointColor.toggle()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.settings.pointColors) { point in
                            Circle()
                                .fill(hueColor(point.hue, saturation: max(0.2, point.saturation), brightness: 0.9))
                                .frame(width: 26, height: 26)
                                .overlay(Circle().stroke(Color.white, lineWidth: model.selectedPointColorID == point.id ? 2 : 0).padding(-3))
                                .onTapGesture { model.selectedPointColorID = point.id }
                        }
                    }
                    .padding(4)
                }
                if model.selectedPointColor != nil {
                    Button(role: .destructive) { model.deleteSelectedPointColor() } label: {
                        Image(systemName: "trash")
                    }
                }
            }
            if let point = model.selectedPointColor {
                ScrollView {
                    VStack(spacing: 12) {
                        AdjustmentSlider("Hue Shift", value: model.pointColorBinding(\.hueShift, default: 0),
                                         gradient: [hueColor(point.hue - 30), hueColor(point.hue), hueColor(point.hue + 30)],
                                         onCommit: model.commit)
                        AdjustmentSlider("Saturation Shift", value: model.pointColorBinding(\.saturationShift, default: 0), onCommit: model.commit)
                        AdjustmentSlider("Luminance Shift", value: model.pointColorBinding(\.luminanceShift, default: 0), onCommit: model.commit)
                        AdjustmentSlider("Range", value: model.pointColorBinding(\.range, default: 50), range: 0...100,
                                         defaultValue: 50, format: .integer, onCommit: model.commit)
                    }
                }
            } else {
                PanelHint(text: "Tap “Pick color”, then tap a color in the photo to adjust just that color.")
            }
        }
    }
}

// MARK: - Color grading

struct GradingPanel: View {
    @Bindable var model: EditorModel
    @State private var range: GradeRange = .midtones

    var body: some View {
        VStack(spacing: 12) {
            Picker("Range", selection: $range) {
                ForEach(GradeRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    ColorWheel(hue: $model.settings.grading[range].hue,
                               saturation: $model.settings.grading[range].saturation,
                               onCommit: model.commit)
                        .frame(width: 128, height: 128)
                    let wheel = model.settings.grading[range]
                    HStack(spacing: 8) {
                        Text("H \(Int(wheel.hue))  S \(Int(wheel.saturation))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                        Button("Reset") {
                            model.settings.grading[range] = GradeWheel()
                            model.commit()
                        }
                        .font(.caption2)
                    }
                }
                VStack(spacing: 12) {
                    AdjustmentSlider("Luminance", value: $model.settings.grading[range].luminance, onCommit: model.commit)
                    AdjustmentSlider("Blending", value: $model.settings.grading.blending, range: 0...100,
                                     defaultValue: 50, format: .integer, onCommit: model.commit)
                    AdjustmentSlider("Balance", value: $model.settings.grading.balance, onCommit: model.commit)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Masking

struct MaskingPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Menu {
                    Button { model.addAIMask(.subject, name: "Subject") } label: {
                        Label("Select Subject", systemImage: "person.crop.rectangle")
                    }
                    Button { model.addAIMask(.skin, name: "Skin") } label: {
                        Label("Select Skin", systemImage: "face.smiling")
                    }
                    Button { model.addAIMask(.sky, name: "Sky") } label: {
                        Label("Select Sky", systemImage: "cloud.sun")
                    }
                    Button { model.addAIMask(.subject, name: "Background", inverted: true) } label: {
                        Label("Select Background", systemImage: "rectangle.dashed")
                    }
                    Button { model.beginObjectSelection() } label: {
                        Label("Select Object (tap a point)", systemImage: "hand.tap")
                    }
                    Button { model.addBrushMask() } label: {
                        Label("Brush", systemImage: "paintbrush.pointed")
                    }
                    Button { model.addRadialMask() } label: {
                        Label("Radial Gradient", systemImage: "circle.dashed")
                    }
                    Button { model.addLinearMask() } label: {
                        Label("Linear Gradient", systemImage: "rectangle.split.1x2")
                    }
                } label: {
                    Label("New", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.settings.masks) { mask in
                            Chip(title: mask.name, systemImage: mask.kind.iconName,
                                 selected: model.selectedMaskID == mask.id) {
                                model.selectedMaskID = mask.id
                                model.cancelObjectSelection()
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }

            if model.isAnalyzing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Detecting…").font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            } else if model.pendingObjectSelection {
                HStack {
                    PanelHint(text: "Tap the object you want to select.")
                    Button("Cancel") { model.cancelObjectSelection() }.font(.footnote)
                }
                Spacer(minLength: 0)
            } else if let mask = model.selectedMask {
                maskToolbar
                if model.brushActive {
                    brushControls(mask)
                } else {
                    if !mask.components.isEmpty { componentChips(mask) }
                    adjustments
                }
            } else {
                PanelHint(text: "Add a mask to adjust only part of the photo: the subject, the sky, the background, an object you tap, a brush or a gradient.")
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Toolbar: invert, overlay, add, subtract, brush, delete

    private var maskToolbar: some View {
        HStack(spacing: 14) {
            Toggle("Invert", isOn: Binding(
                get: { model.selectedMask?.inverted ?? false },
                set: { newValue in
                    model.maskBinding(\.inverted, default: false).wrappedValue = newValue
                    model.commit()
                }))
                .toggleStyle(.button)
                .font(.footnote)
            Button {
                model.showMaskOverlay.toggle()
            } label: {
                Image(systemName: model.showMaskOverlay ? "eye.fill" : "eye.slash")
            }
            Menu {
                partMenu(.add)
            } label: {
                Image(systemName: "plus.square.on.square")
            }
            .accessibilityLabel("Add to mask")
            Menu {
                partMenu(.subtract)
            } label: {
                Image(systemName: "minus.square")
            }
            .accessibilityLabel("Subtract from mask")
            Button {
                if model.brushActive { model.brushActive = false } else { model.startBrushing(erase: false) }
            } label: {
                Image(systemName: model.brushActive ? "paintbrush.pointed.fill" : "paintbrush.pointed")
            }
            .accessibilityLabel("Brush")
            Spacer()
            Button(role: .destructive) { model.deleteSelectedMask() } label: {
                Image(systemName: "trash")
            }
        }
    }

    @ViewBuilder
    private func partMenu(_ mode: MaskCombine) -> some View {
        Button { model.addComponent(.subject, mode: mode) } label: {
            Label("Subject", systemImage: "person.crop.rectangle")
        }
        Button { model.addComponent(.skin, mode: mode) } label: {
            Label("Skin", systemImage: "face.smiling")
        }
        Button { model.addComponent(.sky, mode: mode) } label: {
            Label("Sky", systemImage: "cloud.sun")
        }
        Button { model.beginObjectSelection(mode: mode) } label: {
            Label("Object (tap a point)", systemImage: "hand.tap")
        }
        Button { model.startBrushing(erase: mode == .subtract) } label: {
            Label(mode == .add ? "Brush" : "Brush (Erase)", systemImage: "paintbrush.pointed")
        }
        Button { model.addComponent(EditorModel.defaultRadial, mode: mode) } label: {
            Label("Radial Gradient", systemImage: "circle.dashed")
        }
        Button { model.addComponent(EditorModel.defaultLinear, mode: mode) } label: {
            Label("Linear Gradient", systemImage: "rectangle.split.1x2")
        }
    }

    // MARK: Parts of the mask

    private func componentChips(_ mask: MaskLayer) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Chip(title: mask.kind.title, systemImage: mask.kind.iconName,
                     selected: model.selectedComponentID == nil) {
                    model.selectedComponentID = nil
                }
                ForEach(mask.components) { component in
                    Chip(title: (component.mode == .add ? "+ " : "− ") + component.kind.title,
                         systemImage: component.kind.iconName,
                         selected: model.selectedComponentID == component.id) {
                        model.selectedComponentID = component.id
                    }
                }
                if model.selectedComponentID != nil {
                    Button(role: .destructive) { model.deleteSelectedComponent() } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .accessibilityLabel("Remove this part")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: Brush

    private func brushControls(_ mask: MaskLayer) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Picker("Brush", selection: $model.brushErase) {
                        Text("Paint").tag(false)
                        Text("Erase").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                    Spacer()
                    Button("Clear") { model.clearBrushStrokes() }
                        .disabled(mask.strokes.isEmpty)
                    Button("Done") { model.brushActive = false }
                        .fontWeight(.semibold)
                }
                .font(.footnote)
                AdjustmentSlider("Size", value: $model.brushSize, range: 1...100, defaultValue: 30, format: .integer)
                AdjustmentSlider("Feather", value: $model.brushFeather, range: 0...100, defaultValue: 50, format: .integer)
                PanelHint(text: "Drag on the photo to paint. Pinch to zoom in for detail.")
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: Adjustments

    private var adjustments: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let feather = model.editableRadialFeather {
                    AdjustmentSlider("Feather", value: Binding(
                        get: { feather },
                        set: { model.setSelectedRadialFeather($0) }),
                        range: 0...100, defaultValue: 60, format: .integer, onCommit: model.commit)
                }
                AdjustmentSlider("Exposure", value: model.maskBinding(\.adjustments.exposure, default: 0),
                                 range: -4...4, format: .ev, onCommit: model.commit)
                AdjustmentSlider("Contrast", value: model.maskBinding(\.adjustments.contrast, default: 0), onCommit: model.commit)
                AdjustmentSlider("Highlights", value: model.maskBinding(\.adjustments.highlights, default: 0), onCommit: model.commit)
                AdjustmentSlider("Shadows", value: model.maskBinding(\.adjustments.shadows, default: 0), onCommit: model.commit)
                AdjustmentSlider("Temperature", value: model.maskBinding(\.adjustments.temperature, default: 0),
                                 gradient: [Color(red: 0.3, green: 0.55, blue: 1), Color(red: 1, green: 0.8, blue: 0.3)],
                                 onCommit: model.commit)
                AdjustmentSlider("Tint", value: model.maskBinding(\.adjustments.tint, default: 0),
                                 gradient: [Color(red: 0.3, green: 0.85, blue: 0.35), Color(red: 0.9, green: 0.3, blue: 0.85)],
                                 onCommit: model.commit)
                AdjustmentSlider("Saturation", value: model.maskBinding(\.adjustments.saturation, default: 0), onCommit: model.commit)
                AdjustmentSlider("Clarity", value: model.maskBinding(\.adjustments.clarity, default: 0), onCommit: model.commit)
                AdjustmentSlider("Sharpness", value: model.maskBinding(\.adjustments.sharpness, default: 0), onCommit: model.commit)
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Healing

struct HealingPanel: View {
    @Bindable var model: EditorModel

    private var hint: String {
        switch model.healMode {
        case .heal: return "Tap a blemish to heal it. Select a spot, then drag the dashed circle to pick a different source."
        case .clone: return "Tap to copy a nearby area exactly. Drag the dashed circle to choose what is copied."
        case .remove: return "Paint to select the area to heal, then tap Context-Aware Heal."
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Mode", selection: $model.healMode) {
                ForEach(HealMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if !model.pendingHealStrokes.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        model.applyPendingHeal()
                    } label: {
                        Label("Context-Aware Heal", systemImage: "wand.and.stars")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Clear Selection") {
                        model.clearPendingHeal()
                    }
                    .font(.footnote)
                }
            } else {
                PanelHint(text: hint)
            }
            AdjustmentSlider("Brush Size", value: Binding(
                get: { model.healBrushSize },
                set: { model.setHealBrushSize($0) }),
                range: 1...100, defaultValue: 30, format: .integer, onCommit: model.commit)
            HStack {
                Text("\(model.settings.healing.count) spot\(model.settings.healing.count == 1 ? "" : "s")")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button("Delete Selected", role: .destructive) { model.deleteSelectedHeal() }
                    .disabled(model.selectedHealID == nil)
                Button("Clear All") { model.clearHealing() }
                    .disabled(model.settings.healing.isEmpty)
            }
            .font(.footnote)
            Spacer(minLength: 0)
        }
    }
}

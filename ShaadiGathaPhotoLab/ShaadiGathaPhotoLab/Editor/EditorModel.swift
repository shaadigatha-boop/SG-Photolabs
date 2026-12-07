import SwiftUI
import CoreImage
import Observation

enum EditorTool: String, CaseIterable, Identifiable {
    case presets, crop, edit, curve, mixer, grading, looks, masking, healing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .presets: return "Presets"
        case .crop: return "Crop"
        case .edit: return "Edit"
        case .curve: return "Curve"
        case .mixer: return "Mixer"
        case .grading: return "Grading"
        case .looks: return "Looks"
        case .masking: return "Masking"
        case .healing: return "Healing"
        }
    }

    var icon: String {
        switch self {
        case .presets: return "camera.filters"
        case .crop: return "crop.rotate"
        case .edit: return "slider.horizontal.3"
        case .curve: return "chart.xyaxis.line"
        case .mixer: return "paintpalette"
        case .grading: return "circle.lefthalf.filled"
        case .looks: return "film"
        case .masking: return "circle.dashed.inset.filled"
        case .healing: return "bandage"
        }
    }
}

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free"
    case original = "Original"
    case square = "1:1"
    case r4x5 = "4:5"
    case r5x7 = "5:7"
    case r2x3 = "2:3"
    case r9x16 = "9:16"

    var id: String { rawValue }

    /// Width / height in its portrait form; nil for free.
    func ratio(imageSize: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return imageSize.height > 0 ? min(imageSize.width, imageSize.height) / max(imageSize.width, imageSize.height) : 1
        case .square: return 1
        case .r4x5: return 4.0 / 5.0
        case .r5x7: return 5.0 / 7.0
        case .r2x3: return 2.0 / 3.0
        case .r9x16: return 9.0 / 16.0
        }
    }
}

@MainActor
@Observable
final class EditorModel {
    let photoID: UUID
    let originalURL: URL
    let isRAW: Bool
    let library: LibraryStore
    /// Other photos that receive every change made here (Sync from the library).
    let syncIDs: Set<UUID>
    private(set) var snapshots: [Snapshot]

    var settings: EditSettings {
        didSet { if settings != oldValue { requestRender() } }
    }

    // History: a linear list of committed states; undo/redo move the index.
    private(set) var history: [HistoryEntry]
    private(set) var historyIndex = 0
    var committed: EditSettings { history[historyIndex].settings }
    @ObservationIgnored private var pendingLabel: String?

    var tool: EditorTool = .edit {
        didSet {
            guard tool != oldValue else { return }
            pendingObjectSelection = false
            brushActive = false
            if tool != .healing { pendingHealStrokes = [] }
            if tool != .mixer { pickingPointColor = false }
            if tool != .edit { pickingWhiteBalance = false }
            requestRender()
        }
    }

    var preview: UIImage?
    var originalPreview: UIImage?
    /// The photo with only crop/geometry applied, for before/after comparison.
    var beforePreview: UIImage?
    var showingOriginal = false
    var isLoading = true
    var statusMessage: String?

    // View options
    var showSplit = false
    var showHistogram = UserDefaults.standard.bool(forKey: "editor.showHistogram") {
        didSet {
            UserDefaults.standard.set(showHistogram, forKey: "editor.showHistogram")
            requestRender()
        }
    }
    var showClipping = false { didSet { requestRender() } }
    var histogram: Histogram?

    // Presets
    private(set) var activePreset: Preset?
    var presetAmount: Double = 100
    @ObservationIgnored private var presetBase: EditSettings?
    @ObservationIgnored private var keepPresetOnCommit = false

    // White balance eyedropper
    var pickingWhiteBalance = false { didSet { if pickingWhiteBalance != oldValue { requestRender() } } }

    // Masking
    var selectedMaskID: UUID? {
        didSet {
            guard selectedMaskID != oldValue else { return }
            selectedComponentID = nil
            brushActive = false
            requestRender()
        }
    }
    /// An added/subtracted shape of the selected mask whose handles are shown; nil = the main shape.
    var selectedComponentID: UUID?
    var showMaskOverlay = true { didSet { requestRender() } }
    var pendingObjectSelection = false
    @ObservationIgnored private var pendingComponentMode: MaskCombine?
    var isAnalyzing = false

    // Brush (masking)
    var brushActive = false
    var brushErase = false
    var brushSize: Double = 30              // 1...100 slider value
    var brushFeather: Double = 50           // 0...100

    // Healing
    var healMode: HealMode = .heal {
        didSet {
            if healMode != oldValue {
                selectedHealID = nil
                pendingHealStrokes = []
            }
        }
    }
    var healBrushSize: Double = 30          // 1...100 slider value
    var selectedHealID: UUID?
    var pendingHealStrokes: [[CGPoint]] = []
    var isFindingHorizon = false

    // Point color
    var pickingPointColor = false { didSet { if pickingPointColor != oldValue { requestRender() } } }
    var selectedPointColorID: UUID?

    // Crop
    var cropAspect: CropAspect = .free
    var cropLandscape = false

    @ObservationIgnored private(set) var proxy: CIImage?
    @ObservationIgnored private(set) var tinyProxy: CIImage?
    @ObservationIgnored private var sampler: PixelSampler?
    @ObservationIgnored private var rendering = false
    @ObservationIgnored private var renderPending = false
    @ObservationIgnored private var beforeKey: BeforeKey?

    private struct BeforeKey: Equatable {
        let crop: CropSettings
        let border: BorderSettings
        let mode: GeometryMode
    }

    init(item: PhotoItem, library: LibraryStore, syncIDs: Set<UUID> = []) {
        self.syncIDs = syncIDs.subtracting([item.id])
        snapshots = item.snapshots
        photoID = item.id
        originalURL = library.originalURL(for: item)
        isRAW = item.isRAW
        settings = item.settings
        history = [HistoryEntry(label: item.isEdited ? "Opened" : "Original", settings: item.settings)]
        self.library = library
    }

    // MARK: Loading & rendering

    func load() async {
        let url = originalURL, raw = isRAW, id = photoID
        let loaded = await Task.detached(priority: .userInitiated) { () -> (CIImage, CGImage, CIImage)? in
            guard let proxy = ImageLoader.loadProxy(url: url, isRAW: raw),
                  let cg = RenderEngine.shared.makeCGImage(proxy, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            else { return nil }
            MaskService.shared.register(photoID: id, cgImage: cg)
            // Small copy for preset thumbnails.
            let longSide = max(proxy.extent.width, proxy.extent.height)
            let scale = min(1, 220 / longSide)
            let small = ImageLoader.normalized(proxy.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
            let tiny = RenderEngine.shared.makeCGImage(small).map { CIImage(cgImage: $0) } ?? small
            return (proxy, cg, tiny)
        }.value

        guard let loaded else {
            statusMessage = "This photo couldn't be opened."
            isLoading = false
            return
        }
        let (proxyImage, cg, tiny) = loaded
        proxy = proxyImage
        tinyProxy = tiny
        sampler = PixelSampler(cgImage: cg)
        originalPreview = UIImage(cgImage: cg)
        isLoading = false
        requestRender()
    }

    var isPickingInImage: Bool {
        pickingWhiteBalance || (tool == .mixer && pickingPointColor)
    }

    var geometryMode: GeometryMode {
        if isPickingInImage { return .none }
        switch tool {
        case .crop: return .uncropped
        case .healing, .masking: return .none
        default: return .full
        }
    }

    /// Renders the preview off the main thread; if settings change mid-render, renders once more.
    func requestRender() {
        guard let input = proxy else { return }
        if rendering {
            renderPending = true
            return
        }
        rendering = true
        renderPending = false

        let current = settings
        let mode = geometryMode
        let overlayLayer: MaskLayer? = (tool == .masking && showMaskOverlay) ? selectedMask : nil
        let masks = MaskService.shared.provider(photoID: photoID, url: originalURL, isRAW: isRAW)
        let wantHistogram = showHistogram || tool == .curve
        let wantClipping = showClipping
        let key = BeforeKey(crop: current.crop, border: current.border, mode: mode)
        let needBefore = key != beforeKey

        Task.detached(priority: .userInitiated) { [weak self] in
            let engine = RenderEngine.shared
            let output = engine.process(input, settings: current, masks: masks, geometry: mode)
            let clean = engine.makeCGImage(output)

            var display = clean
            var histogram: Histogram?
            if let clean {
                if wantHistogram { histogram = Histogram.compute(from: clean) }
                if overlayLayer != nil || wantClipping {
                    var image = CIImage(cgImage: clean)
                    if let overlayLayer, let mask = engine.maskImage(for: overlayLayer, extent: image.extent, provider: masks) {
                        image = engine.overlay(image, mask: mask)
                    }
                    if wantClipping { image = engine.clippingOverlay(image) }
                    display = engine.makeCGImage(image) ?? clean
                }
            }

            var before: CGImage?
            if needBefore {
                let beforeImage = engine.process(input, settings: EditSettings(crop: current.crop, border: current.border), masks: nil, geometry: mode)
                before = engine.makeCGImage(beforeImage)
            }

            await MainActor.run {
                guard let self else { return }
                if let display { self.preview = UIImage(cgImage: display) }
                if wantHistogram { self.histogram = histogram }
                if let before {
                    self.beforePreview = UIImage(cgImage: before)
                    self.beforeKey = key
                }
                self.rendering = false
                if self.renderPending { self.requestRender() }
            }
        }
    }

    // MARK: History

    var canUndo: Bool { historyIndex > 0 || settings != committed }
    var canRedo: Bool { historyIndex < history.count - 1 }

    /// Call when a gesture ends: records a history step and saves to the library.
    func commit() {
        guard settings != committed else {
            pendingLabel = nil
            return
        }
        let previous = committed
        let label = pendingLabel ?? ChangeDescriber.describe(from: previous, to: settings)
        pendingLabel = nil
        if historyIndex < history.count - 1 {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(HistoryEntry(label: label, settings: settings))
        if history.count > 120 { history.removeFirst() }
        historyIndex = history.count - 1
        if !keepPresetOnCommit {
            activePreset = nil
            presetBase = nil
        }
        library.updateSettings(settings, for: photoID)
        syncChange(from: previous, to: settings)
    }

    /// Sends what changed (whole groups, except healing spots) to the photos being synced.
    private func syncChange(from old: EditSettings, to new: EditSettings) {
        guard !syncIDs.isEmpty else { return }
        var groups = new.changedGroups(from: old)
        groups.remove(.healing)
        guard !groups.isEmpty else { return }
        library.apply(to: syncIDs) { $0.applying(new, groups: groups) }
    }

    func apply(_ newSettings: EditSettings, label: String? = nil) {
        settings = newSettings
        pendingLabel = label
        commit()
    }

    func undo() {
        commit()
        guard historyIndex > 0 else { return }
        jump(to: historyIndex - 1)
    }

    func redo() {
        guard historyIndex < history.count - 1 else { return }
        jump(to: historyIndex + 1)
    }

    func jump(to index: Int) {
        guard history.indices.contains(index) else { return }
        let previous = settings
        historyIndex = index
        activePreset = nil
        presetBase = nil
        settings = history[index].settings
        library.updateSettings(settings, for: photoID)
        syncChange(from: previous, to: settings)
    }

    // MARK: Snapshots

    func saveSnapshot(named name: String) {
        commit()
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let snapshot = Snapshot(name: trimmed.isEmpty ? "Snapshot \(snapshots.count + 1)" : trimmed, settings: settings)
        snapshots.insert(snapshot, at: 0)
        library.updateSnapshots(snapshots, for: photoID)
        statusMessage = "Snapshot saved."
    }

    func applySnapshot(_ snapshot: Snapshot) {
        commit()
        apply(snapshot.settings, label: "Snapshot: \(snapshot.name)")
    }

    func deleteSnapshot(_ id: UUID) {
        snapshots.removeAll { $0.id == id }
        library.updateSnapshots(snapshots, for: photoID)
    }

    // MARK: Looks

    func setLUT(_ lut: LUTItem?) {
        if let lut {
            settings.look = LookSettings(lutID: lut.id, lutName: lut.name, lutAmount: 100)
        } else {
            settings.look = LookSettings()
        }
        commit()
    }

    /// Small preview of these settings on the photo, for LUT tiles.
    func renderThumbnail(_ thumbnailSettings: EditSettings) async -> UIImage? {
        guard let tiny = tinyProxy else { return nil }
        return await Task.detached(priority: .utility) {
            let output = RenderEngine.shared.process(tiny, settings: thumbnailSettings, masks: nil, geometry: .none)
            return RenderEngine.shared.makeCGImage(output).map { UIImage(cgImage: $0) }
        }.value
    }

    func close() {
        commit()
        let id = photoID
        let library = library
        Task { await library.refreshThumbnail(for: id) }
    }

    // MARK: Auto & white balance

    func autoTone() {
        guard let sampler else { return }
        let suggestion = AutoTone.suggest(from: sampler)
        var next = settings
        next.light = suggestion.light
        next.color.vibrance = suggestion.vibrance
        apply(next, label: "Auto")
    }

    /// Solves for the temperature/tint that make the tapped spot neutral gray.
    func sampleWhiteBalance(at point: CGPoint) {
        guard let sampler else { return }
        let c = sampler.averageColor(at: point, radius: 4)
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = linear(c.x), g = linear(c.y), b = linear(c.z)
        guard min(r, g, b) > 0.003, max(r, g, b) < 0.97 else {
            statusMessage = "Pick a gray or white area that isn't too dark or blown out."
            return
        }
        // Matches RenderEngine.color: red = 1 + 0.18t + 0.05g, green = 1 - 0.12g, blue = 1 - 0.22t + 0.05g
        let a11 = 0.18 * r, a12 = 0.05 * r + 0.12 * g, b1 = g - r
        let a21 = -0.22 * b, a22 = 0.05 * b + 0.12 * g, b2 = g - b
        let det = a11 * a22 - a12 * a21
        guard abs(det) > 1e-9 else { return }
        let t = (b1 * a22 - a12 * b2) / det
        let tint = (a11 * b2 - b1 * a21) / det
        var next = settings
        next.color.temperature = min(max((t * 100).rounded(), -100), 100)
        next.color.tint = min(max((tint * 100).rounded(), -100), 100)
        pickingWhiteBalance = false
        apply(next, label: "White Balance")
    }

    // MARK: Copy / paste / presets

    func copyFromPrevious() {
        guard let previous = library.mostRecentlyEdited(excluding: photoID) else {
            statusMessage = "No other edited photo yet."
            return
        }
        apply(settings.applying(previous.settings, groups: EditGroup.defaultCopy), label: "Previous Edits")
        statusMessage = "Applied edits from the previous photo."
    }

    func pasteEdits() {
        guard let clipboard = library.clipboard else { return }
        apply(settings.applying(clipboard.settings, groups: clipboard.groups), label: "Paste Edits")
        statusMessage = "Edits pasted."
    }

    func applyPreset(_ preset: Preset) {
        commit()
        let base = settings
        apply(base.applying(preset.settings, groups: preset.groups), label: "Preset: \(preset.name)")
        presetBase = base
        activePreset = preset
        presetAmount = 100
    }

    /// Live while the Amount slider moves.
    func setPresetAmount(_ amount: Double) {
        presetAmount = amount
        guard let preset = activePreset, let base = presetBase else { return }
        let target = base.applying(preset.settings, groups: preset.groups)
        settings = EditSettings.blend(base: base, target: target, amount: amount / 100)
    }

    func commitPresetAmount() {
        guard let preset = activePreset else { return }
        keepPresetOnCommit = true
        pendingLabel = "\(preset.name) \(Int(presetAmount.rounded()))%"
        commit()
        keepPresetOnCommit = false
    }

    func resetAll() {
        apply(EditSettings(), label: "Reset All")
        selectedMaskID = nil
        selectedHealID = nil
        selectedPointColorID = nil
        cropAspect = .free
    }

    func renderPresetThumbnail(_ preset: Preset) async -> UIImage? {
        guard let tiny = tinyProxy else { return nil }
        let s = settings.applying(preset.settings, groups: preset.groups)
        return await Task.detached(priority: .utility) {
            let output = RenderEngine.shared.process(tiny, settings: s, masks: nil, geometry: .none)
            return RenderEngine.shared.makeCGImage(output).map { UIImage(cgImage: $0) }
        }.value
    }

    // MARK: Masks

    var selectedMask: MaskLayer? { settings.masks.first { $0.id == selectedMaskID } }

    func maskBinding<T>(_ keyPath: WritableKeyPath<MaskLayer, T>, default fallback: T) -> Binding<T> {
        Binding(
            get: { self.selectedMask?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard let index = self.settings.masks.firstIndex(where: { $0.id == self.selectedMaskID }) else { return }
                self.settings.masks[index][keyPath: keyPath] = newValue
            }
        )
    }

    private var selectedMaskIndex: Int? { settings.masks.firstIndex { $0.id == selectedMaskID } }

    /// The shape whose handles are on screen: the selected added/subtracted part, or the main shape.
    var editableMaskKind: MaskKind? {
        guard let mask = selectedMask else { return nil }
        if let componentID = selectedComponentID, let component = mask.components.first(where: { $0.id == componentID }) {
            return component.kind
        }
        return mask.kind
    }

    var editableRadialFeather: Double? {
        if case let .radial(_, _, feather)? = editableMaskKind { return feather }
        return nil
    }

    func updateSelectedMaskKind(_ kind: MaskKind) {
        guard let index = selectedMaskIndex else { return }
        if let componentID = selectedComponentID,
           let c = settings.masks[index].components.firstIndex(where: { $0.id == componentID }) {
            settings.masks[index].components[c].kind = kind
        } else {
            settings.masks[index].kind = kind
        }
    }

    func setSelectedRadialFeather(_ feather: Double) {
        guard case let .radial(center, radius, _)? = editableMaskKind else { return }
        updateSelectedMaskKind(.radial(center: center, radius: radius, feather: feather))
    }

    static let defaultRadial = MaskKind.radial(center: CGPoint(x: 0.5, y: 0.5), radius: 0.3, feather: 60)
    static let defaultLinear = MaskKind.linear(start: CGPoint(x: 0.5, y: 0.0), end: CGPoint(x: 0.5, y: 0.45))

    func addAIMask(_ kind: MaskKind, name: String, inverted: Bool = false) {
        detect(kind) { [weak self] in
            guard let self else { return }
            var layer = MaskLayer(name: name, kind: kind)
            layer.inverted = inverted
            self.settings.masks.append(layer)
            self.selectedMaskID = layer.id
            self.commit()
        }
    }

    /// Runs subject or sky detection off the main thread, then calls `action` if something was found.
    private func detect(_ kind: MaskKind, then action: @escaping () -> Void) {
        pendingObjectSelection = false
        isAnalyzing = true
        let id = photoID, url = originalURL, raw = isRAW
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                MaskService.shared.analyzer(photoID: id, url: url, isRAW: raw)?.mask(for: kind) != nil
            }.value
            isAnalyzing = false
            guard found else {
                switch kind {
                case .subject: statusMessage = "No subject was detected in this photo."
                case .sky: statusMessage = "No sky was found in this photo."
                case .skin: statusMessage = "No skin was detected in this photo."
                default: statusMessage = "Nothing selectable there. Try tapping the middle of the object."
                }
                return
            }
            action()
        }
    }

    /// Starts "tap an object". With `mode`, the object is added to / subtracted from the selected mask.
    func beginObjectSelection(mode: MaskCombine? = nil) {
        brushActive = false
        pendingComponentMode = mode
        pendingObjectSelection = true
        statusMessage = "Tap an object in the photo."
    }

    func cancelObjectSelection() {
        pendingObjectSelection = false
        pendingComponentMode = nil
    }

    func addObjectMask(at point: CGPoint) {
        if let mode = pendingComponentMode {
            pendingComponentMode = nil
            addComponent(.object(point: point), mode: mode)
            return
        }
        let count = settings.masks.filter { if case .object = $0.kind { return true } else { return false } }.count
        addAIMask(.object(point: point), name: "Object \(count + 1)")
    }

    func addRadialMask() {
        addShapeMask(MaskLayer(name: "Radial", kind: Self.defaultRadial))
    }

    func addLinearMask() {
        addShapeMask(MaskLayer(name: "Linear", kind: Self.defaultLinear))
    }

    func addBrushMask() {
        addShapeMask(MaskLayer(name: "Brush", kind: .brush))
        brushErase = false
        brushActive = true
    }

    private func addShapeMask(_ layer: MaskLayer) {
        pendingObjectSelection = false
        settings.masks.append(layer)
        selectedMaskID = layer.id
        commit()
    }

    // MARK: Add / subtract

    /// Adds a shape to, or cuts it out of, the selected mask.
    func addComponent(_ kind: MaskKind, mode: MaskCombine) {
        guard let maskID = selectedMaskID else { return }
        let append = { [weak self] in
            guard let self, let index = self.settings.masks.firstIndex(where: { $0.id == maskID }) else { return }
            let component = MaskComponent(kind: kind, mode: mode)
            self.settings.masks[index].components.append(component)
            self.selectedComponentID = component.id
            self.commit()
        }
        brushActive = false
        if kind.usesSubjectDetection {
            detect(kind, then: append)
        } else {
            append()
        }
    }

    func deleteSelectedComponent() {
        guard let index = selectedMaskIndex, let componentID = selectedComponentID else { return }
        settings.masks[index].components.removeAll { $0.id == componentID }
        selectedComponentID = nil
        commit()
    }

    // MARK: Brush

    /// Brush radius relative to the image width.
    var brushRadius: Double { 0.004 + brushSize / 100 * 0.1 }

    func startBrushing(erase: Bool) {
        pendingObjectSelection = false
        selectedComponentID = nil
        brushErase = erase
        brushActive = true
    }

    /// Called while the finger moves. `newStroke` is true for the first point of a drag.
    func paintBrush(at point: CGPoint, newStroke: Bool) {
        guard let index = selectedMaskIndex else { return }
        if newStroke {
            let stroke = BrushStroke(points: [point], radius: brushRadius, feather: brushFeather, erase: brushErase)
            settings.masks[index].strokes.append(stroke)
            return
        }
        guard let last = settings.masks[index].strokes.indices.last,
              let previous = settings.masks[index].strokes[last].points.last else { return }
        // Skip points too close to the previous one to keep strokes small.
        let step = CGFloat(brushRadius) * 0.3
        guard hypot(point.x - previous.x, point.y - previous.y) >= step else { return }
        settings.masks[index].strokes[last].points.append(point)
    }

    func clearBrushStrokes() {
        guard let index = selectedMaskIndex, !settings.masks[index].strokes.isEmpty else { return }
        settings.masks[index].strokes.removeAll()
        commit()
    }

    func deleteSelectedMask() {
        settings.masks.removeAll { $0.id == selectedMaskID }
        selectedMaskID = settings.masks.last?.id
        commit()
    }

    // MARK: Healing

    var healRadius: Double { 0.004 + healBrushSize / 100 * 0.08 }

    /// Heal or Clone: a round spot at `point`.
    func addHealSpot(at point: CGPoint) {
        guard let sampler else { return }
        let radius = healRadius
        let offset = HealingSourceFinder.findOffset(center: point, radius: radius, sampler: sampler)
        let spot = HealSpot(center: point, radius: radius, sourceOffset: offset,
                            mode: healMode == .clone ? .clone : .heal)
        settings.healing.append(spot)
        selectedHealID = spot.id
        commit()
    }

    /// Remove: the painted area is replaced with a matched patch from nearby.
    func addRemoveSpot(path: [CGPoint]) {
        applyRemoveStrokes([path])
    }

    func applyPendingHeal() {
        let strokes = pendingHealStrokes.filter { !$0.isEmpty }
        guard !strokes.isEmpty else { return }
        pendingHealStrokes = []
        applyRemoveStrokes(strokes)
    }

    func clearPendingHeal() {
        pendingHealStrokes = []
    }

    private func applyRemoveStrokes(_ strokes: [[CGPoint]]) {
        guard let sampler, let first = strokes.first, !first.isEmpty else { return }
        let allPoints = strokes.flatMap { $0 }
        let radius = healRadius
        let count = CGFloat(allPoints.count)
        let center = CGPoint(x: allPoints.reduce(0) { $0 + $1.x } / count,
                             y: allPoints.reduce(0) { $0 + $1.y } / count)
        // Size of the painted area in image-width units, so the copied patch doesn't overlap it.
        let aspect = CGFloat(sampler.height) / CGFloat(max(sampler.width, 1))
        let farthest = allPoints.map { hypot($0.x - center.x, ($0.y - center.y) * aspect) }.max() ?? 0
        let regionRadius = Double(farthest) + radius
        let offset = HealingSourceFinder.findOffset(center: center, radius: regionRadius, sampler: sampler)
        let spot = HealSpot(center: center, radius: radius, sourceOffset: offset,
                            mode: .remove, path: first, extraPaths: Array(strokes.dropFirst()))
        settings.healing.append(spot)
        selectedHealID = spot.id
        commit()
    }

    func setHealBrushSize(_ value: Double) {
        healBrushSize = value
        if let index = settings.healing.firstIndex(where: { $0.id == selectedHealID }) {
            settings.healing[index].radius = healRadius
        }
    }

    func moveHealSource(id: UUID, to offset: CGPoint) {
        guard let index = settings.healing.firstIndex(where: { $0.id == id }) else { return }
        settings.healing[index].sourceOffset = offset
    }

    func deleteSelectedHeal() {
        settings.healing.removeAll { $0.id == selectedHealID }
        selectedHealID = nil
        commit()
    }

    func clearHealing() {
        settings.healing.removeAll()
        selectedHealID = nil
        commit()
    }

    // MARK: Point color

    var selectedPointColor: PointColor? { settings.pointColors.first { $0.id == selectedPointColorID } }

    func pointColorBinding(_ keyPath: WritableKeyPath<PointColor, Double>, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { self.selectedPointColor?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard let index = self.settings.pointColors.firstIndex(where: { $0.id == self.selectedPointColorID }) else { return }
                self.settings.pointColors[index][keyPath: keyPath] = newValue
            }
        )
    }

    func samplePointColor(at point: CGPoint) {
        guard let sampler else { return }
        let hsl = ColorLUT.rgbToHSL(sampler.averageColor(at: point))
        guard hsl.s > 0.06 else {
            statusMessage = "That spot is almost gray. Pick a more colorful area."
            return
        }
        let color = PointColor(hue: hsl.h, saturation: hsl.s)
        settings.pointColors.append(color)
        selectedPointColorID = color.id
        pickingPointColor = false
        commit()
    }

    func deleteSelectedPointColor() {
        settings.pointColors.removeAll { $0.id == selectedPointColorID }
        selectedPointColorID = settings.pointColors.last?.id
        commit()
    }

    // MARK: Crop

    /// Pixel size of the image after quarter turns (what the crop tool shows).
    var geometrySize: CGSize {
        guard let extent = proxy?.extent else { return CGSize(width: 1, height: 1) }
        return settings.crop.quarterTurns % 2 == 0 ? extent.size : CGSize(width: extent.height, height: extent.width)
    }

    /// Locked crop ratio in normalized units (width / height of the 0...1 rect), or nil when free.
    var normalizedCropRatio: CGFloat? {
        let size = geometrySize
        guard var pixelRatio = cropAspect.ratio(imageSize: size), size.width > 0, size.height > 0 else { return nil }
        if cropLandscape { pixelRatio = 1 / pixelRatio }
        return pixelRatio * size.height / size.width
    }

    func setCropAspect(_ aspect: CropAspect) {
        cropAspect = aspect
        let size = geometrySize
        cropLandscape = size.width > size.height
        fitCropToAspect()
        commit()
    }

    func toggleCropOrientation() {
        cropLandscape.toggle()
        fitCropToAspect()
        commit()
    }

    private func fitCropToAspect() {
        guard let ratio = normalizedCropRatio else { return }
        let r = settings.crop.rect
        var width = r.width, height = r.height
        if width / height > ratio { width = height * ratio } else { height = width / ratio }
        if width > 1 { width = 1; height = 1 / ratio }
        if height > 1 { height = 1; width = ratio }
        let x = min(max(r.midX - width / 2, 0), 1 - width)
        let y = min(max(r.midY - height / 2, 0), 1 - height)
        settings.crop.rect = CGRect(x: x, y: y, width: width, height: height)
    }

    func rotateCrop() {
        settings.crop.quarterTurns = (settings.crop.quarterTurns + 1) % 4
        settings.crop.rect = CropSettings.fullRect
        fitCropToAspect()
        commit()
    }

    func flipCrop() {
        settings.crop.flipHorizontal.toggle()
        let r = settings.crop.rect
        settings.crop.rect.origin.x = 1 - r.maxX
        commit()
    }

    func resetCrop() {
        settings.crop = CropSettings()
        cropAspect = .free
        commit()
    }

    func resetPerspective() {
        settings.crop.perspectiveVertical = 0
        settings.crop.perspectiveHorizontal = 0
        commit()
    }

    func resetLens() {
        settings.lens = LensSettings()
        commit()
    }

    /// Finds the horizon with Vision and sets Straighten to level it.
    func autoStraighten() {
        guard let input = proxy, !isFindingHorizon else { return }
        var crop = settings.crop
        crop.straighten = 0
        crop.rect = CropSettings.fullRect
        let geometryOnly = EditSettings(crop: crop, lens: settings.lens)
        isFindingHorizon = true
        Task {
            let angle: Double? = await Task.detached(priority: .userInitiated) { () -> Double? in
                let engine = RenderEngine.shared
                let image = engine.process(input, settings: geometryOnly, masks: nil, geometry: .uncropped)
                guard let cg = engine.makeCGImage(image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
                return GeometryTools.horizonAngle(in: cg)
            }.value
            isFindingHorizon = false
            guard let angle else {
                statusMessage = "Couldn't find a horizon to level."
                return
            }
            // Straighten rotates clockwise for positive values, which cancels a counter-clockwise tilt.
            let level = (min(max(angle, -45), 45) * 10).rounded() / 10
            guard abs(level - settings.crop.straighten) >= 0.1 else {
                statusMessage = "Already level."
                return
            }
            var next = settings
            next.crop.straighten = level
            apply(next, label: "Auto Straighten")
        }
    }
}

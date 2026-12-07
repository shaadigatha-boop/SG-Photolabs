import Foundation
import CoreGraphics

// All edits are stored as plain values and re-applied to the untouched original
// whenever an image is rendered (non-destructive editing).
//
// Coordinate convention for anything positional (healing spots, masks, point samples):
// normalized 0...1 in the *oriented original image*, origin at the top-left.

// MARK: - Basic panel

struct LightSettings: Codable, Equatable {
    var exposure: Double = 0      // EV, -5...5
    var contrast: Double = 0      // -100...100
    var highlights: Double = 0
    var shadows: Double = 0
    var whites: Double = 0
    var blacks: Double = 0
}

struct ColorSettings: Codable, Equatable {
    var temperature: Double = 0   // -100 (cool) ... 100 (warm)
    var tint: Double = 0          // -100 (green) ... 100 (magenta)
    var vibrance: Double = 0
    var saturation: Double = 0
}

struct EffectsSettings: Codable, Equatable {
    var texture: Double = 0
    var clarity: Double = 0
    var dehaze: Double = 0
    var vignette: Double = 0      // negative darkens the corners
    var grain: Double = 0         // 0...100
}

struct DetailSettings: Codable, Equatable {
    var sharpening: Double = 0    // 0...100
    var noiseReduction: Double = 0
}

// MARK: - Color mixer

struct HSLAdjust: Codable, Equatable {
    var hue: Double = 0           // -100...100
    var saturation: Double = 0
    var luminance: Double = 0
}

enum MixerBand: Int, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    var id: Int { rawValue }

    var name: String {
        ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"][rawValue]
    }

    /// Center of the band on the hue circle, in degrees.
    var centerHue: Double {
        [0, 30, 60, 120, 180, 225, 270, 315][rawValue]
    }
}

struct ColorMixer: Codable, Equatable {
    var bands: [HSLAdjust] = Array(repeating: HSLAdjust(), count: MixerBand.allCases.count)

    subscript(band: MixerBand) -> HSLAdjust {
        get { bands[band.rawValue] }
        set { bands[band.rawValue] = newValue }
    }

    var isIdentity: Bool { bands.allSatisfy { $0 == HSLAdjust() } }
}

/// A color picked from the photo with the eyedropper, then shifted.
struct PointColor: Codable, Equatable, Identifiable {
    var id = UUID()
    var hue: Double               // 0...360, sampled
    var saturation: Double        // 0...1, sampled
    var range: Double = 50        // 0...100, how wide a selection around the sample
    var hueShift: Double = 0      // -100...100
    var saturationShift: Double = 0
    var luminanceShift: Double = 0

    var isIdentity: Bool { hueShift == 0 && saturationShift == 0 && luminanceShift == 0 }
}

// MARK: - Color grading

struct GradeWheel: Codable, Equatable {
    var hue: Double = 0           // 0...360
    var saturation: Double = 0    // 0...100
    var luminance: Double = 0     // -100...100

    var isIdentity: Bool { saturation == 0 && luminance == 0 }
}

enum GradeRange: String, CaseIterable, Identifiable {
    case shadows, midtones, highlights, global
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ColorGrading: Codable, Equatable {
    var shadows = GradeWheel()
    var midtones = GradeWheel()
    var highlights = GradeWheel()
    var global = GradeWheel()
    var blending: Double = 50     // 0...100
    var balance: Double = 0       // -100...100

    subscript(range: GradeRange) -> GradeWheel {
        get {
            switch range {
            case .shadows: return shadows
            case .midtones: return midtones
            case .highlights: return highlights
            case .global: return global
            }
        }
        set {
            switch range {
            case .shadows: shadows = newValue
            case .midtones: midtones = newValue
            case .highlights: highlights = newValue
            case .global: global = newValue
            }
        }
    }

    var isIdentity: Bool {
        shadows.isIdentity && midtones.isIdentity && highlights.isIdentity && global.isIdentity
    }
}

// MARK: - Tone curve

enum CurveChannel: String, CaseIterable, Identifiable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue"
    var id: String { rawValue }
}

/// Point curves in display (gamma) space. Points are 0...1, x = input, y = output.
struct ToneCurve: Codable, Equatable {
    static let identity: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]

    var rgb: [CGPoint] = ToneCurve.identity
    var red: [CGPoint] = ToneCurve.identity
    var green: [CGPoint] = ToneCurve.identity
    var blue: [CGPoint] = ToneCurve.identity

    subscript(channel: CurveChannel) -> [CGPoint] {
        get {
            switch channel {
            case .rgb: return rgb
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        set {
            switch channel {
            case .rgb: rgb = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    static func isIdentity(_ points: [CGPoint]) -> Bool {
        points.allSatisfy { abs($0.x - $0.y) < 0.0001 }
    }

    var isIdentity: Bool {
        Self.isIdentity(rgb) && Self.isIdentity(red) && Self.isIdentity(green) && Self.isIdentity(blue)
    }
}

// MARK: - Crop & geometry

struct CropSettings: Codable, Equatable {
    /// Normalized crop rectangle (top-left origin) in the image *after* quarter turns, flip and straighten.
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var straighten: Double = 0    // degrees, -45...45
    var quarterTurns: Int = 0     // 0...3
    var flipHorizontal = false
    /// Keystone correction, -100...100. Positive vertical narrows the bottom (fixes buildings leaning back);
    /// positive horizontal narrows the right side.
    var perspectiveVertical: Double = 0
    var perspectiveHorizontal: Double = 0

    static let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    var hasPerspective: Bool { perspectiveVertical != 0 || perspectiveHorizontal != 0 }
}

// MARK: - Lens corrections

struct LensSettings: Codable, Equatable {
    /// Positive removes barrel (bulging) distortion, negative removes pincushion. -100...100
    var distortion: Double = 0
    /// Positive brightens dark corners, negative darkens them. -100...100
    var vignetting: Double = 0
    /// Shifts the red and blue channels to cancel color fringes at the edges. -100...100
    var chromaticAberration: Double = 0

    var isIdentity: Bool { self == LensSettings() }
}

// MARK: - Masking

enum MaskKind: Codable, Equatable {
    /// Every subject Vision finds in the photo.
    case subject
    /// The single object under a tapped point.
    case object(point: CGPoint)
    /// Circular gradient. `radius` is relative to the shorter image side, `feather` is 0...100.
    case radial(center: CGPoint, radius: Double, feather: Double)
    /// Full effect at `start`, fading to none at `end`.
    case linear(start: CGPoint, end: CGPoint)
    /// The sky, found from color, smoothness and connection to the top of the photo.
    case sky
    /// Facial and body skin within detected subjects.
    case skin
    /// Empty to start with; the area comes from the layer's brush strokes.
    case brush

    /// Needs the photo analyzed (subject detection or sky detection) before it can be drawn.
    var usesSubjectDetection: Bool {
        switch self {
        case .subject, .object, .sky, .skin: return true
        default: return false
        }
    }

    var iconName: String {
        switch self {
        case .subject: return "person.crop.rectangle"
        case .object: return "hand.tap"
        case .radial: return "circle.dashed"
        case .linear: return "rectangle.split.1x2"
        case .sky: return "cloud.sun"
        case .skin: return "face.smiling"
        case .brush: return "paintbrush.pointed"
        }
    }

    var title: String {
        switch self {
        case .subject: return "Subject"
        case .object: return "Object"
        case .radial: return "Radial"
        case .linear: return "Linear"
        case .sky: return "Sky"
        case .skin: return "Skin"
        case .brush: return "Brush"
        }
    }
}

/// How an extra shape changes a mask.
enum MaskCombine: String, Codable {
    case add, subtract
}

/// An extra shape added to or subtracted from a mask.
struct MaskComponent: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: MaskKind
    var mode: MaskCombine
}

/// One brush stroke. Points are normalized (top-left origin); radius is relative to the image width.
struct BrushStroke: Codable, Equatable {
    var points: [CGPoint]
    var radius: Double
    var feather: Double = 50      // 0...100
    var erase = false
}

struct LocalAdjustments: Codable, Equatable {
    var exposure: Double = 0      // EV, -4...4
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var temperature: Double = 0
    var tint: Double = 0
    var saturation: Double = 0
    var clarity: Double = 0
    var sharpness: Double = 0

    var isIdentity: Bool { self == LocalAdjustments() }
}

struct MaskLayer: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var kind: MaskKind
    var inverted = false
    var isVisible = true
    var adjustments = LocalAdjustments()
    /// Shapes added to or subtracted from the main one, in order.
    var components: [MaskComponent] = []
    /// Brush strokes painted on top of everything else (add or erase), in order.
    var strokes: [BrushStroke] = []

    enum CodingKeys: String, CodingKey {
        case id, name, kind, inverted, isVisible, adjustments, components, strokes
    }

    var radialFeather: Double? {
        if case let .radial(_, _, feather) = kind { return feather }
        return nil
    }
}

extension MaskLayer {
    /// Reads masks saved by older versions, which had no components or strokes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Mask"
        kind = try c.decode(MaskKind.self, forKey: .kind)
        inverted = try c.decodeIfPresent(Bool.self, forKey: .inverted) ?? false
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        adjustments = try c.decodeIfPresent(LocalAdjustments.self, forKey: .adjustments) ?? LocalAdjustments()
        components = try c.decodeIfPresent([MaskComponent].self, forKey: .components) ?? []
        strokes = try c.decodeIfPresent([BrushStroke].self, forKey: .strokes) ?? []
    }
}

// MARK: - Healing

enum HealMode: String, Codable, CaseIterable, Identifiable {
    /// Copies a nearby patch and matches its color and brightness to the spot.
    case heal
    /// Copies a nearby patch exactly.
    case clone
    /// Paint over something; it is replaced with a matched patch from elsewhere.
    case remove

    var id: String { rawValue }
    var title: String {
        switch self {
        case .heal: return "Heal"
        case .clone: return "Clone"
        case .remove: return "Context Aware"
        }
    }
}

struct HealSpot: Codable, Equatable, Identifiable {
    var id = UUID()
    var center: CGPoint           // normalized, top-left origin
    var radius: Double            // relative to image width (brush radius for Remove)
    var sourceOffset: CGPoint     // normalized offset from center to the patch that is copied
    var mode: HealMode = .heal
    /// The painted area for Remove (normalized points). Empty for round spots.
    var path: [CGPoint] = []
    /// Additional painted strokes in the same selection.
    var extraPaths: [[CGPoint]] = []

    enum CodingKeys: String, CodingKey {
        case id, center, radius, sourceOffset, mode, path, extraPaths
    }
}

extension HealSpot {
    /// Reads spots saved by older versions, which had no mode or path.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        center = try c.decode(CGPoint.self, forKey: .center)
        radius = try c.decode(Double.self, forKey: .radius)
        sourceOffset = try c.decodeIfPresent(CGPoint.self, forKey: .sourceOffset) ?? CGPoint(x: 0.05, y: 0)
        mode = try c.decodeIfPresent(HealMode.self, forKey: .mode) ?? .heal
        path = try c.decodeIfPresent([CGPoint].self, forKey: .path) ?? []
        extraPaths = try c.decodeIfPresent([[CGPoint]].self, forKey: .extraPaths) ?? []
    }
}

// MARK: - Everything together

struct EditSettings: Codable, Equatable {
    var light = LightSettings()
    var color = ColorSettings()
    var effects = EffectsSettings()
    var detail = DetailSettings()
    var curve = ToneCurve()
    var mixer = ColorMixer()
    var pointColors: [PointColor] = []
    var grading = ColorGrading()
    var crop = CropSettings()
    var lens = LensSettings()
    var look = LookSettings()
    var film = FilmSettings()
    var border = BorderSettings()
    var masks: [MaskLayer] = []
    var healing: [HealSpot] = []

    enum CodingKeys: String, CodingKey {
        case light, color, effects, detail, curve, mixer, pointColors, grading, crop, lens, look, film, border, masks, healing
    }

    var isDefault: Bool { self == EditSettings() }

    /// Copies the chosen groups from `other` onto these settings.
    func applying(_ other: EditSettings, groups: Set<EditGroup>) -> EditSettings {
        var result = self
        for group in groups {
            switch group {
            case .light: result.light = other.light
            case .color: result.color = other.color
            case .effects: result.effects = other.effects
            case .detail: result.detail = other.detail
            case .curve: result.curve = other.curve
            case .mixer:
                result.mixer = other.mixer
                result.pointColors = other.pointColors.map { var p = $0; p.id = UUID(); return p }
            case .grading: result.grading = other.grading
            case .crop: result.crop = other.crop
            case .lens: result.lens = other.lens
            case .looks:
                result.look = other.look
                result.film = other.film
            case .border: result.border = other.border
            case .masks: result.masks = other.masks.map { var m = $0; m.id = UUID(); return m }
            case .healing: result.healing = other.healing.map { var h = $0; h.id = UUID(); return h }
            }
        }
        return result
    }
}

/// Groups of settings that can be copied, pasted or saved in a preset.
enum EditGroup: String, CaseIterable, Codable, Identifiable {
    case light, color, effects, detail, curve, mixer, grading, crop, lens, looks, border, masks, healing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Light"
        case .color: return "Color"
        case .effects: return "Effects"
        case .detail: return "Detail"
        case .curve: return "Tone Curve"
        case .mixer: return "Color Mixer"
        case .grading: return "Color Grading"
        case .crop: return "Crop & Geometry"
        case .lens: return "Lens Corrections"
        case .looks: return "LUT & Film"
        case .border: return "Border"
        case .masks: return "Masks"
        case .healing: return "Healing"
        }
    }

    var subtitle: String {
        switch self {
        case .light: return "Exposure, contrast, highlights, shadows, whites, blacks"
        case .color: return "Temperature, tint, vibrance, saturation"
        case .effects: return "Texture, clarity, dehaze, vignette, grain"
        case .detail: return "Sharpening, noise reduction"
        case .curve: return "RGB and red / green / blue point curves"
        case .mixer: return "Hue / saturation / luminance bands and point colors"
        case .grading: return "Shadow, midtone, highlight and global wheels"
        case .crop: return "Crop, straighten, rotate, flip, perspective"
        case .lens: return "Distortion, lens vignetting, color fringing"
        case .looks: return "Imported LUT, fade, halation, bloom, light leak"
        case .border: return "Frame style, width and color"
        case .masks: return "Subject, sky, object, brush and gradient masks"
        case .healing: return "Heal, clone and remove (usually photo-specific)"
        }
    }

    /// What "Previous", copy and paste use unless the user changes it.
    static let defaultCopy: Set<EditGroup> = [.light, .color, .effects, .detail, .curve, .mixer, .grading, .lens, .looks, .border]
}

extension EditSettings {
    /// Missing groups (saved by an older version) get their defaults, so snapshots and presets
    /// keep loading as features are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        light = try c.decodeIfPresent(LightSettings.self, forKey: .light) ?? LightSettings()
        color = try c.decodeIfPresent(ColorSettings.self, forKey: .color) ?? ColorSettings()
        effects = try c.decodeIfPresent(EffectsSettings.self, forKey: .effects) ?? EffectsSettings()
        detail = try c.decodeIfPresent(DetailSettings.self, forKey: .detail) ?? DetailSettings()
        curve = try c.decodeIfPresent(ToneCurve.self, forKey: .curve) ?? ToneCurve()
        mixer = try c.decodeIfPresent(ColorMixer.self, forKey: .mixer) ?? ColorMixer()
        pointColors = try c.decodeIfPresent([PointColor].self, forKey: .pointColors) ?? []
        grading = try c.decodeIfPresent(ColorGrading.self, forKey: .grading) ?? ColorGrading()
        crop = try c.decodeIfPresent(CropSettings.self, forKey: .crop) ?? CropSettings()
        lens = try c.decodeIfPresent(LensSettings.self, forKey: .lens) ?? LensSettings()
        look = try c.decodeIfPresent(LookSettings.self, forKey: .look) ?? LookSettings()
        film = try c.decodeIfPresent(FilmSettings.self, forKey: .film) ?? FilmSettings()
        border = try c.decodeIfPresent(BorderSettings.self, forKey: .border) ?? BorderSettings()
        masks = try c.decodeIfPresent([MaskLayer].self, forKey: .masks) ?? []
        healing = try c.decodeIfPresent([HealSpot].self, forKey: .healing) ?? []
    }

    /// Groups whose values differ between the two settings, for syncing edits to other photos.
    func changedGroups(from old: EditSettings) -> Set<EditGroup> {
        var groups = Set<EditGroup>()
        if light != old.light { groups.insert(.light) }
        if color != old.color { groups.insert(.color) }
        if effects != old.effects { groups.insert(.effects) }
        if detail != old.detail { groups.insert(.detail) }
        if curve != old.curve { groups.insert(.curve) }
        if mixer != old.mixer || pointColors != old.pointColors { groups.insert(.mixer) }
        if grading != old.grading { groups.insert(.grading) }
        if crop != old.crop { groups.insert(.crop) }
        if lens != old.lens { groups.insert(.lens) }
        if look != old.look || film != old.film { groups.insert(.looks) }
        if border != old.border { groups.insert(.border) }
        if masks != old.masks { groups.insert(.masks) }
        if healing != old.healing { groups.insert(.healing) }
        return groups
    }
}

struct EditClipboard {
    var settings: EditSettings
    var groups: Set<EditGroup>
}

import Foundation

struct HistoryEntry: Identifiable {
    let id = UUID()
    let label: String
    let settings: EditSettings
    let date = Date()
}

/// Turns the difference between two edit states into a short history label like "Exposure +0.50".
enum ChangeDescriber {
    private typealias Field<T> = (name: String, path: KeyPath<T, Double>, format: SliderFormat)

    private static let lightFields: [Field<LightSettings>] = [
        ("Exposure", \.exposure, .ev), ("Contrast", \.contrast, .signed), ("Highlights", \.highlights, .signed),
        ("Shadows", \.shadows, .signed), ("Whites", \.whites, .signed), ("Blacks", \.blacks, .signed),
    ]
    private static let colorFields: [Field<ColorSettings>] = [
        ("Temperature", \.temperature, .signed), ("Tint", \.tint, .signed),
        ("Vibrance", \.vibrance, .signed), ("Saturation", \.saturation, .signed),
    ]
    private static let effectsFields: [Field<EffectsSettings>] = [
        ("Texture", \.texture, .signed), ("Clarity", \.clarity, .signed), ("Dehaze", \.dehaze, .signed),
        ("Vignette", \.vignette, .signed), ("Grain", \.grain, .integer),
    ]
    private static let detailFields: [Field<DetailSettings>] = [
        ("Sharpening", \.sharpening, .integer), ("Noise Reduction", \.noiseReduction, .integer),
    ]
    private static let lensFields: [Field<LensSettings>] = [
        ("Distortion", \.distortion, .signed), ("Lens Vignetting", \.vignetting, .signed),
        ("Chromatic Aberration", \.chromaticAberration, .signed),
    ]
    private static let filmFields: [Field<FilmSettings>] = [
        ("Fade", \.fade, .integer), ("Halation", \.halation, .integer), ("Bloom", \.bloom, .integer),
        ("Light Leak", \.lightLeak, .integer), ("Leak Position", \.leakPosition, .integer),
        ("Grain Size", \.grainSize, .integer),
    ]
    private static let cropFields: [Field<CropSettings>] = [
        ("Straighten", \.straighten, .degrees), ("Vertical", \.perspectiveVertical, .signed),
        ("Horizontal", \.perspectiveHorizontal, .signed),
    ]

    static func describe(from old: EditSettings, to new: EditSettings) -> String {
        if new.isDefault && !old.isDefault { return "Reset All" }
        var parts: [String] = []
        if old.light != new.light { parts.append(single(old.light, new.light, lightFields) ?? "Light") }
        if old.color != new.color { parts.append(single(old.color, new.color, colorFields) ?? "Color") }
        if old.effects != new.effects { parts.append(single(old.effects, new.effects, effectsFields) ?? "Effects") }
        if old.detail != new.detail { parts.append(single(old.detail, new.detail, detailFields) ?? "Detail") }
        if old.curve != new.curve { parts.append("Tone Curve") }
        if old.mixer != new.mixer { parts.append("Color Mixer") }
        if old.pointColors != new.pointColors { parts.append("Point Color") }
        if old.grading != new.grading { parts.append("Color Grading") }
        if old.crop != new.crop { parts.append(single(old.crop, new.crop, cropFields) ?? "Crop") }
        if old.lens != new.lens { parts.append(single(old.lens, new.lens, lensFields) ?? "Lens Corrections") }
        if old.look != new.look {
            if new.look.lutID == nil {
                parts.append("Remove LUT")
            } else if old.look.lutID != new.look.lutID {
                parts.append("LUT: \(new.look.lutName)")
            } else {
                parts.append("LUT Amount \(Int(new.look.lutAmount.rounded()))")
            }
        }
        if old.film != new.film { parts.append(single(old.film, new.film, filmFields) ?? "Film") }
        if old.border != new.border {
            parts.append(new.border.style == .none ? "Remove Border" : "Border")
        }
        if old.masks != new.masks {
            if new.masks.count > old.masks.count, let added = new.masks.last {
                parts.append("Add \(added.name) Mask")
            } else if new.masks.count < old.masks.count {
                parts.append("Delete Mask")
            } else {
                parts.append(maskChange(old.masks, new.masks))
            }
        }
        if old.healing != new.healing {
            if new.healing.count > old.healing.count, let added = new.healing.last {
                switch added.mode {
                case .heal: parts.append("Heal Spot")
                case .clone: parts.append("Clone Spot")
                case .remove: parts.append("Remove")
                }
            } else if new.healing.count < old.healing.count {
                parts.append("Remove Heal Spot")
            } else {
                parts.append("Healing")
            }
        }
        guard !parts.isEmpty else { return "Edit" }
        if parts.count <= 2 { return parts.joined(separator: ", ") }
        return parts.prefix(2).joined(separator: ", ") + " +\(parts.count - 2)"
    }

    private static func maskChange(_ old: [MaskLayer], _ new: [MaskLayer]) -> String {
        for (a, b) in zip(old, new) where a != b {
            if b.strokes.count > a.strokes.count, let stroke = b.strokes.last {
                return stroke.erase ? "Brush Erase" : "Brush"
            }
            if b.strokes.count < a.strokes.count { return "Clear Brush" }
            if b.components.count > a.components.count, let added = b.components.last {
                return (added.mode == .add ? "Add " : "Subtract ") + added.kind.title
            }
            if b.components.count < a.components.count { return "Remove Mask Part" }
        }
        return "Mask Adjustment"
    }

    private static func single<T>(_ a: T, _ b: T, _ fields: [Field<T>]) -> String? {
        let changed = fields.filter { a[keyPath: $0.path] != b[keyPath: $0.path] }
        guard changed.count == 1, let field = changed.first else { return nil }
        return "\(field.name) \(field.format.text(b[keyPath: field.path]))"
    }
}

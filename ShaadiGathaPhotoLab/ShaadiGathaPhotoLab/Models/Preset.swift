import Foundation

struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var category: String
    var settings: EditSettings
    var groups: Set<EditGroup>
    var isBuiltIn = false
}

extension Preset {
    private static func make(_ name: String, _ category: String, _ edit: (inout EditSettings) -> Void) -> Preset {
        var settings = EditSettings()
        edit(&settings)
        return Preset(name: name, category: category, settings: settings, groups: EditGroup.defaultCopy, isBuiltIn: true)
    }

    static let builtIns: [Preset] = [
        make("Auto Pop", "Color") { s in
            s.light.contrast = 12; s.light.highlights = -20; s.light.shadows = 20
            s.color.vibrance = 22; s.effects.clarity = 8
        },
        make("Vivid", "Color") { s in
            s.light.contrast = 15; s.color.vibrance = 40; s.color.saturation = 10
        },
        make("Golden Hour", "Color") { s in
            s.color.temperature = 25; s.color.tint = 8; s.color.vibrance = 15
            s.light.highlights = -15
            s.grading.highlights = GradeWheel(hue: 38, saturation: 25, luminance: 0)
            s.grading.midtones = GradeWheel(hue: 30, saturation: 8, luminance: 0)
        },
        make("Teal & Orange", "Cinematic") { s in
            s.light.contrast = 10
            s.grading.shadows = GradeWheel(hue: 190, saturation: 30, luminance: 0)
            s.grading.highlights = GradeWheel(hue: 32, saturation: 25, luminance: 0)
            s.mixer[.orange] = HSLAdjust(hue: 0, saturation: 15, luminance: 5)
            s.mixer[.blue] = HSLAdjust(hue: -30, saturation: 10, luminance: -5)
        },
        make("Moody", "Cinematic") { s in
            s.light.exposure = -0.3; s.light.contrast = 20; s.light.highlights = -40; s.light.shadows = -10
            s.color.saturation = -20; s.effects.vignette = -25
            s.grading.shadows = GradeWheel(hue: 220, saturation: 15, luminance: -5)
        },
        make("Warm Film", "Film") { s in
            s.color.temperature = 18; s.color.tint = 6; s.color.saturation = -8
            s.light.contrast = -8; s.light.blacks = 18
            s.grading.shadows = GradeWheel(hue: 200, saturation: 12, luminance: 0)
            s.grading.highlights = GradeWheel(hue: 40, saturation: 18, luminance: 0)
            s.effects.grain = 20
        },
        make("Cool Matte", "Film") { s in
            s.color.temperature = -14; s.color.saturation = -12
            s.light.contrast = -15; s.light.blacks = 25
            s.grading.shadows = GradeWheel(hue: 210, saturation: 15, luminance: 0)
        },
        make("Faded", "Film") { s in
            s.light.blacks = 30; s.light.contrast = -20; s.color.saturation = -15
            s.grading.global = GradeWheel(hue: 40, saturation: 6, luminance: 0)
        },
        make("Crisp Landscape", "Landscape") { s in
            s.effects.dehaze = 15; s.effects.clarity = 20; s.effects.texture = 15
            s.color.vibrance = 20
            s.mixer[.blue] = HSLAdjust(hue: 0, saturation: 15, luminance: -15)
            s.mixer[.green] = HSLAdjust(hue: 0, saturation: 10, luminance: 0)
        },
        make("Soft Portrait", "Portrait") { s in
            s.effects.texture = -20; s.effects.clarity = -10
            s.light.highlights = -10; s.light.shadows = 15
            s.mixer[.orange] = HSLAdjust(hue: 0, saturation: -5, luminance: 10)
            s.mixer[.red] = HSLAdjust(hue: 0, saturation: -5, luminance: 0)
        },
        make("B&W Classic", "Black & White") { s in
            s.color.saturation = -100; s.light.contrast = 20; s.effects.clarity = 10
        },
        make("B&W Contrast", "Black & White") { s in
            s.color.saturation = -100; s.light.contrast = 45; s.light.whites = 20; s.light.blacks = -25
            s.effects.grain = 25; s.effects.vignette = -20
        },
        make("B&W Soft", "Black & White") { s in
            s.color.saturation = -100; s.light.contrast = -15; s.light.blacks = 20; s.light.highlights = -20
        },
    ]
}

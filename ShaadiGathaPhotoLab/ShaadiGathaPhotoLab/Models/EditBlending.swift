import Foundation
import CoreGraphics

/// Blends between two sets of edits. Used for the preset Amount slider (0...150%).
extension EditSettings {
    static func blend(base: EditSettings, target: EditSettings, amount t: Double) -> EditSettings {
        var out = target

        out.light.exposure = mix(base.light.exposure, target.light.exposure, t, -5, 5)
        out.light.contrast = mix(base.light.contrast, target.light.contrast, t)
        out.light.highlights = mix(base.light.highlights, target.light.highlights, t)
        out.light.shadows = mix(base.light.shadows, target.light.shadows, t)
        out.light.whites = mix(base.light.whites, target.light.whites, t)
        out.light.blacks = mix(base.light.blacks, target.light.blacks, t)

        out.color.temperature = mix(base.color.temperature, target.color.temperature, t)
        out.color.tint = mix(base.color.tint, target.color.tint, t)
        out.color.vibrance = mix(base.color.vibrance, target.color.vibrance, t)
        out.color.saturation = mix(base.color.saturation, target.color.saturation, t)

        out.effects.texture = mix(base.effects.texture, target.effects.texture, t)
        out.effects.clarity = mix(base.effects.clarity, target.effects.clarity, t)
        out.effects.dehaze = mix(base.effects.dehaze, target.effects.dehaze, t)
        out.effects.vignette = mix(base.effects.vignette, target.effects.vignette, t)
        out.effects.grain = mix(base.effects.grain, target.effects.grain, t, 0, 100)

        out.detail.sharpening = mix(base.detail.sharpening, target.detail.sharpening, t, 0, 100)
        out.detail.noiseReduction = mix(base.detail.noiseReduction, target.detail.noiseReduction, t, 0, 100)

        out.lens.distortion = mix(base.lens.distortion, target.lens.distortion, t)
        out.lens.vignetting = mix(base.lens.vignetting, target.lens.vignetting, t)
        out.lens.chromaticAberration = mix(base.lens.chromaticAberration, target.lens.chromaticAberration, t)

        out.film.fade = mix(base.film.fade, target.film.fade, t, 0, 100)
        out.film.halation = mix(base.film.halation, target.film.halation, t, 0, 100)
        out.film.bloom = mix(base.film.bloom, target.film.bloom, t, 0, 100)
        out.film.lightLeak = mix(base.film.lightLeak, target.film.lightLeak, t, 0, 100)
        if target.look.lutID != nil {
            // The preset brings a LUT: fade it in with the amount.
            let from = base.look.lutID == target.look.lutID ? base.look.lutAmount : 0
            out.look.lutAmount = mix(from, target.look.lutAmount, t, 0, 100)
        }

        for i in out.mixer.bands.indices {
            let a = base.mixer.bands[i], b = target.mixer.bands[i]
            out.mixer.bands[i] = HSLAdjust(hue: mix(a.hue, b.hue, t),
                                           saturation: mix(a.saturation, b.saturation, t),
                                           luminance: mix(a.luminance, b.luminance, t))
        }

        for range in GradeRange.allCases {
            out.grading[range] = mixWheel(base.grading[range], target.grading[range], t)
        }
        out.grading.blending = mix(base.grading.blending, target.grading.blending, t, 0, 100)
        out.grading.balance = mix(base.grading.balance, target.grading.balance, t)

        for channel in CurveChannel.allCases {
            out.curve[channel] = mixCurve(base.curve[channel], target.curve[channel], t)
        }
        if t <= 0 { out.pointColors = base.pointColors }
        return out
    }

    private static func mix(_ a: Double, _ b: Double, _ t: Double, _ lo: Double = -100, _ hi: Double = 100) -> Double {
        min(max(a + (b - a) * t, lo), hi)
    }

    private static func mixWheel(_ a: GradeWheel, _ b: GradeWheel, _ t: Double) -> GradeWheel {
        var hue = b.hue
        if b.saturation == 0 {
            hue = a.hue
        } else if a.saturation != 0 {
            var delta = (b.hue - a.hue).truncatingRemainder(dividingBy: 360)
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            hue = (a.hue + delta * min(max(t, 0), 1)).truncatingRemainder(dividingBy: 360)
            if hue < 0 { hue += 360 }
        }
        return GradeWheel(hue: hue,
                          saturation: mix(a.saturation, b.saturation, t, 0, 100),
                          luminance: mix(a.luminance, b.luminance, t))
    }

    private static func mixCurve(_ a: [CGPoint], _ b: [CGPoint], _ t: Double) -> [CGPoint] {
        guard a != b else { return b }
        if ToneCurve.isIdentity(a) {
            // Scale the target curve toward (or past) the straight line.
            return b.map { p in
                CGPoint(x: p.x, y: min(max(p.x + (p.y - p.x) * CGFloat(t), 0), 1))
            }
        }
        return t < 0.5 ? a : b
    }
}

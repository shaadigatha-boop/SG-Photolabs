import Foundation

/// An imported .cube LUT applied as a creative look.
struct LookSettings: Codable, Equatable {
    var lutID: UUID?
    var lutName: String = ""
    var lutAmount: Double = 100       // 0...100

    var isIdentity: Bool { lutID == nil }
}

/// Film-style effects, applied to the final framing.
struct FilmSettings: Codable, Equatable {
    var fade: Double = 0              // 0...100, lifted matte blacks
    var halation: Double = 0          // 0...100, red glow around bright highlights
    var bloom: Double = 0             // 0...100, soft white glow
    var lightLeak: Double = 0         // 0...100
    var leakPosition: Double = 30     // 0...100, top to bottom along the right edge
    var grainSize: Double = 25        // 0...100, used with Effects › Grain

    var isIdentity: Bool {
        fade == 0 && halation == 0 && bloom == 0 && lightLeak == 0
    }
}

enum BorderStyle: String, Codable, CaseIterable, Identifiable {
    case none, even, polaroid, square, portrait

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "None"
        case .even: return "Even"
        case .polaroid: return "Instant"
        case .square: return "1:1"
        case .portrait: return "4:5"
        }
    }
}

/// A frame around the finished photo.
struct BorderSettings: Codable, Equatable {
    var style: BorderStyle = .none
    var width: Double = 5             // % of the photo's shorter side
    var red: Double = 1
    var green: Double = 1
    var blue: Double = 1

    var isIdentity: Bool { style == .none }
}

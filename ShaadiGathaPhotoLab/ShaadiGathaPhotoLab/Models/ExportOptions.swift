import Foundation

enum ExportFormat: String, Codable, CaseIterable, Identifiable {
    case jpeg = "JPEG"
    case heic = "HEIC"
    var id: String { rawValue }
    var fileExtension: String { self == .jpeg ? "jpg" : "heic" }
}

enum ExportSize: String, Codable, CaseIterable, Identifiable {
    case full = "Full size"
    case large = "4096 px"
    case medium = "2048 px"
    case small = "1080 px"
    var id: String { rawValue }
    var maxDimension: CGFloat? {
        switch self {
        case .full: return nil
        case .large: return 4096
        case .medium: return 2048
        case .small: return 1080
        }
    }
}

enum WatermarkPosition: String, Codable, CaseIterable, Identifiable {
    case bottomRight, bottomLeft, bottomCenter, topRight, topLeft, center

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomRight: return "Bottom Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomCenter: return "Bottom Center"
        case .topRight: return "Top Right"
        case .topLeft: return "Top Left"
        case .center: return "Center"
        }
    }
}

struct WatermarkSettings: Codable, Equatable {
    var enabled = false
    var text = "ShaadiGatha"
    /// Uses the logo picked in the export sheet instead of the text.
    var useLogo = false
    var position: WatermarkPosition = .bottomRight
    var size: Double = 4              // % of the photo's shorter side (text height / logo height)
    var opacity: Double = 70          // 0...100
    var darkText = false
}

struct ExportOptions: Codable, Equatable {
    var format: ExportFormat = .jpeg
    var quality: Double = 0.92
    var size: ExportSize = .full
    /// Copies camera details (EXIF, TIFF, IPTC) from the original.
    var keepMetadata = true
    /// Leaves out GPS location even when keeping metadata.
    var removeLocation = false
    var watermark = WatermarkSettings()
}

struct ExportPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var options: ExportOptions
    var isBuiltIn = false

    static let builtIns: [ExportPreset] = [
        ExportPreset(name: "Full Quality", options: ExportOptions(format: .jpeg, quality: 0.95, size: .full), isBuiltIn: true),
        ExportPreset(name: "Instagram", options: ExportOptions(format: .jpeg, quality: 0.85, size: .small, removeLocation: true), isBuiltIn: true),
        ExportPreset(name: "Web 2048", options: ExportOptions(format: .jpeg, quality: 0.85, size: .medium, removeLocation: true), isBuiltIn: true),
        ExportPreset(name: "Client Proof",
                     options: ExportOptions(format: .jpeg, quality: 0.8, size: .medium, keepMetadata: false,
                                            watermark: WatermarkSettings(enabled: true, position: .center, size: 7, opacity: 35)),
                     isBuiltIn: true),
    ]
}

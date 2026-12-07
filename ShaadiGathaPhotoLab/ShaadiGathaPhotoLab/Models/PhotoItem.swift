import Foundation

/// One photo in the in-app library. The original file is never modified.
/// A virtual copy is another item that shares the same original file but has its own edits.
struct PhotoItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var fileName: String
    var isRAW: Bool
    var dateAdded = Date()
    var dateEdited: Date?
    var settings = EditSettings()

    // Organizing
    var rating: Int = 0               // 0...5 stars
    var flag: PhotoFlag = .none
    var albumIDs: [UUID] = []

    /// Named saved versions of the edits.
    var snapshots: [Snapshot] = []

    /// Set on virtual copies: the item this copy was made from.
    var masterID: UUID?
    var copyName: String = ""

    var isEdited: Bool { !settings.isDefault }
    var isVirtualCopy: Bool { masterID != nil }
}

enum PhotoFlag: String, Codable, CaseIterable, Identifiable {
    case none, picked, rejected

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Unflagged"
        case .picked: return "Pick"
        case .rejected: return "Reject"
        }
    }
    var icon: String {
        switch self {
        case .none: return "flag.slash"
        case .picked: return "flag.fill"
        case .rejected: return "xmark.circle.fill"
        }
    }
}

struct Snapshot: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var date = Date()
    var settings: EditSettings
}

struct Album: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var dateCreated = Date()
}

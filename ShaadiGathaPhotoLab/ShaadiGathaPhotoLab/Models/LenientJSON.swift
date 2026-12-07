import Foundation

/// Decodes saved JSON while filling in any fields that didn't exist when it was saved,
/// so adding new features never wipes the user's library or presets.
enum LenientJSON {
    static func decodeArray<T: Codable>(_ type: T.Type, from data: Data, elementDefault: T) throws -> [T] {
        let stored = try JSONSerialization.jsonObject(with: data)
        guard let array = stored as? [Any] else { return try JSONDecoder().decode([T].self, from: data) }
        let template = try JSONSerialization.jsonObject(with: JSONEncoder().encode(elementDefault))
        var results: [T] = []
        for element in array {
            let merged = merge(template, element)
            do {
                let mergedData = try JSONSerialization.data(withJSONObject: merged)
                results.append(try JSONDecoder().decode(T.self, from: mergedData))
            } catch {
                print("Skipping unreadable saved item: \(error)")
            }
        }
        return results
    }

    /// Stored values win; missing dictionary keys come from the defaults.
    static func merge(_ defaults: Any, _ stored: Any) -> Any {
        guard let d = defaults as? [String: Any], let s = stored as? [String: Any] else { return stored }
        var out = d
        for (key, value) in s {
            if let defaultValue = d[key] {
                out[key] = merge(defaultValue, value)
            } else {
                out[key] = value
            }
        }
        return out
    }
}

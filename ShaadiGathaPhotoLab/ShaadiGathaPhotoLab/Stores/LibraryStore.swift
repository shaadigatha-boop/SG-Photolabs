import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import Observation

/// The in-app photo library: original files on disk plus a JSON index of edit settings.
@MainActor
@Observable
final class LibraryStore {
    private(set) var items: [PhotoItem] = []
    private(set) var albums: [Album] = []
    var thumbnails: [UUID: UIImage] = [:]
    var clipboard: EditClipboard?
    var isImporting = false

    let rootURL: URL
    @ObservationIgnored private var thumbnailsInFlight = Set<UUID>()
    @ObservationIgnored private var thumbnailsStale = Set<UUID>()

    private var photosDir: URL { rootURL.appendingPathComponent("Originals", isDirectory: true) }
    private var thumbsDir: URL { rootURL.appendingPathComponent("Thumbnails", isDirectory: true) }
    private var indexURL: URL { rootURL.appendingPathComponent("library.json") }
    private var albumsURL: URL { rootURL.appendingPathComponent("albums.json") }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        rootURL = docs.appendingPathComponent("PhotoLabLibrary", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: photosDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        load()
    }

    // MARK: Lookup

    func item(with id: UUID) -> PhotoItem? { items.first { $0.id == id } }

    func originalURL(for item: PhotoItem) -> URL { photosDir.appendingPathComponent(item.fileName) }

    func thumbnailURL(for id: UUID) -> URL { thumbsDir.appendingPathComponent("\(id.uuidString).jpg") }

    /// The most recently edited photo other than `id`, for "Previous".
    func mostRecentlyEdited(excluding id: UUID) -> PhotoItem? {
        items
            .filter { $0.id != id && $0.dateEdited != nil && $0.isEdited }
            .max { ($0.dateEdited ?? .distantPast) < ($1.dateEdited ?? .distantPast) }
    }

    // MARK: Import

    private static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw", "3fr", "iiq", "x3f"]

    func importPhotos(_ selections: [PhotosPickerItem]) async {
        isImporting = true
        defer { isImporting = false }
        for selection in selections {
            guard let data = try? await selection.loadTransferable(type: Data.self) else { continue }

            var type: UTType?
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let identifier = CGImageSourceGetType(source) {
                type = UTType(identifier as String)
            }
            if type == nil { type = selection.supportedContentTypes.first }
            let resolved = type ?? .jpeg
            let ext = (resolved.preferredFilenameExtension ?? "jpg").lowercased()
            let isRAW = resolved.conforms(to: .rawImage) || Self.rawExtensions.contains(ext)

            let id = UUID()
            let fileName = "\(id.uuidString).\(ext)"
            do {
                try data.write(to: photosDir.appendingPathComponent(fileName), options: .atomic)
            } catch {
                continue
            }
            items.insert(PhotoItem(id: id, fileName: fileName, isRAW: isRAW), at: 0)
            save()
            await refreshThumbnail(for: id)
        }
    }

    /// Imports image files picked in the Files app (iCloud Drive, USB drives, SD card readers…).
    /// Returns how many files could not be read.
    @discardableResult
    func importFiles(_ urls: [URL]) async -> Int {
        isImporting = true
        defer { isImporting = false }
        var failures = 0
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            let ext = url.pathExtension.lowercased()
            let type = UTType(filenameExtension: ext)
            let isRAW = (type?.conforms(to: .rawImage) ?? false) || Self.rawExtensions.contains(ext)
            guard isRAW || (type?.conforms(to: .image) ?? false) else {
                failures += 1
                continue
            }
            let id = UUID()
            let fileName = "\(id.uuidString).\(ext.isEmpty ? "jpg" : ext)"
            let destination = photosDir.appendingPathComponent(fileName)
            let copied = await Task.detached(priority: .userInitiated) { () -> Bool in
                (try? FileManager.default.copyItem(at: url, to: destination)) != nil
            }.value
            guard copied else {
                failures += 1
                continue
            }
            items.insert(PhotoItem(id: id, fileName: fileName, isRAW: isRAW), at: 0)
            save()
            await refreshThumbnail(for: id)
        }
        return failures
    }

    // MARK: Virtual copies

    /// New library items that share the original file but have their own edits.
    func createVirtualCopies(of ids: Set<UUID>) {
        var created: [UUID] = []
        for item in items where ids.contains(item.id) {
            let masterID = item.masterID ?? item.id
            let siblings = items.filter { $0.id == masterID || $0.masterID == masterID }.count
            var copy = PhotoItem(fileName: item.fileName, isRAW: item.isRAW)
            copy.settings = item.settings
            copy.rating = item.rating
            copy.albumIDs = item.albumIDs
            copy.masterID = masterID
            copy.copyName = "Copy \(siblings)"
            copy.dateEdited = item.dateEdited
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { continue }
            items.insert(copy, at: index + 1)
            created.append(copy.id)
        }
        save()
        Task {
            for id in created { await refreshThumbnail(for: id) }
        }
    }

    // MARK: Rating, flags, albums

    func setRating(_ rating: Int, for ids: Set<UUID>) {
        for index in items.indices where ids.contains(items[index].id) {
            items[index].rating = min(max(rating, 0), 5)
        }
        save()
    }

    func setFlag(_ flag: PhotoFlag, for ids: Set<UUID>) {
        for index in items.indices where ids.contains(items[index].id) {
            items[index].flag = flag
        }
        save()
    }

    @discardableResult
    func createAlbum(named name: String) -> Album {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let album = Album(name: trimmed.isEmpty ? "Untitled Album" : trimmed)
        albums.append(album)
        saveAlbums()
        return album
    }

    func renameAlbum(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let index = albums.firstIndex(where: { $0.id == id }) else { return }
        albums[index].name = trimmed
        saveAlbums()
    }

    /// Deletes the album only; its photos stay in the library.
    func deleteAlbum(_ id: UUID) {
        albums.removeAll { $0.id == id }
        for index in items.indices { items[index].albumIDs.removeAll { $0 == id } }
        saveAlbums()
        save()
    }

    func add(_ ids: Set<UUID>, toAlbum albumID: UUID) {
        for index in items.indices where ids.contains(items[index].id) && !items[index].albumIDs.contains(albumID) {
            items[index].albumIDs.append(albumID)
        }
        save()
    }

    func remove(_ ids: Set<UUID>, fromAlbum albumID: UUID) {
        for index in items.indices where ids.contains(items[index].id) {
            items[index].albumIDs.removeAll { $0 == albumID }
        }
        save()
    }

    func count(inAlbum albumID: UUID) -> Int { items.filter { $0.albumIDs.contains(albumID) }.count }

    // MARK: Snapshots

    func updateSnapshots(_ snapshots: [Snapshot], for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].snapshots = snapshots
        save()
    }

    // MARK: Editing

    func updateSettings(_ settings: EditSettings, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].settings != settings else { return }
        items[index].settings = settings
        items[index].dateEdited = Date()
        save()
    }

    func apply(to ids: Set<UUID>, transform: (EditSettings) -> EditSettings) {
        for id in ids {
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            items[index].settings = transform(items[index].settings)
            items[index].dateEdited = Date()
        }
        save()
        let ordered = items.map(\.id).filter { ids.contains($0) }
        Task {
            for id in ordered { await refreshThumbnail(for: id) }
        }
    }

    func pasteClipboard(to ids: Set<UUID>) {
        guard let clipboard else { return }
        apply(to: ids) { $0.applying(clipboard.settings, groups: clipboard.groups) }
    }

    func applyPreset(_ preset: Preset, to ids: Set<UUID>) {
        apply(to: ids) { $0.applying(preset.settings, groups: preset.groups) }
    }

    func resetEdits(_ ids: Set<UUID>) {
        apply(to: ids) { _ in EditSettings() }
    }

    func delete(_ ids: Set<UUID>) {
        let fm = FileManager.default
        let remaining = items.filter { !ids.contains($0.id) }
        for item in items where ids.contains(item.id) {
            // Virtual copies share the original file: keep it while any item still uses it.
            if !remaining.contains(where: { $0.fileName == item.fileName }) {
                try? fm.removeItem(at: originalURL(for: item))
            }
            try? fm.removeItem(at: thumbnailURL(for: item.id))
            thumbnails[item.id] = nil
            MaskService.shared.forget(photoID: item.id)
        }
        items = remaining
        // A copy whose master was deleted becomes a regular photo.
        let remainingIDs = Set(items.map(\.id))
        for index in items.indices {
            if let master = items[index].masterID, !remainingIDs.contains(master) {
                items[index].masterID = nil
                items[index].copyName = ""
            }
        }
        save()
    }

    // MARK: Thumbnails

    func loadThumbnail(for id: UUID) async {
        guard thumbnails[id] == nil else { return }
        let url = thumbnailURL(for: id)
        if let image = await Task.detached(priority: .utility, operation: { UIImage(contentsOfFile: url.path) }).value {
            thumbnails[id] = image
        } else {
            await refreshThumbnail(for: id)
        }
    }

    func refreshThumbnail(for id: UUID) async {
        guard item(with: id) != nil else { return }
        if thumbnailsInFlight.contains(id) {
            thumbnailsStale.insert(id)   // re-render once the current pass finishes
            return
        }
        thumbnailsInFlight.insert(id)
        repeat {
            thumbnailsStale.remove(id)
            guard let item = item(with: id) else { break }
            let source = originalURL(for: item)
            let destination = thumbnailURL(for: id)
            let image = await Task.detached(priority: .utility) {
                ThumbnailRenderer.render(item: item, originalURL: source, maxDimension: 600, writeTo: destination)
            }.value
            if let image { thumbnails[id] = image }
        } while thumbnailsStale.contains(id)
        thumbnailsInFlight.remove(id)
    }

    // MARK: Persistence

    private func load() {
        if let data = try? Data(contentsOf: albumsURL),
           let decoded = try? LenientJSON.decodeArray(Album.self, from: data, elementDefault: Album(name: "")) {
            albums = decoded
        }
        guard let data = try? Data(contentsOf: indexURL) else { return }
        do {
            items = try LenientJSON.decodeArray(PhotoItem.self, from: data,
                                                elementDefault: PhotoItem(fileName: "", isRAW: false))
        } catch {
            print("Could not read library index: \(error)")
        }
    }

    private func saveAlbums() {
        if let data = try? JSONEncoder().encode(albums) {
            try? data.write(to: albumsURL, options: .atomic)
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            print("Could not save library index: \(error)")
        }
    }
}

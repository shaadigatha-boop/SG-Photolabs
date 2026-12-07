import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// What the editor opens: one photo, optionally syncing its edits to other photos.
struct EditRequest: Identifiable {
    let id = UUID()
    let photoID: UUID
    var syncIDs: Set<UUID> = []
}

enum FlagFilter: String, CaseIterable, Identifiable {
    case all = "All", picked = "Picks", unflagged = "Unflagged", rejected = "Rejected", hideRejected = "Hide Rejected"
    var id: String { rawValue }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PresetStore.self) private var presets
    @Environment(LUTStore.self) private var luts
    @Environment(ExportPresetStore.self) private var exportPresets

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var editing: EditRequest?
    @State private var copySource: PhotoItem?
    @State private var showPresetPicker = false
    @State private var exportIDs: ExportRequest?
    @State private var confirmDelete = false
    @State private var confirmReset = false
    @State private var notice: String?

    // Filters
    @State private var albumFilter: UUID?
    @State private var minimumRating = 0
    @State private var flagFilter: FlagFilter = .all
    @State private var editedOnly = false

    // Albums
    @State private var newAlbumName = ""
    @State private var showNewAlbum = false
    @State private var newAlbumPhotoIDs = Set<UUID>()
    @State private var renamingAlbum: Album?
    @State private var renameText = ""

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 2)]

    private var visibleItems: [PhotoItem] {
        library.items.filter { item in
            if let albumFilter, !item.albumIDs.contains(albumFilter) { return false }
            if item.rating < minimumRating { return false }
            if editedOnly && !item.isEdited { return false }
            switch flagFilter {
            case .all: return true
            case .picked: return item.flag == .picked
            case .unflagged: return item.flag == .none
            case .rejected: return item.flag == .rejected
            case .hideRejected: return item.flag != .rejected
            }
        }
    }

    private var filtersActive: Bool { minimumRating > 0 || flagFilter != .all || editedOnly }

    private var title: String {
        if selecting { return "\(selection.count) Selected" }
        if let albumFilter, let album = library.albums.first(where: { $0.id == albumFilter }) { return album.name }
        return "ShaadiGatha PhotoLab"
    }

    var body: some View {
        NavigationStack {
            Group {
                if library.items.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        albumStrip
                        if visibleItems.isEmpty {
                            ContentUnavailableView("No Matching Photos", systemImage: "line.3.horizontal.decrease.circle",
                                                   description: Text("Change the album or filters to see more photos."))
                        } else {
                            grid
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(selecting ? .inline : .large)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                if selecting { selectionBar }
            }
            .overlay {
                if library.isImporting {
                    ProgressView("Importing…")
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, selecting ? 80 : 24)
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(2.5))
                            self.notice = nil
                        }
                }
            }
        }
        .photosPicker(isPresented: $showPhotosPicker, selection: $pickerItems, maxSelectionCount: 50,
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image, .rawImage],
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            Task {
                let failures = await library.importFiles(urls)
                if failures > 0 { notice = "\(failures) file\(failures == 1 ? "" : "s") couldn't be imported." }
            }
        }
        .onChange(of: pickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            Task {
                await library.importPhotos(newItems)
                pickerItems = []
            }
        }
        .fullScreenCover(item: $editing) { request in
            EditorView(photoID: request.photoID, syncIDs: request.syncIDs)
                .environment(library)
                .environment(presets)
                .environment(luts)
                .environment(exportPresets)
                .preferredColorScheme(.dark)
        }
        .sheet(item: $copySource) { item in
            CopyEditsSheet(settings: item.settings) { library.clipboard = $0 }
        }
        .sheet(isPresented: $showPresetPicker) {
            PresetPickerSheet { preset in library.applyPreset(preset, to: selection) }
                .environment(presets)
        }
        .sheet(item: $exportIDs) { request in
            ExportSheet(photoIDs: request.ids)
                .environment(library)
                .environment(exportPresets)
        }
        .confirmationDialog("Delete \(selection.count) photo\(selection.count == 1 ? "" : "s") from ShaadiGatha PhotoLab?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                library.delete(selection)
                selection.removeAll()
            }
        } message: {
            Text("Only the app's copies and their edits are removed. Your Photos library is not touched.")
        }
        .confirmationDialog("Reset edits on \(selection.count) photo\(selection.count == 1 ? "" : "s")?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Edits", role: .destructive) { library.resetEdits(selection) }
        }
        .alert("New Album", isPresented: $showNewAlbum) {
            TextField("Album name", text: $newAlbumName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let album = library.createAlbum(named: newAlbumName)
                if !newAlbumPhotoIDs.isEmpty {
                    library.add(newAlbumPhotoIDs, toAlbum: album.id)
                    notice = "Added to \(album.name)."
                }
            }
        }
        .alert("Rename Album", isPresented: Binding(get: { renamingAlbum != nil }, set: { if !$0 { renamingAlbum = nil } })) {
            TextField("Album name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingAlbum = nil }
            Button("Rename") {
                if let album = renamingAlbum { library.renameAlbum(album.id, to: renameText) }
                renamingAlbum = nil
            }
        }
    }

    // MARK: Albums strip

    private var albumStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                stripChip("All Photos", icon: "photo.on.rectangle", selected: albumFilter == nil) { albumFilter = nil }
                ForEach(library.albums) { album in
                    stripChip("\(album.name) · \(library.count(inAlbum: album.id))", icon: "rectangle.stack",
                              selected: albumFilter == album.id) { albumFilter = album.id }
                        .contextMenu {
                            Button {
                                renameText = album.name
                                renamingAlbum = album
                            } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) {
                                if albumFilter == album.id { albumFilter = nil }
                                library.deleteAlbum(album.id)
                            } label: { Label("Delete Album", systemImage: "trash") }
                        }
                }
                stripChip("New Album", icon: "plus", selected: false) { beginNewAlbum(with: []) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func stripChip(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(selected ? Color.accentColor : Color.white.opacity(0.1)))
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func beginNewAlbum(with ids: Set<UUID>) {
        newAlbumName = ""
        newAlbumPhotoIDs = ids
        showNewAlbum = true
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(visibleItems) { item in
                    PhotoCell(item: item,
                              image: library.thumbnails[item.id],
                              selecting: selecting,
                              selected: selection.contains(item.id))
                        .onTapGesture { tap(item) }
                        .task(id: item.id) { await library.loadThumbnail(for: item.id) }
                        .contextMenu { contextMenu(for: item) }
                }
            }
        }
    }

    private func tap(_ item: PhotoItem) {
        if selecting {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
        } else {
            editing = EditRequest(photoID: item.id)
        }
    }

    @ViewBuilder
    private func contextMenu(for item: PhotoItem) -> some View {
        Button { editing = EditRequest(photoID: item.id) } label: { Label("Edit", systemImage: "slider.horizontal.3") }
        Button { copySource = item } label: { Label("Copy Edits…", systemImage: "doc.on.doc") }
            .disabled(!item.isEdited)
        Button { library.pasteClipboard(to: [item.id]) } label: { Label("Paste Edits", systemImage: "doc.on.clipboard") }
            .disabled(library.clipboard == nil)
        Divider()
        organizeMenus(for: [item.id])
        Button { library.createVirtualCopies(of: [item.id]) } label: {
            Label("Create Virtual Copy", systemImage: "plus.square.on.square")
        }
        Divider()
        Button { exportIDs = ExportRequest(ids: [item.id]) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
        Button(role: .destructive) {
            selection = [item.id]
            confirmDelete = true
        } label: { Label("Delete", systemImage: "trash") }
    }

    /// Rating, flag and album menus for some photos.
    @ViewBuilder
    private func organizeMenus(for ids: Set<UUID>) -> some View {
        Menu {
            ForEach(Array((0...5).reversed()), id: \.self) { stars in
                Button {
                    library.setRating(stars, for: ids)
                } label: {
                    Text(stars == 0 ? "No Rating" : String(repeating: "★", count: stars))
                }
            }
        } label: { Label("Rate", systemImage: "star") }
        Menu {
            ForEach(PhotoFlag.allCases) { flag in
                Button { library.setFlag(flag, for: ids) } label: { Label(flag.title, systemImage: flag.icon) }
            }
        } label: { Label("Flag", systemImage: "flag") }
        Menu {
            ForEach(library.albums) { album in
                Button {
                    library.add(ids, toAlbum: album.id)
                    notice = "Added to \(album.name)."
                } label: { Text(album.name) }
            }
            Button { beginNewAlbum(with: ids) } label: { Label("New Album…", systemImage: "plus") }
        } label: { Label("Add to Album", systemImage: "rectangle.stack.badge.plus") }
        if let albumFilter {
            Button {
                library.remove(ids, fromAlbum: albumFilter)
            } label: { Label("Remove from Album", systemImage: "rectangle.stack.badge.minus") }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if !library.items.isEmpty {
                Button(selecting ? "Done" : "Select") {
                    selecting.toggle()
                    selection.removeAll()
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if selecting {
                let visibleIDs = Set(visibleItems.map(\.id))
                Button(selection == visibleIDs && !visibleIDs.isEmpty ? "Deselect All" : "Select All") {
                    selection = selection == visibleIDs ? [] : visibleIDs
                }
            } else {
                if !library.items.isEmpty { filterMenu }
                importMenu
            }
        }
    }

    private var importMenu: some View {
        Menu {
            Button { showPhotosPicker = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { showFileImporter = true } label: { Label("From Files", systemImage: "folder") }
        } label: {
            Image(systemName: "plus")
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Rating", selection: $minimumRating) {
                Text("Any Rating").tag(0)
                ForEach(1...5, id: \.self) { stars in
                    Text(String(repeating: "★", count: stars) + (stars < 5 ? " & up" : "")).tag(stars)
                }
            }
            Picker("Flag", selection: $flagFilter) {
                ForEach(FlagFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Edited Only", isOn: $editedOnly)
            if filtersActive {
                Button("Clear Filters") {
                    minimumRating = 0
                    flagFilter = .all
                    editedOnly = false
                }
            }
        } label: {
            Image(systemName: filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }

    // MARK: Selection bar

    private var selectedInOrder: [UUID] { library.items.map(\.id).filter { selection.contains($0) } }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            barButton("Copy", "doc.on.doc") {
                if let id = selection.first, let item = library.item(with: id) { copySource = item }
            }
            .disabled(selection.count != 1)
            barButton("Paste", "doc.on.clipboard") {
                library.pasteClipboard(to: selection)
            }
            .disabled(library.clipboard == nil || selection.isEmpty)
            barButton("Sync", "arrow.triangle.2.circlepath") {
                let ordered = selectedInOrder
                guard let first = ordered.first else { return }
                editing = EditRequest(photoID: first, syncIDs: Set(ordered.dropFirst()))
            }
            .disabled(selection.count < 2)
            barButton("Export", "square.and.arrow.up") {
                exportIDs = ExportRequest(ids: selectedInOrder)
            }
            .disabled(selection.isEmpty)
            Menu {
                Button { showPresetPicker = true } label: { Label("Apply Preset…", systemImage: "camera.filters") }
                organizeMenus(for: selection)
                Button { library.createVirtualCopies(of: selection) } label: {
                    Label("Create Virtual Copies", systemImage: "plus.square.on.square")
                }
                Divider()
                Button(role: .destructive) { confirmReset = true } label: {
                    Label("Reset Edits", systemImage: "arrow.counterclockwise")
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                barLabel("More", "ellipsis.circle")
            }
            .disabled(selection.isEmpty)
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func barButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, icon) }
            .buttonStyle(.plain)
    }

    private func barLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 18))
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Photos Yet", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Import photos to start editing. RAW, HEIC and JPEG are supported. Your originals are never changed.")
        } actions: {
            VStack(spacing: 12) {
                Button {
                    showPhotosPicker = true
                } label: {
                    Text("Import from Photos")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                Button("Import from Files") { showFileImporter = true }
            }
        }
    }
}

struct ExportRequest: Identifiable {
    let id = UUID()
    let ids: [UUID]
}

private struct PhotoCell: View {
    let item: PhotoItem
    let image: UIImage?
    let selecting: Bool
    let selected: Bool

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .opacity(item.flag == .rejected ? 0.45 : 1)
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    if item.isRAW { badge("RAW") }
                    if item.isVirtualCopy {
                        Image(systemName: "square.on.square")
                            .font(.system(size: 9, weight: .bold))
                            .padding(3)
                            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                .padding(5)
            }
            .overlay(alignment: .topTrailing) {
                if item.flag != .none {
                    Image(systemName: item.flag.icon)
                        .font(.caption2)
                        .foregroundStyle(item.flag == .picked ? Color.green : Color.red)
                        .padding(4)
                        .background(Color.black.opacity(0.5), in: Circle())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.rating > 0 {
                    Text(String(repeating: "★", count: item.rating))
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : Color.white)
                        .background(Circle().fill(Color.black.opacity(0.3)))
                        .padding(6)
                } else if item.isEdited {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption2)
                        .padding(4)
                        .background(Color.black.opacity(0.5), in: Circle())
                        .padding(5)
                }
            }
            .overlay {
                if selecting && selected {
                    Color.white.opacity(0.15)
                }
            }
            .contentShape(Rectangle())
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
    }
}

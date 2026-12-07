import SwiftUI

/// Full-screen editor for one photo.
struct EditorView: View {
    let photoID: UUID
    var syncIDs: Set<UUID> = []
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var model: EditorModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                EditorContent(model: model) {
                    model.close()
                    dismiss()
                }
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil, let item = library.item(with: photoID) else { return }
            let newModel = EditorModel(item: item, library: library, syncIDs: syncIDs)
            model = newModel
            await newModel.load()
        }
    }
}

private struct EditorContent: View {
    @Bindable var model: EditorModel
    var onClose: () -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(PresetStore.self) private var presets
    @Environment(ExportPresetStore.self) private var exportPresets
    @State private var showCopySheet = false
    @State private var showSavePreset = false
    @State private var showExport = false
    @State private var showHistory = false
    @State private var confirmReset = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            panel
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .frame(height: 260, alignment: .top)
                .background(Color(white: 0.08))
            toolBar
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .overlay(alignment: .top) { toast }
        .task(id: model.statusMessage) {
            guard model.statusMessage != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            model.statusMessage = nil
        }
        .sheet(isPresented: $showCopySheet) {
            CopyEditsSheet(settings: model.settings) { library.clipboard = $0 }
        }
        .sheet(isPresented: $showSavePreset) {
            SavePresetSheet(settings: model.settings)
                .environment(presets)
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(photoIDs: [model.photoID])
                .environment(library)
                .environment(exportPresets)
        }
        .sheet(isPresented: $showHistory) {
            HistorySheet(model: model)
        }
        .confirmationDialog("Reset all edits on this photo?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset All", role: .destructive) { model.resetAll() }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 18) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
            Button { model.commit(); showHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
            Image(systemName: model.showingOriginal ? "square.split.2x1.fill" : "square.split.2x1")
                .onLongPressGesture(minimumDuration: 0, perform: {}, onPressingChanged: { pressing in
                    model.showingOriginal = pressing
                })
                .accessibilityLabel("Hold to see the original")
            Menu {
                Section {
                    Toggle(isOn: $model.showSplit) {
                        Label("Before / After Split", systemImage: "rectangle.split.2x1")
                    }
                    Toggle(isOn: $model.showHistogram) {
                        Label("Histogram", systemImage: "chart.bar")
                    }
                    Toggle(isOn: $model.showClipping) {
                        Label("Clipping Warnings", systemImage: "exclamationmark.triangle")
                    }
                }
                Section {
                    Button { model.copyFromPrevious() } label: {
                        Label("Apply Previous Edits", systemImage: "arrow.uturn.backward.circle")
                    }
                    Button { model.commit(); showCopySheet = true } label: {
                        Label("Copy Edits…", systemImage: "doc.on.doc")
                    }
                    Button { model.pasteEdits() } label: {
                        Label("Paste Edits", systemImage: "doc.on.clipboard")
                    }
                    .disabled(library.clipboard == nil)
                }
                Section {
                    Button { model.commit(); showSavePreset = true } label: {
                        Label("Save as Preset…", systemImage: "plus.square.on.square")
                    }
                    Button(role: .destructive) { confirmReset = true } label: {
                        Label("Reset All", systemImage: "arrow.counterclockwise")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            Button {
                model.commit()
                showExport = true
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .font(.system(size: 18))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Canvas

    private var displayedImage: UIImage? {
        if model.showingOriginal {
            return model.beforePreview ?? model.originalPreview ?? model.preview
        }
        return model.preview
    }

    private var allowsTapHoldBeforeAfter: Bool {
        !model.isPickingInImage && !model.showSplit && model.tool != .crop && model.tool != .healing && model.tool != .masking
    }

    private var canvas: some View {
        ZStack {
            ImageCanvas(image: displayedImage,
                        beforeImage: model.beforePreview,
                        showSplit: model.showSplit && !model.showingOriginal,
                        allowsSingleFingerPan: model.tool != .masking && model.tool != .healing,
                        onHoldOriginal: { pressing in
                            if allowsTapHoldBeforeAfter {
                                model.showingOriginal = pressing
                            } else if !pressing {
                                model.showingOriginal = false
                            }
                        }) { frame in
                if !model.showingOriginal {
                    toolOverlay(frame: frame)
                }
            }
            if model.isLoading {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .topLeading) {
            if model.showHistogram, let histogram = model.histogram {
                HistogramView(histogram: histogram, showsClipping: model.showClipping)
                    .frame(width: 150, height: 66)
                    .padding(10)
                    .onTapGesture { model.showClipping.toggle() }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !model.syncIDs.isEmpty {
                Label("Syncing to \(model.syncIDs.count) more photo\(model.syncIDs.count == 1 ? "" : "s")", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
            }
        }
        .overlay(alignment: .top) {
            if model.showingOriginal {
                Text("Before")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            } else if model.pickingWhiteBalance {
                Text("Tap something that should be white or gray")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
    }

    @ViewBuilder
    private func toolOverlay(frame: CGRect) -> some View {
        if model.pickingWhiteBalance {
            EyedropperOverlay(frame: frame) { model.sampleWhiteBalance(at: $0) }
        } else {
            switch model.tool {
            case .crop:
                CropOverlay(model: model, frame: frame)
            case .healing:
                HealOverlay(model: model, frame: frame)
            case .masking:
                MaskOverlay(model: model, frame: frame)
            case .mixer:
                if model.pickingPointColor {
                    EyedropperOverlay(frame: frame) { model.samplePointColor(at: $0) }
                }
            default:
                EmptyView()
            }
        }
    }

    // MARK: Panel

    @ViewBuilder
    private var panel: some View {
        switch model.tool {
        case .presets: PresetsPanel(model: model)
        case .crop: CropPanel(model: model)
        case .edit: EditPanel(model: model)
        case .curve: CurvePanel(model: model)
        case .mixer: MixerPanel(model: model)
        case .grading: GradingPanel(model: model)
        case .looks: LooksPanel(model: model)
        case .masking: MaskingPanel(model: model)
        case .healing: HealingPanel(model: model)
        }
    }

    private var toolBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(EditorTool.allCases) { tool in
                    Button {
                        model.tool = tool
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tool.icon).font(.system(size: 19))
                            Text(tool.title).font(.caption2)
                        }
                        .frame(width: 62)
                        .foregroundStyle(model.tool == tool ? Color.accentColor : Color.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 10)
        .background(Color(white: 0.05))
    }

    @ViewBuilder
    private var toast: some View {
        if let message = model.statusMessage {
            Text(message)
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 58)
                .transition(.opacity)
        }
    }
}

// MARK: - History

private struct HistorySheet: View {
    @Bindable var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var showNameAlert = false
    @State private var snapshotName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        snapshotName = "Snapshot \(model.snapshots.count + 1)"
                        showNameAlert = true
                    } label: {
                        Label("Save Snapshot of Current Edits", systemImage: "camera.on.rectangle")
                    }
                    ForEach(model.snapshots) { snapshot in
                        Button {
                            model.applySnapshot(snapshot)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snapshot.name).foregroundStyle(Color.primary)
                                Text(snapshot.date, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { model.deleteSnapshot(snapshot.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Snapshots")
                } footer: {
                    Text("Snapshots are named versions you can go back to at any time. Tap one to apply it.")
                }

                Section("History") {
                    historyRows
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Save Snapshot", isPresented: $showNameAlert) {
                TextField("Name", text: $snapshotName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.saveSnapshot(named: snapshotName) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var historyRows: some View {
                ForEach(Array(model.history.enumerated()).reversed(), id: \.element.id) { index, entry in
                    Button {
                        model.jump(to: index)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.label)
                                    .foregroundStyle(index > model.historyIndex ? Color.secondary : Color.primary)
                                Text(entry.date, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if index == model.historyIndex {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
    }
}

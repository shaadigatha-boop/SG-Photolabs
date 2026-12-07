import SwiftUI

private let canvasSpace = NamedCoordinateSpace.named(CanvasMath.space)

/// A round grab handle with a finger-sized hit area.
struct HandleDot: View {
    var size: CGFloat = 18
    var body: some View {
        Circle()
            .fill(Color.white)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - Crop

struct CropOverlay: View {
    @Bindable var model: EditorModel
    let frame: CGRect
    @State private var moveStart: CGRect?

    private enum Corner: CaseIterable, Hashable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isRight: Bool { self == .topRight || self == .bottomRight }
        var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
    }

    var body: some View {
        let r = model.settings.crop.rect
        let rect = CGRect(x: frame.minX + r.minX * frame.width,
                          y: frame.minY + r.minY * frame.height,
                          width: r.width * frame.width,
                          height: r.height * frame.height)
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(frame)
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Path { path in
                for i in 1...2 {
                    let x = rect.minX + rect.width * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: rect.minY))
                    path.addLine(to: CGPoint(x: x, y: rect.maxY))
                    let y = rect.minY + rect.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: rect.minX, y: y))
                    path.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.5)
            .allowsHitTesting(false)

            Rectangle()
                .stroke(Color.white, lineWidth: 1.5)
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(moveGesture)

            ForEach(Corner.allCases, id: \.self) { corner in
                HandleDot(size: 16)
                    .position(x: corner.isRight ? rect.maxX : rect.minX,
                              y: corner.isBottom ? rect.maxY : rect.minY)
                    .gesture(cornerGesture(corner))
            }
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: canvasSpace)
            .onChanged { drag in
                let start = moveStart ?? model.settings.crop.rect
                if moveStart == nil { moveStart = start }
                var r = start
                r.origin.x = min(max(start.minX + drag.translation.width / frame.width, 0), 1 - start.width)
                r.origin.y = min(max(start.minY + drag.translation.height / frame.height, 0), 1 - start.height)
                model.settings.crop.rect = r
            }
            .onEnded { _ in
                moveStart = nil
                model.commit()
            }
    }

    private func cornerGesture(_ corner: Corner) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
            .onChanged { drag in
                let r = model.settings.crop.rect
                // The opposite corner stays put.
                let anchor = CGPoint(x: corner.isRight ? r.minX : r.maxX, y: corner.isBottom ? r.minY : r.maxY)
                let finger = CanvasMath.clampedNormalize(drag.location, in: frame)
                let maxWidth = corner.isRight ? 1 - anchor.x : anchor.x
                let maxHeight = corner.isBottom ? 1 - anchor.y : anchor.y
                let minSize: CGFloat = 0.06
                var width = max(minSize, corner.isRight ? finger.x - anchor.x : anchor.x - finger.x)
                var height = max(minSize, corner.isBottom ? finger.y - anchor.y : anchor.y - finger.y)
                if let ratio = model.normalizedCropRatio {
                    if width / ratio > height { height = width / ratio } else { width = height * ratio }
                    let limit = min(maxWidth, maxHeight * ratio)
                    if width > limit {
                        width = limit
                        height = width / ratio
                    }
                } else {
                    width = min(width, maxWidth)
                    height = min(height, maxHeight)
                }
                let x = corner.isRight ? anchor.x : anchor.x - width
                let y = corner.isBottom ? anchor.y : anchor.y - height
                model.settings.crop.rect = CGRect(x: x, y: y, width: width, height: height)
            }
            .onEnded { _ in model.commit() }
    }
}

// MARK: - Healing

struct HealOverlay: View {
    @Bindable var model: EditorModel
    let frame: CGRect
    @State private var dragStartOffset: CGPoint?
    @State private var paintedPath: [CGPoint] = []

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.healMode == .remove {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(removePaintGesture)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: canvasSpace) { location in
                        if let point = CanvasMath.normalize(location, in: frame) {
                            model.addHealSpot(at: point)
                        }
                    }
            }
            ForEach(model.settings.healing) { spot in
                spotView(spot)
            }
            ForEach(model.pendingHealStrokes.indices, id: \.self) { i in
                strokePath(model.pendingHealStrokes[i])
                    .stroke(Color.red.opacity(0.45),
                            style: StrokeStyle(lineWidth: CGFloat(model.healRadius) * frame.width * 2,
                                               lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }
            if !paintedPath.isEmpty {
                strokePath(paintedPath)
                    .stroke(Color.red.opacity(0.45),
                            style: StrokeStyle(lineWidth: CGFloat(model.healRadius) * frame.width * 2,
                                               lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }
        }
    }

    private var removePaintGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
            .onChanged { drag in
                let point = CanvasMath.clampedNormalize(drag.location, in: frame)
                if let last = paintedPath.last,
                   hypot(point.x - last.x, point.y - last.y) < CGFloat(model.healRadius) * 0.3 {
                    return
                }
                paintedPath.append(point)
            }
            .onEnded { _ in
                let path = paintedPath
                paintedPath = []
                if !path.isEmpty {
                    model.pendingHealStrokes.append(path)
                }
            }
    }

    /// A view-space path through normalized points, offset by `shift` (normalized).
    private func strokePath(_ points: [CGPoint], shift: CGPoint = .zero) -> Path {
        Path { path in
            guard let first = points.first else { return }
            func view(_ p: CGPoint) -> CGPoint {
                CanvasMath.viewPoint(CGPoint(x: p.x + shift.x, y: p.y + shift.y), in: frame)
            }
            path.move(to: view(first))
            if points.count == 1 {
                // A zero-length line still draws a round dot with round caps.
                path.addLine(to: CGPoint(x: view(first).x + 0.1, y: view(first).y))
            }
            for p in points.dropFirst() { path.addLine(to: view(p)) }
        }
    }

    @ViewBuilder
    private func spotView(_ spot: HealSpot) -> some View {
        let selected = spot.id == model.selectedHealID
        let center = CanvasMath.viewPoint(spot.center, in: frame)
        let sourcePoint = CGPoint(x: spot.center.x + spot.sourceOffset.x, y: spot.center.y + spot.sourceOffset.y)
        let source = CanvasMath.viewPoint(sourcePoint, in: frame)
        let diameter = CGFloat(spot.radius) * frame.width * 2
        let lineStyle = StrokeStyle(lineWidth: diameter, lineCap: .round, lineJoin: .round)

        if spot.path.isEmpty && spot.extraPaths.isEmpty {
            Circle()
                .stroke(Color.white, style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: spot.mode == .clone ? [2, 2] : []))
                .background(Circle().fill(Color.white.opacity(0.001)))
                .frame(width: diameter, height: diameter)
                .position(center)
                .onTapGesture { model.selectedHealID = spot.id }
        } else {
            ForEach(([spot.path] + spot.extraPaths).indices, id: \.self) { i in
                let p = ([spot.path] + spot.extraPaths)[i]
                if !p.isEmpty {
                    strokePath(p)
                        .stroke(Color.white.opacity(selected ? 0.35 : 0.18), style: lineStyle)
                        .allowsHitTesting(false)
                }
            }
            HandleDot(size: selected ? 12 : 9)
                .position(center)
                .onTapGesture { model.selectedHealID = spot.id }
        }

        if selected {
            Path { path in
                path.move(to: center)
                path.addLine(to: source)
            }
            .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .allowsHitTesting(false)

            if spot.path.isEmpty {
                Circle()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .background(Circle().fill(Color.white.opacity(0.001)))
                    .frame(width: max(diameter, 30), height: max(diameter, 30))
                    .position(source)
                    .gesture(sourceDrag(spot))
            } else {
                strokePath(spot.path, shift: spot.sourceOffset)
                    .stroke(Color.white.opacity(0.2), style: lineStyle)
                    .allowsHitTesting(false)
                HandleDot()
                    .position(source)
                    .gesture(sourceDrag(spot))
            }
        }
    }

    private func sourceDrag(_ spot: HealSpot) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: canvasSpace)
            .onChanged { drag in
                let start = dragStartOffset ?? spot.sourceOffset
                if dragStartOffset == nil { dragStartOffset = start }
                let offset = CGPoint(x: start.x + drag.translation.width / frame.width,
                                     y: start.y + drag.translation.height / frame.height)
                model.moveHealSource(id: spot.id, to: offset)
            }
            .onEnded { _ in
                dragStartOffset = nil
                model.commit()
            }
    }
}

// MARK: - Masking

struct MaskOverlay: View {
    @Bindable var model: EditorModel
    let frame: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if model.pendingObjectSelection {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: canvasSpace) { location in
                        if let point = CanvasMath.normalize(location, in: frame) {
                            model.addObjectMask(at: point)
                        }
                    }
            } else if model.brushActive {
                BrushPaintOverlay(model: model, frame: frame)
            } else if let kind = model.editableMaskKind {
                switch kind {
                case let .radial(center, radius, feather):
                    RadialHandles(model: model, frame: frame, center: center, radius: radius, feather: feather)
                case let .linear(start, end):
                    LinearHandles(model: model, frame: frame, start: start, end: end)
                default:
                    EmptyView()
                }
            }
        }
    }
}

/// Drag to paint on the selected mask (or erase from it). Shows the brush size under the finger.
private struct BrushPaintOverlay: View {
    @Bindable var model: EditorModel
    let frame: CGRect
    @State private var cursor: CGPoint?
    @State private var painting = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
                        .onChanged { drag in
                            cursor = drag.location
                            let point = CanvasMath.clampedNormalize(drag.location, in: frame)
                            model.paintBrush(at: point, newStroke: !painting)
                            painting = true
                        }
                        .onEnded { _ in
                            painting = false
                            cursor = nil
                            model.commit()
                        }
                )
            if let cursor {
                Circle()
                    .stroke(model.brushErase ? Color.red : Color.white, lineWidth: 1.5)
                    .frame(width: brushDiameter, height: brushDiameter)
                    .position(cursor)
                    .allowsHitTesting(false)
            }
        }
    }

    private var brushDiameter: CGFloat { CGFloat(model.brushRadius) * frame.width * 2 }
}

private struct RadialHandles: View {
    @Bindable var model: EditorModel
    let frame: CGRect
    let center: CGPoint
    let radius: Double
    let feather: Double

    var body: some View {
        let c = CanvasMath.viewPoint(center, in: frame)
        let shortSide = min(frame.width, frame.height)
        let outer = CGFloat(radius) * shortSide
        let inner = outer * CGFloat(1 - feather / 100 * 0.95)
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Color.white, lineWidth: 1.5)
                .frame(width: outer * 2, height: outer * 2)
                .position(c)
                .allowsHitTesting(false)
            Circle()
                .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: inner * 2, height: inner * 2)
                .position(c)
                .allowsHitTesting(false)
            HandleDot()
                .position(c)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
                        .onChanged { drag in
                            let p = CanvasMath.clampedNormalize(drag.location, in: frame)
                            model.updateSelectedMaskKind(.radial(center: p, radius: radius, feather: feather))
                        }
                        .onEnded { _ in model.commit() }
                )
            HandleDot(size: 12)
                .position(x: c.x + outer, y: c.y)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
                        .onChanged { drag in
                            let distance = hypot(drag.location.x - c.x, drag.location.y - c.y)
                            let r = max(0.02, Double(distance / shortSide))
                            model.updateSelectedMaskKind(.radial(center: center, radius: r, feather: feather))
                        }
                        .onEnded { _ in model.commit() }
                )
        }
    }
}

private struct LinearHandles: View {
    @Bindable var model: EditorModel
    let frame: CGRect
    let start: CGPoint
    let end: CGPoint

    var body: some View {
        let s = CanvasMath.viewPoint(start, in: frame)
        let e = CanvasMath.viewPoint(end, in: frame)
        let length = max(1, hypot(e.x - s.x, e.y - s.y))
        let nx = -(e.y - s.y) / length * 3000
        let ny = (e.x - s.x) / length * 3000
        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: s.x - nx, y: s.y - ny))
                path.addLine(to: CGPoint(x: s.x + nx, y: s.y + ny))
                path.move(to: CGPoint(x: e.x - nx, y: e.y - ny))
                path.addLine(to: CGPoint(x: e.x + nx, y: e.y + ny))
            }
            .stroke(Color.white, lineWidth: 1.2)
            .mask {
                Rectangle()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
            .allowsHitTesting(false)

            Path { path in
                path.move(to: s)
                path.addLine(to: e)
            }
            .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .allowsHitTesting(false)

            HandleDot()
                .position(s)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
                        .onChanged { drag in
                            let p = CanvasMath.clampedNormalize(drag.location, in: frame)
                            model.updateSelectedMaskKind(.linear(start: p, end: end))
                        }
                        .onEnded { _ in model.commit() }
                )
            HandleDot(size: 12)
                .position(e)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: canvasSpace)
                        .onChanged { drag in
                            let p = CanvasMath.clampedNormalize(drag.location, in: frame)
                            model.updateSelectedMaskKind(.linear(start: start, end: p))
                        }
                        .onEnded { _ in model.commit() }
                )
        }
    }
}

// MARK: - Eyedropper (point color, white balance)

struct EyedropperOverlay: View {
    let frame: CGRect
    var onPick: (CGPoint) -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: canvasSpace) { location in
                if let point = CanvasMath.normalize(location, in: frame) {
                    onPick(point)
                }
            }
    }
}

import SwiftUI

enum CanvasMath {
    static let space = "canvas"

    /// Where an image of `imageSize` sits when fitted into `size`.
    static func fit(imageSize: CGSize, in size: CGSize, padding: CGFloat = 12) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let available = CGSize(width: max(1, size.width - padding * 2), height: max(1, size.height - padding * 2))
        let scale = min(available.width / imageSize.width, available.height / imageSize.height)
        let w = imageSize.width * scale, h = imageSize.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    /// View point -> normalized image point (top-left origin), nil when outside the image.
    static func normalize(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
        guard frame.width > 0, frame.height > 0, frame.contains(point) else { return nil }
        return CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    }

    /// Same as `normalize` but clamped to the image.
    static func clampedNormalize(_ point: CGPoint, in frame: CGRect) -> CGPoint {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1),
                       y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    static func viewPoint(_ normalized: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + normalized.x * frame.width, y: frame.minY + normalized.y * frame.height)
    }
}

/// Shows the preview fitted to the available space, with pinch-to-zoom, panning and an optional
/// before/after split. Tool overlays receive the image's on-screen frame (already zoomed), so
/// their math works at any zoom. Gestures in overlays use the "canvas" coordinate space.
struct ImageCanvas<Overlay: View>: View {
    let image: UIImage?
    var beforeImage: UIImage?
    var showSplit: Bool
    var allowsSingleFingerPan: Bool
    var onHoldOriginal: ((Bool) -> Void)?
    let overlay: (CGRect) -> Overlay

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize)?
    @State private var panStart: CGSize?
    @State private var split: CGFloat = 0.5

    static var maxZoom: CGFloat { 6 }

    init(image: UIImage?, beforeImage: UIImage? = nil, showSplit: Bool = false,
         allowsSingleFingerPan: Bool = true,
         onHoldOriginal: ((Bool) -> Void)? = nil,
         @ViewBuilder overlay: @escaping (CGRect) -> Overlay) {
        self.image = image
        self.beforeImage = beforeImage
        self.showSplit = showSplit
        self.allowsSingleFingerPan = allowsSingleFingerPan
        self.onHoldOriginal = onHoldOriginal
        self.overlay = overlay
    }

    var body: some View {
        GeometryReader { geo in
            let base = CanvasMath.fit(imageSize: image?.size ?? .zero, in: geo.size)
            let frame = zoomedFrame(base)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)

                    if showSplit, let beforeImage {
                        splitView(before: beforeImage, frame: frame)
                    }

                    overlay(frame)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .coordinateSpace(.named(CanvasMath.space))
            .simultaneousGesture(magnifyGesture(base: base, size: geo.size))
            .gesture(panGesture(base: base, size: geo.size), including: (zoom > 1.01 && allowsSingleFingerPan) ? .all : .subviews)
            .onLongPressGesture(minimumDuration: 0.2, maximumDistance: 15, perform: {}, onPressingChanged: { pressing in
                onHoldOriginal?(pressing)
            })
            .overlay(alignment: .bottomTrailing) {
                if zoom > 1.01 {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            zoom = 1
                            pan = .zero
                        }
                    } label: {
                        Text("\(Int((zoom * 100).rounded()))%  Fit")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(10)
                }
            }
            .onChange(of: image?.size) { _, _ in
                pan = clampPan(pan, base: base, size: geo.size, zoom: zoom)
            }
        }
    }

    // MARK: Split

    @ViewBuilder
    private func splitView(before: UIImage, frame: CGRect) -> some View {
        let lineX = frame.minX + frame.width * split
        Image(uiImage: before)
            .resizable()
            .interpolation(.high)
            .frame(width: frame.width, height: frame.height)
            .mask(alignment: .leading) {
                Rectangle().frame(width: max(0, frame.width * split))
            }
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)

        Rectangle()
            .fill(Color.white)
            .frame(width: 2, height: frame.height)
            .position(x: lineX, y: frame.midY)
            .allowsHitTesting(false)

        Image(systemName: "arrow.left.and.right")
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .frame(width: 32, height: 32)
            .background(Circle().fill(Color.white))
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
            .position(x: lineX, y: frame.midY)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(CanvasMath.space))
                    .onChanged { drag in
                        guard frame.width > 0 else { return }
                        split = min(max((drag.location.x - frame.minX) / frame.width, 0.02), 0.98)
                    }
            )

        HStack {
            Text("Before")
            Spacer()
            Text("After")
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: frame.width)
        .position(x: frame.midX, y: max(frame.minY, 0) + 14)
        .allowsHitTesting(false)
    }

    // MARK: Zoom & pan

    private func zoomedFrame(_ base: CGRect) -> CGRect {
        let w = base.width * zoom, h = base.height * zoom
        return CGRect(x: base.midX + pan.width - w / 2, y: base.midY + pan.height - h / 2, width: w, height: h)
    }

    private func clampPan(_ proposed: CGSize, base: CGRect, size: CGSize, zoom: CGFloat) -> CGSize {
        let slack: CGFloat = 40
        let maxX = max(0, (base.width * zoom - size.width) / 2 + slack)
        let maxY = max(0, (base.height * zoom - size.height) / 2 + slack)
        guard zoom > 1.01 else { return .zero }
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func magnifyGesture(base: CGRect, size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? (zoom: zoom, pan: pan)
                if pinchStart == nil { pinchStart = start }
                let newZoom = min(max(start.zoom * value.magnification, 1), Self.maxZoom)
                // Keep the point between the fingers fixed while zooming.
                let anchor = value.startLocation
                let startCenter = CGPoint(x: base.midX + start.pan.width, y: base.midY + start.pan.height)
                let k = newZoom / start.zoom
                let center = CGPoint(x: anchor.x - (anchor.x - startCenter.x) * k,
                                     y: anchor.y - (anchor.y - startCenter.y) * k)
                zoom = newZoom
                pan = clampPan(CGSize(width: center.x - base.midX, height: center.y - base.midY),
                               base: base, size: size, zoom: newZoom)
            }
            .onEnded { _ in
                pinchStart = nil
                if zoom < 1.05 {
                    withAnimation(.easeOut(duration: 0.2)) {
                        zoom = 1
                        pan = .zero
                    }
                }
            }
    }

    private func panGesture(base: CGRect, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag in
                guard pinchStart == nil else { return }
                let start = panStart ?? pan
                if panStart == nil { panStart = start }
                pan = clampPan(CGSize(width: start.width + drag.translation.width,
                                      height: start.height + drag.translation.height),
                               base: base, size: size, zoom: zoom)
            }
            .onEnded { _ in panStart = nil }
    }
}

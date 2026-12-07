import SwiftUI

struct HistogramView: View {
    let histogram: Histogram
    var showsClipping = false

    var body: some View {
        Canvas { context, size in
            func area(_ bins: [Double]) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                let last = CGFloat(max(bins.count - 1, 1))
                for (i, value) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: size.width * CGFloat(i) / last,
                                             y: size.height * (1 - CGFloat(value))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                return path
            }
            context.blendMode = .screen
            context.fill(area(histogram.red), with: .color(Color.red.opacity(0.6)))
            context.fill(area(histogram.green), with: .color(Color.green.opacity(0.6)))
            context.fill(area(histogram.blue), with: .color(Color.blue.opacity(0.7)))
            context.blendMode = .normal
            context.fill(area(histogram.luma), with: .color(Color.white.opacity(0.18)))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
            clipIndicator(active: histogram.shadowClipping > 0.002, color: .blue)
        }
        .overlay(alignment: .topTrailing) {
            clipIndicator(active: histogram.highlightClipping > 0.002, color: .red)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(showsClipping ? Color.white.opacity(0.7) : Color.white.opacity(0.15), lineWidth: 1)
        )
        .accessibilityLabel("Histogram. Tap to toggle clipping warnings.")
    }

    private func clipIndicator(active: Bool, color: Color) -> some View {
        Circle()
            .fill(active ? color : Color.white.opacity(0.25))
            .frame(width: 7, height: 7)
            .padding(4)
    }
}

/// Draggable point curve. Tap to add a point; drag a point far up/down off the graph to remove it.
struct CurveEditor: View {
    @Binding var points: [CGPoint]
    var color: Color
    var histogram: [Double]?
    @Binding var selectedIndex: Int?
    var onCommit: () -> Void

    @State private var dragIndex: Int?
    @State private var removing = false

    init(points: Binding<[CGPoint]>, color: Color, histogram: [Double]? = nil,
         selectedIndex: Binding<Int?> = .constant(nil), onCommit: @escaping () -> Void) {
        self._points = points
        self.color = color
        self.histogram = histogram
        self._selectedIndex = selectedIndex
        self.onCommit = onCommit
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Rectangle().fill(Color.white.opacity(0.05))

                if let histogram {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: size.height))
                        let last = CGFloat(max(histogram.count - 1, 1))
                        for (i, value) in histogram.enumerated() {
                            path.addLine(to: CGPoint(x: size.width * CGFloat(i) / last,
                                                     y: size.height * (1 - CGFloat(value) * 0.9)))
                        }
                        path.addLine(to: CGPoint(x: size.width, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(Color.white.opacity(0.12))
                }

                Path { path in
                    for i in 1...3 {
                        let x = size.width * CGFloat(i) / 4
                        let y = size.height * CGFloat(i) / 4
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.12), lineWidth: 0.5)

                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                }
                .stroke(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))

                Path { path in
                    let table = CurveMath.table(points, count: 120)
                    for (i, value) in table.enumerated() {
                        let p = CGPoint(x: size.width * CGFloat(i) / 119, y: size.height * (1 - CGFloat(value)))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                }
                .stroke(color, lineWidth: 2)

                ForEach(points.indices, id: \.self) { i in
                    let isSelected = selectedIndex == i
                    Circle()
                        .fill(color)
                        .overlay(Circle().stroke(isSelected ? Color.white : Color.black.opacity(0.5), lineWidth: isSelected ? 2 : 1))
                        .frame(width: isSelected ? 15 : 12, height: isSelected ? 15 : 12)
                        .opacity(dragIndex == i && removing ? 0.3 : 1)
                        .position(viewPoint(points[i], size))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in handleDrag(drag, size: size) }
                    .onEnded { _ in
                        if let index = dragIndex, removing, index > 0, index < points.count - 1 {
                            points.remove(at: index)
                            selectedIndex = nil
                        }
                        dragIndex = nil
                        removing = false
                        onCommit()
                    }
            )
        }
    }

    private func viewPoint(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
    }

    private func curvePoint(_ location: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(location.x / max(size.width, 1), 0), 1),
                y: min(max(1 - location.y / max(size.height, 1), 0), 1))
    }

    private func handleDrag(_ drag: DragGesture.Value, size: CGSize) {
        if dragIndex == nil {
            // Grab the nearest point, or add a new one where the finger went down.
            let start = drag.startLocation
            var nearest: (index: Int, distance: CGFloat)?
            for (i, p) in points.enumerated() {
                let v = viewPoint(p, size)
                let d = hypot(v.x - start.x, v.y - start.y)
                if d < 24, d < (nearest?.distance ?? .greatestFiniteMagnitude) { nearest = (i, d) }
            }
            if let nearest {
                dragIndex = nearest.index
                selectedIndex = nearest.index
            } else {
                let p = curvePoint(start, size)
                guard p.x > 0.01, p.x < 0.99,
                      !points.contains(where: { abs($0.x - p.x) < 0.02 }) else { return }
                let insertAt = points.firstIndex(where: { $0.x > p.x }) ?? points.count
                points.insert(p, at: insertAt)
                dragIndex = insertAt
                selectedIndex = insertAt
            }
        }
        guard let index = dragIndex, points.indices.contains(index) else { return }

        // Dragging an inner point well outside the graph marks it for removal.
        let outside = drag.location.y < -30 || drag.location.y > size.height + 30
        removing = outside && index > 0 && index < points.count - 1

        var p = curvePoint(drag.location, size)
        if index == 0 {
            p.x = 0
        } else if index == points.count - 1 {
            p.x = 1
        } else {
            p.x = min(max(p.x, points[index - 1].x + 0.01), points[index + 1].x - 0.01)
        }
        points[index] = p
    }
}

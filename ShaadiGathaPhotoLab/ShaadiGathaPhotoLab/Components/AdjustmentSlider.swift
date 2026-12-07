import SwiftUI

enum SliderFormat {
    case integer, signed, ev, degrees

    func text(_ value: Double) -> String {
        switch self {
        case .integer:
            return "\(Int(value.rounded()))"
        case .signed:
            let v = Int(value.rounded())
            return v > 0 ? "+\(v)" : "\(v)"
        case .ev:
            return String(format: "%+.2f", value)
        case .degrees:
            return String(format: "%.1f°", value)
        }
    }

    func snapped(_ value: Double) -> Double {
        switch self {
        case .ev: return (value * 100).rounded() / 100
        case .degrees: return (value * 10).rounded() / 10
        default: return value.rounded()
        }
    }
}

/// Lightroom-style slider: drag anywhere on the track (relative), double-tap to reset.
/// Vertical drags are ignored so the panel can still scroll.
struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var defaultValue: Double = 0
    var format: SliderFormat = .signed
    var gradient: [Color]? = nil
    var onCommit: () -> Void = {}

    @State private var dragStart: Double?
    @State private var horizontal: Bool?

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100,
         defaultValue: Double = 0, format: SliderFormat = .signed, gradient: [Color]? = nil,
         onCommit: @escaping () -> Void = {}) {
        self.title = title
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.format = format
        self.gradient = gradient
        self.onCommit = onCommit
    }

    private var span: Double { range.upperBound - range.lowerBound }

    private func fraction(_ v: Double) -> CGFloat {
        CGFloat(min(max((v - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text(format.text(value))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(value == defaultValue ? Color.white.opacity(0.45) : Color.white)
            }
            GeometryReader { geo in
                let width = geo.size.width
                let current = fraction(value)
                let origin = fraction(defaultValue)
                ZStack(alignment: .leading) {
                    if let gradient {
                        Capsule()
                            .fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                            .frame(height: 4)
                    } else {
                        Capsule()
                            .fill(Color.white.opacity(0.2))
                            .frame(height: 3)
                        Rectangle()
                            .fill(Color.white.opacity(0.9))
                            .frame(width: abs(current - origin) * width, height: 3)
                            .offset(x: min(current, origin) * width)
                    }
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: current * width - 9)
                }
                .frame(width: width, height: 26)
                .contentShape(Rectangle())
                .simultaneousGesture(dragGesture(width: width))
                .onTapGesture(count: 2) {
                    value = defaultValue
                    onCommit()
                }
            }
            .frame(height: 26)
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { drag in
                if horizontal == nil {
                    horizontal = abs(drag.translation.width) >= abs(drag.translation.height)
                }
                guard horizontal == true, width > 0 else { return }
                if dragStart == nil { dragStart = value }
                var next = (dragStart ?? value) + Double(drag.translation.width / width) * span
                next = min(max(next, range.lowerBound), range.upperBound)
                // Gentle snap to the default value.
                if abs(next - defaultValue) < span * 0.012 { next = defaultValue }
                value = format.snapped(next)
            }
            .onEnded { _ in
                if horizontal == true { onCommit() }
                horizontal = nil
                dragStart = nil
            }
    }
}

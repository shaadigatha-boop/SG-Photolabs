import SwiftUI

/// Hue/saturation wheel for color grading. Angle = hue, distance from center = saturation.
struct ColorWheel: View {
    @Binding var hue: Double          // 0...360
    @Binding var saturation: Double   // 0...100
    var onCommit: () -> Void = {}

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let angle = CGFloat(hue * .pi / 180)
            let distance = CGFloat(saturation / 100) * radius
            ZStack {
                Color.clear
                Circle()
                    .fill(AngularGradient(colors: (0...12).map { Color(hue: Double($0) / 12, saturation: 0.85, brightness: 0.9) },
                                          center: .center))
                    .frame(width: size, height: size)
                    .position(center)
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.55), Color(white: 0.55).opacity(0)],
                                         center: .center, startRadius: 0, endRadius: radius))
                    .frame(width: size, height: size)
                    .position(center)
                Circle()
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    .frame(width: size, height: size)
                    .position(center)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .position(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let dx = drag.location.x - center.x
                        let dy = drag.location.y - center.y
                        var degrees = atan2(dy, dx) * 180 / .pi
                        if degrees < 0 { degrees += 360 }
                        hue = Double(degrees)
                        saturation = Double(min(1, hypot(dx, dy) / radius) * 100).rounded()
                    }
                    .onEnded { _ in onCommit() }
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

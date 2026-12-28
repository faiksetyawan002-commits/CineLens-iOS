import SwiftUI

/// Displays the live Rack Focus target reticle plus saved A and B follow-focus pins.
struct FocusReticleView: View {
    let imageRect: CGRect
    let currentPoint: CGPoint
    let markA: FocusMark?
    let markB: FocusMark?
    let isAnimating: Bool
    let bokehEnabled: Bool
    let aperture: Float
    let trackingMode: FocusTrackingMode

    var body: some View {
        ZStack {
            // Persistent Mark A pin
            if let markA {
                focusMarkPin(label: "A", color: .cyan, point: screenPoint(for: markA.normalizedPoint))
            }

            // Persistent Mark B pin
            if let markB {
                focusMarkPin(label: "B", color: .orange, point: screenPoint(for: markB.normalizedPoint))
            }

            // Active Cinema Focus Reticle
            let pos = screenPoint(for: currentPoint)
            VStack(spacing: 4) {
                ZStack {
                    ReticleBracketsShape()
                        .stroke(
                            isAnimating ? Color.amberCinema : Color.amberCinema.opacity(0.9),
                            style: StrokeStyle(lineWidth: isAnimating ? 2.2 : 1.6, lineCap: .round)
                        )
                        .frame(width: isAnimating ? 68 : 58, height: isAnimating ? 68 : 58)

                    Circle()
                        .fill(Color.amberCinema)
                        .frame(width: 4, height: 4)
                }

                HStack(spacing: 4) {
                    Text(isAnimating ? "PULLING" : trackingMode.label)
                    if bokehEnabled {
                        Text(String(format: "f/%.1f", aperture))
                    }
                }
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.amberCinema.opacity(0.92))
                .clipShape(Capsule())
            }
            .position(pos)
            .animation(.easeOut(duration: 0.14), value: isAnimating)
        }
        .allowsHitTesting(false)
    }

    private func screenPoint(for normalized: CGPoint) -> CGPoint {
        CGPoint(
            x: imageRect.minX + normalized.x * imageRect.width,
            y: imageRect.minY + normalized.y * imageRect.height
        )
    }

    private func focusMarkPin(label: String, color: Color, point: CGPoint) -> some View {
        ZStack {
            Circle()
                .stroke(color, lineWidth: 1.5)
                .background(Circle().fill(color.opacity(0.22)))
                .frame(width: 24, height: 24)
            Text(label)
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundColor(.white)
        }
        .position(point)
    }
}

private struct ReticleBracketsShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let len: CGFloat = min(rect.width, rect.height) * 0.28

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        // Top-right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))

        return path
    }
}

extension Color {
    static let amberCinema = Color(red: 0.96, green: 0.69, blue: 0.18)
}

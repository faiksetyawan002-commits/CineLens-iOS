import SwiftUI

/// Renders cinema aspect ratio masks (e.g. 2.39:1 Anamorphic, 16:9, 9:16)
/// and composition grid guides cleanly aligned with the active image rectangle.
struct FramingOverlayView: View {
    let imageRect: CGRect
    let aspectRatio: AspectRatioPreset
    let burnAspectMask: Bool
    let gridType: GridOverlayType

    var body: some View {
        let activeRect = computeAspectFrameRect()

        ZStack {
            // Cinema letterbox / pillarbox bars outside the target aspect area
            if aspectRatio != .full {
                Path { path in
                    path.addRect(imageRect)
                    path.addRect(activeRect)
                }
                .fill(
                    Color.black.opacity(burnAspectMask ? 0.96 : 0.72),
                    style: FillStyle(eoFill: true)
                )
                .animation(.easeInOut(duration: 0.22), value: aspectRatio)

                // Thin viewfinder frame outline
                Rectangle()
                    .path(in: activeRect)
                    .stroke(Color.white.opacity(0.28), lineWidth: 0.75)
            }

            // Composition grid inside the active cinema frame
            if gridType != .none {
                gridPath(in: activeRect)
                    .stroke(Color.white.opacity(0.24), lineWidth: 0.7)
            }

            // Corner cinema sensor tick marks
            cornerTicks(in: activeRect)
                .stroke(Color.white.opacity(0.45), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }

    private func computeAspectFrameRect() -> CGRect {
        guard imageRect.width > 0, imageRect.height > 0,
              let targetRatio = aspectRatio.landscapeRatio else {
            return imageRect
        }

        let currentRatio = imageRect.width / imageRect.height
        if currentRatio < targetRatio {
            let newH = imageRect.width / targetRatio
            let yOffset = (imageRect.height - newH) * 0.5
            return CGRect(x: imageRect.minX, y: imageRect.minY + yOffset, width: imageRect.width, height: newH)
        } else if currentRatio > targetRatio {
            let newW = imageRect.height * targetRatio
            let xOffset = (imageRect.width - newW) * 0.5
            return CGRect(x: imageRect.minX + xOffset, y: imageRect.minY, width: newW, height: imageRect.height)
        }
        return imageRect
    }

    private func gridPath(in rect: CGRect) -> Path {
        var path = Path()
        switch gridType {
        case .none:
            break
        case .thirds:
            for i in 1...2 {
                let x = rect.minX + rect.width * CGFloat(i) / 3.0
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))

                let y = rect.minY + rect.height * CGFloat(i) / 3.0
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        case .goldenRatio:
            let phiA: CGFloat = 0.382
            let phiB: CGFloat = 0.618
            for ratio in [phiA, phiB] {
                let x = rect.minX + rect.width * ratio
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))

                let y = rect.minY + rect.height * ratio
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        case .crosshair:
            let cx = rect.midX
            let cy = rect.midY
            let arm: CGFloat = 14
            path.move(to: CGPoint(x: cx - arm, y: cy))
            path.addLine(to: CGPoint(x: cx + arm, y: cy))
            path.move(to: CGPoint(x: cx, y: cy - arm))
            path.addLine(to: CGPoint(x: cx, y: cy + arm))
        }
        return path
    }

    private func cornerTicks(in rect: CGRect) -> Path {
        var path = Path()
        let len: CGFloat = 12
        let inset: CGFloat = 8
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > len * 2, r.height > len * 2 else { return path }

        // Top-Left
        path.move(to: CGPoint(x: r.minX, y: r.minY + len))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + len, y: r.minY))

        // Top-Right
        path.move(to: CGPoint(x: r.maxX - len, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + len))

        // Bottom-Right
        path.move(to: CGPoint(x: r.maxX, y: r.maxY - len))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX - len, y: r.maxY))

        // Bottom-Left
        path.move(to: CGPoint(x: r.minX + len, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - len))

        return path
    }
}

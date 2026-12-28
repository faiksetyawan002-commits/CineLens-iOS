import CoreImage
import MetalKit
import SwiftUI

/// High-performance Metal-backed live camera preview using CoreImage `CIRenderDestination`.
struct MetalPreviewView: UIViewRepresentable {
    @ObservedObject var cameraManager: CameraManager
    var onImageRectChange: ((CGRect) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(cameraManager: cameraManager, onImageRectChange: onImageRectChange)
    }

    func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.device = cameraManager.imageProcessor.metalDevice ?? MTLCreateSystemDefaultDevice()
        mtkView.framebufferOnly = false
        mtkView.isPaused = false
        mtkView.enableSetNeedsDisplay = false
        mtkView.preferredFramesPerSecond = 60
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 1.0)
        mtkView.contentMode = .scaleAspectFit
        mtkView.delegate = context.coordinator

        cameraManager.onPreviewImage = { [weak coordinator = context.coordinator] ciImage in
            coordinator?.updateImage(ciImage)
        }

        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.onImageRectChange = onImageRectChange
    }

    /// Maps a SwiftUI tap location inside `viewSize` into normalized `(0...1, 0...1)` coordinates
    /// relative to the displayed camera frame rect.
    static func normalizedPoint(
        for tapLocation: CGPoint,
        in imageRect: CGRect
    ) -> CGPoint? {
        guard imageRect.width > 1, imageRect.height > 1 else { return nil }
        let nx = (tapLocation.x - imageRect.minX) / imageRect.width
        let ny = (tapLocation.y - imageRect.minY) / imageRect.height
        guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
        return CGPoint(x: nx, y: ny)
    }

    static func computeDisplayRect(imageSize: CGSize, in viewSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, viewSize.width > 0, viewSize.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }
        let scale = min(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let drawnW = imageSize.width * scale
        let drawnH = imageSize.height * scale
        let originX = (viewSize.width - drawnW) * 0.5
        let originY = (viewSize.height - drawnH) * 0.5
        return CGRect(x: originX, y: originY, width: drawnW, height: drawnH)
    }

    final class Coordinator: NSObject, MTKViewDelegate, @unchecked Sendable {
        private let ciContext: CIContext
        private let commandQueue: MTLCommandQueue?
        private let lock = NSLock()
        private var latestImage: CIImage?
        private var frameVersion: UInt64 = 0
        private var lastDrawnVersion: UInt64 = 0
        private var lastReportedImageSize: CGSize = .zero
        private var lastReportedViewSize: CGSize = .zero

        var onImageRectChange: ((CGRect) -> Void)?

        init(cameraManager: CameraManager, onImageRectChange: ((CGRect) -> Void)?) {
            self.ciContext = cameraManager.imageProcessor.ciContext
            self.commandQueue = cameraManager.imageProcessor.metalDevice?.makeCommandQueue()
            self.onImageRectChange = onImageRectChange
            super.init()
        }

        nonisolated func updateImage(_ image: CIImage) {
            lock.lock()
            latestImage = image
            frameVersion &+= 1
            lock.unlock()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            lock.lock()
            guard let image = latestImage, frameVersion != lastDrawnVersion else {
                lock.unlock()
                return
            }
            let currentVersion = frameVersion
            lock.unlock()

            guard let drawable = view.currentDrawable,
                  let commandBuffer = commandQueue?.makeCommandBuffer() else {
                return
            }

            let drawableSize = view.drawableSize
            guard drawableSize.width > 0, drawableSize.height > 0 else { return }

            let extent = image.extent
            guard extent.width > 0, extent.height > 0 else { return }

            // Report exact display rect in points so SwiftUI reticles & aspect masks align 1:1
            let viewSize = view.bounds.size
            if extent.size != lastReportedImageSize || viewSize != lastReportedViewSize {
                lastReportedImageSize = extent.size
                lastReportedViewSize = viewSize
                let rect = MetalPreviewView.computeDisplayRect(imageSize: extent.size, in: viewSize)
                DispatchQueue.main.async { [weak self] in
                    self?.onImageRectChange?(rect)
                }
            }

            let scale = min(drawableSize.width / extent.width, drawableSize.height / extent.height)
            let scaledW = extent.width * scale
            let scaledH = extent.height * scale
            let offsetX = (drawableSize.width - scaledW) * 0.5
            let offsetY = (drawableSize.height - scaledH) * 0.5

            let transformed = image
                .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

            let background = CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 1.0))
                .cropped(to: CGRect(origin: .zero, size: drawableSize))
            let composited = transformed.composited(over: background)

            let destination = CIRenderDestination(
                width: Int(drawableSize.width),
                height: Int(drawableSize.height),
                pixelFormat: view.colorPixelFormat,
                commandBuffer: commandBuffer,
                mtlTextureProvider: { drawable.texture }
            )

            do {
                _ = try ciContext.startTask(toRender: composited, to: destination)
                commandBuffer.present(drawable)
                commandBuffer.commit()

                lock.lock()
                lastDrawnVersion = currentVersion
                lock.unlock()
            } catch {
                // Skip frame on transient Metal error
            }
        }
    }
}

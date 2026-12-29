import CoreImage
import Foundation
import Metal

/// GPU-accelerated Core Image processor for real-time bokeh, 3D LUT color grading,
/// halation, vignette, focus peaking, exposure zebra overlays, and luma histograms.
final class CinematicImageProcessor: @unchecked Sendable {
    let metalDevice: MTLDevice?
    let ciContext: CIContext
    let colorSpace: CGColorSpace

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.metalDevice = device
        self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        if let device {
            self.ciContext = CIContext(
                mtlDevice: device,
                options: [
                    .cacheIntermediates: false,
                    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? self.colorSpace
                ]
            )
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    struct ProcessedFrame {
        let recordingImage: CIImage?
        let previewImage: CIImage
    }

    /// Downscales high-resolution camera frames cleanly for responsive real-time GPU preview.
    func downscaleForPreviewIfNeeded(
        _ image: CIImage,
        maxLongEdge: CGFloat = 960
    ) -> (image: CIImage, scale: CGFloat) {
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        guard longEdge > maxLongEdge, longEdge > 0 else {
            return (image, 1.0)
        }
        let scale = maxLongEdge / longEdge
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return (scaled, scale)
    }

    func process(
        sourceImage: CIImage,
        blurMask: CIImage?,
        params: RenderParameters,
        blurRadiusScale: CGFloat = 1.0,
        highQualityPhotoBlur: Bool = false,
        includeViewfinderOverlays: Bool,
        includeRecordingOutput: Bool = true
    ) -> ProcessedFrame {
        let extent = sourceImage.extent
        var working = sourceImage

        // 1. Bokeh Blur driven by RackFocusEngine CoC matte
        let radius = params.effectiveBlurRadius * Double(blurRadiusScale)
        if radius > 0.2, let blurMask {
            if highQualityPhotoBlur, let variableBlur = CIFilter(name: "CIMaskedVariableBlur") {
                variableBlur.setValue(working.clampedToExtent(), forKey: kCIInputImageKey)
                variableBlur.setValue(blurMask, forKey: "inputMask")
                variableBlur.setValue(radius, forKey: kCIInputRadiusKey)
                if let blurred = variableBlur.outputImage?.cropped(to: extent) {
                    working = blurred
                }
            } else {
                // Fast real-time GPU bokeh: separable Gaussian blur at 0.5x scale + CIBlendWithMask (~10x faster)
                let halfScale: CGFloat = 0.5
                let halfRes = working
                    .clampedToExtent()
                    .transformed(by: CGAffineTransform(scaleX: halfScale, y: halfScale))
                let blurredHalf = halfRes.applyingGaussianBlur(sigma: max(1.0, radius * 0.42))
                let blurredFull = blurredHalf
                    .transformed(by: CGAffineTransform(scaleX: 2.0, y: 2.0))
                    .cropped(to: extent)

                if let blend = CIFilter(name: "CIBlendWithMask") {
                    blend.setValue(blurredFull, forKey: kCIInputImageKey)
                    blend.setValue(working, forKey: kCIInputBackgroundImageKey)
                    blend.setValue(blurMask, forKey: kCIInputMaskImageKey)
                    if let blended = blend.outputImage?.cropped(to: extent) {
                        working = blended
                    }
                }
            }
        }

        // 2. Subtle Cinema Halation / Highlight Bloom
        if params.halationAmount > 0.01, let bloom = CIFilter(name: "CIBloom") {
            bloom.setValue(working.clampedToExtent(), forKey: kCIInputImageKey)
            bloom.setValue(10.0, forKey: kCIInputRadiusKey)
            bloom.setValue(params.halationAmount * 0.42, forKey: kCIInputIntensityKey)
            if let bloomed = bloom.outputImage?.cropped(to: extent) {
                working = bloomed
            }
        }

        // 3. 3D Film LUT Color Grading with adjustable blend intensity
        if params.lutPreset != .natural,
           params.lutIntensity > 0.01,
           let cubeFilter = LUTGenerator.shared.makeColorCubeFilter(for: params.lutPreset) {
            cubeFilter.setValue(working, forKey: kCIInputImageKey)
            if let graded = cubeFilter.outputImage {
                if params.lutIntensity >= 0.99 {
                    working = graded
                } else if let dissolve = CIFilter(name: "CIDissolveTransition") {
                    dissolve.setValue(working, forKey: kCIInputImageKey)
                    dissolve.setValue(graded, forKey: kCIInputTargetImageKey)
                    dissolve.setValue(params.lutIntensity, forKey: kCIInputTimeKey)
                    if let blended = dissolve.outputImage?.cropped(to: extent) {
                        working = blended
                    }
                }
            }
        }

        // 4. Optical Cinema Vignette
        if params.vignetteAmount > 0.01, let vignette = CIFilter(name: "CIVignette") {
            vignette.setValue(working, forKey: kCIInputImageKey)
            vignette.setValue(params.vignetteAmount * 1.15, forKey: kCIInputIntensityKey)
            vignette.setValue(1.55, forKey: kCIInputRadiusKey)
            if let vignetted = vignette.outputImage?.cropped(to: extent) {
                working = vignetted
            }
        }

        // 5. Optional Cinema Aspect Ratio Letterbox burn-in for recording/export
        let recordingClean: CIImage?
        if includeRecordingOutput {
            if params.burnAspectMask, params.aspectRatio != .full {
                recordingClean = applyLetterboxMask(to: working, preset: params.aspectRatio)
            } else {
                recordingClean = working
            }
        } else {
            recordingClean = nil
        }

        // 6. Preview-only technical overlays (Focus Peaking & Exposure Zebras)
        var preview = working
        if includeViewfinderOverlays {
            if params.focusPeakingEnabled {
                preview = applyFocusPeakingOverlay(over: preview, source: working)
            }
            if params.zebraEnabled {
                preview = applyZebraOverlay(over: preview, source: working)
            }
        }

        return ProcessedFrame(recordingImage: recordingClean, previewImage: preview)
    }

    func computeLumaHistogram(from image: CIImage, bins: Int = 32) -> [Float] {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else {
            return Array(repeating: 0, count: bins)
        }

        let sampleW = 32
        let sampleH = 18
        let sx = CGFloat(sampleW) / extent.width
        let sy = CGFloat(sampleH) / extent.height
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        var buffer = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        ciContext.render(
            scaled,
            toBitmap: &buffer,
            rowBytes: sampleW * 4,
            bounds: CGRect(x: 0, y: 0, width: sampleW, height: sampleH),
            format: .RGBA8,
            colorSpace: colorSpace
        )

        var counts = [Int](repeating: 0, count: bins)
        let totalPixels = sampleW * sampleH
        for i in 0..<totalPixels {
            let base = i * 4
            let r = Float(buffer[base]) / 255.0
            let g = Float(buffer[base + 1]) / 255.0
            let b = Float(buffer[base + 2]) / 255.0
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let bin = max(0, min(bins - 1, Int(luma * Float(bins - 1))))
            counts[bin] += 1
        }

        let maxCount = max(1, counts.max() ?? 1)
        return counts.map { Float($0) / Float(maxCount) }
    }

    // MARK: - Technical Overlays & Letterbox

    private func applyFocusPeakingOverlay(over base: CIImage, source: CIImage) -> CIImage {
        let extent = source.extent
        guard let edges = CIFilter(name: "CIEdges"),
              let matrix = CIFilter(name: "CIColorMatrix") else {
            return base
        }

        edges.setValue(source.clampedToExtent(), forKey: kCIInputImageKey)
        edges.setValue(7.5, forKey: kCIInputIntensityKey)
        guard let edgeOutput = edges.outputImage?.cropped(to: extent) else { return base }

        // Map strong edges to vivid emerald green alpha overlay
        matrix.setValue(edgeOutput, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0.35, y: 0.95, z: 0.35, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0.35, y: 0.70, z: 0.20, w: 0), forKey: "inputAVector")
        matrix.setValue(CIVector(x: 0, y: 0.2, z: 0, w: -0.18), forKey: "inputBiasVector")

        guard let tintedEdges = matrix.outputImage?.cropped(to: extent) else { return base }
        return tintedEdges.composited(over: base)
    }

    private func applyZebraOverlay(over base: CIImage, source: CIImage) -> CIImage {
        let extent = source.extent
        guard let threshold = CIFilter(name: "CIColorThreshold"),
              let stripes = CIFilter(name: "CIStripesGenerator"),
              let maskFilter = CIFilter(name: "CIBlendWithMask") else {
            return base
        }

        threshold.setValue(source, forKey: kCIInputImageKey)
        threshold.setValue(0.93, forKey: "inputThreshold")
        guard let highlightMask = threshold.outputImage?.cropped(to: extent) else { return base }

        stripes.setValue(CIColor(red: 1.0, green: 0.22, blue: 0.18, alpha: 0.65), forKey: "inputColor0")
        stripes.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 0), forKey: "inputColor1")
        stripes.setValue(10.0, forKey: "inputWidth")
        stripes.setValue(1.0, forKey: "inputSharpness")

        guard let stripeImage = stripes.outputImage?
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
            .cropped(to: extent) else {
            return base
        }

        let redWarn = stripeImage.composited(over: base)
        maskFilter.setValue(redWarn, forKey: kCIInputImageKey)
        maskFilter.setValue(base, forKey: kCIInputBackgroundImageKey)
        maskFilter.setValue(highlightMask, forKey: kCIInputMaskImageKey)
        return maskFilter.outputImage?.cropped(to: extent) ?? base
    }

    private func applyLetterboxMask(to image: CIImage, preset: AspectRatioPreset) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, let targetRatio = preset.landscapeRatio else {
            return image
        }

        let currentRatio = extent.width / extent.height

        var visibleRect = extent
        if currentRatio < targetRatio {
            // Frame is taller than target (common for 2.39:1 on 16:9 or portrait)
            let newHeight = extent.width / targetRatio
            let yOffset = (extent.height - newHeight) / 2.0
            visibleRect = CGRect(x: extent.minX, y: extent.minY + yOffset, width: extent.width, height: newHeight)
        } else if currentRatio > targetRatio {
            let newWidth = extent.height * targetRatio
            let xOffset = (extent.width - newWidth) / 2.0
            visibleRect = CGRect(x: extent.minX + xOffset, y: extent.minY, width: newWidth, height: extent.height)
        }

        let blackBackground = CIImage(color: .black).cropped(to: extent)
        let croppedCenter = image.cropped(to: visibleRect)
        return croppedCenter.composited(over: blackBackground)
    }
}

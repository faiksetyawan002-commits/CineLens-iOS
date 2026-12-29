@preconcurrency import AVFoundation
import CoreImage
import Foundation
import Vision

/// Thread-safe rack focus controller and multi-source depth/CoC matte generator.
/// Supports:
/// 1. Hardware AVDepthData disparity (Dual / Triple / TrueDepth cameras)
/// 2. Neural subject segmentation fallback (VNGeneratePersonSegmentationRequest)
/// 3. Smooth optical radial focal-plane fallback for single-lens / Simulator environments
final class RackFocusEngine: @unchecked Sendable {
    struct FocusSnapshot: Sendable {
        let currentPoint: CGPoint
        let currentDisparity: Float
        let markA: FocusMark?
        let markB: FocusMark?
        let activeMarkLabel: String?
        let isAnimating: Bool
        let depthSource: DepthSourceMode
    }

    private let lock = NSLock()
    private let visionQueue = DispatchQueue(label: "com.cinelens.visionQueue", qos: .userInitiated)

    private var currentPoint = CGPoint(x: 0.5, y: 0.5)
    private var currentDisparity: Float = 0.45

    private var startPoint = CGPoint(x: 0.5, y: 0.5)
    private var targetPoint = CGPoint(x: 0.5, y: 0.5)
    private var startDisparity: Float = 0.45
    private var targetDisparity: Float = 0.45

    private var isAnimating = false
    private var transitionProgress: Double = 1.0
    private var transitionDuration: Double = 1.2
    private var lastFrameTimestamp: CFTimeInterval = 0

    private var markA: FocusMark?
    private var markB: FocusMark?
    private var activeMarkLabel: String?
    private var pendingDisparitySampleAtTarget = false

    private var latestDepthSource: DepthSourceMode = .opticalFallback
    private var maskBufferPool: CVPixelBufferPool?
    private var maskPoolSize: (width: Int, height: Int) = (0, 0)

    // Async neural fallback state (never blocks capture queue)
    private var isVisionBusy = false
    private var lastVisionTimestamp: CFTimeInterval = 0
    private var cachedPersonMaskImage: CIImage?
    private var cachedPersonGrid: [UInt8] = []
    private let personGridDim = 16
    private let personSegmentationRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .fast
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()

    init() {}

    // MARK: - Public Controls

    func snapshot() -> FocusSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return FocusSnapshot(
            currentPoint: currentPoint,
            currentDisparity: currentDisparity,
            markA: markA,
            markB: markB,
            activeMarkLabel: activeMarkLabel,
            isAnimating: isAnimating,
            depthSource: latestDepthSource
        )
    }

    func triggerTapFocus(at normalizedPoint: CGPoint, latestDepthData: AVDepthData?, duration: Double) {
        let clampedPoint = CGPoint(
            x: max(0.02, min(0.98, normalizedPoint.x)),
            y: max(0.02, min(0.98, normalizedPoint.y))
        )

        let sampled = latestDepthData.flatMap { sampleDisparity(from: $0, at: clampedPoint) }

        lock.lock()
        startPoint = currentPoint
        targetPoint = clampedPoint
        startDisparity = currentDisparity
        if let sampled {
            targetDisparity = sampled
            pendingDisparitySampleAtTarget = false
        } else {
            // Keep disparity ready to sample on next frame if depth arrives slightly later
            pendingDisparitySampleAtTarget = true
        }
        transitionProgress = 0.0
        transitionDuration = max(0.25, duration)
        isAnimating = true
        activeMarkLabel = nil
        lock.unlock()
    }

    func setManualFocusDisparity(_ disparity: Float) {
        lock.lock()
        let clamped = max(0.02, min(2.5, disparity))
        currentDisparity = clamped
        targetDisparity = clamped
        isAnimating = false
        transitionProgress = 1.0
        activeMarkLabel = nil
        lock.unlock()
    }

    func saveMarkA() -> FocusMark {
        lock.lock()
        let mark = FocusMark(normalizedPoint: currentPoint, disparity: currentDisparity, label: "A")
        markA = mark
        activeMarkLabel = "A"
        lock.unlock()
        return mark
    }

    func saveMarkB() -> FocusMark {
        lock.lock()
        let mark = FocusMark(normalizedPoint: currentPoint, disparity: currentDisparity, label: "B")
        markB = mark
        activeMarkLabel = "B"
        lock.unlock()
        return mark
    }

    func clearMarks() {
        lock.lock()
        markA = nil
        markB = nil
        activeMarkLabel = nil
        lock.unlock()
    }

    @discardableResult
    func pullToMark(_ label: String, duration: Double) -> FocusMark? {
        lock.lock()
        let destination: FocusMark? = (label == "A") ? markA : markB
        guard let dest = destination else {
            lock.unlock()
            return nil
        }

        startPoint = currentPoint
        startDisparity = currentDisparity
        targetPoint = dest.normalizedPoint
        targetDisparity = dest.disparity
        transitionProgress = 0.0
        transitionDuration = max(0.25, duration)
        isAnimating = true
        pendingDisparitySampleAtTarget = false
        activeMarkLabel = label
        lock.unlock()
        return dest
    }

    @discardableResult
    func toggleABPull(duration: Double) -> FocusMark? {
        lock.lock()
        let nextLabel: String
        if activeMarkLabel == "A", markB != nil {
            nextLabel = "B"
        } else if markA != nil {
            nextLabel = "A"
        } else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        return pullToMark(nextLabel, duration: duration)
    }

    // MARK: - Frame Step & Blur Mask Generation

    func buildBlurMask(
        for pixelBuffer: CVPixelBuffer,
        targetExtent: CGRect,
        depthData: AVDepthData?,
        params: RenderParameters,
        timestamp: CFTimeInterval
    ) -> (mask: CIImage?, snapshot: FocusSnapshot) {
        updateAnimationState(timestamp: timestamp, depthData: depthData)

        let snap = snapshot()
        guard params.bokehEnabled, params.effectiveBlurRadius > 0.2 else {
            return (nil, snap)
        }

        // 1. Hardware depth disparity path (Dual / Triple / TrueDepth)
        if let depthData, let hardwareMask = makeHardwareDisparityMask(
            depthData: depthData,
            targetExtent: targetExtent,
            focusDisparity: snap.currentDisparity,
            aperture: params.aperture,
            blurSigma: 4.5
        ) {
            lock.lock()
            latestDepthSource = .hardwareDepth
            lock.unlock()
            return (hardwareMask, snapshot())
        }

        // 2. Neural subject segmentation / tracking path (runs asynchronously on visionQueue)
        scheduleNeuralFallbackIfReady(
            pixelBuffer: pixelBuffer,
            trackingEnabled: params.focusTrackingMode == .autoSubject,
            timestamp: timestamp
        )

        lock.lock()
        let personMask = cachedPersonMaskImage
        let personGrid = cachedPersonGrid
        lock.unlock()

        if let personMask {
            let focusOnPerson = isFocusPointOnPerson(grid: personGrid, normalizedPoint: snap.currentPoint)
            let preparedMask: CIImage = focusOnPerson
                ? personMask.applyingFilter("CIColorInvert")
                : personMask

            // Feather at low native mask resolution BEFORE upscaling to targetExtent
            let featheredSmall = preparedMask
                .clampedToExtent()
                .applyingGaussianBlur(sigma: 1.8)
                .cropped(to: personMask.extent)
            let scaledMask = scaleMask(featheredSmall, to: targetExtent)

            lock.lock()
            latestDepthSource = .neuralPerson
            lock.unlock()
            return (scaledMask, snapshot())
        }

        // 3. Optical radial focal plane fallback
        let radialMask = makeOpticalRadialMask(
            targetExtent: targetExtent,
            normalizedCenter: snap.currentPoint,
            aperture: params.aperture
        )
        lock.lock()
        latestDepthSource = .opticalFallback
        lock.unlock()
        return (radialMask, snapshot())
    }

    // MARK: - Private Helpers

    private func updateAnimationState(timestamp: CFTimeInterval, depthData: AVDepthData?) {
        lock.lock()
        let dt: Double
        if lastFrameTimestamp > 0 && timestamp > lastFrameTimestamp {
            dt = min(0.1, timestamp - lastFrameTimestamp)
        } else {
            dt = 1.0 / 30.0
        }
        lastFrameTimestamp = timestamp

        let needsSample = pendingDisparitySampleAtTarget
        let targetPt = targetPoint
        lock.unlock()

        if needsSample, let depthData, let sampled = sampleDisparity(from: depthData, at: targetPt) {
            lock.lock()
            targetDisparity = sampled
            pendingDisparitySampleAtTarget = false
            lock.unlock()
        }

        lock.lock()
        if isAnimating {
            transitionProgress = min(1.0, transitionProgress + dt / max(0.25, transitionDuration))
            // Smoothstep / cubic ease-in-out for cinema follow-focus motor feel
            let t = transitionProgress
            let eased = t * t * (3.0 - 2.0 * t)

            currentPoint = CGPoint(
                x: startPoint.x + (targetPoint.x - startPoint.x) * eased,
                y: startPoint.y + (targetPoint.y - startPoint.y) * eased
            )
            currentDisparity = startDisparity + (targetDisparity - startDisparity) * Float(eased)

            if transitionProgress >= 1.0 {
                isAnimating = false
                currentPoint = targetPoint
                currentDisparity = targetDisparity
            }
        }
        lock.unlock()
    }

    func sampleDisparity(from depthData: AVDepthData, at normalizedPoint: CGPoint) -> Float? {
        let converted: AVDepthData
        if depthData.depthDataType == kCVPixelFormatType_DisparityFloat32 {
            converted = depthData
        } else {
            converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        }

        let map = converted.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(map) else { return nil }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        let floatStride = bytesPerRow / MemoryLayout<Float32>.stride
        let ptr = baseAddress.assumingMemoryBound(to: Float32.self)

        let centerX = max(0, min(width - 1, Int(normalizedPoint.x * CGFloat(width))))
        let centerY = max(0, min(height - 1, Int(normalizedPoint.y * CGFloat(height))))

        var samples: [Float] = []
        samples.reserveCapacity(25)

        for dy in -2...2 {
            let y = max(0, min(height - 1, centerY + dy))
            for dx in -2...2 {
                let x = max(0, min(width - 1, centerX + dx))
                let val = ptr[y * floatStride + x]
                if val.isFinite && val > 0.01 {
                    samples.append(val)
                }
            }
        }

        guard !samples.isEmpty else { return nil }
        samples.sort()
        return samples[samples.count / 2]
    }

    func makeHardwareDisparityMask(
        depthData: AVDepthData,
        targetExtent: CGRect,
        focusDisparity: Float,
        aperture: Float,
        blurSigma: Double = 4.5
    ) -> CIImage? {
        let converted: AVDepthData
        if depthData.depthDataType == kCVPixelFormatType_DisparityFloat32 {
            converted = depthData
        } else {
            converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        }

        let disparityMap = converted.depthDataMap
        let width = CVPixelBufferGetWidth(disparityMap)
        let height = CVPixelBufferGetHeight(disparityMap)
        guard width > 0, height > 0 else { return nil }

        guard let maskBuffer = dequeueMaskBuffer(width: width, height: height) else {
            return nil
        }

        CVPixelBufferLockBaseAddress(disparityMap, .readOnly)
        CVPixelBufferLockBaseAddress(maskBuffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(disparityMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(maskBuffer, [])
        }

        guard let srcBase = CVPixelBufferGetBaseAddress(disparityMap),
              let dstBase = CVPixelBufferGetBaseAddress(maskBuffer) else {
            return nil
        }

        let srcStride = CVPixelBufferGetBytesPerRow(disparityMap) / MemoryLayout<Float32>.stride
        let dstStride = CVPixelBufferGetBytesPerRow(maskBuffer)
        let srcPtr = srcBase.assumingMemoryBound(to: Float32.self)
        let dstPtr = dstBase.assumingMemoryBound(to: UInt8.self)

        // Aperture-controlled Depth of Field window
        let apertureNorm = max(0.0, min(1.0, (aperture - 1.4) / 14.6))
        let deadzone: Float = 0.02 + apertureNorm * 0.24
        let falloffWidth: Float = 0.11 + apertureNorm * 0.36

        for y in 0..<height {
            let srcRow = srcPtr.advanced(by: y * srcStride)
            let dstRow = dstPtr.advanced(by: y * dstStride)
            for x in 0..<width {
                let d = srcRow[x]
                let coc: Float
                if d.isFinite && d > 0.005 {
                    let delta = abs(d - focusDisparity)
                    let t = max(0.0, min(1.0, (delta - deadzone) / falloffWidth))
                    coc = t * t * (3.0 - 2.0 * t)
                } else {
                    coc = 0.35
                }
                dstRow[x] = UInt8(max(0, min(255, Int(coc * 255.0))))
            }
        }

        // Feather small disparity mask BEFORE upscaling so blur cost is negligible
        let rawMask = CIImage(cvPixelBuffer: maskBuffer)
        let smallFeathered = rawMask
            .clampedToExtent()
            .applyingGaussianBlur(sigma: min(2.0, blurSigma * 0.35))
            .cropped(to: rawMask.extent)
        return scaleMask(smallFeathered, to: targetExtent)
    }

    private func scheduleNeuralFallbackIfReady(
        pixelBuffer: CVPixelBuffer,
        trackingEnabled: Bool,
        timestamp: CFTimeInterval
    ) {
        lock.lock()
        let interval = trackingEnabled ? 0.08 : 0.12
        let shouldRun = !isVisionBusy && (timestamp - lastVisionTimestamp >= interval || lastVisionTimestamp == 0)
        if shouldRun {
            isVisionBusy = true
            lastVisionTimestamp = timestamp
        }
        lock.unlock()

        guard shouldRun else { return }

        visionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.isVisionBusy = false
                self.lock.unlock()
            }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            var requests: [VNRequest] = [self.personSegmentationRequest]

            let faceRequest: VNDetectFaceRectanglesRequest?
            if trackingEnabled {
                let faceReq = VNDetectFaceRectanglesRequest()
                requests.append(faceReq)
                faceRequest = faceReq
            } else {
                faceRequest = nil
            }

            do {
                try handler.perform(requests)
                if let segBuffer = self.personSegmentationRequest.results?.first?.pixelBuffer {
                    let grid = self.samplePersonGrid(from: segBuffer)
                    let ciMask = CIImage(cvPixelBuffer: segBuffer)
                    self.lock.lock()
                    self.cachedPersonMaskImage = ciMask
                    self.cachedPersonGrid = grid
                    self.lock.unlock()
                }
                if let face = faceRequest?.results?.first {
                    let center = CGPoint(
                        x: face.boundingBox.midX,
                        y: 1.0 - face.boundingBox.midY
                    )
                    self.lock.lock()
                    self.targetPoint = center
                    self.currentPoint = CGPoint(
                        x: self.currentPoint.x + (center.x - self.currentPoint.x) * 0.25,
                        y: self.currentPoint.y + (center.y - self.currentPoint.y) * 0.25
                    )
                    self.lock.unlock()
                }
            } catch {
                // Keep previous mask
            }
        }
    }

    private func samplePersonGrid(from segBuffer: CVPixelBuffer) -> [UInt8] {
        let dim = personGridDim
        var grid = [UInt8](repeating: 0, count: dim * dim)
        CVPixelBufferLockBaseAddress(segBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(segBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(segBuffer) else { return grid }
        let width = CVPixelBufferGetWidth(segBuffer)
        let height = CVPixelBufferGetHeight(segBuffer)
        let stride = CVPixelBufferGetBytesPerRow(segBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        for gy in 0..<dim {
            let py = min(height - 1, (gy * height) / dim)
            let rowPtr = ptr.advanced(by: py * stride)
            for gx in 0..<dim {
                let px = min(width - 1, (gx * width) / dim)
                grid[gy * dim + gx] = rowPtr[px]
            }
        }
        return grid
    }

    private func isFocusPointOnPerson(grid: [UInt8], normalizedPoint: CGPoint) -> Bool {
        let dim = personGridDim
        guard grid.count == dim * dim else { return true }
        let gx = max(0, min(dim - 1, Int(normalizedPoint.x * CGFloat(dim))))
        let gy = max(0, min(dim - 1, Int(normalizedPoint.y * CGFloat(dim))))
        return grid[gy * dim + gx] > 90
    }

    func makeOpticalRadialMask(
        targetExtent: CGRect,
        normalizedCenter: CGPoint,
        aperture: Float
    ) -> CIImage {
        let apertureNorm = max(0.0, min(1.0, (aperture - 1.4) / 14.6))
        let sharpScale = 0.14 + CGFloat(apertureNorm) * 0.35
        let minDim = min(targetExtent.width, targetExtent.height)

        let ciCenter = CIVector(
            x: targetExtent.origin.x + normalizedCenter.x * targetExtent.width,
            y: targetExtent.origin.y + (1.0 - normalizedCenter.y) * targetExtent.height
        )

        guard let gradient = CIFilter(name: "CIRadialGradient") else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }
        gradient.setValue(ciCenter, forKey: "inputCenter")
        gradient.setValue(minDim * sharpScale, forKey: "inputRadius0")
        gradient.setValue(minDim * (sharpScale + 0.34), forKey: "inputRadius1")
        gradient.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 1), forKey: "inputColor0")
        gradient.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 1), forKey: "inputColor1")

        return (gradient.outputImage ?? CIImage(color: .black)).cropped(to: targetExtent)
    }

    private func scaleMask(_ mask: CIImage, to targetExtent: CGRect) -> CIImage {
        let srcExtent = mask.extent
        guard srcExtent.width > 0, srcExtent.height > 0 else { return mask }
        let sx = targetExtent.width / srcExtent.width
        let sy = targetExtent.height / srcExtent.height
        return mask
            .transformed(by: CGAffineTransform(translationX: -srcExtent.origin.x, y: -srcExtent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y))
    }

    private func dequeueMaskBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if maskBufferPool == nil || maskPoolSize.width != width || maskPoolSize.height != height {
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 3
            ]
            let pixelAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_OneComponent8,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pixelAttrs as CFDictionary, &pool)
            maskBufferPool = pool
            maskPoolSize = (width, height)
        }

        guard let pool = maskBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }
}

@preconcurrency import AVFoundation
@preconcurrency import CoreImage
import Foundation
import Metal

/// Records processed cinematic CIImage frames (HEVC / H.264 fallback) and AAC audio
/// to a `.mov` file via `AVAssetWriter` on a dedicated non-blocking serial queue so
/// live camera preview never stalls during encoding.
final class MovieRecorder: @unchecked Sendable {
    private let ciContext: CIContext
    private let colorSpace: CGColorSpace
    private let recordingQueue = DispatchQueue(label: "com.cinelens.recordingQueue", qos: .userInitiated)
    private let stateLock = NSLock()

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

    private var outputURL: URL?
    private var outputWidth: Int = 1080
    private var outputHeight: Int = 1920
    private var isRecordingActive = false
    private var isEncodingVideoFrame = false
    private var hasStartedSession = false
    private var sessionStartTime: CMTime = .zero

    init(metalDevice: MTLDevice?, colorSpace: CGColorSpace) {
        self.colorSpace = colorSpace
        if let metalDevice {
            self.ciContext = CIContext(
                mtlDevice: metalDevice,
                options: [
                    .cacheIntermediates: false,
                    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? colorSpace
                ]
            )
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    func startRecording(
        outputURL: URL,
        width: Int,
        height: Int,
        includeAudio: Bool,
        expectedFPS: Int
    ) throws {
        // Ensure even dimensions required by hardware video encoders
        let alignedWidth = max(2, (width / 2) * 2)
        let alignedHeight = max(2, (height / 2) * 2)

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let is4K = max(alignedWidth, alignedHeight) >= 2160
        let bitrate = is4K ? 24_000_000 : 12_000_000

        // Disable B-frame reordering for zero-latency real-time encoding
        let hevcSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: alignedWidth,
            AVVideoHeightKey: alignedHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: expectedFPS,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let h264Settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: alignedWidth,
            AVVideoHeightKey: alignedHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: expectedFPS,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let chosenVideoSettings = writer.canApply(outputSettings: hevcSettings, forMediaType: .video)
            ? hevcSettings
            : h264Settings

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: chosenVideoSettings)
        vInput.expectsMediaDataInRealTime = true

        let sourceAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: alignedWidth,
            kCVPixelBufferHeightKey as String: alignedHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourceAttrs
        )

        guard writer.canAdd(vInput) else {
            throw NSError(
                domain: "com.cinelens.recorder",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Tidak dapat menambahkan video input ke AVAssetWriter."]
            )
        }
        writer.add(vInput)

        var aInput: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                aInput = input
            }
        }

        stateLock.lock()
        self.assetWriter = writer
        self.videoInput = vInput
        self.audioInput = aInput
        self.pixelBufferAdaptor = adaptor
        self.outputURL = outputURL
        self.outputWidth = alignedWidth
        self.outputHeight = alignedHeight
        self.hasStartedSession = false
        self.isEncodingVideoFrame = false
        self.sessionStartTime = .zero
        self.isRecordingActive = true
        stateLock.unlock()
    }

    var canAcceptVideoFrame: Bool {
        stateLock.lock()
        let ready = isRecordingActive && !isEncodingVideoFrame
        stateLock.unlock()
        return ready
    }

    func appendVideoImage(_ image: CIImage, presentationTime: CMTime) {
        stateLock.lock()
        guard isRecordingActive, !isEncodingVideoFrame else {
            stateLock.unlock()
            return
        }
        isEncodingVideoFrame = true
        stateLock.unlock()

        recordingQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.isEncodingVideoFrame = false
                self.stateLock.unlock()
            }

            self.stateLock.lock()
            let active = self.isRecordingActive
            let writer = self.assetWriter
            let videoInput = self.videoInput
            let adaptor = self.pixelBufferAdaptor
            let started = self.hasStartedSession
            let outW = self.outputWidth
            let outH = self.outputHeight
            self.stateLock.unlock()

            guard active, let writer, let videoInput, let adaptor else { return }

            if !started {
                guard writer.startWriting() else {
                    self.stateLock.lock()
                    self.isRecordingActive = false
                    self.stateLock.unlock()
                    return
                }
                writer.startSession(atSourceTime: presentationTime)
                self.stateLock.lock()
                self.sessionStartTime = presentationTime
                self.hasStartedSession = true
                self.stateLock.unlock()
            }

            guard writer.status == .writing, videoInput.isReadyForMoreMediaData else {
                return
            }

            guard let pool = adaptor.pixelBufferPool else { return }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            guard status == kCVReturnSuccess, let outputBuffer = pixelBuffer else { return }

            let targetBounds = CGRect(x: 0, y: 0, width: outW, height: outH)
            let normalizedImage = self.fitImage(image, to: targetBounds)

            self.ciContext.render(
                normalizedImage,
                to: outputBuffer,
                bounds: targetBounds,
                colorSpace: self.colorSpace
            )

            adaptor.append(outputBuffer, withPresentationTime: presentationTime)
        }
    }

    func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        let active = isRecordingActive && hasStartedSession
        stateLock.unlock()
        guard active else { return }

        recordingQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillActive = self.isRecordingActive && self.hasStartedSession
            let writer = self.assetWriter
            let audioInput = self.audioInput
            let startTime = self.sessionStartTime
            self.stateLock.unlock()

            guard stillActive,
                  let writer,
                  writer.status == .writing,
                  let audioInput,
                  audioInput.isReadyForMoreMediaData else {
                return
            }

            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard CMTimeCompare(timestamp, startTime) >= 0 else {
                return
            }

            audioInput.append(sampleBuffer)
        }
    }

    func stopRecording() async -> URL? {
        stateLock.lock()
        guard isRecordingActive else {
            stateLock.unlock()
            return nil
        }
        isRecordingActive = false
        stateLock.unlock()

        return await withCheckedContinuation { continuation in
            recordingQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }

                self.stateLock.lock()
                let writer = self.assetWriter
                let url = self.outputURL
                let started = self.hasStartedSession
                let vInput = self.videoInput
                let aInput = self.audioInput
                self.stateLock.unlock()

                guard let writer, let url else {
                    self.resetState()
                    continuation.resume(returning: nil)
                    return
                }

                if !started {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    self.resetState()
                    continuation.resume(returning: nil)
                    return
                }

                vInput?.markAsFinished()
                aInput?.markAsFinished()

                writer.finishWriting { [weak self] in
                    let succeeded = (writer.status == .completed)
                    if !succeeded {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self?.resetState()
                    continuation.resume(returning: succeeded ? url : nil)
                }
            }
        }
    }

    private func fitImage(_ image: CIImage, to targetBounds: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }

        var result = image
        if extent.origin != .zero {
            result = result.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        }

        if Int(extent.width.rounded()) != Int(targetBounds.width) ||
            Int(extent.height.rounded()) != Int(targetBounds.height) {
            let sx = targetBounds.width / extent.width
            let sy = targetBounds.height / extent.height
            let scale = max(sx, sy)
            let scaledW = extent.width * scale
            let scaledH = extent.height * scale
            let tx = (targetBounds.width - scaledW) * 0.5
            let ty = (targetBounds.height - scaledH) * 0.5
            result = result
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: tx, y: ty))
                .cropped(to: targetBounds)
        }

        return result
    }

    private func resetState() {
        stateLock.lock()
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        pixelBufferAdaptor = nil
        outputURL = nil
        hasStartedSession = false
        isEncodingVideoFrame = false
        sessionStartTime = .zero
        stateLock.unlock()
    }
}

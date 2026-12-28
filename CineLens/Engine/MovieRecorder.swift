@preconcurrency import AVFoundation
import CoreImage
import Foundation

/// Records processed cinematic CIImage frames (HEVC / H.264 fallback) and AAC audio
/// to a `.mov` file via `AVAssetWriter` with zero per-frame buffer allocations.
final class MovieRecorder: @unchecked Sendable {
    private let ciContext: CIContext
    private let colorSpace: CGColorSpace

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

    private var outputURL: URL?
    private var outputWidth: Int = 1080
    private var outputHeight: Int = 1920
    private var isRecordingActive = false
    private var hasStartedSession = false
    private var sessionStartTime: CMTime = .zero

    init(ciContext: CIContext, colorSpace: CGColorSpace) {
        self.ciContext = ciContext
        self.colorSpace = colorSpace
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
        let bitrate = is4K ? 28_000_000 : 14_000_000

        let hevcSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: alignedWidth,
            AVVideoHeightKey: alignedHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: expectedFPS,
                AVVideoAllowFrameReorderingKey: true
            ]
        ]

        let h264Settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: alignedWidth,
            AVVideoHeightKey: alignedHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: expectedFPS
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

        self.assetWriter = writer
        self.videoInput = vInput
        self.audioInput = aInput
        self.pixelBufferAdaptor = adaptor
        self.outputURL = outputURL
        self.outputWidth = alignedWidth
        self.outputHeight = alignedHeight
        self.hasStartedSession = false
        self.sessionStartTime = .zero
        self.isRecordingActive = true
    }

    func appendVideoImage(_ image: CIImage, presentationTime: CMTime) {
        guard isRecordingActive,
              let writer = assetWriter,
              let videoInput,
              let adaptor = pixelBufferAdaptor else {
            return
        }

        if !hasStartedSession {
            guard writer.startWriting() else {
                isRecordingActive = false
                return
            }
            writer.startSession(atSourceTime: presentationTime)
            sessionStartTime = presentationTime
            hasStartedSession = true
        }

        guard writer.status == .writing, videoInput.isReadyForMoreMediaData else {
            return
        }

        guard let pool = adaptor.pixelBufferPool else { return }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        guard status == kCVReturnSuccess, let outputBuffer = pixelBuffer else { return }

        let targetBounds = CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight)
        let normalizedImage = fitImage(image, to: targetBounds)

        ciContext.render(
            normalizedImage,
            to: outputBuffer,
            bounds: targetBounds,
            colorSpace: colorSpace
        )

        adaptor.append(outputBuffer, withPresentationTime: presentationTime)
    }

    func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard isRecordingActive,
              hasStartedSession,
              let writer = assetWriter,
              writer.status == .writing,
              let audioInput,
              audioInput.isReadyForMoreMediaData else {
            return
        }

        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard CMTimeCompare(timestamp, sessionStartTime) >= 0 else {
            return
        }

        audioInput.append(sampleBuffer)
    }

    func stopRecording() async -> URL? {
        guard isRecordingActive else { return nil }
        isRecordingActive = false

        guard let writer = assetWriter, let url = outputURL else {
            resetState()
            return nil
        }

        if !hasStartedSession {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            resetState()
            return nil
        }

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()

        return await withCheckedContinuation { continuation in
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
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        pixelBufferAdaptor = nil
        outputURL = nil
        hasStartedSession = false
        sessionStartTime = .zero
    }
}

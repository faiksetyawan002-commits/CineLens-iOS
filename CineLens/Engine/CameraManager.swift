@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Photos
import UIKit

/// Isolated observable for high-frequency HUD meters (audio level & histogram)
/// so updating meters never forces the entire camera viewfinder to re-render.
final class TelemetryMonitor: ObservableObject, @unchecked Sendable {
    @Published var histogramBins: [Float] = Array(repeating: 0, count: 32)
    @Published var audioLevelNormalized: Float = 0.0
}

/// Central coordinator for AVFoundation capture, hardware/neural depth Rack Focus,
/// manual cinema exposure controls, live Metal preview delivery, and photo/video export.
final class CameraManager: NSObject, ObservableObject, @unchecked Sendable {
    // MARK: - Permissions
    @Published var cameraPermissionGranted = false
    @Published var micPermissionGranted = false
    @Published var photoLibraryAuthorized = false
    @Published var permissionDeniedPermanently = false

    var hasRequiredPermissions: Bool {
        cameraPermissionGranted
    }

    // MARK: - Session & Capture Settings
    @Published var isSessionRunning = false
    @Published var isRecording = false
    @Published var recordingDurationSeconds: TimeInterval = 0
    @Published var activeLens: CameraLensOption = .wide
    @Published var availableLenses: [CameraLensOption] = [.wide, .front]
    @Published var captureMode: CaptureMode = .cinematicVideo
    @Published var frameRate: CinemaFrameRate = .fps24
    @Published var resolution: VideoResolution = .hd1080
    @Published var aspectRatio: AspectRatioPreset = .anamorphic239
    @Published var burnAspectMask: Bool = true
    @Published var gridOverlay: GridOverlayType = .thirds

    // MARK: - Rack Focus & Depth Bokeh
    @Published var bokehEnabled: Bool = true
    @Published var aperture: Float = 1.8
    @Published var focusTrackingMode: FocusTrackingMode = .rackManual
    @Published var rackDuration: Double = 1.2
    @Published var currentFocusPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @Published var manualFocusDisparity: Float = 0.45
    @Published var isRackAnimating: Bool = false
    @Published var focusMarkA: FocusMark?
    @Published var focusMarkB: FocusMark?
    @Published var activeFocusMarkLabel: String?
    @Published var activeDepthSource: DepthSourceMode = .opticalFallback
    @Published var hardwareDepthAvailable: Bool = false

    // MARK: - Film Look & Pro Tools
    @Published var selectedLUT: FilmLUTPreset = .tealOrange
    @Published var lutIntensity: Float = 0.85
    @Published var halationAmount: Float = 0.0
    @Published var vignetteAmount: Float = 0.22
    @Published var focusPeakingEnabled: Bool = false
    @Published var zebraEnabled: Bool = false
    @Published var showHistogram: Bool = true

    /// High-frequency telemetry observed only by mini HUD meters.
    let telemetry = TelemetryMonitor()

    // MARK: - Exposure & White Balance
    @Published var autoExposureEnabled: Bool = true
    @Published var isoValue: Float = 100
    @Published var minISO: Float = 32
    @Published var maxISO: Float = 3200
    @Published var shutterSeconds: Double = 1.0 / 48.0
    @Published var exposureBias: Float = 0.0
    @Published var whiteBalancePreset: WhiteBalancePreset = .auto
    @Published var torchEnabled: Bool = false
    @Published var torchAvailable: Bool = false

    // MARK: - Media & Status
    @Published var capturedItems: [CapturedMediaItem] = []
    @Published var latestThumbnail: UIImage?
    @Published var statusToastMessage: String?
    @Published var flashCaptureEffect: Bool = false

    // MARK: - Engine Components
    let imageProcessor = CinematicImageProcessor()
    private let rackFocusEngine = RackFocusEngine()
    private lazy var movieRecorder = MovieRecorder(
        metalDevice: imageProcessor.metalDevice,
        colorSpace: imageProcessor.colorSpace
    )

    /// Lock-free hook consumed by `MetalPreviewView` to draw live CIImages on GPU.
    var onPreviewImage: ((CIImage) -> Void)?

    // MARK: - Private AVFoundation & Concurrency State
    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.cinelens.sessionQueue", qos: .userInitiated)
    private let dataOutputQueue = DispatchQueue(label: "com.cinelens.dataOutputQueue", qos: .userInteractive)

    private var videoDeviceInput: AVCaptureDeviceInput?
    private var audioDeviceInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var dataOutputSynchronizer: AVCaptureDataOutputSynchronizer?

    private let stateLock = NSLock()
    private var renderParams = RenderParameters()
    private var latestDepthData: AVDepthData?
    private var currentVideoDimensions: (width: Int, height: Int) = (1080, 1920)
    private var isRecordingFlag = false
    private var isConfigured = false
    private var frameTickCounter = 0
    private var lastAudioPublishTime: CFTimeInterval = 0
    private var lastPublishedAudioLevel: Float = 0
    private var lastPublishedFocusPoint = CGPoint(x: 0.5, y: 0.5)
    private var lastPublishedAnimating = false
    private var lastPublishedDepthSource: DepthSourceMode = .opticalFallback
    private var recordingTimer: Timer?
    private var recordingStartDate: Date?
    private var toastDismissWorkItem: DispatchWorkItem?

    // Photo capture context passed from trigger to delegate
    private var pendingPhotoParams: RenderParameters?
    private var pendingPhotoFocusSnapshot: RackFocusEngine.FocusSnapshot?
    private var pendingPhotoFallbackDepth: AVDepthData?

    override init() {
        super.init()
        LUTGenerator.shared.prewarm(preset: .tealOrange)
        sessionQueue.async { [weak self] in
            self?.refreshAvailableLenses()
        }
    }

    // MARK: - Permissions

    func checkAndRequestPermissionsIfNeeded() async {
        let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let camGranted: Bool
        switch camStatus {
        case .authorized:
            camGranted = true
        case .notDetermined:
            camGranted = await AVCaptureDevice.requestAccess(for: .video)
        default:
            camGranted = false
        }

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let micGranted: Bool
        switch micStatus {
        case .authorized:
            micGranted = true
        case .notDetermined:
            micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micGranted = false
        }

        let photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let photoGranted: Bool
        switch photoStatus {
        case .authorized, .limited:
            photoGranted = true
        case .notDetermined:
            let updated = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            photoGranted = (updated == .authorized || updated == .limited)
        default:
            photoGranted = false
        }

        await MainActor.run {
            self.cameraPermissionGranted = camGranted
            self.micPermissionGranted = micGranted
            self.photoLibraryAuthorized = photoGranted
            self.permissionDeniedPermanently = (camStatus == .denied || camStatus == .restricted)
        }

        if camGranted {
            startSessionIfNeeded()
        }
    }

    // MARK: - Session Lifecycle

    func startSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.configureSession()
            }
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = self.captureSession.isRunning
                }
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = false
                }
            }
        }
    }

    func updateVideoOrientation(_ interfaceOrientation: UIInterfaceOrientation) {
        let angle = rotationAngle(for: interfaceOrientation)
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.applyRotationAngle(angle)
        }
    }

    // MARK: - Parameter Sync & Controls

    func syncRenderParameters() {
        let snapshot = RenderParameters(
            captureMode: captureMode,
            bokehEnabled: bokehEnabled,
            aperture: aperture,
            lutPreset: selectedLUT,
            lutIntensity: lutIntensity,
            halationAmount: halationAmount,
            vignetteAmount: vignetteAmount,
            aspectRatio: aspectRatio,
            burnAspectMask: burnAspectMask,
            focusTrackingMode: focusTrackingMode,
            focusPeakingEnabled: focusPeakingEnabled,
            zebraEnabled: zebraEnabled,
            showHistogram: showHistogram,
            rackDuration: rackDuration
        )
        stateLock.lock()
        renderParams = snapshot
        stateLock.unlock()
    }

    func setCaptureMode(_ mode: CaptureMode) {
        captureMode = mode
        switch mode {
        case .photo:
            bokehEnabled = true
        case .cinematicVideo:
            bokehEnabled = true
        case .proVideo:
            break
        }
        syncRenderParameters()
        reconfigureActiveFormat()
    }

    func setFrameRate(_ fps: CinemaFrameRate) {
        frameRate = fps
        if autoExposureEnabled {
            shutterSeconds = fps.standard180ShutterSeconds
        }
        reconfigureActiveFormat()
    }

    func setResolution(_ res: VideoResolution) {
        resolution = res
        reconfigureActiveFormat()
    }

    func switchLens(to lens: CameraLensOption) {
        guard lens != activeLens else { return }
        activeLens = lens
        sessionQueue.async { [weak self] in
            self?.configureSession()
        }
    }

    func flipCamera() {
        let next: CameraLensOption = (activeLens == .front) ? .wide : .front
        switchLens(to: next)
    }

    // MARK: - Rack Focus Controls

    func tapToRackFocus(at normalizedPoint: CGPoint) {
        stateLock.lock()
        let depth = latestDepthData
        let duration = renderParams.rackDuration
        stateLock.unlock()

        rackFocusEngine.triggerTapFocus(
            at: normalizedPoint,
            latestDepthData: depth,
            duration: duration
        )

        let snap = rackFocusEngine.snapshot()
        DispatchQueue.main.async {
            self.currentFocusPoint = snap.currentPoint
            self.manualFocusDisparity = snap.currentDisparity
            self.activeFocusMarkLabel = nil
            self.isRackAnimating = true
        }

        // Update optical focus hardware smoothly too
        sessionQueue.async { [weak self] in
            self?.focusHardwareDevice(at: normalizedPoint)
        }
    }

    func setManualFocusDisparity(_ value: Float) {
        manualFocusDisparity = value
        rackFocusEngine.setManualFocusDisparity(value)
        activeFocusMarkLabel = nil
    }

    func saveFocusMarkA() {
        let mark = rackFocusEngine.saveMarkA()
        focusMarkA = mark
        activeFocusMarkLabel = "A"
        showToast("Mark A dikunci")
    }

    func saveFocusMarkB() {
        let mark = rackFocusEngine.saveMarkB()
        focusMarkB = mark
        activeFocusMarkLabel = "B"
        showToast("Mark B dikunci")
    }

    func clearFocusMarks() {
        rackFocusEngine.clearMarks()
        focusMarkA = nil
        focusMarkB = nil
        activeFocusMarkLabel = nil
    }

    func pullFocusToMark(_ label: String) {
        stateLock.lock()
        let duration = renderParams.rackDuration
        stateLock.unlock()

        guard let target = rackFocusEngine.pullToMark(label, duration: duration) else {
            return
        }
        activeFocusMarkLabel = label
        isRackAnimating = true
        sessionQueue.async { [weak self] in
            self?.focusHardwareDevice(at: target.normalizedPoint)
        }
    }

    func toggleABFocusPull() {
        stateLock.lock()
        let duration = renderParams.rackDuration
        stateLock.unlock()

        guard let target = rackFocusEngine.toggleABPull(duration: duration) else {
            showToast("Atur Mark A dan Mark B dulu")
            return
        }
        activeFocusMarkLabel = target.label
        isRackAnimating = true
        sessionQueue.async { [weak self] in
            self?.focusHardwareDevice(at: target.normalizedPoint)
        }
    }

    // MARK: - Manual Exposure, WB & Torch

    func applyManualExposure(iso: Float? = nil, shutter: Double? = nil) {
        if let iso { isoValue = iso }
        if let shutter { shutterSeconds = shutter }
        autoExposureEnabled = false

        let targetISO = isoValue
        let targetShutter = shutterSeconds

        sessionQueue.async { [weak self] in
            guard let device = self?.videoDeviceInput?.device else { return }
            guard device.isExposureModeSupported(.custom) else { return }
            do {
                try device.lockForConfiguration()
                let clampedISO = max(device.activeFormat.minISO, min(device.activeFormat.maxISO, targetISO))
                let rawDuration = CMTimeMakeWithSeconds(targetShutter, preferredTimescale: 1_000_000)
                let clampedDuration = CMTimeClampToRange(
                    rawDuration,
                    range: CMTimeRange(
                        start: device.activeFormat.minExposureDuration,
                        end: device.activeFormat.maxExposureDuration
                    )
                )
                device.setExposureModeCustom(duration: clampedDuration, iso: clampedISO)
                device.unlockForConfiguration()
            } catch {
                // Ignore transient lock failure
            }
        }
    }

    func setAutoExposure(_ enabled: Bool) {
        autoExposureEnabled = enabled
        sessionQueue.async { [weak self] in
            guard let device = self?.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if enabled, device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                } else if !enabled, device.isExposureModeSupported(.custom) {
                    let clampedISO = max(device.activeFormat.minISO, min(device.activeFormat.maxISO, self?.isoValue ?? 100))
                    let rawDuration = CMTimeMakeWithSeconds(self?.shutterSeconds ?? (1.0 / 48.0), preferredTimescale: 1_000_000)
                    let clampedDuration = CMTimeClampToRange(
                        rawDuration,
                        range: CMTimeRange(
                            start: device.activeFormat.minExposureDuration,
                            end: device.activeFormat.maxExposureDuration
                        )
                    )
                    device.setExposureModeCustom(duration: clampedDuration, iso: clampedISO)
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore
            }
        }
    }

    func setExposureBias(_ bias: Float) {
        exposureBias = bias
        sessionQueue.async { [weak self] in
            guard let device = self?.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                let clamped = max(device.minExposureTargetBias, min(device.maxExposureTargetBias, bias))
                device.setExposureTargetBias(clamped)
                device.unlockForConfiguration()
            } catch {
                // Ignore
            }
        }
    }

    func setWhiteBalance(_ preset: WhiteBalancePreset) {
        whiteBalancePreset = preset
        sessionQueue.async { [weak self] in
            guard let device = self?.videoDeviceInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if let kelvin = preset.kelvin, device.isWhiteBalanceModeSupported(.locked) {
                    let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
                    var gains = device.deviceWhiteBalanceGains(for: tempTint)
                    let maxGain = device.maxWhiteBalanceGain
                    gains.redGain = max(1.0, min(maxGain, gains.redGain))
                    gains.greenGain = max(1.0, min(maxGain, gains.greenGain))
                    gains.blueGain = max(1.0, min(maxGain, gains.blueGain))
                    device.setWhiteBalanceModeLocked(with: gains)
                } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                device.unlockForConfiguration()
            } catch {
                // Ignore
            }
        }
    }

    func toggleTorch() {
        let next = !torchEnabled
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device, device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                if next {
                    try device.setTorchModeOn(level: 0.7)
                } else {
                    device.torchMode = .off
                }
                device.unlockForConfiguration()
                DispatchQueue.main.async {
                    self.torchEnabled = next
                }
            } catch {
                // Ignore
            }
        }
    }

    // MARK: - Capture Actions (Photo & Video)

    func triggerShutterAction() {
        if captureMode == .photo {
            capturePhoto()
        } else {
            toggleRecording()
        }
    }

    func capturePhoto() {
        DispatchQueue.main.async {
            self.flashCaptureEffect = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                self.flashCaptureEffect = false
            }
        }

        stateLock.lock()
        pendingPhotoParams = renderParams
        pendingPhotoFocusSnapshot = rackFocusEngine.snapshot()
        pendingPhotoFallbackDepth = latestDepthData
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.isDepthDataDeliverySupported && self.photoOutput.isDepthDataDeliveryEnabled {
                settings.isDepthDataDeliveryEnabled = true
                settings.embedsDepthDataInPhoto = true
            }
            if let connection = self.photoOutput.connection(with: .video),
               let videoAngle = self.videoOutput.connection(with: .video)?.videoRotationAngle,
               connection.isVideoRotationAngleSupported(videoAngle) {
                connection.videoRotationAngle = videoAngle
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = (self.activeLens == .front)
                }
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func toggleRecording() {
        if isRecording {
            stopVideoRecording()
        } else {
            startVideoRecording()
        }
    }

    private func startVideoRecording() {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineLens_\(UUID().uuidString).mov")

        stateLock.lock()
        let dims = currentVideoDimensions
        let fps = frameRate.rawValue
        let hasAudio = (audioDeviceInput != nil)
        stateLock.unlock()

        dataOutputQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.movieRecorder.startRecording(
                    outputURL: tempURL,
                    width: dims.width,
                    height: dims.height,
                    includeAudio: hasAudio,
                    expectedFPS: fps
                )
                self.stateLock.lock()
                self.isRecordingFlag = true
                self.stateLock.unlock()
                DispatchQueue.main.async {
                    self.isRecording = true
                    self.recordingDurationSeconds = 0
                    self.recordingStartDate = Date()
                    self.startRecordingTimer()
                }
            } catch {
                DispatchQueue.main.async {
                    self.showToast("Gagal memulai rekaman: \(error.localizedDescription)")
                }
            }
        }
    }

    private func stopVideoRecording() {
        stateLock.lock()
        isRecordingFlag = false
        stateLock.unlock()
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordingTimer?.invalidate()
            self.recordingTimer = nil
        }

        let summary = buildMetadataSummary(isPhoto: false)
        dataOutputQueue.async { [weak self] in
            guard let self else { return }
            Task {
                guard let finishedURL = await self.movieRecorder.stopRecording() else {
                    await MainActor.run {
                        self.showToast("Rekaman dibatalkan")
                    }
                    return
                }

                let thumbnail = await self.generateVideoThumbnail(url: finishedURL)
                await self.saveVideoToPhotoLibrary(url: finishedURL)

                let item = CapturedMediaItem(
                    id: UUID(),
                    type: .video,
                    localURL: finishedURL,
                    thumbnail: thumbnail,
                    createdAt: Date(),
                    metadataSummary: summary
                )

                await MainActor.run {
                    self.capturedItems.insert(item, at: 0)
                    if let thumbnail { self.latestThumbnail = thumbnail }
                    self.showToast("Video sinematik tersimpan")
                }
            }
        }
    }

    // MARK: - AVFoundation Session Configuration

    private func refreshAvailableLenses() {
        var lenses: [CameraLensOption] = []
        if discoverDevice(for: .ultraWide) != nil { lenses.append(.ultraWide) }
        if discoverDevice(for: .wide) != nil { lenses.append(.wide) }
        if discoverDevice(for: .telephoto) != nil { lenses.append(.telephoto) }
        if discoverDevice(for: .front) != nil { lenses.append(.front) }
        if lenses.isEmpty { lenses = [.wide] }
        DispatchQueue.main.async {
            self.availableLenses = lenses
            if !lenses.contains(self.activeLens), let first = lenses.first {
                self.activeLens = first
            }
        }
    }

    private func discoverDevice(for lens: CameraLensOption) -> AVCaptureDevice? {
        switch lens {
        case .ultraWide:
            return AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInUltraWideCamera],
                mediaType: .video,
                position: .back
            ).devices.first

        case .wide:
            // Prefer multi-camera depth devices first so Rack Focus gets real disparity data
            return AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .builtInTripleCamera,
                    .builtInDualWideCamera,
                    .builtInDualCamera,
                    .builtInWideAngleCamera
                ],
                mediaType: .video,
                position: .back
            ).devices.first

        case .telephoto:
            return AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTelephotoCamera],
                mediaType: .video,
                position: .back
            ).devices.first

        case .front:
            return AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTrueDepthCamera, .builtInWideAngleCamera],
                mediaType: .video,
                position: .front
            ).devices.first
        }
    }

    private func configureSession() {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .inputPriority

        // Remove existing video input
        if let existingInput = videoDeviceInput {
            captureSession.removeInput(existingInput)
            videoDeviceInput = nil
        }

        guard let device = discoverDevice(for: activeLens) else {
            captureSession.commitConfiguration()
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if captureSession.canAddInput(input) {
                captureSession.addInput(input)
                videoDeviceInput = input
            }
        } catch {
            captureSession.commitConfiguration()
            return
        }

        // Audio input (added once)
        if audioDeviceInput == nil,
           let audioDevice = AVCaptureDevice.default(for: .audio),
           let aInput = try? AVCaptureDeviceInput(device: audioDevice),
           captureSession.canAddInput(aInput) {
            captureSession.addInput(aInput)
            audioDeviceInput = aInput
        }

        // Video output
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        if !captureSession.outputs.contains(videoOutput), captureSession.canAddOutput(videoOutput) {
            captureSession.addOutput(videoOutput)
        }

        // Audio output
        if !captureSession.outputs.contains(audioOutput), captureSession.canAddOutput(audioOutput) {
            audioOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
            captureSession.addOutput(audioOutput)
        }

        // Photo output
        if !captureSession.outputs.contains(photoOutput), captureSession.canAddOutput(photoOutput) {
            captureSession.addOutput(photoOutput)
        }

        // Select best format for target FPS, resolution, and hardware depth
        let depthSupported = configureDeviceFormat(device: device)

        // Attach or detach depth output based on hardware capability
        if depthSupported {
            depthOutput.isFilteringEnabled = true
            depthOutput.alwaysDiscardsLateDepthData = true
            if !captureSession.outputs.contains(depthOutput), captureSession.canAddOutput(depthOutput) {
                captureSession.addOutput(depthOutput)
            }
            if photoOutput.isDepthDataDeliverySupported {
                photoOutput.isDepthDataDeliveryEnabled = true
            }
        } else {
            if captureSession.outputs.contains(depthOutput) {
                captureSession.removeOutput(depthOutput)
            }
            photoOutput.isDepthDataDeliveryEnabled = false
        }

        captureSession.commitConfiguration()

        // Apply rotation & stabilization after commitConfiguration creates connections
        applyRotationAngle(90)

        // Wire synchronized data outputs or single video delegate
        if depthSupported, captureSession.outputs.contains(depthOutput) {
            videoOutput.setSampleBufferDelegate(nil, queue: nil)
            let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOutput, depthOutput])
            sync.setDelegate(self, queue: dataOutputQueue)
            dataOutputSynchronizer = sync
        } else {
            dataOutputSynchronizer = nil
            videoOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
        }

        isConfigured = true

        let minISOVal = device.activeFormat.minISO
        let maxISOVal = device.activeFormat.maxISO
        let hasTorch = device.hasTorch
        DispatchQueue.main.async {
            self.hardwareDepthAvailable = depthSupported
            self.minISO = minISOVal
            self.maxISO = maxISOVal
            self.isoValue = max(minISOVal, min(maxISOVal, self.isoValue))
            self.torchAvailable = hasTorch
            if !hasTorch { self.torchEnabled = false }
        }
    }

    private func reconfigureActiveFormat() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDeviceInput?.device else { return }
            self.captureSession.beginConfiguration()
            let depthSupported = self.configureDeviceFormat(device: device)
            if depthSupported {
                self.depthOutput.isFilteringEnabled = true
                if !self.captureSession.outputs.contains(self.depthOutput),
                   self.captureSession.canAddOutput(self.depthOutput) {
                    self.captureSession.addOutput(self.depthOutput)
                }
            } else if self.captureSession.outputs.contains(self.depthOutput) {
                self.captureSession.removeOutput(self.depthOutput)
            }
            self.captureSession.commitConfiguration()

            if depthSupported, self.captureSession.outputs.contains(self.depthOutput) {
                self.videoOutput.setSampleBufferDelegate(nil, queue: nil)
                let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [self.videoOutput, self.depthOutput])
                sync.setDelegate(self, queue: self.dataOutputQueue)
                self.dataOutputSynchronizer = sync
            } else {
                self.dataOutputSynchronizer = nil
                self.videoOutput.setSampleBufferDelegate(self, queue: self.dataOutputQueue)
            }

            DispatchQueue.main.async {
                self.hardwareDepthAvailable = depthSupported
            }
        }
    }

    @discardableResult
    private func configureDeviceFormat(device: AVCaptureDevice) -> Bool {
        let targetFPS = Double(frameRate.rawValue)
        let targetWidth = resolution.targetWidth

        let candidates = device.formats.filter { format in
            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return supportsFPS && dims.width >= 1280
        }

        // Score formats: prefer hardware depth support, matching resolution, and 420f/BGRA compatibility
        let ranked = candidates.sorted { lhs, rhs in
            let lHasDepth = !lhs.supportedDepthDataFormats.isEmpty
            let rHasDepth = !rhs.supportedDepthDataFormats.isEmpty
            if lHasDepth != rHasDepth { return lHasDepth }

            let lDims = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let rDims = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            let lDiff = abs(lDims.width - targetWidth)
            let rDiff = abs(rDims.width - targetWidth)
            return lDiff < rDiff
        }

        guard let bestFormat = ranked.first else { return false }

        var chosenDepthFormat: AVCaptureDevice.Format?
        if !bestFormat.supportedDepthDataFormats.isEmpty {
            chosenDepthFormat = bestFormat.supportedDepthDataFormats.first { depthFmt in
                let mediaSubType = CMFormatDescriptionGetMediaSubType(depthFmt.formatDescription)
                return mediaSubType == kCVPixelFormatType_DisparityFloat32
                    || mediaSubType == kCVPixelFormatType_DisparityFloat16
            } ?? bestFormat.supportedDepthDataFormats.first
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = bestFormat
            if let depthFmt = chosenDepthFormat {
                device.activeDepthDataFormat = depthFmt
            }

            // Virtual triple / dual-wide cameras start at 0.5x unless zoomed to switchover factor for 1x
            if activeLens == .wide,
               (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera),
               let switchOver = device.virtualDeviceSwitchOverVideoZoomFactors.first {
                let targetZoom = CGFloat(truncating: switchOver)
                device.videoZoomFactor = min(device.activeFormat.videoMaxZoomFactor, targetZoom)
            } else {
                device.videoZoomFactor = 1.0
            }

            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate.rawValue))
            if bestFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }) {
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            }

            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        } catch {
            return false
        }

        return chosenDepthFormat != nil
    }

    private func applyRotationAngle(_ angle: CGFloat) {
        let isMirrored = (activeLens == .front)
        if let vConn = videoOutput.connection(with: .video) {
            if vConn.isVideoRotationAngleSupported(angle) {
                vConn.videoRotationAngle = angle
            }
            if vConn.isVideoMirroringSupported {
                vConn.isVideoMirrored = isMirrored
            }
            if vConn.isVideoStabilizationSupported {
                vConn.preferredVideoStabilizationMode = .standard
            }
        }
        if let dConn = depthOutput.connection(with: .depthData) {
            if dConn.isVideoRotationAngleSupported(angle) {
                dConn.videoRotationAngle = angle
            }
            if dConn.isVideoMirroringSupported {
                dConn.isVideoMirrored = isMirrored
            }
        }
    }

    private func focusHardwareDevice(at normalizedPoint: CGPoint) {
        guard let device = videoDeviceInput?.device else { return }
        do {
            try device.lockForConfiguration()
            // Convert UI top-left normalized point to AVCaptureDevice coordinate space (landscape sensor origin)
            let devicePoint = CGPoint(x: normalizedPoint.y, y: 1.0 - normalizedPoint.x)
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
            }
            if autoExposureEnabled, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
        } catch {
            // Ignore transient lock failure
        }
    }

    // MARK: - Frame Processing Core

    private func processVideoFrame(
        sampleBuffer: CMSampleBuffer,
        depthData: AVDepthData?
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        stateLock.lock()
        let params = renderParams
        let isRecordingNow = isRecordingFlag
        if let depthData {
            latestDepthData = depthData
        }
        currentVideoDimensions = (width, height)
        stateLock.unlock()

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestampSeconds = CMTimeGetSeconds(pts)
        let rawImage = CIImage(cvPixelBuffer: pixelBuffer)

        // Always render live viewfinder at responsive preview resolution (zero viewfinder lag even while recording)
        let previewScaled = imageProcessor.downscaleForPreviewIfNeeded(rawImage, maxLongEdge: 960)
        let (previewMask, focusSnap) = rackFocusEngine.buildBlurMask(
            for: pixelBuffer,
            targetExtent: previewScaled.image.extent,
            depthData: depthData,
            params: params,
            timestamp: timestampSeconds
        )

        let previewProcessed = imageProcessor.process(
            sourceImage: previewScaled.image,
            blurMask: previewMask,
            params: params,
            blurRadiusScale: previewScaled.scale,
            highQualityPhotoBlur: false,
            includeViewfinderOverlays: true,
            includeRecordingOutput: false
        )

        // Deliver GPU preview image immediately
        onPreviewImage?(previewProcessed.previewImage)

        // Build and enqueue full-res frame asynchronously only when recorder is ready
        if isRecordingNow, movieRecorder.canAcceptVideoFrame {
            let fullMask: CIImage?
            if let previewMask {
                let invScaleX = rawImage.extent.width / max(1, previewMask.extent.width)
                let invScaleY = rawImage.extent.height / max(1, previewMask.extent.height)
                fullMask = previewMask
                    .transformed(by: CGAffineTransform(scaleX: invScaleX, y: invScaleY))
                    .cropped(to: rawImage.extent)
            } else {
                fullMask = nil
            }

            let recProcessed = imageProcessor.process(
                sourceImage: rawImage,
                blurMask: fullMask,
                params: params,
                blurRadiusScale: 1.0,
                highQualityPhotoBlur: false,
                includeViewfinderOverlays: false,
                includeRecordingOutput: true
            )
            if let recImage = recProcessed.recordingImage {
                movieRecorder.appendVideoImage(recImage, presentationTime: pts)
            }
        }

        // Only notify SwiftUI when focus state actually changes (eliminates idle Main Thread churn)
        let pointChanged = abs(focusSnap.currentPoint.x - lastPublishedFocusPoint.x) > 0.003
            || abs(focusSnap.currentPoint.y - lastPublishedFocusPoint.y) > 0.003
        let stateChanged = pointChanged
            || focusSnap.isAnimating != lastPublishedAnimating
            || focusSnap.depthSource != lastPublishedDepthSource

        if stateChanged {
            lastPublishedFocusPoint = focusSnap.currentPoint
            lastPublishedAnimating = focusSnap.isAnimating
            lastPublishedDepthSource = focusSnap.depthSource
            DispatchQueue.main.async {
                self.currentFocusPoint = focusSnap.currentPoint
                self.isRackAnimating = focusSnap.isAnimating
                self.activeDepthSource = focusSnap.depthSource
                if !focusSnap.isAnimating {
                    self.manualFocusDisparity = focusSnap.currentDisparity
                }
            }
        }

        // Update mini histogram at ~2 Hz inside isolated TelemetryMonitor
        frameTickCounter &+= 1
        if params.showHistogram, frameTickCounter % 12 == 0 {
            let bins = imageProcessor.computeLumaHistogram(from: previewProcessed.previewImage)
            DispatchQueue.main.async {
                self.telemetry.histogramBins = bins
            }
        }
    }

    // MARK: - Helpers

    private func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 180
        case .landscapeRight: return 0
        default: return 90
        }
    }

    private func startRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartDate else { return }
            self.recordingDurationSeconds = Date().timeIntervalSince(start)
        }
    }

    private func buildMetadataSummary(isPhoto: Bool) -> String {
        let fStop = bokehEnabled ? String(format: "f/%.1f", aperture) : "Deep Focus"
        if isPhoto {
            return "\(fStop) • \(selectedLUT.title) • \(aspectRatio.label)"
        } else {
            return "\(frameRate.rawValue) FPS • \(resolution.label) • \(fStop) • \(selectedLUT.title)"
        }
    }

    private func showToast(_ message: String) {
        toastDismissWorkItem?.cancel()
        statusToastMessage = message
        let work = DispatchWorkItem { [weak self] in
            self?.statusToastMessage = nil
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    private func generateVideoThumbnail(url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        do {
            let (cgImage, _) = try await generator.image(at: .zero)
            return UIImage(cgImage: cgImage)
        } catch {
            return nil
        }
    }

    private func saveVideoToPhotoLibrary(url: URL) async {
        guard photoLibraryAuthorized else { return }
        try? await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    private func savePhotoDataToLibrary(_ data: Data) async {
        guard photoLibraryAuthorized else { return }
        try? await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }
}

// MARK: - Synchronized Video + Depth Delegate

extension CameraManager: AVCaptureDataOutputSynchronizerDelegate {
    func dataOutputSynchronizer(
        _ synchronizer: AVCaptureDataOutputSynchronizer,
        didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection
    ) {
        guard let syncedVideo = synchronizedDataCollection.synchronizedData(for: videoOutput)
                as? AVCaptureSynchronizedSampleBufferData,
              !syncedVideo.sampleBufferWasDropped else {
            return
        }

        let syncedDepth = synchronizedDataCollection.synchronizedData(for: depthOutput)
            as? AVCaptureSynchronizedDepthData
        let depthData = (syncedDepth?.depthDataWasDropped == false) ? syncedDepth?.depthData : nil

        processVideoFrame(sampleBuffer: syncedVideo.sampleBuffer, depthData: depthData)
    }
}

// MARK: - Fallback Video & Audio Delegates

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            processVideoFrame(sampleBuffer: sampleBuffer, depthData: nil)
        } else if output === audioOutput {
            movieRecorder.appendAudioSampleBuffer(sampleBuffer)

            // Update audio meter level (throttled to ~10 Hz inside TelemetryMonitor)
            if let firstChannel = connection.audioChannels.first {
                let db = firstChannel.averagePowerLevel
                let norm = max(0.0, min(1.0, (db + 55.0) / 55.0))
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastAudioPublishTime >= 0.10, abs(norm - lastPublishedAudioLevel) >= 0.03 {
                    lastAudioPublishTime = now
                    lastPublishedAudioLevel = norm
                    DispatchQueue.main.async {
                        self.telemetry.audioLevelNormalized = norm
                    }
                }
            }
        }
    }
}

// MARK: - Photo Capture Delegate

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil, let rawData = photo.fileDataRepresentation() else {
            DispatchQueue.main.async {
                self.showToast("Gagal mengambil foto")
            }
            return
        }

        stateLock.lock()
        let params = pendingPhotoParams ?? renderParams
        let focusSnap = pendingPhotoFocusSnapshot ?? rackFocusEngine.snapshot()
        let fallbackDepth = pendingPhotoFallbackDepth
        stateLock.unlock()

        dataOutputQueue.async { [weak self] in
            guard let self else { return }

            guard var ciImage = CIImage(data: rawData, options: [.applyOrientationProperty: true]) else {
                return
            }
            // Normalize origin to (0, 0)
            if ciImage.extent.origin != .zero {
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y)
                )
            }

            let activeDepth = photo.depthData ?? fallbackDepth
            var blurMask: CIImage?

            if params.bokehEnabled, params.effectiveBlurRadius > 0.2 {
                if let depth = activeDepth {
                    blurMask = self.rackFocusEngine.makeHardwareDisparityMask(
                        depthData: depth,
                        targetExtent: ciImage.extent,
                        focusDisparity: focusSnap.currentDisparity,
                        aperture: params.aperture,
                        blurSigma: 10.0
                    )
                }
                if blurMask == nil {
                    blurMask = self.rackFocusEngine.makeOpticalRadialMask(
                        targetExtent: ciImage.extent,
                        normalizedCenter: focusSnap.currentPoint,
                        aperture: params.aperture
                    )
                }
            }

            let processed = self.imageProcessor.process(
                sourceImage: ciImage,
                blurMask: blurMask,
                params: params,
                blurRadiusScale: 1.0,
                highQualityPhotoBlur: true,
                includeViewfinderOverlays: false,
                includeRecordingOutput: true
            )

            let jpegOptions: [CIImageRepresentationOption: Any] = [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.94
            ]
            guard let finalPhotoImage = processed.recordingImage,
                  let jpegData = self.imageProcessor.ciContext.jpegRepresentation(
                    of: finalPhotoImage,
                    colorSpace: self.imageProcessor.colorSpace,
                    options: jpegOptions
                  ) else {
                return
            }

            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("CineLens_\(UUID().uuidString).jpg")
            try? jpegData.write(to: fileURL)

            let uiImage = UIImage(data: jpegData)
            let summary = self.buildMetadataSummary(isPhoto: true)

            Task {
                await self.savePhotoDataToLibrary(jpegData)
                let item = CapturedMediaItem(
                    id: UUID(),
                    type: .photo,
                    localURL: fileURL,
                    thumbnail: uiImage,
                    createdAt: Date(),
                    metadataSummary: summary
                )
                await MainActor.run {
                    self.capturedItems.insert(item, at: 0)
                    if let uiImage { self.latestThumbnail = uiImage }
                    self.showToast("Foto sinematik tersimpan")
                }
            }
        }
    }
}

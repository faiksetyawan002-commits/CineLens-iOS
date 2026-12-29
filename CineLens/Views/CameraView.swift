import SwiftUI

/// Primary cinematic camera viewfinder & control deck.
struct CameraView: View {
    @EnvironmentObject private var cameraManager: CameraManager

    @State private var imageDisplayRect: CGRect = .zero
    @State private var showProDrawer = false
    @State private var showGallery = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // Live Metal Viewfinder + Framing & Rack Focus Overlays
                ZStack {
                    MetalPreviewView(cameraManager: cameraManager) { rect in
                        imageDisplayRect = rect
                    }

                    if imageDisplayRect.width > 10 {
                        FramingOverlayView(
                            imageRect: imageDisplayRect,
                            aspectRatio: cameraManager.aspectRatio,
                            burnAspectMask: cameraManager.burnAspectMask,
                            gridType: cameraManager.gridOverlay
                        )

                        FocusReticleView(
                            imageRect: imageDisplayRect,
                            currentPoint: cameraManager.currentFocusPoint,
                            markA: cameraManager.focusMarkA,
                            markB: cameraManager.focusMarkB,
                            isAnimating: cameraManager.isRackAnimating,
                            bokehEnabled: cameraManager.bokehEnabled,
                            aperture: cameraManager.aperture,
                            trackingMode: cameraManager.focusTrackingMode
                        )
                    }

                    // Photo shutter flash feedback
                    if cameraManager.flashCaptureEffect {
                        Color.white.opacity(0.65)
                            .allowsHitTesting(false)
                    }
                }
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            if let normalized = MetalPreviewView.normalizedPoint(
                                for: value.location,
                                in: imageDisplayRect
                            ) {
                                cameraManager.tapToRackFocus(at: normalized)
                            }
                        }
                )

                // Cinema HUD Chrome
                VStack(spacing: 0) {
                    topCinemaBar
                        .padding(.horizontal, 12)
                        .padding(.top, 6)

                    // Toast notification banner
                    if let toast = cameraManager.statusToastMessage {
                        Text(toast)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.amberCinema)
                            .clipShape(Capsule())
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    Spacer()

                    if showProDrawer {
                        ProControlsDrawer(
                            cameraManager: cameraManager,
                            isPresented: $showProDrawer
                        )
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    bottomControlDeck
                        .padding(.bottom, 10)
                }
            }
            .onChange(of: geo.size) { _, _ in
                syncInterfaceOrientation()
            }
            .onAppear {
                syncInterfaceOrientation()
                cameraManager.syncRenderParameters()
            }
        }
        .statusBarHidden(true)
        .sheet(isPresented: $showGallery) {
            GalleryReviewView(items: cameraManager.capturedItems)
        }
    }

    // MARK: - Top Cinema Telemetry Bar

    private var topCinemaBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                // REC / STBY Status Pill
                HStack(spacing: 5) {
                    Circle()
                        .fill(cameraManager.isRecording ? Color.red : Color.green.opacity(0.85))
                        .frame(width: 7, height: 7)
                    Text(cameraManager.isRecording
                         ? formattedTimecode(cameraManager.recordingDurationSeconds)
                         : "STBY")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(cameraManager.isRecording ? Color.red.opacity(0.32) : Color.black.opacity(0.62))
                .overlay(
                    Capsule().stroke(cameraManager.isRecording ? Color.red : Color.white.opacity(0.18), lineWidth: 1)
                )
                .clipShape(Capsule())

                // Frame Rate cycle button (24 / 30 / 60 FPS)
                if cameraManager.captureMode.isVideoMode {
                    Button {
                        cycleFrameRate()
                    } label: {
                        Text(cameraManager.frameRate.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.amberCinema)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Capsule())
                    }

                    // Resolution cycle (1080p / 4K)
                    Button {
                        let next: VideoResolution = (cameraManager.resolution == .hd1080) ? .uhd4K : .hd1080
                        cameraManager.setResolution(next)
                    } label: {
                        Text(cameraManager.resolution.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Capsule())
                    }
                }

                // Active LUT badge
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showProDrawer.toggle()
                    }
                } label: {
                    Text(cameraManager.selectedLUT.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Capsule())
                }

                Spacer()

                // Torch toggle
                if cameraManager.torchAvailable {
                    Button {
                        cameraManager.toggleTorch()
                    } label: {
                        Image(systemName: cameraManager.torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 12))
                            .foregroundColor(cameraManager.torchEnabled ? .amberCinema : .white)
                            .padding(7)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Circle())
                    }
                }

                // Flip camera
                Button {
                    cameraManager.flipCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(7)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Circle())
                }
            }

            // Second telemetry row: Depth Source badge, Audio VU Meter & Mini Luma Histogram
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: cameraManager.hardwareDepthAvailable ? "sensor.tag.radiowaves.forward.fill" : "sparkles")
                        .font(.system(size: 9))
                        .foregroundColor(cameraManager.hardwareDepthAvailable ? .green : .amberCinema)
                    Text(cameraManager.activeDepthSource.rawValue)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.55))
                .clipShape(Capsule())

                if cameraManager.captureMode.isVideoMode {
                    AudioVUMeterView(telemetry: cameraManager.telemetry)
                }

                Spacer()

                if cameraManager.showHistogram {
                    HistogramMiniView(telemetry: cameraManager.telemetry)
                        .frame(width: 78, height: 22)
                        .padding(3)
                        .background(Color.black.opacity(0.55))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }

    // MARK: - Bottom Control Deck

    private var bottomControlDeck: some View {
        VStack(spacing: 10) {
            // Lens Selector Row (0.5x / 1x / 2x)
            HStack(spacing: 8) {
                ForEach(cameraManager.availableLenses.filter { $0 != .front }) { lens in
                    let selected = cameraManager.activeLens == lens
                    Button {
                        cameraManager.switchLens(to: lens)
                    } label: {
                        Text(lens.label)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(selected ? .amberCinema : .white.opacity(0.8))
                            .frame(width: 36, height: 26)
                            .background(Color.black.opacity(selected ? 0.78 : 0.45))
                            .overlay(
                                Circle().stroke(selected ? Color.amberCinema : Color.clear, lineWidth: 1)
                            )
                            .clipShape(Circle())
                    }
                }
            }

            // Rack Focus & Aperture Dial Strip
            ApertureDialView(cameraManager: cameraManager)

            // Capture Mode Segmented Pill Buttons (FOTO / CINEMA / PRO)
            HStack(spacing: 4) {
                ForEach(CaptureMode.allCases) { mode in
                    let selected = cameraManager.captureMode == mode
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            cameraManager.setCaptureMode(mode)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: iconName(for: mode))
                                .font(.system(size: 10, weight: .bold))
                            Text(mode.title)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .foregroundColor(selected ? .black : .white.opacity(0.82))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(selected ? Color.amberCinema : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(cameraManager.isRecording)
                }
            }
            .padding(4)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.72))
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
            )
            .opacity(cameraManager.isRecording ? 0.55 : 1.0)
            .padding(.top, 2)

            // Main Action Row: Gallery Thumbnail | Shutter / Record | Pro Rig Drawer
            HStack {
                // Gallery Review Button
                Button {
                    showGallery = true
                } label: {
                    ZStack {
                        if let thumb = cameraManager.latestThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.12)
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 18))
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )
                }

                Spacer()

                // Cinema Shutter / Record Button
                Button {
                    cameraManager.triggerShutterAction()
                } label: {
                    shutterButtonGraphic
                }

                Spacer()

                // Pro Controls Rig Toggle
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showProDrawer.toggle()
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 18, weight: .semibold))
                        Text("RIG")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(showProDrawer ? .black : .white)
                    .frame(width: 48, height: 48)
                    .background(showProDrawer ? Color.amberCinema : Color.white.opacity(0.14))
                    .clipShape(Circle())
                }
            }
            .padding(.horizontal, 28)
        }
    }

    private var shutterButtonGraphic: some View {
        ZStack {
            Circle()
                .stroke(Color.white, lineWidth: 3.5)
                .frame(width: 74, height: 74)

            if cameraManager.captureMode == .photo {
                Circle()
                    .fill(Color.white)
                    .frame(width: 60, height: 60)
            } else {
                RoundedRectangle(cornerRadius: cameraManager.isRecording ? 8 : 30, style: .continuous)
                    .fill(Color.red)
                    .frame(
                        width: cameraManager.isRecording ? 28 : 58,
                        height: cameraManager.isRecording ? 28 : 58
                    )
                    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: cameraManager.isRecording)
            }
        }
    }

    private func iconName(for mode: CaptureMode) -> String {
        switch mode {
        case .photo: return "camera.fill"
        case .cinematicVideo: return "film"
        case .proVideo: return "video.fill"
        }
    }

    private func cycleFrameRate() {
        let all = CinemaFrameRate.allCases
        let currentIdx = all.firstIndex(of: cameraManager.frameRate) ?? 0
        let next = all[(currentIdx + 1) % all.count]
        cameraManager.setFrameRate(next)
    }

    private func formattedTimecode(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func syncInterfaceOrientation() {
        let orientation = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
            .interfaceOrientation ?? .portrait
        cameraManager.updateVideoOrientation(orientation)
    }
}

private struct AudioVUMeterView: View {
    @ObservedObject var telemetry: TelemetryMonitor

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "mic.fill")
                .font(.system(size: 8))
                .foregroundColor(.white.opacity(0.75))
            GeometryReader { barGeo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule()
                        .fill(telemetry.audioLevelNormalized > 0.85 ? Color.red : Color.green)
                        .frame(width: barGeo.size.width * CGFloat(telemetry.audioLevelNormalized))
                }
            }
            .frame(width: 44, height: 5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.55))
        .clipShape(Capsule())
    }
}

private struct HistogramMiniView: View {
    @ObservedObject var telemetry: TelemetryMonitor

    var body: some View {
        let bins = telemetry.histogramBins
        GeometryReader { geo in
            Path { path in
                guard bins.count > 1 else { return }
                let step = geo.size.width / CGFloat(bins.count - 1)
                path.move(to: CGPoint(x: 0, y: geo.size.height))
                for (index, val) in bins.enumerated() {
                    let x = CGFloat(index) * step
                    let y = geo.size.height * (1.0 - CGFloat(max(0, min(1, val))))
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                path.closeSubpath()
            }
            .fill(Color.white.opacity(0.65))
        }
    }
}

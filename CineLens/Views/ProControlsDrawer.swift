import SwiftUI

/// Collapsible cinema rig drawer for Film LUT color grading, Manual Exposure (ISO / 180° Shutter / WB),
/// and Framing / Assist tools (2.39:1 aspect, Grids, Focus Peaking, Zebras, Histogram).
struct ProControlsDrawer: View {
    @ObservedObject var cameraManager: CameraManager
    @Binding var isPresented: Bool

    enum Tab: String, CaseIterable, Identifiable {
        case color = "COLOR"
        case exposure = "EXPOSURE"
        case frame = "TOOLS"

        var id: String { rawValue }
    }

    @State private var selectedTab: Tab = .color

    private let shutterPresets: [(label: String, seconds: Double)] = [
        ("1/48s", 1.0 / 48.0),
        ("1/60s", 1.0 / 60.0),
        ("1/100s", 1.0 / 100.0),
        ("1/250s", 1.0 / 250.0),
        ("1/1000s", 1.0 / 1000.0)
    ]

    var body: some View {
        VStack(spacing: 10) {
            // Drawer Header Tabs
            HStack(spacing: 8) {
                ForEach(Tab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(selectedTab == tab ? .black : .white.opacity(0.75))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selectedTab == tab ? Color.amberCinema : Color.white.opacity(0.1))
                            .clipShape(Capsule())
                    }
                }

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        isPresented = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                        .padding(7)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
            }

            // Tab Content
            switch selectedTab {
            case .color:
                colorGradingTab
            case .exposure:
                exposureTab
            case .frame:
                toolsTab
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.86))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        )
        .padding(.horizontal, 12)
    }

    // MARK: - Color & Film LUT Tab

    private var colorGradingTab: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FilmLUTPreset.allCases) { preset in
                        let selected = cameraManager.selectedLUT == preset
                        Button {
                            cameraManager.selectedLUT = preset
                            cameraManager.syncRenderParameters()
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color(hex: preset.badgeColorHex).opacity(0.95),
                                                Color(hex: preset.badgeColorHex).opacity(0.35)
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 56, height: 34)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(selected ? Color.amberCinema : Color.white.opacity(0.2), lineWidth: selected ? 2 : 0.7)
                                    )
                                Text(preset.title)
                                    .font(.system(size: 10, weight: selected ? .bold : .medium))
                                    .foregroundColor(selected ? .amberCinema : .white.opacity(0.85))
                            }
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                sliderItem(title: "LUT", value: Binding(
                    get: { Double(cameraManager.lutIntensity) },
                    set: {
                        cameraManager.lutIntensity = Float($0)
                        cameraManager.syncRenderParameters()
                    }
                ))
                sliderItem(title: "HALATION", value: Binding(
                    get: { Double(cameraManager.halationAmount) },
                    set: {
                        cameraManager.halationAmount = Float($0)
                        cameraManager.syncRenderParameters()
                    }
                ))
                sliderItem(title: "VIGNETTE", value: Binding(
                    get: { Double(cameraManager.vignetteAmount) },
                    set: {
                        cameraManager.vignetteAmount = Float($0)
                        cameraManager.syncRenderParameters()
                    }
                ))
            }
        }
    }

    // MARK: - Exposure & White Balance Tab

    private var exposureTab: some View {
        VStack(spacing: 10) {
            HStack {
                Toggle(isOn: Binding(
                    get: { cameraManager.autoExposureEnabled },
                    set: { cameraManager.setAutoExposure($0) }
                )) {
                    Text("Auto Exposure")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                }
                .toggleStyle(.switch)
                .tint(.amberCinema)
            }

            if cameraManager.autoExposureEnabled {
                HStack {
                    Text("EV BIAS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 60, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(cameraManager.exposureBias) },
                            set: { cameraManager.setExposureBias(Float($0)) }
                        ),
                        in: -2.5...2.5
                    )
                    .tint(.amberCinema)
                    Text(String(format: "%+.1f", cameraManager.exposureBias))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.amberCinema)
                        .frame(width: 40, alignment: .trailing)
                }
            } else {
                // Manual ISO slider
                HStack {
                    Text("ISO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 48, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(cameraManager.isoValue) },
                            set: { cameraManager.applyManualExposure(iso: Float($0)) }
                        ),
                        in: Double(cameraManager.minISO)...Double(cameraManager.maxISO)
                    )
                    .tint(.amberCinema)
                    Text("\(Int(cameraManager.isoValue))")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.amberCinema)
                        .frame(width: 44, alignment: .trailing)
                }

                // Shutter Speed Presets
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("SHUTTER")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                        ForEach(shutterPresets, id: \.label) { item in
                            let selected = abs(cameraManager.shutterSeconds - item.seconds) < 0.002
                            Button {
                                cameraManager.applyManualExposure(shutter: item.seconds)
                            } label: {
                                Text(item.label)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(selected ? .black : .white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(selected ? Color.amberCinema : Color.white.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
            }

            // White Balance Presets
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("WB")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                    ForEach(WhiteBalancePreset.allCases) { wb in
                        let selected = cameraManager.whiteBalancePreset == wb
                        Button {
                            cameraManager.setWhiteBalance(wb)
                        } label: {
                            Text(wb.label)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(selected ? .black : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(selected ? Color.amberCinema : Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    // MARK: - Framing & Monitoring Tools Tab

    private var toolsTab: some View {
        VStack(spacing: 10) {
            // Aspect Ratios
            HStack(spacing: 6) {
                Text("ASPECT")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 48, alignment: .leading)
                ForEach(AspectRatioPreset.allCases) { ratio in
                    let selected = cameraManager.aspectRatio == ratio
                    Button {
                        cameraManager.aspectRatio = ratio
                        cameraManager.syncRenderParameters()
                    } label: {
                        Text(ratio.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(selected ? .black : .white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(selected ? Color.amberCinema : Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }
            }

            // Grid Overlays
            HStack(spacing: 6) {
                Text("GRID")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 48, alignment: .leading)
                ForEach(GridOverlayType.allCases) { grid in
                    let selected = cameraManager.gridOverlay == grid
                    Button {
                        cameraManager.gridOverlay = grid
                    } label: {
                        Text(grid.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(selected ? .black : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(selected ? Color.amberCinema : Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }
            }

            // Pro Monitoring Toggles
            HStack(spacing: 8) {
                toolTogglePill(
                    title: "PEAKING",
                    isOn: cameraManager.focusPeakingEnabled
                ) {
                    cameraManager.focusPeakingEnabled.toggle()
                    cameraManager.syncRenderParameters()
                }
                toolTogglePill(
                    title: "ZEBRA",
                    isOn: cameraManager.zebraEnabled
                ) {
                    cameraManager.zebraEnabled.toggle()
                    cameraManager.syncRenderParameters()
                }
                toolTogglePill(
                    title: "HISTOGRAM",
                    isOn: cameraManager.showHistogram
                ) {
                    cameraManager.showHistogram.toggle()
                    cameraManager.syncRenderParameters()
                }
                toolTogglePill(
                    title: "BURN MASK",
                    isOn: cameraManager.burnAspectMask
                ) {
                    cameraManager.burnAspectMask.toggle()
                    cameraManager.syncRenderParameters()
                }
            }
        }
    }

    private func sliderItem(title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                Spacer()
                Text("\(Int(value.wrappedValue * 100))%")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.amberCinema)
            }
            Slider(value: value, in: 0...1)
                .tint(.amberCinema)
        }
    }

    private func toolTogglePill(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(isOn ? .black : .white.opacity(0.85))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(isOn ? Color.amberCinema : Color.white.opacity(0.12))
                .clipShape(Capsule())
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

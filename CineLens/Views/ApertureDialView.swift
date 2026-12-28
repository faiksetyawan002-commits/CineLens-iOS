import SwiftUI

/// Tactile cinema Rack Focus & Depth Bokeh control bar featuring A/B focus marks,
/// pull transition speed, aperture f-stop selector, and manual focus wheel.
struct ApertureDialView: View {
    @ObservedObject var cameraManager: CameraManager
    @State private var showApertureWheel = false
    @State private var showManualFocusSlider = false

    private let fStops: [Float] = [1.4, 1.8, 2.0, 2.8, 4.0, 5.6, 8.0, 11.0, 16.0]
    private let rackSpeeds: [Double] = [0.6, 1.2, 2.0, 3.0]

    var body: some View {
        VStack(spacing: 8) {
            if showApertureWheel {
                apertureStrip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showManualFocusSlider {
                manualFocusBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Main Rack Focus A / B & Aperture Action Strip
            HStack(spacing: 6) {
                // Bokeh & Aperture f-stop pill
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showApertureWheel.toggle()
                        if showApertureWheel { showManualFocusSlider = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: cameraManager.bokehEnabled ? "camera.aperture" : "circle.dashed")
                            .font(.system(size: 12, weight: .semibold))
                        Text(cameraManager.bokehEnabled
                             ? String(format: "f/%.1f", cameraManager.aperture)
                             : "OFF")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(cameraManager.bokehEnabled ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(cameraManager.bokehEnabled ? Color.amberCinema : Color.white.opacity(0.14))
                    .clipShape(Capsule())
                }

                // Mark A Set / Pull button
                markButton(
                    label: "A",
                    mark: cameraManager.focusMarkA,
                    color: .cyan
                ) {
                    if cameraManager.focusMarkA == nil {
                        cameraManager.saveFocusMarkA()
                    } else {
                        cameraManager.pullFocusToMark("A")
                    }
                } onLongPress: {
                    cameraManager.saveFocusMarkA()
                }

                // Motorized Pull A <-> B trigger
                Button {
                    cameraManager.toggleABFocusPull()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .bold))
                        Text("RACK")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor((cameraManager.focusMarkA != nil && cameraManager.focusMarkB != nil) ? .black : .white.opacity(0.7))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (cameraManager.focusMarkA != nil && cameraManager.focusMarkB != nil)
                        ? Color.amberCinema
                        : Color.white.opacity(0.12)
                    )
                    .clipShape(Capsule())
                }

                // Mark B Set / Pull button
                markButton(
                    label: "B",
                    mark: cameraManager.focusMarkB,
                    color: .orange
                ) {
                    if cameraManager.focusMarkB == nil {
                        cameraManager.saveFocusMarkB()
                    } else {
                        cameraManager.pullFocusToMark("B")
                    }
                } onLongPress: {
                    cameraManager.saveFocusMarkB()
                }

                // Rack Transition Speed cycle
                Button {
                    cycleRackSpeed()
                } label: {
                    Text(String(format: "%.1fs", cameraManager.rackDuration))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                }

                // Manual Follow-Focus Wheel toggle
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showManualFocusSlider.toggle()
                        if showManualFocusSlider { showApertureWheel = false }
                    }
                } label: {
                    Image(systemName: "dial.low.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(showManualFocusSlider ? .black : .white)
                        .padding(7)
                        .background(showManualFocusSlider ? Color.amberCinema : Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial.opacity(0.85))
            .clipShape(Capsule())
        }
    }

    private var apertureStrip: some View {
        HStack(spacing: 8) {
            Button {
                cameraManager.bokehEnabled.toggle()
                cameraManager.syncRenderParameters()
            } label: {
                Text(cameraManager.bokehEnabled ? "BOKEH" : "DEEP")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(cameraManager.bokehEnabled ? .black : .white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(cameraManager.bokehEnabled ? Color.amberCinema : Color.white.opacity(0.18))
                    .clipShape(Capsule())
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(fStops, id: \.self) { stop in
                        let selected = abs(cameraManager.aperture - stop) < 0.05 && cameraManager.bokehEnabled
                        Button {
                            cameraManager.bokehEnabled = true
                            cameraManager.aperture = stop
                            cameraManager.syncRenderParameters()
                        } label: {
                            Text(String(format: "f/%.1f", stop))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(selected ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(selected ? Color.amberCinema : Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var manualFocusBar: some View {
        VStack(spacing: 4) {
            HStack {
                Text("MANUAL FOLLOW FOCUS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.amberCinema)
                Spacer()
                Button {
                    cameraManager.focusTrackingMode = (cameraManager.focusTrackingMode == .rackManual)
                        ? .autoSubject
                        : .rackManual
                    cameraManager.syncRenderParameters()
                } label: {
                    Text(cameraManager.focusTrackingMode.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.amberCinema)
                        .clipShape(Capsule())
                }
                if cameraManager.focusMarkA != nil || cameraManager.focusMarkB != nil {
                    Button("Clear A/B") {
                        cameraManager.clearFocusMarks()
                    }
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                }
            }

            HStack(spacing: 8) {
                Text("FAR")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.6))
                Slider(
                    value: Binding(
                        get: { Double(cameraManager.manualFocusDisparity) },
                        set: { cameraManager.setManualFocusDisparity(Float($0)) }
                    ),
                    in: 0.05...1.8
                )
                .tint(.amberCinema)
                Text("NEAR")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func markButton(
        label: String,
        mark: FocusMark?,
        color: Color,
        onTap: @escaping () -> Void,
        onLongPress: @escaping () -> Void
    ) -> some View {
        let isActive = cameraManager.activeFocusMarkLabel == label
        return Text(mark == nil ? "+\(label)" : label)
            .font(.system(size: 11, weight: .heavy, design: .monospaced))
            .foregroundColor(isActive ? .black : (mark != nil ? color : .white.opacity(0.85)))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                isActive
                ? color
                : (mark != nil ? color.opacity(0.22) : Color.white.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .stroke(mark != nil ? color.opacity(0.75) : Color.clear, lineWidth: 1)
            )
            .clipShape(Capsule())
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.45, perform: onLongPress)
    }

    private func cycleRackSpeed() {
        let current = cameraManager.rackDuration
        let currentIdx = rackSpeeds.firstIndex(where: { abs($0 - current) < 0.1 }) ?? 0
        let nextIndex = (currentIdx + 1) % rackSpeeds.count
        cameraManager.rackDuration = rackSpeeds[nextIndex]
        cameraManager.syncRenderParameters()
    }
}

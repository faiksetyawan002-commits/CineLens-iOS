import SwiftUI

/// Onboarding permission screen explaining Camera, Microphone, and Photos access.
struct PermissionsView: View {
    @EnvironmentObject private var cameraManager: CameraManager

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "camera.aperture")
                    .font(.system(size: 64, weight: .thin))
                    .foregroundColor(.amberCinema)

                VStack(spacing: 8) {
                    Text("CineLens")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text("Kamera Sinematik iPhone dengan Rack Focus & Depth Bokeh")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                VStack(alignment: .leading, spacing: 14) {
                    permissionRow(
                        icon: "video.fill",
                        title: "Kamera & Depth Sensor",
                        subtitle: "Untuk pratinjau langsung, bokeh sinematik f/1.4–f/16, dan Rack Focus."
                    )
                    permissionRow(
                        icon: "mic.fill",
                        title: "Mikrofon",
                        subtitle: "Untuk merekam audio jernih bersamaan dengan video 24fps."
                    )
                    permissionRow(
                        icon: "photo.on.rectangle.angled",
                        title: "Galeri Foto",
                        subtitle: "Untuk menyimpan foto dan video sinematik langsung ke iPhone Anda."
                    )
                }
                .padding(20)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 20)

                Spacer()

                if cameraManager.permissionDeniedPermanently {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Text("Buka Pengaturan iPhone")
                            .font(.headline)
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(Color.amberCinema)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(.horizontal, 24)
                } else {
                    Button {
                        Task {
                            await cameraManager.checkAndRequestPermissionsIfNeeded()
                        }
                    } label: {
                        Text("Izinkan Akses Kamera")
                            .font(.headline)
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(Color.amberCinema)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(.horizontal, 24)
                }

                Spacer(minLength: 24)
            }
        }
    }

    private func permissionRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(.amberCinema)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.7))
            }
        }
    }
}

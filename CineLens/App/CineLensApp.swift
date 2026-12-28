import SwiftUI

@main
struct CineLensApp: App {
    @StateObject private var cameraManager = CameraManager()

    var body: some Scene {
        WindowGroup {
            RootContentView()
                .environmentObject(cameraManager)
                .preferredColorScheme(.dark)
        }
    }
}

private struct RootContentView: View {
    @EnvironmentObject private var cameraManager: CameraManager

    var body: some View {
        Group {
            if cameraManager.hasRequiredPermissions {
                CameraView()
            } else {
                PermissionsView()
            }
        }
        .task {
            await cameraManager.checkAndRequestPermissionsIfNeeded()
        }
    }
}

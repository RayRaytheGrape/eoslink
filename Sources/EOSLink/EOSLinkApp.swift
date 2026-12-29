import SwiftUI
import UIKit

@main
struct EOSLinkApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var bluetooth = BluetoothCamera()
    @StateObject private var timer = ShotTimer()

    var body: some View {
        Group {
            if camera.phase == .connected {
                ShootView(camera: camera, timer: timer)
            } else {
                ConnectView(camera: camera, bluetooth: bluetooth, timer: timer)
            }
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .onAppear { bluetooth.resume() }
        .onChange(of: camera.phase == .connected || timer.isRunning, initial: true) { _, isActive in
            // A locked iPhone would end the connection.
            UIApplication.shared.isIdleTimerDisabled = isActive
        }
        .onChange(of: bluetooth.network) { _, network in
            if let network, !network.address.isEmpty { camera.address = network.address }
        }
    }
}

enum Theme {
    static let accent = Color(red: 1.0, green: 0.78, blue: 0.16)   // focus-point yellow
    static let ready = Color(red: 0.24, green: 0.86, blue: 0.52)
    static let recording = Color(red: 0.95, green: 0.23, blue: 0.21)
    static let dim = Color.white.opacity(0.6)
    static let panel = Color.white.opacity(0.1)
}

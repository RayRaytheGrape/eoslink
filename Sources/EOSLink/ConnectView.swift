import SwiftUI
import UIKit

/// The first screen. Wi-Fi gives live view, settings and photos. Bluetooth is a
/// quick remote that needs no network.
struct ConnectView: View {
    private enum Screen: String, Identifiable {
        case log, address, timer
        var id: String { rawValue }
    }

    @ObservedObject var camera: CameraModel
    @ObservedObject var bluetooth: BluetoothCamera
    @ObservedObject var timer: ShotTimer
    @AppStorage("usesBluetooth") private var usesBluetooth = false
    @State private var screen: Screen?

    var body: some View {
        VStack(spacing: 0) {
            TextSwitch(left: "Wi-Fi", right: "Bluetooth", isRight: usesBluetooth) { usesBluetooth = $0 }
                .disabled(camera.isBusy || timer.isRunning)
                .padding(.vertical, 4)
            if usesBluetooth {
                BluetoothView(bluetooth: bluetooth, timer: timer) { usesBluetooth = false }
                bottom(BluetoothButton(bluetooth: bluetooth, timer: timer)) {
                    RoundButton(symbol: "timer", label: "Timer") { screen = .timer }
                        .disabled(bluetooth.state != .ready || timer.isRunning)
                }
            } else {
                wifi
                bottom(connectButton) {
                    RoundButton(symbol: "wifi", label: "Address") { screen = .address }
                        .disabled(camera.isBusy)
                }
            }
        }
        .sheet(item: $screen) { screen in
            switch screen {
            case .log: LogView()
            case .address: AddressView(camera: camera)
            case .timer:
                TimerView(timer: timer, usesWiFi: false, isBulb: true) {
                    timer.start { plan in try await bluetooth.shoot(bulb: plan.bulb) }
                }
            }
        }
    }

    private func bottom<Main: View, Side: View>(
        _ main: Main, @ViewBuilder side: () -> Side
    ) -> some View {
        HStack {
            RoundButton(symbol: "text.alignleft", label: "Log") { screen = .log }
            Spacer()
            main
            Spacer()
            side()
        }
        .padding(.horizontal, 32)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    // MARK: Wi-Fi

    private var wifi: some View {
        ZStack {
            Color(white: 0.07)
            FocusBrackets()
                .stroke(frameColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 270, height: 180)
            VStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
            .frame(width: 240)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var connectButton: some View {
        Button { camera.connectOrCancel() } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 4)
                if camera.isBusy {
                    ProgressView().tint(.white)
                } else {
                    Circle().fill(.white).padding(7)
                }
            }
            .frame(width: 78, height: 78)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(camera.isBusy ? "Cancel" : "Connect")
    }

    private var frameColor: Color {
        switch camera.phase {
        case .idle: return .white.opacity(0.5)
        case .connecting: return Theme.accent
        case .connected: return Theme.ready
        case .failed: return .orange
        }
    }

    private var title: String {
        switch camera.phase {
        case .idle: return "Ready to connect"
        case .connecting: return "Connecting"
        case .connected: return "Connected"
        case .failed: return "Not connected"
        }
    }

    private var detail: String {
        switch camera.phase {
        case .idle: return "Join the camera's Wi-Fi in Settings, then tap the button"
        case .connecting(let step): return step
        case .connected: return ""
        case .failed(let reason): return reason
        }
    }
}

private struct AddressView: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.2", text: $camera.address)
                        .keyboardType(.numbersAndPunctuation)
                        .monospacedDigit()
                } header: {
                    Text("Camera address")
                } footer: {
                    Text("Usually 192.168.1.2. If that fails, open Settings > Wi-Fi, tap the info button next to the camera's network and try the Router address.")
                }
            }
            .navigationTitle("Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .tint(Theme.accent)
        .presentationDetents([.medium])
    }
}

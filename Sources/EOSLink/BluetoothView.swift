import SwiftUI
import UIKit

/// Status and extras of the Bluetooth remote. The shutter button is below it.
struct BluetoothView: View {
    @ObservedObject var bluetooth: BluetoothCamera
    @ObservedObject var timer: ShotTimer
    let showWiFi: () -> Void
    @State private var asksToTurnOff = false
    @State private var asksToForget = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(Theme.dim)
                    if let note = bluetooth.note {
                        Text(note).font(.subheadline).foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 20)
                if bluetooth.state == .ready { actions }
                if bluetooth.isPaired { location }
                if bluetooth.isPaired { forget }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(white: 0.07))
        .onAppear { bluetooth.showRemote(true) }
        .onDisappear { bluetooth.showRemote(false) }
    }

    // MARK: Status

    private var title: String {
        switch bluetooth.state {
        case .off: return "Bluetooth is off"
        case .unpaired: return "Pair with the camera"
        case .searching: return "Looking for the camera"
        case .waiting: return "Waiting for \(bluetooth.cameraName ?? "the camera")"
        case .connecting: return "Connecting"
        case .confirming: return "Choose OK on the camera"
        case .ready: return timer.isRunning ? timer.status : (bluetooth.cameraName ?? "Connected")
        case .failed: return "Not connected"
        }
    }

    private var detail: String {
        switch bluetooth.state {
        case .off(let reason), .failed(let reason):
            return reason
        case .unpaired, .searching:
            return """
                On the camera, open Menu > Wi-Fi/Bluetooth connection > Connect to smartphone > \
                Pair via Bluetooth, and choose Do not display if it offers a QR code. \
                Then tap the round button here.
                """
        case .waiting:
            return "It connects by itself when the camera is near and its Bluetooth is on."
        case .connecting:
            return "Accept the pairing question on this iPhone if one appears."
        case .confirming:
            return "The camera asks whether this iPhone may connect."
        case .ready:
            if bluetooth.isExposing { return "The picture is running. Press again to end it." }
            return "Press the round button to focus and take a picture. On Bulb, press once to start and once to stop."
        }
    }

    // MARK: Rows

    @ViewBuilder private var actions: some View {
        wifi
        Divider()
        row(bluetooth.isRecording ? "Stop video" : "Start video",
            symbol: bluetooth.isRecording ? "stop.fill" : "video") {
            bluetooth.startOrStopRecording()
        }
        .disabled(timer.isRunning)
        Divider()
        HStack {
            Label("Motor zoom", systemImage: "plus.magnifyingglass").labelStyle(RowLabel())
            Spacer()
            HoldButton(symbol: "minus", label: "Zoom out") { bluetooth.zoom(closer: false, isHeld: $0) }
            HoldButton(symbol: "plus", label: "Zoom in") { bluetooth.zoom(closer: true, isHeld: $0) }
        }
        .frame(minHeight: 54)
        Divider()
        row("Turn camera off", symbol: "power") { asksToTurnOff = true }
            .disabled(timer.isRunning)
            .confirmationDialog("Turn the camera off?", isPresented: $asksToTurnOff, titleVisibility: .visible) {
                Button("Turn off") { bluetooth.turnCameraOff() }
            } message: {
                Text("Use its power switch to turn it on again.")
            }
        Divider()
    }

    @ViewBuilder private var wifi: some View {
        row(bluetooth.isStartingWiFi ? "Turning on Wi-Fi" : "Turn on camera Wi-Fi", symbol: "wifi") {
            bluetooth.startWiFi()
        }
        .disabled(bluetooth.isStartingWiFi || timer.isRunning)
        if let network = bluetooth.network, network.isComplete {
            VStack(alignment: .leading, spacing: 10) {
                Text("Open Settings > Wi-Fi, choose \(network.name) and paste the password. iOS remembers it for next time.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                HStack(spacing: 24) {
                    Button("Copy password") { UIPasteboard.general.string = network.password }
                    Button("Continue to Wi-Fi", action: showWiFi)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(minHeight: 44)
            }
            .padding(.bottom, 8)
        }
    }

    private var location: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $bluetooth.sendsLocation) {
                Label("Add location to pictures", systemImage: "location").labelStyle(RowLabel())
            }
            .frame(minHeight: 54)
            if bluetooth.sendsLocation, let note = bluetooth.locationNote {
                Text(note).font(.footnote).foregroundStyle(Theme.dim).padding(.bottom, 10)
            }
            Divider()
        }
    }

    private var forget: some View {
        row("Forget this camera", symbol: "xmark") { asksToForget = true }
            .disabled(timer.isRunning)
            .confirmationDialog("Forget this camera?", isPresented: $asksToForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { bluetooth.forget() }
            } message: {
                Text("To pair again, also forget it in Settings > Bluetooth and delete this iPhone on the camera.")
            }
    }

    private func row(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(RowLabel())
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The round button of the Bluetooth screen: pair first, then the shutter.
struct BluetoothButton: View {
    @ObservedObject var bluetooth: BluetoothCamera
    @ObservedObject var timer: ShotTimer

    var body: some View {
        switch bluetooth.state {
        case .ready:
            if timer.isRunning {
                ShutterButton(look: .stop, down: {}, up: { if !$0 { timer.stop() } })
            } else {
                ShutterButton(
                    look: .picture, isLit: bluetooth.isExposing,
                    down: { bluetooth.press() }, up: { _ in bluetooth.release() })
            }
        case .searching, .connecting, .confirming:
            round(ProgressView().tint(.white), label: "Cancel") { bluetooth.cancelPairing() }
        case .unpaired, .failed:
            round(Circle().fill(.white).padding(7), label: "Pair") { bluetooth.pair() }
        case .waiting, .off:
            round(Circle().fill(Theme.panel).padding(7), label: "Waiting") {}.disabled(true)
        }
    }

    private func round<Core: View>(
        _ core: Core, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4)
                core
            }
            .frame(width: 78, height: 78)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct RowLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.icon.frame(width: 24).foregroundStyle(Theme.dim)
            configuration.title
        }
    }
}

/// Works for as long as it is held.
private struct HoldButton: View {
    let symbol: String
    let label: String
    let change: (Bool) -> Void
    @GestureState private var isPressed = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 44, height: 44)
            .background(isPressed ? Color.white.opacity(0.3) : Theme.panel, in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).updating($isPressed) { _, pressed, _ in pressed = true })
            .onChange(of: isPressed) { _, pressed in change(pressed) }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }
}

import SwiftUI
import UIKit

/// Phase 1 screen, laid out like a camera: readouts on top, a viewfinder in the
/// middle, and one large button within thumb reach.
struct ConnectView: View {
    @StateObject private var camera = CameraModel()
    @State private var showLog = false
    @State private var showSettings = false
    @State private var showGallery = false

    var body: some View {
        VStack(spacing: 0) {
            readouts
            viewfinder
            features
            controls
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .sheet(isPresented: $showLog) { LogView(camera: camera) }
        .sheet(isPresented: $showSettings) { AddressView(camera: camera) }
        .sheet(isPresented: $showGallery) { GalleryView(camera: camera) }
    }

    private var readouts: some View {
        HStack {
            ReadoutItem(title: "Camera", value: camera.readout.model)
            ReadoutItem(title: "Firmware", value: camera.readout.firmware)
            ReadoutItem(title: "Card free", value: camera.readout.card)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var viewfinder: some View {
        ZStack {
            Color(white: 0.07)
            FocusBrackets()
                .stroke(frameColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 240, height: 160)
            VStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var features: some View {
        HStack(spacing: 8) {
            ForEach(camera.features) { feature in
                Label(feature.name, systemImage: feature.available ? "checkmark" : "xmark")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(feature.available ? Color.white : Theme.dim)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 12)
    }

    private var controls: some View {
        HStack {
            RoundButton(symbol: "text.alignleft", label: "Log") { showLog = true }
            Spacer()
            Button { camera.mainButton() } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                    buttonCore
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(buttonLabel)
            Spacer()
            if camera.phase == .connected {
                RoundButton(symbol: "photo.on.rectangle", label: "Photos") { showGallery = true }
            } else {
                RoundButton(symbol: "wifi", label: "Address") { showSettings = true }
                    .disabled(camera.isBusy)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    @ViewBuilder private var buttonCore: some View {
        switch camera.phase {
        case .idle, .failed:
            Circle().fill(.white).frame(width: 64, height: 64)
        case .connecting:
            ProgressView().tint(.white)
        case .connected:
            RoundedRectangle(cornerRadius: 6).fill(Theme.ready).frame(width: 30, height: 30)
        }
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
        case .connected: return "Tap Photos to see the card. Tap the button to disconnect."
        case .failed(let reason): return reason
        }
    }

    private var buttonLabel: String {
        switch camera.phase {
        case .idle, .failed: return "Connect"
        case .connecting: return "Cancel"
        case .connected: return "Disconnect"
        }
    }
}

private struct ReadoutItem: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title).font(.caption2).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 50, height: 50)
                .background(Theme.panel, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The four corners of a focus frame.
private struct FocusBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let arm: CGFloat = 22
        var path = Path()
        for (x, dx) in [(rect.minX, arm), (rect.maxX, -arm)] {
            for (y, dy) in [(rect.minY, arm), (rect.maxY, -arm)] {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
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

private struct LogView: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(camera.log.isEmpty ? "Nothing yet. Connect first." : camera.logText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy") { UIPasteboard.general.string = camera.logText }
                        .disabled(camera.log.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }
}

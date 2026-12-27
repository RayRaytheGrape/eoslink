import Foundation
import SwiftUI

@MainActor
final class CameraModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case connected
        case failed(String)
    }

    struct Feature: Identifiable {
        let name: String
        let available: Bool
        var id: String { name }
    }

    struct Readout {
        var model = "--"
        var firmware = "--"
        var card = "--"
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var readout = Readout()
    @Published private(set) var features: [Feature] = []
    @Published private(set) var log: [String] = []
    @Published var address = UserDefaults.standard.string(forKey: "cameraIP") ?? "192.168.1.2" {
        didSet { UserDefaults.standard.set(address, forKey: "cameraIP") }
    }

    private var client: PTPIPClient?
    private var attempt: Task<Void, Never>?
    private let started = Date()

    var isBusy: Bool {
        if case .connecting = phase { return true }
        return false
    }

    var logText: String { log.joined(separator: "\n") }

    func mainButton() {
        switch phase {
        case .idle, .failed:
            attempt = Task { await connect() }
        case .connecting, .connected:
            attempt?.cancel()
            Task { await disconnect() }
        }
    }

    private func connect() async {
        let ip = address.trimmingCharacters(in: .whitespaces)
        guard Self.isValid(ip) else {
            phase = .failed(PTPError.badAddress.localizedDescription)
            return
        }
        readout = Readout()
        features = []
        let client = PTPIPClient(host: ip) { [weak self] line in
            Task { @MainActor [weak self] in self?.add(line) }
        }
        self.client = client
        do {
            phase = .connecting("If the camera asks, choose OK on it")
            _ = try await client.connect(clientID: Self.clientID, clientName: "iPhone")
            phase = .connecting("Opening a session")
            try await client.openSession()
            phase = .connecting("Reading camera details")
            let info = try await client.deviceInfo()
            readout.model = info.model.replacingOccurrences(of: "Canon ", with: "")
            readout.firmware = info.firmware
            features = Self.featureList(info.operations)
            add("\(info.manufacturer) \(info.model), firmware \(info.firmware)")
            add("Commands: " + info.operations.sorted().map(hex).joined(separator: " "))
            if let card = try await client.storages().first {
                readout.card = ByteCountFormatter.string(
                    fromByteCount: Int64(clamping: card.free), countStyle: .file)
            }
            guard !Task.isCancelled else { return }
            phase = .connected
        } catch {
            await client.disconnect()
            guard !Task.isCancelled else { return }
            self.client = nil
            add("STOP: \(error.localizedDescription) [\(error)]")
            phase = .failed(error.localizedDescription)
        }
    }

    private func disconnect() async {
        phase = .idle
        let old = client
        client = nil
        await old?.disconnect()
    }

    private func add(_ line: String) {
        let seconds = String(format: "%7.2f", Date().timeIntervalSince(started))
        log.append("[\(seconds)] \(line)")
    }

    /// The camera remembers this phone by this ID, so it is created only once.
    private static var clientID: UUID {
        let key = "clientID"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved) {
            return id
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private static func isValid(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    private static func featureList(_ have: Set<UInt16>) -> [Feature] {
        let wanted: [(String, Set<UInt16>)] = [
            ("Gallery", [0x1007, 0x1008, 0x1009, 0x100A]),
            ("Shutter", [0x9114, 0x9128, 0x9129]),
            ("Live view", [0x9153]),
            ("Exposure", [0x9110, 0x9116]),
        ]
        return wanted.map { Feature(name: $0.0, available: $0.1.isSubset(of: have)) }
    }
}

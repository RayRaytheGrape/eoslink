import Foundation
import Photos
import SwiftUI
import UIKit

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

    /// One picture or video on the card.
    struct Photo: Identifiable, Equatable {
        let id: UInt32                  // the camera's handle
        let name: String
        let size: UInt32
        let date: String

        /// JPG, CR3, HIF, MP4...
        var kind: String { URL(fileURLWithPath: name).pathExtension.uppercased() }
        var isVideo: Bool { ["MP4", "MOV"].contains(kind) }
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

    @Published private(set) var photos: [Photo] = []
    @Published private(set) var thumbnails: [UInt32: UIImage] = [:]
    @Published private(set) var galleryStatus: String?
    @Published private(set) var saveStatus: String?
    @Published private(set) var isSaving = false

    private var galleryLoaded = false
    private var galleryLoading = false
    private var thumbnailsAsked: Set<UInt32> = []
    private var saveTask: Task<Void, Never>?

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
        resetGallery()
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
        saveTask?.cancel()
        saveTask = nil
        let old = client
        client = nil
        await old?.disconnect()
    }

    // MARK: Gallery (phase 2). Read-only: nothing here changes the card.

    private func resetGallery() {
        photos = []
        thumbnails = [:]
        thumbnailsAsked = []
        galleryStatus = nil
        saveStatus = nil
        galleryLoaded = false
    }

    /// Reads the list of files once per connection, newest first.
    func loadGallery() async {
        guard let client, !galleryLoaded, !galleryLoading else { return }
        galleryLoading = true
        defer { galleryLoading = false }
        galleryStatus = "Reading the card"
        let started = Date()
        do {
            let handles = try await client.objectHandles()
            add("Card lists \(handles.count) items")
            var found: [Photo] = []
            for (index, handle) in handles.enumerated() {
                let info = try await client.objectInfo(handle)
                if !info.isFolder {
                    found.append(Photo(id: handle, name: info.filename, size: info.size, date: info.captureDate))
                }
                if index % 20 == 19 {
                    photos = Self.newestFirst(found)
                    galleryStatus = "Reading the card (\(index + 1) of \(handles.count))"
                }
            }
            photos = Self.newestFirst(found)
            galleryLoaded = true
            galleryStatus = photos.isEmpty ? "No pictures on the card" : nil
            add(String(format: "Gallery: %ld files in %.1f s", photos.count, Date().timeIntervalSince(started)))
        } catch {
            galleryStatus = error.localizedDescription
            add("Gallery STOP: \(error.localizedDescription) [\(error)]")
        }
    }

    private static func newestFirst(_ photos: [Photo]) -> [Photo] {
        photos.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Called as each tile appears. Cancelled if it scrolls away first.
    func loadThumbnail(_ id: UInt32) async {
        guard let client, !thumbnailsAsked.contains(id) else { return }
        thumbnailsAsked.insert(id)
        do {
            let bytes = try await client.thumbnail(id)
            if let image = UIImage(data: Data(bytes)) {
                thumbnails[id] = image
            } else {
                add("Thumbnail \(id): not a picture (\(bytes.count) bytes)")
            }
        } catch is CancellationError {
            thumbnailsAsked.remove(id)      // ask again when it comes back on screen
        } catch {
            thumbnailsAsked.remove(id)
            add("Thumbnail \(id): \(error.localizedDescription)")
        }
    }

    /// Downloads the chosen files and adds them to Photos. Keeps running if the
    /// gallery is closed; stops on disconnect.
    func save(_ ids: [UInt32]) {
        guard !isSaving, !ids.isEmpty else { return }
        let chosen = photos.filter { ids.contains($0.id) }
        saveTask = Task { await saveNow(chosen) }
    }

    private func saveNow(_ chosen: [Photo]) async {
        guard let client else { return }
        isSaving = true
        defer { isSaving = false }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            saveStatus = "Photos access is off. Turn it on in Settings > EOS Link > Photos."
            return
        }
        var saved = 0
        var inFiles: [String] = []
        var failed: [String] = []
        for (index, photo) in chosen.enumerated() {
            if Task.isCancelled { break }
            saveStatus = "Downloading \(index + 1) of \(chosen.count): \(photo.name)"
            let started = Date()
            let data: Data
            do {
                data = Data(try await client.file(photo.id))
            } catch {
                failed.append(photo.name)
                add("Download \(photo.name) STOP: \(error.localizedDescription) [\(error)]")
                continue
            }
            let seconds = Date().timeIntervalSince(started)
            add(String(format: "Downloaded %@, %.1f MB in %.1f s", photo.name,
                       Double(data.count) / 1_000_000, seconds))
            do {
                try await Self.addToPhotos(data, photo: photo)
                saved += 1
            } catch {
                // Usually a RAW file this iPhone can't read. Keep it in Files instead.
                add("Photos refused \(photo.name): \(error.localizedDescription)")
                if Self.keepInFiles(data, name: photo.name) {
                    inFiles.append(photo.name)
                } else {
                    failed.append(photo.name)
                }
            }
        }
        var parts = ["Saved \(saved) to Photos."]
        if !inFiles.isEmpty {
            parts.append("\(inFiles.count) kept in Files > On My iPhone > EOS Link.")
        }
        if !failed.isEmpty {
            parts.append("Not saved: \(failed.joined(separator: ", ")). See Log.")
        }
        saveStatus = parts.joined(separator: " ")
    }

    private static func addToPhotos(_ data: Data, photo: Photo) async throws {
        let name = photo.name
        let type: PHAssetResourceType = photo.isVideo ? .video : .photo
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            PHAssetCreationRequest.forAsset().addResource(with: type, data: data, options: options)
        }
    }

    private static func keepInFiles(_ data: Data, name: String) -> Bool {
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        return (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil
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

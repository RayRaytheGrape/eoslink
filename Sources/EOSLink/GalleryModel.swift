import ImageIO
import Photos
import SwiftUI
import UIKit

/// The pictures on the camera's card. Nothing here changes the card.
@MainActor
final class GalleryModel: ObservableObject {
    enum AutoSave: String, CaseIterable, Identifiable {
        case off = "Off"
        case jpg = "JPG only"
        case all = "Everything"
        var id: String { rawValue }
    }

    @Published private(set) var files: [CardFile] = []              // newest first
    @Published private(set) var thumbnails: [UInt32: UIImage] = [:]
    @Published private(set) var status: String?
    @Published private(set) var freeSpace = "--"
    /// How much of each running download is done, from 0 to 1.
    @Published private(set) var progress: [UInt32: Double] = [:]
    @Published private(set) var saving: String?
    @Published private(set) var result: String?
    @Published private(set) var saved: Set<UInt32> = []

    @Published var autoSave = AutoSave(
        rawValue: UserDefaults.standard.string(forKey: "autoSave") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(autoSave.rawValue, forKey: "autoSave") }
    }

    private let log = AppLog.shared
    private var client: PTPIPClient?
    private var cards: [Card] = []

    // MARK: The list

    private var isReading = false
    private var readsOneByOne = false
    private var hasWholeList = false
    private var readSeconds = 0.0
    private var emptyAnswers = 0
    private var isOutdated = false
    private var refresh: Task<Void, Never>?

    func start(_ client: PTPIPClient, cards: [Card]) async {
        self.client = client
        self.cards = cards
        files = []
        thumbnails = [:]
        saved = []
        result = nil
        status = nil
        readsOneByOne = false
        hasWholeList = false
        let free = cards.reduce(UInt64(0)) { $0 + $1.free }
        freeSpace = ByteCountFormatter.string(fromByteCount: Int64(clamping: free), countStyle: .file)
        guard !cards.isEmpty else {
            status = "There is no card in the camera."
            return
        }
        await read()
        if files.isEmpty {
            // The quick way gave nothing. The slow way can take a while, so it
            // must not hold up the connection.
            readsOneByOne = true
            refresh = Task {
                await read()
                if files.isEmpty { readsOneByOne = false }      // the card really is empty
            }
        }
    }

    func stop() {
        client = nil
        refresh?.cancel()
        worker?.cancel()
        queue = []
        try? FileManager.default.removeItem(at: Self.folder)
    }

    /// Reads the list again if the card changed while nobody was looking.
    func refreshIfNeeded() async {
        if isOutdated { await read() }
    }

    /// Reads the list of files. Returns the ones added since the last complete
    /// list, so that auto-save never copies pictures that were there already.
    @discardableResult
    private func read() async -> [CardFile] {
        guard let client, !isReading else { return [] }
        isReading = true
        defer { isReading = false }
        isOutdated = false
        if files.isEmpty { status = "Reading the card" }
        let started = Date()
        do {
            var found: [CardFile] = []
            for card in cards {
                if readsOneByOne {
                    found += try await listOneByOne(client, card.id)
                } else {
                    found += try await client.files(on: card.id)
                }
            }
            readSeconds = Date().timeIntervalSince(started)
            let wanted = Self.arrange(found)
            log.add(String(format: "Card: %ld entries, %ld pictures and videos, %.1f s",
                           found.count, wanted.count, readSeconds))
            // One empty answer after a full one is more likely a busy camera.
            emptyAnswers = wanted.isEmpty ? emptyAnswers + 1 : 0
            if wanted.isEmpty, !files.isEmpty, emptyAnswers < 2 { return [] }
            let known = Set(files.map { $0.id })
            let canCompare = hasWholeList
            files = wanted
            hasWholeList = true
            status = files.isEmpty ? "No pictures found on the card." : nil
            return canCompare ? files.filter { !known.contains($0.id) } : []
        } catch is CancellationError {
            isOutdated = true
            return []
        } catch {
            log.add("Card list: \(error.localizedDescription) [\(error)]")
            if files.isEmpty { status = error.localizedDescription }
            return []
        }
    }

    /// Pictures and videos only, newest first.
    private static func arrange(_ found: [CardFile]) -> [CardFile] {
        found.filter { !$0.isFolder && ($0.isPicture || $0.isVideo) }
            .sorted { ($0.time, $0.name) > ($1.time, $1.name) }
    }

    /// The slow way: one request per file. Files already known are not asked again.
    private func listOneByOne(_ client: PTPIPClient, _ card: UInt32) async throws -> [CardFile] {
        let handles = try await client.handles(on: card)
        log.add("Reading \(handles.count) entries one by one")
        let known = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var result: [CardFile] = []
        for (index, handle) in handles.enumerated() {
            if let file = known[handle] {
                result.append(file)
            } else {
                result.append(try await client.fileDetails(handle))
            }
            if index % 20 == 19, result.count > known.count {
                files = Self.arrange(result)
                status = "Reading the card (\(index + 1) of \(handles.count))"
            }
        }
        return result
    }

    /// The camera took a picture or the card changed. Several signals come for
    /// one picture, so wait a moment for the last one.
    func cardChanged() {
        isOutdated = true
        // Reading a very full card takes long enough to stall the live picture.
        guard readSeconds < 2 || autoSave != .off else { return }
        refresh?.cancel()
        refresh = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let new = await read()
            if let newest = files.first { await loadThumbnail(newest) }
            switch autoSave {
            case .off: break
            case .jpg: save(new.filter { $0.isPicture && !$0.isRaw })
            case .all: save(new)
            }
        }
    }

    // MARK: Small and large previews

    private var asked: Set<UInt32> = []
    private let previews: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 12
        return cache
    }()

    /// Called as each picture appears. Cancelled if it scrolls away first.
    func loadThumbnail(_ file: CardFile) async {
        guard let client, thumbnails[file.id] == nil, !asked.contains(file.id) else { return }
        asked.insert(file.id)
        defer { asked.remove(file.id) }
        do {
            let bytes = try await client.thumbnail(file.id)
            if let image = UIImage(data: Data(bytes)) {
                thumbnails[file.id] = image
            } else {
                log.add("Thumbnail of \(file.name) isn't a picture (\(bytes.count) bytes)")
            }
        } catch is CancellationError {
            return
        } catch {
            log.add("Thumbnail of \(file.name): \(error.localizedDescription)")
        }
    }

    /// A picture large enough to fill the screen. Nil for videos.
    func preview(_ file: CardFile) async throws -> UIImage? {
        let key = NSNumber(value: file.id)
        if let ready = previews.object(forKey: key) { return ready }
        var image: UIImage?
        if file.isRaw {
            image = try await rawPreview(file)
        } else if file.isPicture {
            let url = try await download(file)
            image = await Task.detached { ScreenImage.load(url) }.value
        }
        if let image { previews.setObject(image, forKey: key) }
        return image
    }

    /// RAW files carry a screen-size JPEG near their start, so the rest isn't needed.
    private func rawPreview(_ file: CardFile) async throws -> UIImage? {
        guard let client else { throw PTPError.closed }
        var size = 1_500_000
        for _ in 0..<3 {
            let bytes = try await client.part(of: file.id, from: 0, size: min(size, Int(file.size)))
            switch RawPreview.find(in: bytes) {
            case .picture(let jpeg, let turn): return ScreenImage.turned(jpeg, turn)
            case .needsMore(let more): size = more
            case .missing: return nil
            }
        }
        return nil
    }

    // MARK: Downloads

    private var running: [UInt32: Task<URL, Error>] = [:]
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("card", isDirectory: true)

    /// The whole file as a temporary copy. Two callers share one download.
    private func download(_ file: CardFile) async throws -> URL {
        let task: Task<URL, Error>
        if let already = running[file.id] {
            task = already
        } else {
            task = Task { try await fetch(file) }
            running[file.id] = task
        }
        defer { if running[file.id] == task { running[file.id] = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Reads the file in pieces, so that a long video never has to fit in memory
    /// and the camera can do other things in between. Picks up where it stopped.
    private func fetch(_ file: CardFile) async throws -> URL {
        guard let client else { throw PTPError.closed }
        let manager = FileManager.default
        try manager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("\(file.id)-\(file.name)")
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        let output = try FileHandle(forWritingTo: url)
        defer {
            try? output.close()
            progress[file.id] = nil
        }
        var offset = try output.seekToEnd()
        let first = offset
        let started = Date()
        while offset < file.size {
            try Task.checkCancellation()
            let size = Int(min(1 << 20, file.size - offset))
            let part = try await client.part(of: file.id, from: offset, size: size)
            guard !part.isEmpty else { throw PTPError.malformed("the download stopped early") }
            try output.write(contentsOf: part)
            offset += UInt64(part.count)
            progress[file.id] = Double(offset) / Double(file.size)
        }
        let megabytes = Double(offset - first) / 1_000_000
        log.add(String(format: "Downloaded %@, %.1f MB in %.1f s",
                       file.name, megabytes, Date().timeIntervalSince(started)))
        return url
    }

    // MARK: Saving to the iPhone

    private var queue: [CardFile] = []
    private var total = 0
    private var worker: Task<Void, Never>?

    /// Downloads files and adds them to Photos. Goes on when the gallery is closed.
    func save(_ chosen: [CardFile]) {
        let new = chosen.filter { !queue.contains($0) }
        guard !new.isEmpty else { return }
        queue += new
        total += new.count
        guard worker == nil else { return }
        worker = Task {
            await saveQueue()
            queue = []
            total = 0
            saving = nil
            worker = nil
        }
    }

    func stopSaving() { worker?.cancel() }

    private func saveQueue() async {
        result = nil
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else {
            result = "Photos access is off. Turn it on in Settings > EOS Link > Photos."
            return
        }
        var count = 0, inPhotos = 0, inFiles = 0
        var failed: [String] = []
        while !queue.isEmpty, !Task.isCancelled {
            let file = queue.removeFirst()
            count += 1
            saving = total > 1 ? "\(file.name), \(count) of \(total)" : file.name
            do {
                let url = try await downloadPatiently(file)
                if await addToPhotos(url, file) {
                    inPhotos += 1
                } else if keepInFiles(url, file) {
                    inFiles += 1
                } else {
                    failed.append(file.name)
                    continue
                }
                saved.insert(file.id)
                try? FileManager.default.removeItem(at: url)
            } catch is CancellationError {
                break
            } catch {
                log.add("Download of \(file.name): \(error.localizedDescription) [\(error)]")
                failed.append(file.name)
                if !error.leavesConnectionOpen { break }
            }
        }
        var parts: [String] = []
        if inPhotos > 0 { parts.append("Saved \(inPhotos) to Photos.") }
        if inFiles > 0 { parts.append("Saved \(inFiles) to Files > On My iPhone > EOS Link.") }
        if !failed.isEmpty {
            parts.append("Not saved: \(failed.prefix(3).joined(separator: ", "))\(failed.count > 3 ? "..." : "").")
        }
        if Task.isCancelled { parts.append("Stopped.") }
        result = parts.joined(separator: " ")
    }

    /// Closing the large preview cancels its download. If this file is also being
    /// saved, start again from where that stopped.
    private func downloadPatiently(_ file: CardFile) async throws -> URL {
        while true {
            do {
                return try await download(file)
            } catch is CancellationError {
                try Task.checkCancellation()
            }
        }
    }

    private func addToPhotos(_ url: URL, _ file: CardFile) async -> Bool {
        do {
            try await PhotoLibrary.add(url, name: file.name, isVideo: file.isVideo)
            return true
        } catch {
            // Usually a RAW file from a camera this iOS version doesn't know yet.
            log.add("Photos refused \(file.name): \(error.localizedDescription)")
            return false
        }
    }

    private func keepInFiles(_ url: URL, _ file: CardFile) -> Bool {
        let manager = FileManager.default
        guard let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        let target = documents.appendingPathComponent(file.name)
        try? manager.removeItem(at: target)
        return (try? manager.copyItem(at: url, to: target)) != nil
    }
}

enum PhotoLibrary {
    static func add(_ url: URL, name: String, isVideo: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            PHAssetCreationRequest.forAsset()
                .addResource(with: isVideo ? .video : .photo, fileURL: url, options: options)
        }
    }
}

/// Loads pictures no larger than a screen needs, the right way up.
enum ScreenImage {
    static func load(_ url: URL) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 3000,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    static func turned(_ jpeg: [UInt8], _ turn: Int) -> UIImage? {
        guard let image = UIImage(data: Data(jpeg)) else { return nil }
        guard let picture = image.cgImage else { return image }
        switch turn {
        case 3: return UIImage(cgImage: picture, scale: 1, orientation: .down)
        case 6: return UIImage(cgImage: picture, scale: 1, orientation: .right)
        case 8: return UIImage(cgImage: picture, scale: 1, orientation: .left)
        default: return image
        }
    }
}

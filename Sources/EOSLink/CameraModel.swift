import SwiftUI
import UIKit

/// The camera over Wi-Fi: the connection, its settings and its shutter button.
@MainActor
final class CameraModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case connected
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var name = "--"
    @Published private(set) var firmware = "--"
    @Published private(set) var lens = ""

    /// What the camera is set to, what it offers instead, and what its light
    /// meter picked for the values it chooses itself.
    @Published private(set) var values: [UInt32: CanonValue] = [:]
    @Published private(set) var choices: [UInt32: [CanonValue]] = [:]
    @Published private(set) var metered: [UInt32: CanonValue] = [:]

    /// A short message over the picture. It goes away by itself.
    @Published private(set) var note: String?
    @Published private(set) var isFocusing = false
    @Published private(set) var videoChosen = false
    @Published private(set) var recordingSince: Date?

    @Published var showsHistogram = UserDefaults.standard.bool(forKey: "histogram") {
        didSet { UserDefaults.standard.set(showsHistogram, forKey: "histogram") }
    }
    @Published var showsPeaking = false
    @Published var address = UserDefaults.standard.string(forKey: "cameraIP") ?? "192.168.1.2" {
        didSet { UserDefaults.standard.set(address, forKey: "cameraIP") }
    }

    let live = LiveView()
    let gallery = GalleryModel()

    /// Set while another screen hides the live picture, to save the Wi-Fi for it.
    var isCovered = false

    private let log = AppLog.shared
    private var client: PTPIPClient?
    private var attempt: Task<Void, Never>?
    private var engine: Task<Void, Never>?
    private var noteTimer: Task<Void, Never>?
    private var lastClosed = Date.distantPast

    var isBusy: Bool {
        if case .connecting = phase { return true }
        return false
    }

    // MARK: Connecting

    func connectOrCancel() {
        if isBusy {
            attempt?.cancel()
            disconnect()
        } else {
            attempt = Task { await connect() }
        }
    }

    func disconnect() {
        phase = .idle
        Task { await close() }
    }

    private func connect() async {
        let ip = address.trimmingCharacters(in: .whitespaces)
        guard Self.isValid(ip) else {
            phase = .failed(PTPError.badAddress.localizedDescription)
            return
        }
        reset()
        log.add("iOS \(UIDevice.current.systemVersion), app \(Self.version)")
        do {
            let client = try await reach(ip)
            phase = .connecting("Opening a session")
            try await client.openSession()
            phase = .connecting("Reading camera details")
            let info = try await client.deviceInfo()
            name = info.model.replacingOccurrences(of: "Canon ", with: "")
            firmware = info.firmware
            log.add("\(info.manufacturer) \(info.model), firmware \(info.firmware)")
            let missing = PTPOperation.allCases.filter { !info.operations.contains($0.rawValue) }
            if !missing.isEmpty {
                log.add("This camera lacks: " + missing.map { "\($0)" }.joined(separator: ", "))
            }
            let cards = try await client.cards()
            phase = .connecting("Reading the card")
            await gallery.start(client, cards: cards)
            guard !Task.isCancelled else { return }
            phase = .connected
            engine = Task { await run(client) }
        } catch {
            guard !Task.isCancelled else { return }
            log.add("STOP: \(error.localizedDescription) [\(error)]")
            await close()
            phase = .failed(error.localizedDescription)
        }
    }

    /// Opens the connection. For about 15 seconds after the last one was closed
    /// the camera turns everyone away, so keep trying during that time.
    private func reach(_ ip: String) async throws -> PTPIPClient {
        while true {
            let client = PTPIPClient(host: ip) { AppLog.shared.add($0) }
            self.client = client
            phase = .connecting("If the camera asks, choose OK on it")
            do {
                _ = try await client.connect(clientID: PhoneIdentity.id, clientName: "iPhone")
                return client
            } catch PTPError.portClosed where Date().timeIntervalSince(lastClosed) < 25 {
                await client.disconnect()
                phase = .connecting("The camera is still closing the last connection")
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func close() async {
        let old = client
        client = nil
        engine?.cancel()
        engine = nil
        gallery.stop()
        live.show(nil)
        guard let old else { return }
        await old.disconnect(liveViewOutput: outputBefore)
        lastClosed = Date()
    }

    private func lost(_ error: Error) async {
        guard client != nil else { return }
        log.add("Connection lost: \(error.localizedDescription) [\(error)]")
        await close()
        phase = .failed("Connection lost. \(error.localizedDescription)")
    }

    private func reset() {
        name = "--"
        firmware = "--"
        lens = ""
        values = [:]
        choices = [:]
        metered = [:]
        note = nil
        videoChosen = false
        recordingSince = nil
        changing = []
        newerValue = [:]
        outputBefore = 1
        hasLiveView = false
        frames = 0
        isCapturing = false
        logged = [:]
    }

    // MARK: The regular work while connected

    private var outputBefore: UInt32 = 1    // where the camera showed its picture before
    private var output: UInt32 = 3          // where it shows it now
    private var hasLiveView = false
    private var frames = 0
    private var firstFrame = Date()
    private var lastFrame = Date()
    private var lastProblem = ""

    /// Reads events, shows live view and keeps the camera awake, until disconnected.
    private func run(_ client: PTPIPClient) async {
        do {
            try await startRemote(client)
            try await startLiveView(client)
            var nextEvents = Date.distantPast
            var nextAwake = Date().addingTimeInterval(10)
            while true {
                try Task.checkCancellation()
                if Date() >= nextEvents {
                    try await soft("Events") { apply(try await client.events()) }
                    nextEvents = Date().addingTimeInterval(0.3)
                }
                if Date() >= nextAwake {
                    try await soft("Keep awake") { try await client.send(.keepDeviceOn, quiet: true) }
                    nextAwake = Date().addingTimeInterval(10)
                }
                if isCovered || !hasLiveView {
                    try await Task.sleep(for: .milliseconds(100))
                } else {
                    try await nextFrame(client)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            await lost(error)
        }
    }

    /// Runs one step. A refused command is only noted; a broken connection is thrown on.
    private func soft(_ what: String, _ step: () async throws -> Void) async throws {
        do {
            try await step()
        } catch let error where error.leavesConnectionOpen && !(error is CancellationError) {
            let line = "\(what): \(error.localizedDescription)"
            if line != lastProblem { log.add(line) }
            lastProblem = line
        }
    }

    private func startRemote(_ client: PTPIPClient) async throws {
        do {
            try await client.startRemote()
        } catch let error where error.leavesConnectionOpen && !(error is CancellationError) {
            log.add("Remote control: \(error.localizedDescription)")
            say("The camera refused remote control. Photos still work.")
        }
        // The first answers list every setting and what can be chosen for it.
        try await soft("First events") {
            for _ in 0..<60 {
                let events = try await client.events()
                apply(events)
                if events.isEmpty {
                    if !values.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        outputBefore = values[CanonProperty.liveViewOutput]?.number ?? 1
        logSettings()
        if values[CanonProperty.destination]?.number == 4 {
            // 4 would send new pictures to the phone only. 2 keeps them on the card.
            try await soft("Save to card") {
                try await client.set(CanonProperty.destination, to: CanonValue(2))
            }
        }
    }

    /// Asks for live view on the phone, best with the camera's own screen still on.
    private func startLiveView(_ client: PTPIPClient) async throws {
        var outputs: [UInt32] = [3, 2, 9]
        let worked = UInt32(UserDefaults.standard.integer(forKey: "liveViewOutput"))
        if let index = outputs.firstIndex(of: worked) { outputs.swapAt(0, index) }
        for candidate in outputs {
            var accepted = false
            try await soft("Live view output \(candidate)") {
                try await client.set(CanonProperty.liveViewOutput, to: CanonValue(candidate))
                accepted = true
            }
            guard accepted else { continue }
            var lastCode: UInt16 = 0
            let limit = Date().addingTimeInterval(5)
            while Date() < limit {
                let reply = try await client.liveView()
                lastCode = reply.code
                if reply.code == PTPCode.ok, let picture = await decode(reply.data) {
                    output = candidate
                    hasLiveView = true
                    firstFrame = Date()
                    lastFrame = Date()
                    live.show(picture)
                    UserDefaults.standard.set(Int(candidate), forKey: "liveViewOutput")
                    log.add("Live view with output \(candidate). Parts: "
                        + picture.frame.parts.joined(separator: " "))
                    return
                }
                try await Task.sleep(for: .milliseconds(80))
            }
            log.add("Live view output \(candidate): no picture in 5 s, last answer 0x\(hex(lastCode))")
        }
        say("No live picture. The shutter and settings still work.")
    }

    private func nextFrame(_ client: PTPIPClient) async throws {
        let reply = try await client.liveView()
        if reply.code == PTPCode.ok, let picture = await decode(reply.data) {
            live.show(picture)
            lastFrame = Date()
            frames += 1
            if frames == 100 {
                log.add(String(format: "Live view: 100 pictures in %.1f s", Date().timeIntervalSince(firstFrame)))
            }
            return
        }
        try await Task.sleep(for: .milliseconds(60))
        if Date().timeIntervalSince(lastFrame) > 5 {
            // Something on the camera, such as its menu, stopped live view. Ask again.
            lastFrame = Date()
            log.add("No live picture for 5 s, last answer 0x\(hex(reply.code))")
            try await soft("Restart live view") {
                try await client.set(CanonProperty.liveViewOutput, to: CanonValue(output))
            }
        }
    }

    private func decode(_ bytes: [UInt8]) async -> LiveView.Picture? {
        await FrameDecoder.decode(bytes, histogram: showsHistogram, peaking: showsPeaking)
    }

    // MARK: What the camera reports

    private var isCapturing = false
    private var logged: [UInt32: Int] = [:]

    private func apply(_ events: [CanonEvent]) {
        guard !events.isEmpty else { return }
        var values = self.values
        var choices = self.choices
        for event in events {
            switch event {
            case .value(let property, let value):
                if !changing.contains(property) { values[property] = value }
            case .choices(let property, let list):
                choices[property] = list
            case .text(let property, let text):
                if property == CanonProperty.lensName { lens = text }
            case .fileAdded, .fileRemoved, .cardChanged:
                gallery.cardChanged()
            case .status(let status):
                if status == 1 {
                    isCapturing = true
                } else if isCapturing {
                    isCapturing = false
                    gallery.cardChanged()
                }
            case .readouts(let body):
                let version = values[CanonProperty.readoutVersion]?.number ?? 0
                logSome(0xC1A5, "Meter, version 0x\(String(version, radix: 16))", body)
                let known = MeterReadout.read(body, version: version).filter {
                    CanonLabel.name($0.key, $0.value) != nil
                }
                if !known.isEmpty { metered.merge(known) { $1 } }
            case .focus(let result):
                log.add("Focus result \(result)")
            case .recordingTime, .goingToSleep:
                break
            case .other(let kind, let body):
                logSome(kind, "Event 0x\(String(kind, radix: 16))", body)
            }
        }
        if values != self.values { self.values = values }
        if choices != self.choices { self.choices = choices }
        let isRecording = values[CanonProperty.record]?.number == 4
        if isRecording != (recordingSince != nil) { recordingSince = isRecording ? Date() : nil }
    }

    /// Notes the first few events of a kind, to learn from without filling the log.
    private func logSome(_ kind: UInt32, _ title: String, _ body: [UInt8]) {
        let count = logged[kind, default: 0]
        guard count < 4 else { return }
        logged[kind] = count + 1
        log.add("\(title): \(hexDump(body, limit: 80))")
    }

    private func logSettings() {
        let now = values.sorted { $0.key < $1.key }.map { property, value -> String in
            String(property, radix: 16) + "=" + String(value.number, radix: 16)
        }
        log.add("Values: " + now.joined(separator: " "))
        let lists = choices.sorted { $0.key < $1.key }.map { property, list -> String in
            let numbers = list.prefix(12).map { String($0.number, radix: 16) }.joined(separator: ",")
            return String(property, radix: 16) + "(\(list.count))=" + numbers
        }
        log.add("Choices: " + lists.joined(separator: " "))
    }

    func say(_ text: String) {
        note = text
        noteTimer?.cancel()
        noteTimer = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { note = nil }
        }
    }

    private func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        log.add("\(error.localizedDescription) [\(error)]")
        say(error.localizedDescription)
    }

    /// Runs a command in the background and shows a message if the camera refuses.
    private func perform(_ work: @escaping @MainActor (PTPIPClient) async throws -> Void) {
        guard let client else { return }
        Task {
            do { try await work(client) } catch { report(error) }
        }
    }

    // MARK: Settings

    private var changing: Set<UInt32> = []
    private var newerValue: [UInt32: CanonValue] = [:]

    /// Changes a setting. While one change is on its way only the newest of the
    /// following ones is kept, so sliding through values stays quick.
    func set(_ property: UInt32, to value: CanonValue) {
        guard let client, values[property] != value else { return }
        values[property] = value
        if changing.contains(property) {
            newerValue[property] = value
            return
        }
        changing.insert(property)
        Task {
            var next = value
            while true {
                do { try await client.set(property, to: next) } catch { report(error) }
                guard let newer = newerValue.removeValue(forKey: property) else { break }
                next = newer
            }
            changing.remove(property)
            // The camera can accept a value and still not use it. Ask what it uses now.
            try? await client.send(.requestProperty, [property], quiet: true)
        }
    }

    func setClock() {
        perform { [self] client in
            try await client.set(CanonProperty.cameraTime, to: CanonValue(UInt32(CameraClock.now)))
            say("The camera now has this iPhone's time")
        }
    }

    // MARK: Shutter button

    private var shutterWork: Task<Void, Never>?
    private var fingerDown = false
    private var hasFired = false

    var isBulb: Bool {
        if values[CanonProperty.mode]?.number == 4 { return true }
        let speed = values[CanonProperty.shutter]?.number ?? 0
        return speed == 4 || speed == 0xC
    }

    /// Burst and Bulb keep going for as long as the button is held.
    private var firesWhileHeld: Bool {
        let bursts: Set<UInt32> = [1, 4, 5, 0x12, 0x14, 0x15, 0x16]
        return isBulb || bursts.contains(values[CanonProperty.drive]?.number ?? 0)
    }

    /// Shutter and focus commands run one after the other, in the order they were given.
    private func inOrder(_ work: @escaping @MainActor () async -> Void) {
        let previous = shutterWork
        shutterWork = Task {
            await previous?.value
            await work()
        }
    }

    /// Finger on the button: focus.
    func shutterDown() {
        guard let client, !fingerDown else { return }
        fingerDown = true
        hasFired = false
        inOrder { [self] in
            isFocusing = true
            do { try await client.press(fully: false) } catch { report(error) }
            isFocusing = false
            if fingerDown && firesWhileHeld { await fire(client) }
        }
    }

    /// Finger lifted: take the picture, unless it slid off the button first.
    func shutterUp(cancelled: Bool) {
        guard let client, fingerDown else { return }
        fingerDown = false
        inOrder { [self] in
            if !cancelled && !hasFired { await fire(client) }
            do { try await client.letGo() } catch { report(error) }
        }
    }

    /// Focuses without taking a picture, like a half press.
    func focusNow() {
        shutterDown()
        shutterUp(cancelled: true)
    }

    private func fire(_ client: PTPIPClient) async {
        hasFired = true
        do { try await client.press(fully: true) } catch { report(error) }
    }

    // MARK: Focus and zoom

    /// Focuses on a point, given in fractions of the picture.
    func focus(at point: CGPoint) {
        guard let client, let frame = live.picture?.frame else { return }
        guard let shown = frame.shown else {
            say("The camera didn't say how large its picture is, so tapping can't work yet.")
            return
        }
        let x = shown.x + Int(Double(shown.width) * Double(point.x))
        let y = shown.y + Int(Double(shown.height) * Double(point.y))
        live.mark(point)
        inOrder { [self] in
            do {
                if frame.zoom > 1 {
                    // Zoomed in, a tap moves the enlarged part instead.
                    let left = UInt32(clamping: x - shown.width / 2)
                    let top = UInt32(clamping: y - shown.height / 2)
                    try await client.send(.zoomPosition, [left, top])
                } else {
                    isFocusing = true
                    defer { isFocusing = false }
                    try await client.touch(x: x, y: y, window: frame.window)
                    try await client.autofocus()
                }
            } catch {
                report(error)
            }
        }
    }

    /// Moves the lens a little. Size 1 to 3.
    func moveFocus(farther: Bool, size: UInt32) {
        perform { try await $0.send(.driveLens, [farther ? 0x8000 | size : size]) }
    }

    func nextZoom() {
        let now = live.picture?.frame.zoom ?? 1
        let next: UInt32 = now < 5 ? 5 : (now < 10 ? 10 : 1)
        perform { try await $0.send(.zoom, [next]) }
    }

    // MARK: Video

    /// Also true when the camera's own dial is on video.
    var isVideo: Bool { videoChosen || values[CanonProperty.movieMode]?.number == 1 }

    func choose(video: Bool) {
        guard video != isVideo else { return }
        videoChosen = video
        perform { [self] client in
            do {
                try await client.send(video ? .movieModeOn : .movieModeOff)
            } catch {
                videoChosen = false
                throw error
            }
        }
    }

    func startOrStopRecording() {
        let start = recordingSince == nil
        perform { [self] client in
            // Only 4 (start) and 0 (stop) are safe to send here.
            let value = CanonValue(start ? 4 : 0)
            try await client.set(CanonProperty.record, to: value, tries: 15)
            values[CanonProperty.record] = value
            recordingSince = start ? Date() : nil
        }
    }

    // MARK: Timer

    /// One round of the timer: a single picture or a series.
    func timedRound(_ plan: ShotPlan) async throws {
        guard let client else { throw PTPError.closed }
        switch plan.series {
        case .single: try await takePicture(client, plan, focusing: plan.refocus)
        case .exposures: try await takeExposures(client, plan)
        case .focus: try await takeFocusSteps(client, plan)
        }
    }

    private func takePicture(_ client: PTPIPClient, _ plan: ShotPlan, focusing: Bool) async throws {
        do {
            try await client.press(fully: true, focusing: focusing)
            try await Task.sleep(for: .seconds(isBulb ? Double(plan.bulb) : 0.1))
        } catch {
            try? await client.letGo()       // also when stopped in the middle
            throw error
        }
        try await client.letGo()
    }

    /// Waits until the camera has finished the picture, so a setting can change.
    private func waitForCapture() async throws {
        try await Task.sleep(for: .milliseconds(500))
        let limit = Date().addingTimeInterval(40)
        while isCapturing, Date() < limit { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Normal, darker, brighter. In M the shutter speed changes, else the exposure setting.
    private func takeExposures(_ client: PTPIPClient, _ plan: ShotPlan) async throws {
        let isManual = values[CanonProperty.mode]?.number == 3
        let property = isManual ? CanonProperty.shutter : CanonProperty.exposure
        guard let normal = values[property], let list = choices[property], list.count > 1 else {
            throw PTPError.unavailable("Turn the camera's dial to P, Tv, Av or M for this.")
        }
        defer { set(property, to: normal) }
        for stops in [0, -plan.stops, plan.stops] {
            if stops != 0, let value = ExposureShift.nearest(property, to: normal, stops: stops, in: list) {
                try await client.set(property, to: value)
                values[property] = value
                try await Task.sleep(for: .milliseconds(300))
            }
            // Focus only once, so the three pictures line up.
            try await takePicture(client, plan, focusing: plan.refocus && stops == 0)
            try await waitForCapture()
        }
    }

    /// The same picture several times, focused a little farther each time.
    private func takeFocusSteps(_ client: PTPIPClient, _ plan: ShotPlan) async throws {
        for shot in 1...max(plan.focusShots, 2) {
            try await takePicture(client, plan, focusing: false)
            try await waitForCapture()
            if shot < plan.focusShots {
                try await client.send(.driveLens, [0x8000 | UInt32(plan.focusStep)])
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: Small helpers

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private static func isValid(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
}

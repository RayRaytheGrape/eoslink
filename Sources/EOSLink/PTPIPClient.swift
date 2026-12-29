import Foundation
import Network

/// Makes sure a continuation is resumed only once. Used on one queue only.
private final class Once: @unchecked Sendable {
    private var done = false

    func run(_ body: () -> Void) {
        guard !done else { return }
        done = true
        body()
    }
}

/// One TCP connection, always over Wi-Fi so iOS can't pick mobile data.
final class Channel: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "eoslink.channel")

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .wifi
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 15740,
            using: parameters
        )
    }

    func open(timeout: TimeInterval) async throws {
        let once = Once()
        let connection = self.connection
        let queue = self.queue
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .waiting(let error):
                    // iOS keeps waiting here while it shows the permission prompt.
                    if case .posix(let code) = error, code == .ECONNREFUSED {
                        once.run { continuation.resume(throwing: PTPError.portClosed) }
                    }
                case .failed(let error):
                    once.run { continuation.resume(throwing: error) }
                case .cancelled:
                    once.run { continuation.resume(throwing: PTPError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                once.run {
                    let denied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                    continuation.resume(throwing: denied
                        ? PTPError.localNetworkDenied
                        : PTPError.timedOut("connecting"))
                }
            }
        }
    }

    func send(type: UInt32, body: [UInt8] = []) async throws {
        var packet = ByteWriter()
        packet.u32(UInt32(body.count + 8))
        packet.u32(type)
        packet.raw(body)
        let data = Data(packet.bytes)
        let connection = self.connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Next packet. With a timeout, a silent camera ends the connection.
    func receive(timeout: TimeInterval? = nil, during what: String = "waiting") async throws
        -> (type: UInt32, body: [UInt8]) {
        let started = Date()
        let connection = self.connection
        var watchdog: DispatchWorkItem?
        if let timeout {
            let item = DispatchWorkItem { connection.cancel() }
            queue.asyncAfter(deadline: .now() + timeout, execute: item)
            watchdog = item
        }
        defer { watchdog?.cancel() }
        do {
            var header = ByteReader(try await read(8))
            let length = Int(try header.u32())
            let type = try header.u32()
            guard length >= 8, length <= 64 * 1024 * 1024 else {
                connection.cancel()         // out of step; nothing after this makes sense
                throw PTPError.closed
            }
            return (type, try await read(length - 8))
        } catch {
            if let timeout, Date().timeIntervalSince(started) >= timeout {
                throw PTPError.timedOut(what)
            }
            throw error
        }
    }

    private func read(_ count: Int) async throws -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(count)
        while result.count < count {
            result += try await chunk(atMost: min(count - result.count, 65_536))
        }
        return result
    }

    private func chunk(atMost limit: Int) async throws -> [UInt8] {
        let connection = self.connection
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<[UInt8], Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: [UInt8](data))
                } else {
                    continuation.resume(throwing: error ?? PTPError.closed)
                }
            }
        }
    }

    func close() { connection.cancel() }

    /// Closes later, even if a reply never comes.
    func close(after seconds: TimeInterval) {
        let connection = self.connection
        queue.asyncAfter(deadline: .now() + seconds) { connection.cancel() }
    }
}

/// Talks PTP/IP to the camera: one command channel and one event channel.
actor PTPIPClient {
    private let host: String
    private let port: UInt16
    private let log: @Sendable (String) -> Void
    private var command: Channel?
    private var event: Channel?
    private var transaction: UInt32 = 0
    private var sessionOpen = false
    private var remoteOn = false
    private var shutterHeld = false
    private var closing = false
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(host: String, port: UInt16 = 15740, log: @escaping @Sendable (String) -> Void) {
        self.host = host
        self.port = port
        self.log = log
    }

    /// Opens both channels. Waits while the owner confirms on the camera.
    /// Returns the camera's name.
    func connect(clientID: UUID, clientName: String) async throws -> String {
        log("Opening \(host):\(port)")
        let command = Channel(host: host, port: port)
        self.command = command
        try await command.open(timeout: 20)
        log("Port \(port) is open")

        var request = ByteWriter()
        request.raw(withUnsafeBytes(of: clientID.uuid) { Array($0) })
        request.text(clientName)
        request.u16(0)                      // protocol 1.0: minor, then major
        request.u16(1)
        try await command.send(type: PTPIPPacket.initCommandRequest, body: request.bytes)
        log("Pairing request sent as \"\(clientName)\"")

        let answer = try await command.receive(timeout: 90, during: "waiting for OK on the camera")
        var reader = ByteReader(answer.body)
        if answer.type == PTPIPPacket.initFail {
            let reason = try? reader.u32()
            log("InitFail, reason \(reason.map { String($0) } ?? "none")")
            throw PTPError.refused(reason)
        }
        guard answer.type == PTPIPPacket.initCommandAck else {
            throw PTPError.malformed("pairing answer type \(answer.type)")
        }
        let connectionNumber = try reader.u32()
        try reader.skip(16)                 // camera ID
        let name = reader.zeroTerminatedText()
        log("Accepted by \"\(name)\"")

        let event = Channel(host: host, port: port)
        self.event = event
        try await event.open(timeout: 10)
        var eventRequest = ByteWriter()
        eventRequest.u32(connectionNumber)
        try await event.send(type: PTPIPPacket.initEventRequest, body: eventRequest.bytes)
        let eventAnswer = try await event.receive(timeout: 10, during: "opening the event channel")
        guard eventAnswer.type == PTPIPPacket.initEventAck else {
            throw PTPError.malformed("event answer type \(eventAnswer.type)")
        }
        log("Event channel open")
        let report = self.log
        Task.detached {
            var reported = 0
            while let packet = try? await event.receive() {
                if packet.type == PTPIPPacket.ping {
                    try? await event.send(type: PTPIPPacket.pong)
                } else if reported < 5 {
                    reported += 1
                    report("Event packet, type \(packet.type): \(hexDump(packet.body))")
                }
            }
        }
        return name
    }

    /// The camera picks the kind of connection from this number: 0x41 is a phone
    /// over Wi-Fi, 1 is a computer over USB. Other numbers can crash the camera.
    func openSession() async throws {
        do {
            try await run(.openSession, [0x41])
        } catch PTPError.response(_, let code) {
            log("Session 0x41 refused (0x\(hex(code))). Trying 1; remote control may not work.")
            transaction = 0
            try await run(.openSession, [1])
        }
        sessionOpen = true
    }

    func deviceInfo() async throws -> DeviceInfo {
        try DeviceInfo(try await run(.getDeviceInfo).data)
    }

    // MARK: Files. Nothing here changes the card.

    func cards() async throws -> [Card] {
        var reader = ByteReader(try await run(.getStorageIDs).data)
        var result: [Card] = []
        // An ID ending in four zeros is a slot without a card.
        for id in try reader.u32Array() where id & 0xFFFF != 0 {
            result.append(try Card(id: id, try await run(.getStorageInfo, [id]).data))
        }
        return result
    }

    /// Every file on a card, folders included, in one request.
    func files(on card: UInt32) async throws -> [CardFile] {
        var limit: UInt32 = 0x10_0000       // room for about 17,000 files
        for _ in 0..<2 {
            let reply = try await run(.listFiles, [card, 0, limit], timeout: 60, tries: 10)
            if !reply.data.isEmpty { return try CardFile.list(reply.data) }
            // Too small: the camera sends nothing and says how much it needs.
            guard reply.parameters.count > 1, reply.parameters[0] == 1 else { break }
            limit = reply.parameters[1]
        }
        throw PTPError.malformed("no file list")
    }

    /// The older way: first only the handles, then one request per file. This
    /// needs the card's real ID. With "all cards" the R100 always answers 0 files.
    func handles(on card: UInt32) async throws -> [UInt32] {
        var reader = ByteReader(
            try await run(.getObjectHandles, [card, 0, 0], timeout: 60, tries: 10).data)
        return try reader.u32Array()
    }

    func fileDetails(_ handle: UInt32) async throws -> CardFile {
        let reply = try await run(.getObjectInfo, [handle], tries: 5, quiet: true)
        return try CardFile.single(handle: handle, reply.data)
    }

    /// The small JPEG the camera keeps with each picture.
    func thumbnail(_ handle: UInt32) async throws -> [UInt8] {
        try await run(.getThumb, [handle], tries: 8, quiet: true).data
    }

    /// A piece of a file, so big videos never have to fit in memory.
    func part(of handle: UInt32, from offset: UInt64, size: Int) async throws -> [UInt8] {
        let low = UInt32(truncatingIfNeeded: offset)
        let high = UInt32(truncatingIfNeeded: offset >> 32)
        return try await run(
            .getPartialObject, [handle, low, UInt32(size), high],
            timeout: 60, tries: 15, quiet: true
        ).data
    }

    func wholeFile(_ handle: UInt32) async throws -> [UInt8] {
        try await run(.getObject, [handle], timeout: 120).data
    }

    // MARK: Remote control

    /// Lets this phone control the camera and turns on its event queue.
    func startRemote() async throws {
        try await run(.setRemoteMode, [1], tries: 10)
        remoteOn = true
        try await run(.setEventMode, [1], tries: 5)
        _ = try await exchange(.requestReadouts, [0x1FFF])      // light meter values; optional
    }

    /// Everything that changed since the last call.
    func events() async throws -> [CanonEvent] {
        CanonEvent.parse(try await run(.getEvent, quiet: true).data)
    }

    /// The next live view picture. The code says why if there is none yet.
    func liveView() async throws -> PTPResponse {
        try await exchange(.getLiveView, [0x20_0000, 0, 0], quiet: true)
    }

    func set(_ property: UInt32, to value: CanonValue, tries: Int = 5) async throws {
        try await run(
            .setProperty, payload: value.payload(for: property), tries: tries,
            note: "0x\(String(property, radix: 16)) = 0x\(String(value.number, radix: 16))")
    }

    func send(_ operation: PTPOperation, _ parameters: [UInt32] = [], quiet: Bool = false) async throws {
        try await run(operation, parameters, tries: 5, quiet: quiet)
    }

    /// Presses the shutter button. Halfway focuses; all the way focuses, unless
    /// it is already held halfway, and takes the picture.
    func press(fully: Bool, focusing: Bool = true) async throws {
        shutterHeld = true
        let reply = try await run(.releaseOn, [fully ? 3 : 1, focusing ? 0 : 1], timeout: 30, tries: 5)
        if let reason = reply.parameters.first, reason != 0 { throw PTPError.shutter(reason) }
    }

    /// Lets go of the shutter button. Sent even if the caller was cancelled.
    func letGo() async throws {
        guard shutterHeld else { return }
        _ = try await exchange(.releaseOff, [3, 0], timeout: 30, always: true)
        shutterHeld = false
    }

    /// Moves the focus point, like a tap on a touchscreen.
    func touch(x: Int, y: Int, window: PixelRect?) async throws {
        let touch = try await exchange(.touchFocus, [3, Self.number(x), Self.number(y), 0])
        if touch.code == PTPCode.ok { return }
        // Second way: place the zoom window, which takes the focus point along.
        guard let window else { throw PTPError.response(.touchFocus, touch.code) }
        try await run(
            .zoomPosition,
            [Self.number(x - window.width / 2), Self.number(y - window.height / 2)], tries: 5)
    }

    /// Focuses without taking a picture. A tap may already have started it, so
    /// "busy" is fine here.
    func autofocus() async throws {
        _ = try await exchange(.autofocus)
        try await Task.sleep(for: .milliseconds(900))
        _ = try await exchange(.cancelAutofocus)
    }

    private static func number(_ value: Int) -> UInt32 { UInt32(clamping: value) }

    // MARK: Leaving

    /// Gives the camera back to its own buttons and screen, then closes.
    func disconnect(liveViewOutput: UInt32 = 1) async {
        guard !closing else { return }
        closing = true                      // everything still in line gives up
        command?.close(after: 4)
        if shutterHeld { _ = try? await exchange(.releaseOff, [3, 0], always: true) }
        if remoteOn {
            let screen = CanonValue(liveViewOutput).payload(for: CanonProperty.liveViewOutput)
            _ = try? await exchange(.setProperty, payload: screen, always: true)
            _ = try? await exchange(.setRemoteMode, [0], always: true)
        }
        if sessionOpen { _ = try? await exchange(.closeSession, always: true) }
        command?.close()
        event?.close()
        command = nil
        event = nil
        log("Disconnected")
    }

    /// The camera handles one command at a time. Actors let a second caller in
    /// while the first one waits, so callers queue here instead.
    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    /// Sends a command, repeats it while the camera is busy, and throws unless it worked.
    @discardableResult
    private func run(
        _ operation: PTPOperation, _ parameters: [UInt32] = [], payload: [UInt8]? = nil,
        timeout: TimeInterval = 15, tries: Int = 1, quiet: Bool = false, note: String = ""
    ) async throws -> PTPResponse {
        var left = tries
        while true {
            let reply = try await exchange(
                operation, parameters, payload: payload, timeout: timeout, quiet: quiet, note: note)
            if reply.code == PTPCode.ok { return reply }
            left -= 1
            let busy = reply.code == PTPCode.busy || reply.code == PTPCode.listBusy
            guard busy, left > 0 else { throw PTPError.response(operation, reply.code) }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// One command and its answer, whatever the answer is. Anything thrown from
    /// here, except being cancelled, means the connection is gone.
    private func exchange(
        _ operation: PTPOperation, _ parameters: [UInt32] = [], payload: [UInt8]? = nil,
        timeout: TimeInterval = 15, quiet: Bool = false, note: String = "", always: Bool = false
    ) async throws -> PTPResponse {
        await acquire()
        defer { release() }
        if !always {
            // A thumbnail that scrolled off screen is no longer wanted.
            try Task.checkCancellation()
            if closing { throw PTPError.closed }
        }
        guard let command else { throw PTPError.closed }
        let id = transaction
        transaction += 1
        var request = ByteWriter()
        request.u32(payload == nil ? 1 : 2)     // 2: data follows from this side
        request.u16(operation.rawValue)
        request.u32(id)
        parameters.forEach { request.u32($0) }
        try await command.send(type: PTPIPPacket.commandRequest, body: request.bytes)
        if let payload {
            var start = ByteWriter()
            start.u32(id)
            start.u64(UInt64(payload.count))
            try await command.send(type: PTPIPPacket.startData, body: start.bytes)
            var contents = ByteWriter()
            contents.u32(id)
            contents.raw(payload)
            try await command.send(type: PTPIPPacket.endData, body: contents.bytes)
        }

        var data: [UInt8] = []
        while true {
            let packet = try await command.receive(timeout: timeout, during: "running \(operation)")
            var reader = ByteReader(packet.body)
            switch packet.type {
            case PTPIPPacket.startData:
                break
            case PTPIPPacket.data, PTPIPPacket.endData:
                data += packet.body.dropFirst(4)
            case PTPIPPacket.commandResponse:
                guard let code = try? reader.u16(), (try? reader.skip(4)) != nil else {
                    throw PTPError.closed
                }
                var values: [UInt32] = []
                while reader.remaining >= 4 { values.append(try reader.u32()) }
                if !quiet {
                    let what = note.isEmpty ? "\(operation)" : "\(operation) \(note)"
                    let extra = values.isEmpty ? "" : ", answer \(values)"
                    log("\(what) -> 0x\(hex(code)), \(data.count) bytes\(extra)")
                }
                return PTPResponse(code: code, parameters: values, data: data)
            default:
                log("Unexpected packet type \(packet.type) during \(operation)")
                throw PTPError.closed
            }
        }
    }
}

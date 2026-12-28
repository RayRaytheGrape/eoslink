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
                throw PTPError.malformed("packet length \(length)")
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
            while let packet = try? await event.receive() {
                if packet.type == PTPIPPacket.ping {
                    try? await event.send(type: PTPIPPacket.pong)
                } else {
                    report("Event packet, type \(packet.type), \(packet.body.count) bytes")
                }
            }
        }
        return name
    }

    func openSession() async throws {
        transaction = 0
        _ = try await run(.openSession, [1])
        sessionOpen = true
    }

    func deviceInfo() async throws -> DeviceInfo {
        try DeviceInfo(try await run(.getDeviceInfo))
    }

    func storages() async throws -> [StorageInfo] {
        var reader = ByteReader(try await run(.getStorageIDs))
        var result: [StorageInfo] = []
        for id in try reader.u32Array() {
            result.append(try StorageInfo(try await run(.getStorageInfo, [id])))
        }
        return result
    }

    /// Every file on every card, folders included. Parameters: all storages,
    /// all formats, all folders.
    func objectHandles() async throws -> [UInt32] {
        var reader = ByteReader(try await run(.getObjectHandles, [0xFFFF_FFFF, 0, 0]))
        return try reader.u32Array()
    }

    func objectInfo(_ handle: UInt32) async throws -> ObjectInfo {
        try ObjectInfo(handle: handle, try await run(.getObjectInfo, [handle]))
    }

    /// The small JPEG preview the camera keeps with each picture.
    func thumbnail(_ handle: UInt32) async throws -> [UInt8] {
        try await run(.getThumb, [handle])
    }

    /// The whole file. A RAW file is about 30 MB, so this waits longer.
    func file(_ handle: UInt32) async throws -> [UInt8] {
        try await run(.getObject, [handle], timeout: 120)
    }

    func disconnect() async {
        // While a download is running, skip the polite goodbye: closing the
        // connections ends the download at once.
        if sessionOpen && !busy {
            sessionOpen = false
            _ = try? await run(.closeSession)
        }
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

    /// Sends one command and collects its data.
    private func run(
        _ operation: PTPOperation, _ parameters: [UInt32] = [], timeout: TimeInterval = 15
    ) async throws -> [UInt8] {
        await acquire()
        defer { release() }
        // A thumbnail that scrolled off screen is no longer wanted.
        try Task.checkCancellation()
        guard let command else { throw PTPError.closed }
        let id = transaction
        transaction += 1
        var request = ByteWriter()
        request.u32(1)                      // no data sent to the camera
        request.u16(operation.rawValue)
        request.u32(id)
        parameters.forEach { request.u32($0) }
        try await command.send(type: PTPIPPacket.commandRequest, body: request.bytes)

        var data: [UInt8] = []
        while true {
            let packet = try await command.receive(timeout: timeout, during: "running \(operation)")
            var reader = ByteReader(packet.body)
            switch packet.type {
            case PTPIPPacket.startData:
                break
            case PTPIPPacket.data, PTPIPPacket.endData:
                try reader.skip(4)
                data += reader.rest()
            case PTPIPPacket.commandResponse:
                let code = try reader.u16()
                log("\(operation) -> 0x\(hex(code)), \(data.count) bytes")
                guard code == 0x2001 else { throw PTPError.response(operation, code) }
                return data
            default:
                throw PTPError.malformed("packet type \(packet.type)")
            }
        }
    }
}

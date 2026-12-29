import CoreBluetooth
import CoreLocation
import SwiftUI

/// The camera over Bluetooth: remote shutter, video, power zoom, location, and
/// turning on its Wi-Fi. Everything in this class runs on the main queue.
final class BluetoothCamera: NSObject, ObservableObject {
    enum State: Equatable {
        case off(String)
        case unpaired
        case searching
        case waiting                // for the paired camera to come near or turn on
        case connecting
        case confirming             // the camera is asking its owner
        case ready
        case failed(String)
    }

    struct Network: Equatable {
        var name = ""
        var password = ""
        var address = ""
        var isComplete: Bool { !name.isEmpty && !password.isEmpty }
    }

    @Published private(set) var state = State.unpaired
    @Published private(set) var note: String?
    @Published private(set) var isExposing = false      // a Bulb picture is running
    @Published private(set) var isRecording = false
    @Published private(set) var isStartingWiFi = false
    @Published private(set) var network: Network?
    @Published private(set) var locationNote: String?
    @Published var sendsLocation = UserDefaults.standard.bool(forKey: "sendsLocation") {
        didSet {
            UserDefaults.standard.set(sendsLocation, forKey: "sendsLocation")
            sendsLocation ? startLocation() : stopLocation()
        }
    }

    /// The camera's name, once one has been paired.
    var cameraName: String? { UserDefaults.standard.string(forKey: "bluetoothName") }
    var isPaired: Bool { savedID != nil }

    private let log = AppLog.shared
    private var central: CBCentralManager?
    private var camera: CBPeripheral?
    private var ports: [Port: CBCharacteristic] = [:]
    private var servicesLeft = 0
    private var wantsPairing = false
    private var isNew = false
    private var checks = 0
    private var session: UInt8 = 0                      // 1 none, 3 playback, 4 shooting
    private var isRemoteOpen = false
    private var isPressed = false
    private var remoteWork: (() -> Void)?               // waits for the remote session
    private var remoteRequests = 0
    private var deadline: DispatchWorkItem?

    private var savedID: UUID? {
        UserDefaults.standard.string(forKey: "bluetoothCamera").flatMap { UUID(uuidString: $0) }
    }

    // MARK: Pairing and connecting

    /// Called when the app opens. Does nothing until a camera has been paired, so
    /// iOS only asks for Bluetooth when it is needed.
    func resume() {
        guard isPaired else { return }
        if sendsLocation { startLocation() }
        turnOn()
    }

    func pair() {
        wantsPairing = true
        turnOn()
    }

    func cancelPairing() {
        wantsPairing = false
        deadline?.cancel()
        central?.stopScan()
        if let camera { central?.cancelPeripheralConnection(camera) }
        camera = nil
        state = isPaired ? .waiting : .unpaired
        reconnect()
    }

    /// Forgets the camera in this app. iOS keeps its own pairing in Settings > Bluetooth.
    func forget() {
        UserDefaults.standard.removeObject(forKey: "bluetoothCamera")
        UserDefaults.standard.removeObject(forKey: "bluetoothName")
        if let camera { central?.cancelPeripheralConnection(camera) }
        camera = nil
        network = nil
        state = .unpaired
    }

    private func turnOn() {
        if let central {
            if central.state == .poweredOn { bluetoothIsOn() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    private func bluetoothIsOn() {
        if case .off = state { state = isPaired ? .waiting : .unpaired }
        if wantsPairing { search() } else { reconnect() }
    }

    private func search() {
        if let camera { central?.cancelPeripheralConnection(camera) }
        camera = nil
        state = .searching
        central?.scanForPeripherals(withServices: [Service.pairing])
        limit(60) { [weak self] in
            self?.central?.stopScan()
            self?.fail("No camera found. Is Pair via Bluetooth open on the camera?")
        }
    }

    /// Asks iOS to connect as soon as the paired camera is near. This can wait for days.
    private func reconnect() {
        guard let central, central.state == .poweredOn, let id = savedID else { return }
        if let camera, camera.state == .connected { return }
        guard let known = central.retrievePeripherals(withIdentifiers: [id]).first else {
            state = .failed("iOS no longer knows this camera. Pair it again.")
            return
        }
        connect(known, isNew: false)
    }

    private func connect(_ peripheral: CBPeripheral, isNew: Bool) {
        self.isNew = isNew
        camera = peripheral
        peripheral.delegate = self
        state = isNew ? .connecting : .waiting
        central?.connect(peripheral)
    }

    /// Tells the camera who this is. A camera that doesn't know this phone yet
    /// then asks its owner.
    private func introduce() {
        let name = Array("iPhone".utf8)
        let id = withUnsafeBytes(of: PhoneIdentity.id.uuid) { Array($0) }
        write(.pairing, [1] + name)
        write(.pairingData, [3] + id)
        write(.pairingData, [4] + name)
        write(.pairingData, [5, 2])
        if isNew {
            state = .confirming
            limit(60) { [weak self] in self?.fail("The camera didn't get an answer. Try again.") }
        } else {
            write(.pairingData, [1]) { [weak self] _ in self?.check() }
        }
    }

    /// A paired camera needs a moment before it takes commands. Ending a remote
    /// session that isn't running is a harmless way to ask whether it does.
    private func check() {
        checks += 1
        write(.session, [4]) { [weak self] error in
            guard let self else { return }
            // 0x81 is the camera's "not yet"; 5 and 15 are missing pairing. Anything
            // else only means that there was no session to end.
            let code = (error as NSError?)?.code
            if code == nil || ![0x81, 5, 15].contains(code) {
                self.becomeReady()
            } else if self.checks == 1 {
                self.introduce()
            } else if self.checks < 12 {
                self.limit(0.7) { [weak self] in self?.check() }
            } else {
                self.fail("The camera doesn't accept this iPhone. Pair it again.")
            }
        }
    }

    private func becomeReady() {
        deadline?.cancel()
        state = .ready
        wantsPairing = false
        note = nil
        if let camera {
            UserDefaults.standard.set(camera.identifier.uuidString, forKey: "bluetoothCamera")
            UserDefaults.standard.set(camera.name ?? "Camera", forKey: "bluetoothName")
        }
        let updates: [Port] = [
            .sessionState, .shootingState, .remoteError, .wifiCommand, .wifiState, .gpsState,
        ]
        for port in updates {
            if let characteristic = ports[port] { camera?.setNotifyValue(true, for: characteristic) }
        }
        for port in [Port.sessionState, .shootingState, .gpsState] {
            if let characteristic = ports[port] { camera?.readValue(for: characteristic) }
        }
        if isRemoteOpen { write(.session, [3]) }
    }

    private func fail(_ text: String) {
        deadline?.cancel()
        wantsPairing = false
        log.add("Bluetooth: \(text)")
        state = .failed(text)
        if isNew, let camera { central?.cancelPeripheralConnection(camera) }
    }

    private func limit(_ seconds: Double, _ work: @escaping () -> Void) {
        deadline?.cancel()
        let item = DispatchWorkItem(block: work)
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: Remote shutter

    /// The remote screen opened or closed. The camera is only put into remote
    /// shooting while it is open.
    func showRemote(_ isOpen: Bool) {
        isRemoteOpen = isOpen
        guard state == .ready else { return }
        write(.session, [isOpen ? 3 : 4])
    }

    /// Focuses and takes a picture. On Bulb the first press starts the picture and
    /// the second one ends it.
    func press() {
        guard state == .ready, !isPressed else { return }
        isPressed = true
        inRemote { [weak self] in
            guard let self else { return }
            self.write(.shutter, [0, 0x01])
            if !self.isPressed { self.write(.shutter, [0, 0x02]) }      // already let go
        }
    }

    func release() {
        guard isPressed else { return }
        isPressed = false
        if remoteWork == nil { write(.shutter, [0, 0x02]) }
    }

    /// Runs something now, or as soon as the camera has switched to remote shooting.
    private func inRemote(_ work: @escaping () -> Void) {
        if session == 4 {
            work()
        } else {
            remoteWork = work
            remoteRequests += 1
            let request = remoteRequests
            write(.session, [3])
            // Forget it if the camera doesn't switch. A picture must not come later by surprise.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.remoteWork != nil, self.remoteRequests == request else { return }
                self.remoteWork = nil
                self.isPressed = false
                self.note = "The camera didn't switch to remote shooting. Close its menus and try again."
            }
        }
    }

    /// One picture for the timer. `seconds` is only used if the camera is on Bulb.
    @MainActor
    func shoot(bulb seconds: Int) async throws {
        guard state == .ready else { throw PTPError.unavailable("The camera isn't connected over Bluetooth.") }
        press()
        for _ in 0..<25 where remoteWork != nil { try? await Task.sleep(for: .milliseconds(100)) }
        if remoteWork != nil {
            remoteWork = nil
            isPressed = false
            throw PTPError.unavailable("The camera didn't switch to remote shooting.")
        }
        try? await Task.sleep(for: .milliseconds(300))
        release()
        try? await Task.sleep(for: .milliseconds(700))
        if isExposing {
            let end = Date().addingTimeInterval(Double(seconds) - 1)
            while Date() < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            press()
            release()
        }
        try Task.checkCancellation()
    }

    func startOrStopRecording() {
        guard state == .ready else { return }
        let command: UInt8 = isRecording ? 0x11 : 0x10
        inRemote { [weak self] in self?.write(.shutter, [0, command]) }
    }

    /// Only for lenses with a motor zoom.
    func zoom(closer: Bool, isHeld: Bool) {
        guard state == .ready, session == 4 else { return }
        write(.shutter, [0, closer ? (isHeld ? 0x20 : 0x21) : (isHeld ? 0x22 : 0x23)])
    }

    func turnCameraOff() {
        guard state == .ready else { return }
        write(.session, [5])
    }

    // MARK: Turning on the camera's Wi-Fi

    func startWiFi() {
        guard state == .ready, !isStartingWiFi else { return }
        isStartingWiFi = true
        network = nil
        note = nil
        if session == 4 { write(.session, [4]) }        // the camera does one or the other
        write(.wifiCommand, [1]) { [weak self] error in
            if error != nil { self?.wifiFailed() }
        }
        limit(8) { [weak self] in
            self?.write(.wifiCommand, [0x0A])           // already on? then ask for its details
            self?.limit(20) { [weak self] in self?.wifiFailed() }
        }
    }

    private func wifiFailed() {
        guard isStartingWiFi else { return }
        deadline?.cancel()
        isStartingWiFi = false
        note = "The camera didn't turn on its Wi-Fi. Close its menus and check that it has a card."
        log.add("Bluetooth: Wi-Fi didn't start")
    }

    /// Parts of [kind, length, contents]. Kind 0x10 is the camera's address.
    private func wifiAnswer(_ bytes: [UInt8]) {
        guard bytes.count > 2, bytes[0] == 0x7F else { return }
        var found = network ?? Network()
        var offset = 2
        while offset + 2 <= bytes.count {
            let length = Int(bytes[offset + 1])
            let start = offset + 2
            guard start + length <= bytes.count else { break }
            if bytes[offset] == 0x10, length == 4 {
                var parts = Array(bytes[start..<(start + 4)])
                if ![10, 172, 192].contains(parts[0]) { parts.reverse() }
                found.address = parts.map { "\($0)" }.joined(separator: ".")
            }
            offset = start + length
        }
        network = found
        for port in [Port.wifiName, .wifiPassword] {
            if let characteristic = ports[port] { camera?.readValue(for: characteristic) }
        }
    }

    // MARK: Location

    private let locator = CLLocationManager()
    private var lastPlace: CLLocation?
    private var lastSent = Date.distantPast
    private var cameraWantsLocation = false

    private func startLocation() {
        locator.delegate = self
        locator.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        locator.distanceFilter = 10
        locator.pausesLocationUpdatesAutomatically = false
        // Keeps working with the phone in a pocket. Setting this without the
        // matching Info.plist entry would end the app.
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        if modes.contains("location") { locator.allowsBackgroundLocationUpdates = true }
        locator.requestWhenInUseAuthorization()
        locator.startUpdatingLocation()
    }

    private func stopLocation() {
        locator.stopUpdatingLocation()
        locationNote = nil
    }

    private func sendLocation() {
        guard sendsLocation, state == .ready, cameraWantsLocation, let place = lastPlace,
              Date().timeIntervalSince(lastSent) > 5 else { return }
        lastSent = Date()
        let record = LocationRecord.bytes(
            latitude: place.coordinate.latitude, longitude: place.coordinate.longitude,
            altitude: place.altitude, time: place.timestamp)
        write(.gps, record) { [weak self] error in
            self?.locationNote = error == nil
                ? "Sent to the camera"
                : "The camera refused it. In its wireless menu, set GPS device to Smartphone."
        }
    }

    // MARK: Writing, one packet at a time

    private struct Job {
        let port: Port
        let bytes: [UInt8]
        let done: ((Error?) -> Void)?
    }

    private var jobs: [Job] = []
    private var isWriting = false

    private func write(_ port: Port, _ bytes: [UInt8], done: ((Error?) -> Void)? = nil) {
        jobs.append(Job(port: port, bytes: bytes, done: done))
        writeNext()
    }

    private func writeNext() {
        guard !isWriting, let job = jobs.first, let camera, camera.state == .connected else { return }
        guard let characteristic = ports[job.port] else {
            jobs.removeFirst()
            log.add("Bluetooth: this camera has no \(job.port)")
            job.done?(PTPError.unavailable("Missing on this camera"))
            writeNext()
            return
        }
        isWriting = true
        camera.writeValue(Data(job.bytes), for: characteristic, type: .withResponse)
    }

    private func written(_ error: Error?) {
        guard isWriting, !jobs.isEmpty else { return }
        isWriting = false
        let job = jobs.removeFirst()
        // Positions and names are private, so only the kind of packet is noted.
        let outcome = error.map { "failed: \($0.localizedDescription) (\(($0 as NSError).code))" } ?? "ok"
        log.add("Bluetooth: \(job.port) \(hexDump(job.bytes, limit: job.port == .gps ? 1 : 2)) \(outcome)")
        job.done?(error)
        writeNext()
    }

    private func reset() {
        ports = [:]
        jobs = []
        isWriting = false
        checks = 0
        session = 0
        isPressed = false
        remoteWork = nil
        isExposing = false
        isRecording = false
        isStartingWiFi = false
        cameraWantsLocation = false
    }

    // MARK: What the camera reports

    private func received(_ port: Port, _ bytes: [UInt8]) {
        let first = bytes.first ?? 0
        switch port {
        case .pairing:
            guard state == .confirming else { return }
            if first == 2 {
                checks = 1                              // already introduced
                write(.pairingData, [1]) { [weak self] _ in self?.check() }
            } else if first == 3 {
                fail("Pairing was refused on the camera.")
            }
        case .sessionState:
            session = first
            if session == 4, let work = remoteWork {
                remoteWork = nil
                note = nil
                work()
            }
        case .shootingState where bytes.count >= 3:
            isExposing = bytes[1] == 3
            isRecording = bytes[2] == 2
        case .remoteError:
            note = "The camera couldn't do that. Check its card and close its menus."
        case .wifiCommand:
            wifiAnswer(bytes)
        case .wifiName:
            network?.name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        case .wifiPassword:
            network?.password = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        case .gpsState:
            if first == 1 {
                cameraWantsLocation = false
                locationNote = "In the camera's wireless menu, set GPS device to Smartphone."
            } else {
                cameraWantsLocation = true
                if first == 3 { write(.gps, [1]) }
                sendLocation()
            }
        default:
            break
        }
        if isStartingWiFi, network?.isComplete == true {
            deadline?.cancel()
            isStartingWiFi = false
        }
    }
}

extension BluetoothCamera: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: bluetoothIsOn()
        case .poweredOff: state = .off("Turn on Bluetooth in Control Center.")
        case .unauthorized: state = .off("Allow Bluetooth in Settings > EOS Link.")
        case .unsupported: state = .off("This device has no Bluetooth.")
        default: break
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard state == .searching else { return }
        log.add("Bluetooth: found \(peripheral.name ?? "a camera"), signal \(RSSI)")
        central.stopScan()
        limit(30) { [weak self] in self?.fail("The camera didn't answer. Try again.") }
        connect(peripheral, isNew: true)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        reset()
        log.add("Bluetooth: connected to \(peripheral.name ?? "the camera")")
        state = .connecting
        peripheral.discoverServices(Service.all)
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        disconnected(error)
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        guard peripheral == camera else { return }
        disconnected(error)
    }

    private func disconnected(_ error: Error?) {
        let wasReady = state == .ready
        reset()
        log.add("Bluetooth: disconnected\(error.map { ", \($0.localizedDescription)" } ?? "")")
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            fail("The camera forgot this iPhone. In Settings > Bluetooth, forget the camera, then pair again.")
        } else if case .failed = state {
            return
        } else if isPaired, wasReady || !isNew {
            reconnect()
        } else {
            fail("The camera ended the connection. Open Pair via Bluetooth on it and try again.")
        }
    }
}

extension BluetoothCamera: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        servicesLeft = services.count
        log.add("Bluetooth: \(services.count) services")
        guard !services.isEmpty else {
            fail("This camera offers no Bluetooth services.")
            return
        }
        services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            if let port = Port(characteristic.uuid) { ports[port] = characteristic }
        }
        servicesLeft -= 1
        guard servicesLeft == 0 else { return }
        guard let pairing = ports[.pairing] else {
            fail("This camera can't be paired with this app.")
            return
        }
        // Listening for the camera's answer makes iOS show its own pairing question.
        peripheral.setNotifyValue(true, for: pairing)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            log.add("Bluetooth: can't listen to \(characteristic.uuid): \(error.localizedDescription)")
        }
        guard Port(characteristic.uuid) == .pairing, state == .connecting else { return }
        if error != nil {
            fail("iOS and the camera didn't pair. Try again and accept both questions.")
        } else if isNew {
            introduce()
        } else {
            check()
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard error == nil, let port = Port(characteristic.uuid) else { return }
        let bytes = [UInt8](characteristic.value ?? Data())
        if port != .wifiName, port != .wifiPassword, port != .wifiCommand {
            log.add("Bluetooth: \(port) is \(hexDump(bytes))")
        }
        received(port, bytes)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        written(error)
    }
}

extension BluetoothCamera: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        lastPlace = locations.last
        sendLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard sendsLocation else { return }
        switch manager.authorizationStatus {
        case .denied, .restricted: locationNote = "Allow location in Settings > EOS Link."
        case .authorizedAlways, .authorizedWhenInUse: manager.startUpdatingLocation()
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        log.add("Location: \(error.localizedDescription)")
    }
}

/// The camera's Bluetooth services and the parts of them this app uses.
private enum Service {
    static let pairing = CBUUID(string: "00010000" + suffix)
    static let all = ["00010000", "00020000", "00030000", "00040000"].map { CBUUID(string: $0 + suffix) }
    static let suffix = "-0000-1000-0000-D8492FFFA821"
}

private enum Port: String {
    case pairing = "00010006"
    case pairingData = "0001000A"
    case wifiCommand = "00020002"
    case wifiState = "00020003"
    case wifiName = "00020004"
    case wifiPassword = "00020006"
    case remoteError = "00030002"
    case session = "00030010"
    case sessionState = "00030011"
    case shutter = "00030030"
    case shootingState = "00030031"
    case gps = "00040002"
    case gpsState = "00040003"

    init?(_ uuid: CBUUID) {
        let text = uuid.uuidString.uppercased()
        guard text.hasSuffix(Service.suffix) else { return nil }
        self.init(rawValue: String(text.prefix(8)))
    }
}

/// The camera remembers this phone by this ID, over Wi-Fi and Bluetooth, so it
/// is made only once.
enum PhoneIdentity {
    static var id: UUID {
        let key = "clientID"
        if let saved = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: saved) {
            return id
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }
}

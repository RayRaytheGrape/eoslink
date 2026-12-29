import Foundation

/// Every command the app may send. There is no delete, format, firmware or
/// network-setup command in this list, on purpose.
enum PTPOperation: UInt16, CaseIterable {
    // Standard commands. These only read.
    case getDeviceInfo = 0x1001
    case openSession = 0x1002
    case closeSession = 0x1003
    case getStorageIDs = 0x1004
    case getStorageInfo = 0x1005
    case getObjectHandles = 0x1007
    case getObjectInfo = 0x1008
    case getObject = 0x1009
    case getThumb = 0x100A
    case getPartialObject = 0x101B
    // Canon commands for remote control.
    case setProperty = 0x9110
    case setRemoteMode = 0x9114
    case setEventMode = 0x9115
    case getEvent = 0x9116
    case keepDeviceOn = 0x911D
    case requestProperty = 0x9127
    case releaseOn = 0x9128
    case releaseOff = 0x9129
    case movieModeOn = 0x9133
    case movieModeOff = 0x9134
    case requestReadouts = 0x913D
    case getLiveView = 0x9153
    case autofocus = 0x9154
    case driveLens = 0x9155
    case zoom = 0x9158
    case zoomPosition = 0x9159
    case touchFocus = 0x915B
    case cancelAutofocus = 0x9160
    case listFiles = 0x9173
}

enum PTPCode {
    static let ok: UInt16 = 0x2001
    static let busy: UInt16 = 0x2019
    static let notReady: UInt16 = 0xA102
    static let listBusy: UInt16 = 0xA106
}

enum PTPIPPacket {
    static let initCommandRequest: UInt32 = 1
    static let initCommandAck: UInt32 = 2
    static let initEventRequest: UInt32 = 3
    static let initEventAck: UInt32 = 4
    static let initFail: UInt32 = 5
    static let commandRequest: UInt32 = 6
    static let commandResponse: UInt32 = 7
    static let startData: UInt32 = 9
    static let data: UInt32 = 10
    static let endData: UInt32 = 12
    static let ping: UInt32 = 13
    static let pong: UInt32 = 14
}

/// What the camera answered to one command.
struct PTPResponse {
    let code: UInt16
    let parameters: [UInt32]
    let data: [UInt8]
}

enum PTPError: LocalizedError {
    case badAddress
    case timedOut(String)
    case refused(UInt32?)
    case portClosed
    case localNetworkDenied
    case closed
    case malformed(String)
    case response(PTPOperation, UInt16)
    case shutter(UInt32)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .badAddress:
            return "That address doesn't look right. It should be like 192.168.1.2."
        case .timedOut(let what):
            return "No reply while \(what). Check that the iPhone is on the camera's Wi-Fi."
        case .refused:
            return "The camera refused this iPhone. Delete the saved connection on the camera and add it again."
        case .portClosed:
            return "The camera is there but not accepting connections. Open its Wi-Fi connection screen and try again."
        case .localNetworkDenied:
            return "Local Network access is off. Turn it on in Settings > Privacy & Security > Local Network."
        case .closed:
            return "The camera closed the connection."
        case .malformed(let what):
            return "Unexpected reply from the camera (\(what))."
        case .response(_, PTPCode.busy), .response(_, PTPCode.listBusy):
            return "The camera is busy. Try again in a moment."
        case .response(let operation, let code):
            return "The camera answered 0x\(hex(code)) to \(operation)."
        case .shutter(let reason):
            return Self.shutterReason(reason)
        case .unavailable(let reason):
            return reason
        }
    }

    /// False once the connection itself is gone and only reconnecting helps.
    var isRecoverable: Bool {
        switch self {
        case .response, .shutter, .malformed, .unavailable: return true
        default: return false
        }
    }

    /// The camera can accept the shutter command and still not take a picture.
    private static func shutterReason(_ reason: UInt32) -> String {
        switch reason {
        case 1: return "Couldn't focus. Aim at something with an edge or more light."
        case 4: return "The camera is cleaning its sensor."
        case 6: return "No card in the camera."
        case 7: return "The camera can't write to the card."
        case 8: return "The card is locked. Slide its side switch."
        case 10: return "The flash is still charging."
        case 11: return "No lens attached."
        case 12, 14: return "The camera is in movie mode."
        case 15: return "The lens is folded in. Twist it out first."
        default: return "The camera didn't take the picture (reason \(reason))."
        }
    }
}

extension Error {
    /// True if only this one command failed and the connection still works.
    var leavesConnectionOpen: Bool {
        (self as? PTPError)?.isRecoverable ?? (self is CancellationError)
    }
}

func hex(_ value: UInt16) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
}

/// First bytes of a packet as text, for the log.
func hexDump(_ bytes: [UInt8], limit: Int = 48) -> String {
    var text = bytes.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
    if bytes.count > limit { text += " ..." }
    return text
}

/// Little-endian number at an offset, or 0 past the end.
func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
    return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

/// Builds little-endian packets.
struct ByteWriter {
    private(set) var bytes: [UInt8] = []

    mutating func u16(_ value: UInt16) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8(value >> 8))
    }

    mutating func u32(_ value: UInt32) {
        for shift in [UInt32(0), 8, 16, 24] {
            bytes.append(UInt8((value >> shift) & 0xFF))
        }
    }

    mutating func u64(_ value: UInt64) {
        u32(UInt32(truncatingIfNeeded: value))
        u32(UInt32(truncatingIfNeeded: value >> 32))
    }

    mutating func raw(_ more: [UInt8]) { bytes += more }

    /// UTF-16, little-endian, ending in a zero.
    mutating func text(_ string: String) {
        for unit in string.utf16 { u16(unit) }
        u16(0)
    }
}

/// Reads little-endian replies and throws instead of running past the end.
struct ByteReader {
    let bytes: [UInt8]
    var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - position }

    private mutating func number(_ size: Int) throws -> UInt64 {
        guard remaining >= size else { throw PTPError.malformed("too short") }
        var value: UInt64 = 0
        for index in 0..<size {
            value |= UInt64(bytes[position + index]) << UInt64(8 * index)
        }
        position += size
        return value
    }

    mutating func u8() throws -> UInt8 { UInt8(try number(1)) }
    mutating func u16() throws -> UInt16 { UInt16(try number(2)) }
    mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
    mutating func u64() throws -> UInt64 { try number(8) }

    mutating func skip(_ count: Int) throws {
        guard remaining >= count else { throw PTPError.malformed("too short") }
        position += count
    }

    mutating func rest() -> [UInt8] {
        defer { position = bytes.count }
        return Array(bytes[position...])
    }

    mutating func u16Array() throws -> [UInt16] {
        let count = Int(try u32())
        guard count <= remaining / 2 else { throw PTPError.malformed("bad list length") }
        var values: [UInt16] = []
        for _ in 0..<count { values.append(try u16()) }
        return values
    }

    mutating func u32Array() throws -> [UInt32] {
        let count = Int(try u32())
        guard count <= remaining / 4 else { throw PTPError.malformed("bad list length") }
        var values: [UInt32] = []
        for _ in 0..<count { values.append(try u32()) }
        return values
    }

    /// PTP string: one byte with the character count, then UTF-16.
    mutating func string() throws -> String {
        let count = Int(try u8())
        var units: [UInt16] = []
        for _ in 0..<count { units.append(try u16()) }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// Plain text in a field of fixed size.
    mutating func ascii(_ size: Int) throws -> String {
        guard remaining >= size else { throw PTPError.malformed("too short") }
        let field = bytes[position..<(position + size)]
        position += size
        return String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Text that ends at a zero or at the end of the packet.
    mutating func zeroTerminatedText() -> String {
        var units: [UInt16] = []
        while remaining >= 2, let unit = try? u16(), unit != 0 { units.append(unit) }
        return String(decoding: units, as: UTF16.self)
    }
}

struct DeviceInfo {
    let operations: Set<UInt16>
    let manufacturer: String
    let model: String
    let firmware: String

    init(_ bytes: [UInt8]) throws {
        var reader = ByteReader(bytes)
        try reader.skip(2 + 4 + 2)          // PTP version, vendor ID, vendor version
        _ = try reader.string()             // vendor description
        try reader.skip(2)                  // functional mode
        operations = Set(try reader.u16Array())
        for _ in 0..<4 { _ = try reader.u16Array() }   // events, properties, formats
        manufacturer = try reader.string()
        model = try reader.string()
        firmware = try reader.string()      // the serial number follows; not read on purpose
    }
}

/// One memory card.
struct Card {
    let id: UInt32
    let capacity: UInt64
    let free: UInt64

    init(id: UInt32, _ bytes: [UInt8]) throws {
        self.id = id
        var reader = ByteReader(bytes)
        try reader.skip(6)                  // storage type, file system, access
        capacity = try reader.u64()
        free = try reader.u64()
    }
}

/// One picture, video or folder on the card.
struct CardFile: Identifiable, Hashable {
    let id: UInt32                  // the camera's handle for it
    let card: UInt32
    let name: String
    let size: UInt64
    /// Seconds since 1970, counted in the camera's own clock time.
    let time: TimeInterval
    let isFolder: Bool

    /// JPG, CR3, MP4...
    var kind: String { (name as NSString).pathExtension.uppercased() }
    var isVideo: Bool { ["MP4", "MOV"].contains(kind) }
    var isRaw: Bool { ["CR3", "CR2"].contains(kind) }
    var isPicture: Bool { isRaw || ["JPG", "JPEG", "HIF"].contains(kind) }

    /// Canon's file list: a count, then one record per file. Records are 60
    /// bytes, or 56 in the older form that has a shorter size field.
    static func list(_ bytes: [UInt8]) throws -> [CardFile] {
        var reader = ByteReader(bytes)
        let count = Int(try reader.u32())
        guard count <= reader.remaining / 56 else { throw PTPError.malformed("file list") }
        var files: [CardFile] = []
        files.reserveCapacity(count)
        for _ in 0..<count {
            let start = reader.position
            let length = Int(try reader.u32())
            guard length >= 56, length <= bytes.count - start else {
                throw PTPError.malformed("file record of \(length) bytes")
            }
            let handle = try reader.u32()
            let card = try reader.u32()
            let format = try reader.u32() & 0xFFFF
            let folder = try reader.u32()
            try reader.skip(4)              // protection and other flags
            let size: UInt64
            if length >= 60 {
                size = try reader.u64()
            } else {
                size = UInt64(try reader.u32())
            }
            try reader.skip(8)              // folder, and the RAW+JPG pair it belongs to
            let name = try reader.ascii(16)
            let time = try reader.u32()
            reader.position = start + length
            files.append(CardFile(
                id: handle, card: card, name: name, size: size,
                time: TimeInterval(time), isFolder: folder == 1 || format == 0x3001))
        }
        return files
    }

    /// The same details from the standard command, for one file.
    static func single(handle: UInt32, _ bytes: [UInt8]) throws -> CardFile {
        var reader = ByteReader(bytes)
        let card = try reader.u32()
        let format = try reader.u16()
        try reader.skip(2)                  // protection
        let size = try reader.u32()
        try reader.skip(2 + 4 * 6)          // thumbnail format, size, width, height; image width, height, depth
        try reader.skip(4 + 2 + 4 + 4)      // folder, association type and detail, sequence
        let name = try reader.string()
        let date = (try? reader.string()) ?? ""
        return CardFile(
            id: handle, card: card, name: name, size: UInt64(size),
            time: seconds(date), isFolder: format == 0x3001)
    }

    /// Reads dates like 20261228T143005.
    private static func seconds(_ date: String) -> TimeInterval {
        let digits = date.filter(\.isNumber)
        guard digits.count >= 14 else { return 0 }
        func part(_ from: Int, _ length: Int) -> Int {
            Int(digits.dropFirst(from).prefix(length)) ?? 0
        }
        var parts = DateComponents()
        parts.year = part(0, 4)
        parts.month = part(4, 2)
        parts.day = part(6, 2)
        parts.hour = part(8, 2)
        parts.minute = part(10, 2)
        parts.second = part(12, 2)
        return CameraClock.calendar.date(from: parts)?.timeIntervalSince1970 ?? 0
    }
}

/// The camera counts time as if its local time were UTC, so its times are shown
/// with a UTC calendar to come out the way the camera shows them.
enum CameraClock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let dayFormatter = formatter("EEEEdMMMM")
    private static let momentFormatter = formatter("dMMMyyyyHHmm")

    /// This iPhone's time now, counted the camera's way.
    static var now: TimeInterval {
        Date().timeIntervalSince1970 + TimeInterval(TimeZone.current.secondsFromGMT())
    }

    static func day(_ time: TimeInterval) -> Int { Int(time / 86_400) }

    static func dayTitle(_ day: Int) -> String {
        let today = self.day(now)
        if day == today { return "Today" }
        if day == today - 1 { return "Yesterday" }
        if day <= 0 { return "No date" }
        return dayFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(day) * 86_400))
    }

    static func moment(_ time: TimeInterval) -> String {
        time <= 0 ? "No date" : momentFormatter.string(from: Date(timeIntervalSince1970: time))
    }
}

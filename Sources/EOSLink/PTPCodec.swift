import Foundation

/// Every command the app may send. All of them only read from the camera:
/// nothing here can delete, format or change a setting.
enum PTPOperation: UInt16 {
    case getDeviceInfo = 0x1001
    case openSession = 0x1002
    case closeSession = 0x1003
    case getStorageIDs = 0x1004
    case getStorageInfo = 0x1005
    case getObjectHandles = 0x1007
    case getObjectInfo = 0x1008
    case getObject = 0x1009
    case getThumb = 0x100A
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

enum PTPError: LocalizedError {
    case badAddress
    case timedOut(String)
    case refused(UInt32?)
    case portClosed
    case localNetworkDenied
    case closed
    case malformed(String)
    case response(PTPOperation, UInt16)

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
        case .response(let operation, let code):
            return "The camera answered 0x\(hex(code)) to \(operation)."
        }
    }
}

func hex(_ value: UInt16) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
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

struct StorageInfo {
    let capacity: UInt64
    let free: UInt64

    init(_ bytes: [UInt8]) throws {
        var reader = ByteReader(bytes)
        try reader.skip(6)                  // storage type, file system, access
        capacity = try reader.u64()
        free = try reader.u64()
    }
}

/// One file or folder on the card (PTP ObjectInfo).
struct ObjectInfo {
    let handle: UInt32
    let format: UInt16
    let size: UInt32
    let filename: String
    let captureDate: String              // like 20261228T143005, may be empty

    var isFolder: Bool { format == 0x3001 }

    init(handle: UInt32, _ bytes: [UInt8]) throws {
        self.handle = handle
        var reader = ByteReader(bytes)
        _ = try reader.u32()                // storage ID
        format = try reader.u16()
        _ = try reader.u16()                // protection
        size = try reader.u32()
        try reader.skip(2 + 4 * 6)          // thumbnail format, size, width, height; image width, height, depth
        try reader.skip(4 + 2 + 4 + 4)      // parent, association type, association detail, sequence
        filename = try reader.string()
        captureDate = (try? reader.string()) ?? ""
    }
}

import Foundation

/// Canon's numbers for the camera's settings and readings.
enum CanonProperty {
    static let aperture: UInt32 = 0xD101
    static let shutter: UInt32 = 0xD102
    static let iso: UInt32 = 0xD103
    static let exposure: UInt32 = 0xD104
    static let mode: UInt32 = 0xD105
    static let drive: UInt32 = 0xD106
    static let metering: UInt32 = 0xD107
    static let focusMode: UInt32 = 0xD108
    static let whiteBalance: UInt32 = 0xD109
    static let colorTemperature: UInt32 = 0xD10A
    static let pictureStyle: UInt32 = 0xD110
    static let battery: UInt32 = 0xD111
    static let colorSpace: UInt32 = 0xD10F
    static let cameraTime: UInt32 = 0xD113
    static let shotsLeft: UInt32 = 0xD11B
    static let destination: UInt32 = 0xD11C
    static let quality: UInt32 = 0xD120
    static let eyeDetection: UInt32 = 0xD12C
    static let noiseReduction: UInt32 = 0xD178
    static let movieServo: UInt32 = 0xD179
    static let aspect: UInt32 = 0xD194
    static let readoutVersion: UInt32 = 0xD199
    static let temperature: UInt32 = 0xD1AB
    static let liveViewOutput: UInt32 = 0xD1B0
    static let record: UInt32 = 0xD1B8
    static let focusArea: UInt32 = 0xD1BA
    static let autoLighting: UInt32 = 0xD1C1
    static let movieMode: UInt32 = 0xD1C2
    static let continuousFocus: UInt32 = 0xD1C9
    static let lensName: UInt32 = 0xD1D8
    static let bracketing: UInt32 = 0xD1D9

    static func isQuality(_ property: UInt32) -> Bool { (0xD120...0xD123).contains(property) }

    /// Cuts padding off values the camera stores in one or two bytes.
    static func mask(_ property: UInt32) -> UInt32 {
        switch property {
        case exposure, metering, whiteBalance, bracketing: return 0xFF
        case aperture, shutter, iso, mode, drive, pictureStyle, battery, record: return 0xFFFF
        default: return 0xFFFF_FFFF
        }
    }
}

/// One value of a camera setting. Picture quality is the only one that needs
/// more than a number: it lists the files written per shot.
struct CanonValue: Hashable {
    let number: UInt32
    let packed: [UInt8]

    init(_ number: UInt32) {
        self.number = number
        packed = []
    }

    init(property: UInt32, _ bytes: [UInt8]) {
        if CanonProperty.isQuality(property) {
            number = le32(bytes, 0)
            packed = Array(bytes.prefix(4 + 16 * Int(number & 0xF)))
        } else {
            var padded = Array(bytes.prefix(4))
            while padded.count < 4 { padded.append(0) }
            number = le32(padded, 0) & CanonProperty.mask(property)
            packed = []
        }
    }

    /// The packet that changes a setting: its length, the setting, the value.
    func payload(for property: UInt32) -> [UInt8] {
        var body = ByteWriter()
        body.u32(packed.isEmpty ? 12 : UInt32(8 + packed.count))
        body.u32(property)
        if packed.isEmpty { body.u32(number) } else { body.raw(packed) }
        return body.bytes
    }
}

/// One entry of the camera's event queue.
enum CanonEvent {
    case value(UInt32, CanonValue)
    case text(UInt32, String)
    case choices(UInt32, [CanonValue])
    case fileAdded(UInt32)
    case fileRemoved(UInt32)
    case cardChanged
    case status(UInt32)
    case focus(UInt32)
    case recordingTime(UInt32)
    case goingToSleep
    case readouts([UInt8])
    case other(UInt32, [UInt8])

    /// The queue arrives as records of [size][kind][contents] and ends with an empty one.
    static func parse(_ bytes: [UInt8]) -> [CanonEvent] {
        var events: [CanonEvent] = []
        var offset = 0
        while offset + 8 <= bytes.count {
            let size = Int(le32(bytes, offset))
            let kind = le32(bytes, offset + 4)
            guard size >= 8, size <= bytes.count - offset, !(size == 8 && kind == 0) else { break }
            events.append(event(kind, Array(bytes[(offset + 8)..<(offset + size)])))
            offset += size
        }
        return events
    }

    private static func event(_ kind: UInt32, _ body: [UInt8]) -> CanonEvent {
        let first = le32(body, 0)
        switch kind {
        case 0xC189 where body.count > 4:
            let contents = Array(body[4...])
            if first == CanonProperty.lensName {
                return .text(first, String(decoding: contents.prefix { $0 != 0 }, as: UTF8.self))
            }
            return .value(first, CanonValue(property: first, contents))
        case 0xC18A where body.count >= 12:
            return .choices(first, readChoices(first, count: Int(le32(body, 8)), Array(body[12...])))
        case 0xC181, 0xC1A7, 0xC1B6:
            return .fileAdded(first)
        case 0xC182:
            return .fileRemoved(first)
        case 0xC185, 0xC192, 0xC193:
            return .cardChanged
        case 0xC18B:
            return .status(first)
        case 0xC1A3:
            return .focus(first)
        case 0xC195:
            return .recordingTime(first)
        case 0xC18D:
            return .goingToSleep
        case 0xC1A5:
            return .readouts(body)
        default:
            return .other(kind, body)
        }
    }

    private static func readChoices(_ property: UInt32, count: Int, _ bytes: [UInt8]) -> [CanonValue] {
        var values: [CanonValue] = []
        var offset = 0
        while values.count < count, offset + 4 <= bytes.count {
            // A quality entry says how many files it has, then 16 bytes for each.
            let size = CanonProperty.isQuality(property) ? 4 + 16 * Int(le32(bytes, offset) & 0xF) : 4
            guard offset + size <= bytes.count else { break }
            values.append(CanonValue(property: property, Array(bytes[offset..<(offset + size)])))
            offset += size
        }
        return values
    }
}

/// A box the camera draws over the picture, in fractions of the picture.
struct FocusFrame: Hashable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let isSubject: Bool             // a face, eye or body the camera found
    let isFocused: Bool
}

struct PixelRect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// One picture from live view, with what the camera says about it.
struct LiveFrame {
    private(set) var jpeg: [UInt8] = []
    private(set) var zoom = 1
    /// The whole area focus positions are counted in.
    private(set) var full: PixelRect?
    /// The part of that area the picture shows.
    private(set) var shown: PixelRect?
    /// Size of the zoom window, which is placed by its top left corner.
    private(set) var window: PixelRect?
    private(set) var focusFrames: [FocusFrame] = []
    /// Kinds and sizes of all parts, for the log.
    private(set) var parts: [String] = []

    /// Records of [size][kind][contents], one of them a JPEG. The first record
    /// is padding.
    init?(_ bytes: [UInt8]) {
        var boxes: [UInt8] = []
        var visible: PixelRect?
        var offset = 0
        while offset + 8 <= bytes.count {
            let size = Int(le32(bytes, offset))
            let kind = le32(bytes, offset + 4)
            guard size >= 8, size <= bytes.count - offset, !(size == 8 && kind == 0) else { break }
            let start = offset + 8
            let length = size - 8
            parts.append(String(kind, radix: 16) + ":" + String(length))
            switch kind {
            case 0x01, 0x09, 0x0B:
                if jpeg.isEmpty, length > 4, bytes[start] == 0xFF, bytes[start + 1] == 0xD8 {
                    jpeg = Array(bytes[start..<(start + length)])
                }
            case 0x04 where length >= 4:
                zoom = max(1, Int(le32(bytes, start)))
            case 0x08:
                boxes = Array(bytes[start..<(start + length)])
            case 0x0D:
                window = Self.rect(bytes, start, length)
            case 0x0E where length >= 8:
                let width = Int(le32(bytes, start)), height = Int(le32(bytes, start + 4))
                if width > 0, height > 0 { full = PixelRect(x: 0, y: 0, width: width, height: height) }
            case 0x13:
                visible = Self.rect(bytes, start, length)
            default:
                break
            }
            offset += size
        }
        guard !jpeg.isEmpty else { return nil }
        shown = zoom > 1 ? window : (visible ?? full)
        if let shown { focusFrames = Self.frames(boxes, in: shown) }
    }

    private static func rect(_ bytes: [UInt8], _ at: Int, _ length: Int) -> PixelRect? {
        guard length >= 16 else { return nil }
        let rect = PixelRect(
            x: Int(le32(bytes, at)), y: Int(le32(bytes, at + 4)),
            width: Int(le32(bytes, at + 8)), height: Int(le32(bytes, at + 12)))
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }

    /// A count, then [state][kind][x][y][width][height] per box, in the full area's pixels.
    private static func frames(_ bytes: [UInt8], in area: PixelRect) -> [FocusFrame] {
        let count = Int(le32(bytes, 0))
        guard count > 0, count <= 144, bytes.count >= 4 + count * 24 else { return [] }
        return (0..<count).compactMap { index in
            let at = 4 + index * 24
            let state = le32(bytes, at)
            let width = Double(le32(bytes, at + 16)) / Double(area.width)
            let height = Double(le32(bytes, at + 20)) / Double(area.height)
            let x = (Double(le32(bytes, at + 8)) - Double(area.x)) / Double(area.width)
            let y = (Double(le32(bytes, at + 12)) - Double(area.y)) / Double(area.height)
            guard width > 0, height > 0, x > -0.5, y > -0.5, x < 1, y < 1 else { return nil }
            return FocusFrame(
                x: x, y: y, width: width, height: height,
                isSubject: state & 0x20 != 0, isFocused: state & 0x11 == 0x11)
        }
    }
}

/// What the camera's light meter would use right now, sent while it is metering.
enum MeterReadout {
    /// Field sizes by the record version the camera reports. The fields are
    /// buttons, shutter speed, aperture and ISO; later ones are not needed.
    private static let sizes: [UInt32: [Int]] = [
        0x11: [2, 7, 6, 6], 0x12: [2, 7, 9, 6], 0x13: [2, 7, 9, 7], 0x14: [2, 9, 9, 7],
    ]

    /// Reads only the layouts whose current value is at a known place.
    static func read(_ body: [UInt8], version: UInt32) -> [UInt32: CanonValue] {
        guard let sizes = sizes[version], body.count > 8 else { return [:] }
        let mask = le32(body, 4) & 0xFFFF
        var result: [UInt32: CanonValue] = [:]
        var offset = 8
        for (field, size) in sizes.enumerated() where mask & (1 << UInt32(field)) != 0 {
            guard offset + size <= body.count else { break }
            if field == 1, size == 7 {
                result[CanonProperty.shutter] = CanonValue(UInt32(body[offset + 5]))
            } else if field == 2, size == 6 {
                result[CanonProperty.aperture] = CanonValue(UInt32(body[offset + 4]))
            } else if field == 3, size == 6 {
                result[CanonProperty.iso] = CanonValue(UInt32(body[offset + 3]))
            }
            offset += size
        }
        return result
    }
}

/// Exposure steps for a series of darker and brighter pictures.
enum ExposureShift {
    /// The camera's choice nearest to `stops` brighter than `value` (negative: darker).
    /// Shutter speed and exposure compensation both count in eighths of a stop.
    static func nearest(
        _ property: UInt32, to value: CanonValue, stops: Int, in choices: [CanonValue]
    ) -> CanonValue? {
        let isShutter = property == CanonProperty.shutter
        func position(_ value: CanonValue) -> Int {
            isShutter ? -Int(value.number) : Int(Int8(truncatingIfNeeded: value.number))
        }
        // Numbers below 0x10 are Auto and Bulb, not real shutter speeds.
        let usable = isShutter ? choices.filter { $0.number >= 0x10 } : choices
        let wanted = position(value) + 8 * stops
        return usable.min { abs(position($0) - wanted) < abs(position($1) - wanted) }
    }
}

/// A position for the camera's Bluetooth location service.
enum LocationRecord {
    static func bytes(latitude: Double, longitude: Double, altitude: Double, time: Date) -> [UInt8] {
        func letter(_ text: Character) -> [UInt8] { [text.asciiValue ?? 0] }
        var record = ByteWriter()
        record.raw([4])
        record.raw(letter(latitude < 0 ? "S" : "N"))
        record.u32(Float(abs(latitude)).bitPattern)
        record.raw(letter(longitude < 0 ? "W" : "E"))
        record.u32(Float(abs(longitude)).bitPattern)
        record.raw(letter(altitude < 0 ? "-" : "+"))
        record.u32(Float(abs(altitude)).bitPattern)
        record.u32(UInt32(max(0, time.timeIntervalSince1970)))
        return record.bytes
    }
}

/// Finds the 1620 x 1080 JPEG inside the first part of a CR3 file.
enum RawPreview {
    case picture([UInt8], turn: Int)    // turn: 1 upright, 3 upside down, 6 and 8 on its side
    case needsMore(Int)                 // fetch this many bytes from the start instead
    case missing

    static func find(in bytes: [UInt8]) -> RawPreview {
        let data = Data(bytes)
        guard let tag = data.range(of: Data("PRVW".utf8)) else { return .missing }
        // After the tag: 12 bytes of version and picture size, the JPEG's length, the JPEG.
        let header = tag.upperBound + 12
        guard header + 4 <= bytes.count else { return .needsMore(header + 1_000_000) }
        let length = Int(bytes[header]) << 24 | Int(bytes[header + 1]) << 16
            | Int(bytes[header + 2]) << 8 | Int(bytes[header + 3])
        let start = header + 4
        guard length > 2, length < 8_000_000 else { return .missing }
        guard start + length <= bytes.count else { return .needsMore(start + length) }
        guard bytes[start] == 0xFF, bytes[start + 1] == 0xD8 else { return .missing }
        return .picture(Array(bytes[start..<(start + length)]), turn: turn(bytes, data))
    }

    /// How the camera was held, from the file's own notes (tag 0x0112).
    private static func turn(_ bytes: [UInt8], _ data: Data) -> Int {
        guard let tag = data.range(of: Data("CMT1".utf8)), tag.upperBound + 10 <= bytes.count,
              bytes[tag.upperBound] == 0x49 else { return 1 }
        let base = tag.upperBound
        let list = base + Int(le32(bytes, base + 4))
        guard list + 2 <= bytes.count else { return 1 }
        let count = Int(bytes[list]) | Int(bytes[list + 1]) << 8
        for index in 0..<min(count, 64) {
            let entry = list + 2 + index * 12
            if le32(bytes, entry) & 0xFFFF == 0x0112 { return Int(le32(bytes, entry + 8) & 0xFFFF) }
        }
        return 1
    }
}

import Foundation

/// One camera setting, with a plain explanation.
struct CameraSetting: Identifiable {
    let property: UInt32
    let title: String
    let hint: String
    var id: UInt32 { property }

    static let shutter = CameraSetting(
        property: CanonProperty.shutter, title: "Shutter",
        hint: "Fast (1/500) freezes movement. Slow lets in more light but blurs it.")
    static let aperture = CameraSetting(
        property: CanonProperty.aperture, title: "Aperture",
        hint: "A low number blurs the background and lets in more light.")
    static let iso = CameraSetting(
        property: CanonProperty.iso, title: "ISO",
        hint: "Brightens the picture. Low is clean, high is grainy.")
    static let exposure = CameraSetting(
        property: CanonProperty.exposure, title: "Exposure",
        hint: "Makes the whole picture darker or brighter.")

    /// The four values under the picture.
    static let dials = [shutter, aperture, iso, exposure]

    struct Group: Identifiable {
        let title: String
        let settings: [CameraSetting]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: "Focus", settings: [
            CameraSetting(property: CanonProperty.focusArea, title: "Focus area",
                          hint: "Where the camera looks for something to focus on."),
            CameraSetting(property: CanonProperty.focusMode, title: "Focus mode",
                          hint: "One-Shot locks on. Servo follows movement."),
            CameraSetting(property: CanonProperty.eyeDetection, title: "Eye detection",
                          hint: "Focuses on eyes when it finds a face."),
            CameraSetting(property: CanonProperty.continuousFocus, title: "Continuous focus",
                          hint: "Keeps focusing before you press. Uses more battery."),
            CameraSetting(property: CanonProperty.movieServo, title: "Video focus",
                          hint: "Keeps focusing while recording."),
        ]),
        Group(title: "Shooting", settings: [
            CameraSetting(property: CanonProperty.drive, title: "Drive",
                          hint: "One picture, a burst while you hold, or the camera's timer."),
            CameraSetting(property: CanonProperty.metering, title: "Metering",
                          hint: "Which part of the picture decides the brightness."),
            CameraSetting(property: CanonProperty.bracketing, title: "Bracketing",
                          hint: "Three pictures: normal, darker, brighter."),
        ]),
        Group(title: "Picture", settings: [
            CameraSetting(property: CanonProperty.quality, title: "Quality",
                          hint: "RAW keeps the most for editing. JPG is ready to share."),
            CameraSetting(property: CanonProperty.whiteBalance, title: "White balance",
                          hint: "Fixes pictures that look too yellow or too blue."),
            CameraSetting(property: CanonProperty.colorTemperature, title: "Color temperature",
                          hint: "Used when white balance is set to Kelvin."),
            CameraSetting(property: CanonProperty.pictureStyle, title: "Picture style",
                          hint: "Colors and contrast of JPGs."),
            CameraSetting(property: CanonProperty.autoLighting, title: "Auto lighting",
                          hint: "Brightens dark parts of JPGs."),
            CameraSetting(property: CanonProperty.noiseReduction, title: "Noise reduction",
                          hint: "Smooths grain in JPGs taken in the dark."),
            CameraSetting(property: CanonProperty.aspect, title: "Shape",
                          hint: "Width to height of the picture."),
            CameraSetting(property: CanonProperty.colorSpace, title: "Color space",
                          hint: "sRGB fits phones and the web."),
        ]),
    ]
}

/// Words for the camera's numbers, the way the camera shows them.
enum CanonLabel {
    static func text(_ property: UInt32, _ value: CanonValue) -> String {
        name(property, value) ?? "0x\(String(value.number, radix: 16, uppercase: true))"
    }

    /// Nil if this value isn't in the tables.
    static func name(_ property: UInt32, _ value: CanonValue) -> String? {
        let number = value.number
        switch property {
        case CanonProperty.aperture:
            return apertures[number].map { $0 == "Auto" ? $0 : "f/\($0)" }
        case CanonProperty.exposure:
            return exposure(number)
        case CanonProperty.bracketing:
            let steps = exposure(number).map { $0.replacingOccurrences(of: "+", with: "") }
            return number == 0 ? "Off" : steps.map { "±\($0)" }
        case CanonProperty.colorTemperature:
            return "\(number) K"
        case CanonProperty.quality:
            return quality(value.packed)
        case CanonProperty.battery:
            // Levels on older cameras, percent on newer ones.
            return number > 5 ? "\(min(number, 100))%" : tables[property]?[number]
        default:
            return tables[property]?[number]
        }
    }

    /// The quality in as few letters as possible, such as RAW+L.
    static func shortQuality(_ value: CanonValue) -> String {
        files(value.packed).map { $0.short }.joined(separator: "+")
    }

    /// Why a value can't be changed right now, and what to do about it.
    static func lockReason(_ property: UInt32, mode: CanonValue?) -> String {
        guard let mode, let name = tables[CanonProperty.mode]?[mode.number] else {
            return "The camera doesn't offer this right now."
        }
        switch property {
        case CanonProperty.shutter:
            return "The camera sets this in \(name). Turn its dial to Tv or M to choose it yourself."
        case CanonProperty.aperture:
            return "The camera sets this in \(name). Turn its dial to Av or M to choose it yourself."
        case CanonProperty.exposure where mode.number == 3:
            return "In M the brightness comes from shutter, aperture and ISO."
        default:
            return "The camera sets this in \(name). Turn its dial to P, Tv, Av or M to change it."
        }
    }

    // MARK: Exposure and quality

    /// Eighths of a stop. The camera uses 3, 4 and 5 for a third, a half and two thirds.
    private static func exposure(_ number: UInt32) -> String? {
        let eighths = Int(Int8(truncatingIfNeeded: number))
        let fractions = [0: "0", 3: "3", 4: "5", 5: "7"]
        guard let fraction = fractions[abs(eighths) % 8] else { return nil }
        if eighths == 0 { return "0" }
        return "\(eighths > 0 ? "+" : "-")\(abs(eighths) / 8).\(fraction)"
    }

    /// A count, then for each file per shot: record size, type, picture size, compression.
    private static func files(_ packed: [UInt8]) -> [(short: String, long: String)] {
        let count = Int(le32(packed, 0) & 0xF)
        guard count > 0, packed.count >= 4 + 16 * count else { return [] }
        let sizes: [UInt32: String] = [
            0: "L", 1: "M", 2: "S", 5: "M1", 6: "M2", 0xE: "S1", 0xF: "S2", 0x10: "S3",
        ]
        return (0..<count).map { index -> (short: String, long: String) in
            let at = 4 + 16 * index
            let type = le32(packed, at + 4)
            let size = sizes[le32(packed, at + 8)] ?? "?"
            let compression = le32(packed, at + 12)
            if type == 6 { return compression == 4 ? ("RAW", "RAW") : ("CRAW", "Small RAW") }
            let kind = type == 8 ? "HEIF" : "JPG"
            return compression == 2 ? ("\(size)n", "\(kind) \(size) normal") : (size, "\(kind) \(size) fine")
        }
    }

    private static func quality(_ packed: [UInt8]) -> String? {
        let names = files(packed).map { $0.long }
        return names.isEmpty ? nil : names.joined(separator: " + ")
    }

    // MARK: Tables, written as "hexadecimal number, space, name"

    private static func table(_ text: String) -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for entry in text.split(whereSeparator: { $0 == "|" || $0 == "\n" }) {
            let parts = entry.split(separator: " ", maxSplits: 1)
            if parts.count == 2, let number = UInt32(parts[0], radix: 16) {
                result[number] = String(parts[1])
            }
        }
        return result
    }

    private static let apertures = table("""
        0 Auto|B0 Auto|FFFF Auto|8 1.0|B 1.1|C 1.2|D 1.2|10 1.4|13 1.6|14 1.8|15 1.8|18 2|1B 2.2
        1C 2.5|1D 2.5|20 2.8|23 3.2|24 3.5|25 3.5|28 4|2B 4.5|2C 4.5|2D 5|30 5.6|33 6.3|34 6.7
        35 7.1|38 8|3B 9|3C 9.5|3D 10|40 11|43 13|44 13|45 14|48 16|4B 18|4C 19|4D 20|50 22|53 25
        54 27|55 29|58 32|5B 36|5C 38|5D 40|60 45|63 51|64 54|65 57|68 64|6B 72|6C 76|6D 81|70 91
        """)

    private static let shutterSpeeds = table("""
        0 Auto|4 Bulb|C Bulb|10 30"|13 25"|14 20"|15 20"|18 15"|1B 13"|1C 10"|1D 10"|20 8"
        23 6"|24 6"|25 5"|28 4"|2B 3.2"|2C 3"|2D 2.5"|30 2"|33 1.6"|34 1.5"|35 1.3"|38 1"
        3B 0.8"|3C 0.7"|3D 0.6"|40 0.5"|43 0.4"|44 0.3"|45 0.3"|48 1/4|4B 1/5|4C 1/6|4D 1/6
        50 1/8|53 1/10|54 1/10|55 1/13|58 1/15|5B 1/20|5C 1/20|5D 1/25|60 1/30|63 1/40|64 1/45
        65 1/50|68 1/60|6B 1/80|6C 1/90|6D 1/100|70 1/125|73 1/160|74 1/180|75 1/200|78 1/250
        7B 1/320|7C 1/350|7D 1/400|80 1/500|83 1/640|84 1/750|85 1/800|88 1/1000|8B 1/1250
        8C 1/1500|8D 1/1600|90 1/2000|93 1/2500|94 1/3000|95 1/3200|98 1/4000|9B 1/5000
        9C 1/6000|9D 1/6400|A0 1/8000|A3 1/10000|A5 1/12800|A8 1/16000
        """)

    private static let isoSpeeds = table("""
        0 Auto|1 Auto|40 50|43 64|45 80|48 100|4B 125|4D 160|50 200|53 250|55 320|58 400|5B 500
        5D 640|60 800|63 1000|65 1250|68 1600|6B 2000|6D 2500|70 3200|73 4000|75 5000|78 6400
        7B 8000|7D 10000|80 12800|83 16000|85 20000|88 25600|8B 32000|8D 40000|90 51200
        93 64000|95 80000|98 102400
        """)

    private static let modes = table("""
        0 P|1 Tv|2 Av|3 M|4 Bulb|5 A-DEP|7 Custom|9 Auto|A Night portrait|B Sports|C Portrait
        D Landscape|E Close-up|F Flash off|13 Creative Auto|14 Movie|16 Auto|17 Handheld night
        18 HDR backlight|19 Scene|1B Food|1E Grainy B/W|1F Soft focus|20 Toy camera|21 Fish-eye
        22 Water painting|23 Miniature|24 HDR art|25 HDR art|26 HDR art|27 HDR art|2D Panning
        31 HDR|32 Self portrait|33 Hybrid Auto|34 Smooth skin|37 Fv
        """)

    private static let whiteBalances = table("""
        0 Auto|1 Daylight|2 Cloudy|3 Tungsten light|4 Fluorescent light|5 Flash|6 Custom|8 Shade
        9 Kelvin|F Custom 2|10 Custom 3|12 Custom 4|13 Custom 5|17 Auto, white priority
        """)

    private static let driveModes = table("""
        0 Single|1 Burst|4 Fast burst|5 Slow burst|6 Silent single|7 Timer, several|10 Timer 10 s
        11 Timer 2 s|12 Fastest burst|13 Silent single|14 Silent burst|15 Silent fast burst
        16 Silent slow burst
        """)

    private static let pictureStyles = table("""
        81 Standard|82 Portrait|83 Landscape|84 Neutral|85 Faithful|86 Black and white|87 Auto
        88 Fine detail|21 User 1|22 User 2|23 User 3
        """)

    private static let focusAreas = table("""
        1 One point|2 Face + tracking|4 Zone|5 Point, wider|6 Point, widest|7 Large zone, tall
        8 Large zone, wide|9 Tracking|A Small spot|B Flexible zone 1|C Flexible zone 2
        D Flexible zone 3|E Whole picture
        """)

    private static let tables: [UInt32: [UInt32: String]] = [
        CanonProperty.shutter: shutterSpeeds,
        CanonProperty.iso: isoSpeeds,
        CanonProperty.mode: modes,
        CanonProperty.battery: table("0 Low|1 50%|2 100%|3 Low|4 75%|5 25%"),
        CanonProperty.whiteBalance: whiteBalances,
        CanonProperty.drive: driveModes,
        CanonProperty.metering: table("1 Spot|3 Whole picture|4 Middle part|5 Center first"),
        CanonProperty.pictureStyle: pictureStyles,
        CanonProperty.focusMode: table("0 One-Shot|1 Servo|2 Automatic|3 Manual"),
        CanonProperty.focusArea: focusAreas,
        CanonProperty.eyeDetection: table("0 Off|1 On|2 Left eye|3 Right eye"),
        CanonProperty.continuousFocus: table("0 Off|1 On"),
        CanonProperty.movieServo: table("0 Off|1 On"),
        CanonProperty.aspect: table("0 3:2|1 1:1|2 4:3|7 16:9"),
        CanonProperty.autoLighting: table("0 Standard|1 Low|2 High|3 Off"),
        CanonProperty.noiseReduction: table("0 Standard|1 Low|2 High|3 Off|4 Multi-shot"),
        CanonProperty.colorSpace: table("1 sRGB|2 Adobe RGB"),
    ]
}

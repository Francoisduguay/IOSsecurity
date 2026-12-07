import Foundation

/// A place the guard must visit during a round.
///
/// All its fields travel inside the checkpoint QR code, covered by the station's signature (see
/// `CheckpointCode`): nobody can change the name, the serial or the zone without the station's key.
///
/// A `Checkpoint` can only hold valid fields. Both ways to make one, the initializer and the JSON
/// decoder, run the same checks: the station can't sign a bad checkpoint, and neither the phone nor
/// the station can read one.
public struct Checkpoint: Codable, Equatable, Sendable {
    /// Longest name, in characters.
    public static let maxNameLength = 60
    /// Longest name, in UTF-8 bytes. One visible character can carry hundreds of accents (combining
    /// marks), so 60 characters alone would not keep the QR code small.
    public static let maxNameBytes = 240
    /// Bytes in a serial. It is written as twice as many hex characters.
    public static let serialByteCount = 8

    /// Stable identity, kept when the code is regenerated (for example `CP-3`):
    /// 1 to 32 ASCII letters, digits, `-` or `_`.
    public let id: String
    /// Shown to the guard and in the round log: 1 to 60 characters, not only spaces, and no control
    /// or invisible characters.
    public let name: String
    /// 8 random bytes as 16 lowercase hex characters, new every time the code is generated. The
    /// station only accepts the current serial, so an old printed or photographed copy of the code
    /// stops working once the code is regenerated (see `CheckpointRegistry`).
    public let serial: String
    /// Where the phone must be when the guard scans. Nil: no position check, the GPS is only recorded.
    public let zone: CheckpointZone?

    /// Throws `CheckpointError` if a field breaks the rules above.
    public init(id: String, name: String, serial: String, zone: CheckpointZone? = nil) throws {
        try Self.validateID(id)
        try Self.validateName(name)
        try Self.validateSerial(serial)
        self.id = id
        self.name = name
        self.serial = serial
        self.zone = zone // A CheckpointZone checks itself when it is made or decoded.
    }

    /// Decodes the fields, then runs the same checks as `init`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: container.decode(String.self, forKey: .id),
                      name: container.decode(String.self, forKey: .name),
                      serial: container.decode(String.self, forKey: .serial),
                      zone: container.decodeIfPresent(CheckpointZone.self, forKey: .zone))
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, serial, zone
    }

    /// A new serial: 8 bytes from CryptoKit's secure random generator, in hex.
    public static func newSerial() -> String {
        SecureRandom.bytes(serialByteCount).hexEncodedString()
    }

    /// The name rules (see `NameRules`). Public so the station's screen can check a name while the
    /// supervisor types it.
    public static func validateName(_ name: String) throws {
        switch NameRules.problem(in: name, maxCharacters: maxNameLength, maxBytes: maxNameBytes) {
        case .length?:
            throw CheckpointError.nameLength
        case .characters?:
            throw CheckpointError.nameCharacters
        case nil:
            return
        }
    }

    static func validateID(_ id: String) throws {
        guard (1...32).contains(id.utf8.count), id.utf8.allSatisfy(isIDByte) else {
            throw CheckpointError.invalidID
        }
    }

    static func validateSerial(_ serial: String) throws {
        guard serial.utf8.count == serialByteCount * 2, serial.utf8.allSatisfy(isLowercaseHexByte) else {
            throw CheckpointError.invalidSerial
        }
    }

    private static func isIDByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            return true
        default:
            return false
        }
    }

    private static func isLowercaseHexByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"):
            return true
        default:
            return false
        }
    }
}

/// A circle around a checkpoint: when the guard scans, the phone's GPS position must be inside it.
///
/// Threat addressed (STRIDE, spoofing): a photo of the QR code scanned somewhere else (at home, in
/// the car) is refused, because the phone is too far away. See `ScanVerifier`, check 6.
public struct CheckpointZone: Codable, Equatable, Sendable {
    /// Smallest and largest radius, in meters. Under 5 m, GPS noise alone would refuse honest scans.
    public static let radiusRange: ClosedRange<Double> = 5...5_000

    public let latitude: Double
    public let longitude: Double
    public let radiusMeters: Double

    /// Throws `CheckpointError` if the center can't exist on Earth or the radius is out of range.
    /// NaN and infinity are refused too: `contains` is false for them.
    public init(latitude: Double, longitude: Double, radiusMeters: Double) throws {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            throw CheckpointError.zoneCenter
        }
        guard Self.radiusRange.contains(radiusMeters) else {
            throw CheckpointError.zoneRadius
        }
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
    }

    /// The zone as the supervisor types it on the station: "48.8566" or "48,8566" (a French keyboard
    /// types a comma). Throws `CheckpointError.zoneNotANumber` for anything else, then runs the
    /// same checks as `init`.
    public init(latitudeText: String, longitudeText: String, radiusText: String) throws {
        guard let latitude = Self.number(from: latitudeText), let longitude = Self.number(from: longitudeText),
              let radius = Self.number(from: radiusText) else {
            throw CheckpointError.zoneNotANumber
        }
        try self.init(latitude: latitude, longitude: longitude, radiusMeters: radius)
    }

    /// A typed number: an optional sign, digits, and optionally a point or a comma followed by more
    /// digits. Nothing else: no exponent, no "nan" or "inf", no hexadecimal, at most 20 characters.
    static func number(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard (1...20).contains(trimmed.utf8.count) else {
            return nil
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        var unsigned = Substring(normalized)
        if unsigned.first == "-" || unsigned.first == "+" {
            unsigned = unsigned.dropFirst()
        }
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy(digits.contains) }) else {
            return nil
        }
        // Two separators ("1.2.3") pass the loop above: Double refuses them.
        return Double(normalized)
    }

    /// Decodes the fields, then runs the same checks as `init`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(latitude: container.decode(Double.self, forKey: .latitude),
                      longitude: container.decode(Double.self, forKey: .longitude),
                      radiusMeters: container.decode(Double.self, forKey: .radiusMeters))
    }

    private enum CodingKeys: String, CodingKey {
        case latitude, longitude, radiusMeters
    }
}

public enum CheckpointError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidID
    case nameLength
    case nameCharacters
    case invalidSerial
    case zoneCenter
    case zoneRadius
    case zoneNotANumber

    /// One sentence for the station's screen.
    public var description: String {
        switch self {
        case .invalidID:
            return "The checkpoint ID must be 1 to 32 letters, digits, '-' or '_'."
        case .nameLength:
            return "The name must have 1 to 60 characters (240 bytes at most), and not only spaces."
        case .nameCharacters:
            return "The name can't contain control characters or invisible formatting characters."
        case .invalidSerial:
            return "The serial must be 16 lowercase hexadecimal characters (8 bytes)."
        case .zoneCenter:
            return "The zone's latitude must be between -90 and 90, and its longitude between -180 and 180."
        case .zoneRadius:
            return "The zone's radius must be between 5 and 5000 meters."
        case .zoneNotANumber:
            return "Type the latitude, the longitude and the radius as numbers, like 48.8566 or 48,8566."
        }
    }
}

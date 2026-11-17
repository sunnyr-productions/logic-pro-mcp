import Foundation

/// Identity of one plug-in as Logic's Plug-in Manager stores it: the `.tagset`
/// filename stem `xxxxxxxx-xxxxxxxx-xxxxxxxx` (three big-endian UInt32s in hex).
///
/// For Audio Units the fields are `type-subtype-manufacturer` (e.g. `61756678-…`
/// is `aufx`). Logic's own built-ins use a numeric or private four-char "type",
/// a numeric "subtype" and an internal manufacturer such as `EMAG` or `CLEM`.
public struct PluginID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let first: UInt32
    public let second: UInt32
    public let manufacturer: UInt32

    /// Audio Unit component types Logic tags. Anything else is a Logic built-in.
    static let audioUnitTypes: Set<String> = ["aufx", "aumf", "aumu", "aumx", "aupn", "augn", "aumi", "aufc", "auol", "aurg", "auou", "aufm"]
    static let instrumentTypes: Set<String> = ["aumu", "augn"]
    static let midiEffectTypes: Set<String> = ["aumi"]

    public init(first: UInt32, second: UInt32, manufacturer: UInt32) {
        self.first = first
        self.second = second
        self.manufacturer = manufacturer
    }

    /// Parses a filename stem (with or without the `.tagset` extension).
    public init?(stem raw: String) {
        let stem = raw.hasSuffix(".tagset") ? String(raw.dropLast(".tagset".count)) : raw
        let parts = stem.lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ $0.count == 8 }),
              let a = UInt32(parts[0], radix: 16),
              let b = UInt32(parts[1], radix: 16),
              let c = UInt32(parts[2], radix: 16) else { return nil }
        self.init(first: a, second: b, manufacturer: c)
    }

    public var stem: String {
        String(format: "%08x-%08x-%08x", first, second, manufacturer)
    }

    public var description: String { stem }

    public var fileName: String { stem + ".tagset" }

    public var manufacturerCode: String { Self.fourCC(manufacturer) ?? String(format: "%08x", manufacturer) }

    public var typeCode: String? { Self.fourCC(first) }

    public var isAudioUnit: Bool {
        guard let t = typeCode else { return false }
        return Self.audioUnitTypes.contains(t)
    }

    public var kind: PluginKind {
        guard isAudioUnit, let t = typeCode else { return .logicBuiltIn }
        if Self.instrumentTypes.contains(t) { return .instrument }
        if Self.midiEffectTypes.contains(t) { return .midiEffect }
        return .effect
    }

    /// Candidate keys into Logic's `DefaultPluginMapping.plist`
    /// (`MAContentTagging.framework`). Apple AUs use `manu|subtype|type` in decimal;
    /// Logic built-ins use `manu|type|subtype`, zero-padded to four digits.
    var defaultMappingKeys: [String] {
        let m = manufacturerCode
        if isAudioUnit { return ["\(m)|\(second)|\(first)"] }
        return [
            "\(m)|\(Self.pad4(first))|\(Self.pad4(second))",
            "\(m)|\(first)|\(Self.pad4(second))",
            "\(m)|\(first)|\(second)",
            "\(m)|\(second)|\(first)",
        ]
    }

    public static func < (lhs: PluginID, rhs: PluginID) -> Bool { lhs.stem < rhs.stem }

    static func pad4(_ n: UInt32) -> String {
        let s = String(n)
        return s.count >= 4 ? s : String(repeating: "0", count: 4 - s.count) + s
    }

    /// Four printable ASCII characters, or nil (numeric IDs such as `0000008b`).
    static func fourCC(_ value: UInt32) -> String? {
        let bytes = [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7f }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum PluginKind: String, Sendable, Codable {
    case effect
    case instrument
    case midiEffect = "midi_effect"
    case logicBuiltIn = "logic_builtin"
}

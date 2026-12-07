import Foundation

/// Tempo and marker events decoded from ProjectData `EvSq` records (Logic 13; also reads 10.8+).
///
/// Events are 16-byte rows; a row's first byte is its type. Positions are u32 ticks at +4 with
/// 960 ticks per quarter note and bar 1 at 38400.
/// - Tempo (type 0x60): BPM × 10000 as u32 at +16.
/// - Marker (type 0x12, 48 bytes): text record id (u16) at +16 → `TxSq` with object id `0000LLHH`.
///   Text is plain (+24 == 0x14) or RTF (0x13); Logic's default name is "Marker ##" (auto number).
/// Each marker-bearing EvSq is one marker set.
public enum ProjectTimeline {
    public static let ticksPerQuarter = 960
    public static let origin = 38400

    public struct Tempo: Codable, Sendable, Equatable {
        public let tick: Int
        public let bpm: Double
    }

    public struct Marker: Codable, Sendable, Equatable {
        public let tick: Int
        public let bar: Double?
        public let name: String
        public let set: Int
    }

    static func u32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
    }

    /// Plain or RTF text from a TxSq payload.
    static func text(_ pl: [UInt8]) -> String? {
        guard pl.count > 26 else { return nil }
        let s = String(decoding: pl.dropFirst(26), as: UTF8.self)
        if let r = s.range(of: "{\\rtf") {
            var body = String(s[r.lowerBound...])
            for pattern in [#"\{\\\*?[^{}]*\}"#, #"\\[a-zA-Z]+-?\d* ?"#] {
                body = body.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            body = body.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
            return clean(body)
        }
        // Plain text follows a 50-byte header.
        guard pl.count > 50 else { return nil }
        return clean(String(decoding: pl.dropFirst(50), as: UTF8.self))
    }

    static func clean(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: "\u{0}", with: "")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "{}")))
        return t.isEmpty ? nil : t
    }

    public static func read(_ file: ProjectDataFile, beatsPerBar: Double = 4) -> (tempo: [Tempo], markers: [Marker]) {
        let b = [UInt8](file.data)
        var texts: [String: [UInt8]] = [:]
        for r in file.records where r.tag == "TxSq" {
            texts[r.objectID] = Array(b[r.payloadOffset..<r.payloadOffset + r.payloadLength])
        }
        var tempo: [Tempo] = []
        var markers: [Marker] = []
        var set = 0
        let ticksPerBar = Double(ticksPerQuarter) * beatsPerBar
        for r in file.records where r.tag == "EvSq" {
            var found = false
            var i = r.payloadOffset
            let end = r.payloadOffset + r.payloadLength
            while i + 16 <= end {
                let type = b[i]
                if type == 0xF1 { break }  // end of sequence
                let pos = u32(b, i + 4)
                if type == 0x60, i + 32 <= end, pos >= origin, pos < 0x4000_0000 {
                    let v = Double(u32(b, i + 16)) / 10000
                    if (5...999).contains(v) { tempo.append(Tempo(tick: pos - origin, bpm: v)) }
                    i += 32
                    continue
                }
                if type == 0x12, i + 48 <= end, pos >= origin, pos < 0x4000_0000 {
                    let key = String(format: "0000%02x%02x", b[i + 16], b[i + 17])
                    let name = texts[key].flatMap(text) ?? "Marker"
                    let tick = pos - origin
                    markers.append(Marker(tick: tick, bar: (Double(tick) / ticksPerBar * 100).rounded() / 100 + 1,
                                          name: name, set: set))
                    found = true
                    i += 48
                    continue
                }
                i += 16
            }
            if found { set += 1 }
        }
        // Logic keeps the tempo map twice in some projects; drop exact duplicates.
        var seen = Set<String>()
        tempo = tempo.filter { seen.insert("\($0.tick)-\($0.bpm)").inserted }.sorted { $0.tick < $1.tick }
        markers.sort { ($0.set, $0.tick) < ($1.set, $1.tick) }
        return (tempo, markers)
    }
}

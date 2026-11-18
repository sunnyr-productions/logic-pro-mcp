import Foundation

/// Track automation in ProjectData (Logic 13). See docs/sunnyr/track-colors-research.md.
///
/// Every channel strip owns an `*Automation` MSeq (payload +8 = sequence number, +234 = low byte of
/// the strip's Envi object id). Its events live in the EvSq whose header +8..12 equals the MSeq
/// object id and whose header +14 (u16) equals the sequence number. Undo snapshots add more MSeqs
/// for the same strip; the live one has the lowest sequence number.
/// Events: 16 bytes, type 0x50, u32 tick at +4, u32 value at +8, parameter at +12, flags at +15
/// (64 = ramp step Logic generates itself; we skip those when reading and never write them).
public enum ProjectAutomation {
    public static let volumeParameter = 7

    public struct Point: Codable, Sendable, Equatable {
        public let tick: Int
        public let bar: Double
        public let value: Double  // Logic's 0...127 scale for volume
        public let db: Double?    // volume only
    }

    public struct Lane: Codable, Sendable {
        public let strip: String
        public let objectID: String
        public let parameter: Int
        public let points: [Point]
        enum CodingKeys: String, CodingKey { case strip, parameter, points; case objectID = "object_id" }
    }

    struct Sequence {
        let stripLowByte: UInt8
        let seqNumber: Int
        let recordIndex: Int  // EvSq record index
    }

    public static func dbToValue(_ db: Double) -> Double { min(127.999, max(0, 90 * pow(10, db / 40))) }
    public static func valueToDb(_ v: Double) -> Double? { v <= 0 ? nil : (40 * log10(v / 90) * 10).rounded() / 10 }

    static func u32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
    }

    /// Live automation EvSq per strip low byte.
    static func sequences(_ file: ProjectDataFile) -> [UInt8: Sequence] {
        let b = [UInt8](file.data)
        var best: [UInt8: (seq: Int, oid: [UInt8])] = [:]
        for r in file.records where r.tag == "MSeq" && r.payloadLength > 236 {
            let po = r.payloadOffset
            let name = b[po + 18..<min(po + 40, po + r.payloadLength)]
            guard String(decoding: name.prefix { $0 != 0 }, as: UTF8.self) == "*Automation" else { continue }
            let seq = u32(b, po + 8), strip = b[po + 234]
            if best[strip].map({ seq < $0.seq }) ?? true { best[strip] = (seq, Array(b[r.offset + 8..<r.offset + 12])) }
        }
        var out: [UInt8: Sequence] = [:]
        for (i, r) in file.records.enumerated() where r.tag == "EvSq" {
            let oid = Array(b[r.offset + 8..<r.offset + 12])
            let seq = Int(b[r.offset + 14]) | Int(b[r.offset + 15]) << 8
            for (strip, m) in best where m.oid == oid && m.seq == seq { out[strip] = Sequence(stripLowByte: strip, seqNumber: seq, recordIndex: i) }
        }
        return out
    }

    public static func read(_ file: ProjectDataFile, beatsPerBar: Double = 4) -> [Lane] {
        let b = [UInt8](file.data)
        let seqs = sequences(file)
        var lanes: [Lane] = []
        for strip in file.strips {
            guard let low = UInt8(strip.objectID.suffix(4).prefix(2), radix: 16), let s = seqs[low] else { continue }
            let r = file.records[s.recordIndex]
            var byParam: [Int: [Point]] = [:]
            var i = r.payloadOffset
            while i + 16 <= r.payloadOffset + r.payloadLength {
                if b[i] == 0xF1 { break }
                if b[i] == 0x50, b[i + 15] != 64 {
                    let tick = u32(b, i + 4) - ProjectTimeline.origin
                    let raw = Double(UInt32(truncatingIfNeeded: u32(b, i + 8))) / 16_777_216
                    let param = Int(b[i + 12])
                    let bar = (Double(tick) / (960 * beatsPerBar) + 1) * 1000
                    byParam[param, default: []].append(Point(tick: tick, bar: bar.rounded() / 1000, value: (raw * 1000).rounded() / 1000,
                                                             db: param == volumeParameter ? valueToDb(raw) : nil))
                }
                i += 16
            }
            for (param, pts) in byParam.sorted(by: { $0.key < $1.key }) {
                lanes.append(Lane(strip: strip.name, objectID: strip.objectID, parameter: param, points: pts.sorted { $0.tick < $1.tick }))
            }
        }
        return lanes
    }

    /// Replaces one parameter's automation on a strip with `points` (tick, raw 0...127 value).
    /// Other parameters' events are kept. Ramps between points are drawn by Logic.
    public static func write(_ file: inout ProjectDataFile, objectID: String, parameter: Int, points: [(tick: Int, value: Double)]) throws {
        guard let low = UInt8(objectID.suffix(4).prefix(2), radix: 16), let s = sequences(file)[low] else {
            throw StudioError("no_automation_sequence", "This strip has no automation sequence in the saved project")
        }
        let b = [UInt8](file.data)
        let r = file.records[s.recordIndex]
        var kept: [[UInt8]] = []
        var i = r.payloadOffset
        while i + 16 <= r.payloadOffset + r.payloadLength {
            if b[i] == 0xF1 { break }
            if !(b[i] == 0x50 && Int(b[i + 12]) == parameter) { kept.append(Array(b[i..<i + 16])) }
            i += 16
        }
        var events: [(tick: Int, bytes: [UInt8])] = kept.map { (u32($0, 4), $0) }
        let sorted = points.sorted { $0.tick < $1.tick }
        for (n, p) in sorted.enumerated() {
            guard p.tick >= 0 else { throw StudioError("invalid_point", "Points must be at or after bar 1") }
            var e = [UInt8](repeating: 0, count: 16)
            e[0] = 0x50
            let pos = UInt32(p.tick + ProjectTimeline.origin), val = UInt32(min(p.value, 127.999) * 16_777_216)
            for k in 0..<4 { e[4 + k] = UInt8(truncatingIfNeeded: pos >> (8 * UInt32(k))); e[8 + k] = UInt8(truncatingIfNeeded: val >> (8 * UInt32(k))) }
            e[12] = UInt8(parameter)
            e[15] = n == sorted.count - 1 ? 1 : 0
            events.append((Int(pos), e))
        }
        events.sort { $0.tick < $1.tick }
        var payload = events.flatMap(\.bytes)
        payload += [0xF1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x3F, 0, 0, 0, 0, 0, 0, 0, 0]
        try file.replacePayload(recordIndex: s.recordIndex, with: payload)
    }
}

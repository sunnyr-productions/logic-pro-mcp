import Foundation

/// Writes markers on Logic's marker track in a saved project (Logic 13 ProjectData).
///
/// The marker track's events live in the `EvSq` of class 0x16, index 4 (header +6 / +10); every
/// project has one, empty (just the 0xF1 end row) when there are no markers. A marker is a 48-byte
/// event: type 0x12, u32 position at +4 (bar 1 = 38400, 960 ticks per quarter), flags at +15 (1),
/// u32 text id at +16, 0x88 at +23 and +39, u32 length at +28 (1 = runs to the next marker).
/// Its name is the `TxSq` record of class 0x20 with that index. Text ids step by 4 and are shared by
/// every text in the project (marker names, notes), so a new one is the highest id + 4.
/// A plain-text TxSq payload: u32 length at +0 and +20, 0x62 (header size 98) at +16, kind at +24
/// (0x14 plain, 0x13 RTF, 0x11 empty), text style/colour at +26..+34, then UTF-8 text and a NUL.
/// TxSq records sit together after the GenM records, before the undo stack (UStk).
public enum ProjectMarkers {
    public static let sequenceClass = 0x16
    public static let sequenceIndex = 4
    public static let textClass = 0x20
    public static let textHeaderSize = 98
    public static let defaultStyle: [UInt8] = [0x00, 0x01, 0x1B, 0x1B, 0x2F, 0x2F, 0x52, 0x52]

    public struct Placed: Codable, Sendable, Equatable {
        public let tick: Int
        public let name: String
        public let textID: Int
        public let action: String  // added | renamed | kept
        enum CodingKeys: String, CodingKey { case tick, name, action; case textID = "text_id" }
    }

    public enum Mode: String, Sendable { case add, replace }

    struct Event {
        var bytes: [UInt8]
        var tick: Int { ProjectTimeline.u32(bytes, 4) - ProjectTimeline.origin }
        var textID: Int { ProjectTimeline.u32(bytes, 16) }
    }

    static func put32(_ v: Int, _ b: inout [UInt8], _ o: Int) {
        for k in 0..<4 { b[o + k] = UInt8(truncatingIfNeeded: v >> (8 * k)) }
    }

    public static func sequenceRecord(_ file: ProjectDataFile) -> Int? {
        file.records.indices.first { i in
            file.records[i].tag == "EvSq" && file.classAndIndex(i) == (sequenceClass, sequenceIndex)
        }
    }

    /// Text records by id.
    static func texts(_ file: ProjectDataFile) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for (i, r) in file.records.enumerated() where r.tag == "TxSq" {
            let ci = file.classAndIndex(i)
            if ci.cls == textClass { out[ci.index] = i }
        }
        return out
    }

    /// Events of the marker sequence (markers and anything else, in order) up to the end row.
    static func events(_ payload: [UInt8]) -> [Event] {
        var out: [Event] = []
        var i = 0
        while i + 16 <= payload.count {
            let type = payload[i]
            if type == 0xF1 { break }
            let size = type == 0x12 ? 48 : (type == 0x60 ? 32 : 16)
            guard i + size <= payload.count else { break }
            out.append(Event(bytes: Array(payload[i..<i + size])))
            i += size
        }
        return out
    }

    public static func markerEvent(tick: Int, textID: Int) -> [UInt8] {
        var e = [UInt8](repeating: 0, count: 48)
        e[0] = 0x12
        put32(tick + ProjectTimeline.origin, &e, 4)
        e[15] = 0x01
        put32(textID, &e, 16)
        e[23] = 0x88
        put32(1, &e, 28)
        e[39] = 0x88
        return e
    }

    public static func textPayload(_ name: String, style: [UInt8] = defaultStyle) -> [UInt8] {
        let text = Array(name.utf8) + [0]
        var p = [UInt8](repeating: 0, count: textHeaderSize)
        let len = textHeaderSize + text.count
        put32(len, &p, 0)
        put32(textHeaderSize, &p, 16)
        put32(len, &p, 20)
        p[24] = 0x14
        for (k, v) in style.prefix(8).enumerated() { p[26 + k] = v }
        return p + text
    }

    /// Header for a new TxSq: copied from an existing one when there is any, else built from the
    /// marker EvSq's header (same layout: 01 00 class 00 | 00 00 index | 00 00 ff.. 02 00 | 00 00 ver 00).
    static func textHeader(_ file: ProjectDataFile, id: Int, sequence: Int, existing: [Int: Int]) -> [UInt8] {
        var h: [UInt8]
        if let any = existing.values.min() {
            h = file.header(of: any)
        } else {
            h = file.header(of: sequence)
            h.replaceSubrange(0..<4, with: Array("TxSq".utf8.reversed()))
            h[6] = UInt8(textClass); h[7] = 0
            for k in 12..<22 { h[k] = k < 14 ? 0 : 0xFF }
            h[22] = 0x02; h[23] = 0
        }
        h[8] = 0; h[9] = 0
        h[10] = UInt8(id & 0xFF); h[11] = UInt8(id >> 8)
        return h
    }

    /// Where new TxSq records go: after the last one; else after the last GenM; else before UStk; else at the end.
    static func textInsertIndex(_ file: ProjectDataFile) -> Int {
        let tags = file.records.map(\.tag)
        if let i = tags.lastIndex(of: "TxSq") { return i + 1 }
        if let i = tags.lastIndex(of: "GenM") { return i + 1 }
        if let i = tags.firstIndex(of: "UStk") { return i }
        return tags.count
    }

    /// Writes `markers` (tick from bar 1, name). `add` keeps existing markers and renames one already at
    /// the same tick; `replace` removes every existing marker first (their text records are reused).
    @discardableResult
    public static func write(_ file: inout ProjectDataFile, markers: [(tick: Int, name: String)], mode: Mode = .add) throws -> [Placed] {
        guard let seq = sequenceRecord(file) else {
            throw StudioError("no_marker_track", "This project has no marker sequence (EvSq 0x16/4) in its saved file")
        }
        var seen = Set<Int>()
        for m in markers {
            guard m.tick >= 0 else { throw StudioError("invalid_marker", "Markers must be at or after bar 1") }
            guard !m.name.isEmpty, m.name.utf8.count <= 1000 else { throw StudioError("invalid_marker", "Marker names must be 1...1000 bytes") }
            guard seen.insert(m.tick).inserted else { throw StudioError("invalid_marker", "Two markers at tick \(m.tick)") }
        }
        let textRecords = texts(file)
        var all = events(file.payload(of: seq))
        var reusable: [Int] = []
        if mode == .replace {
            reusable = all.filter { $0.bytes[0] == 0x12 }.map(\.textID).filter { $0 > 0 && textRecords[$0] != nil }
            all.removeAll { $0.bytes[0] == 0x12 }
        }
        // Keep the existing style (colour) when the project has a plain or RTF marker text.
        var style = defaultStyle
        for e in all where e.bytes[0] == 0x12 {
            if let r = textRecords[e.textID] {
                let p = file.payload(of: r)
                if p.count >= 34, p[24] == 0x13 || p[24] == 0x14 { style = Array(p[26..<34]); break }
            }
        }
        var nextID = max(4, (textRecords.keys.max() ?? 0) + 4)
        var payloads: [Int: [UInt8]] = [:]
        var newTexts: [[UInt8]] = []
        var placed: [Placed] = []
        for m in markers.sorted(by: { $0.tick < $1.tick }) {
            let text = textPayload(m.name, style: style)
            if let k = all.firstIndex(where: { $0.bytes[0] == 0x12 && $0.tick == m.tick }) {
                let id = all[k].textID
                if let r = textRecords[id], id > 0 {
                    payloads[r] = text
                    placed.append(Placed(tick: m.tick, name: m.name, textID: id, action: "renamed"))
                } else {
                    let nid = nextID; nextID += 4
                    newTexts.append(ProjectDataFile.makeRecord(header: textHeader(file, id: nid, sequence: seq, existing: textRecords), payload: text))
                    put32(nid, &all[k].bytes, 16)
                    placed.append(Placed(tick: m.tick, name: m.name, textID: nid, action: "renamed"))
                }
                continue
            }
            let id: Int
            if !reusable.isEmpty {
                id = reusable.removeFirst()
                payloads[textRecords[id]!] = text
            } else {
                id = nextID; nextID += 4
                newTexts.append(ProjectDataFile.makeRecord(header: textHeader(file, id: id, sequence: seq, existing: textRecords), payload: text))
            }
            all.append(Event(bytes: markerEvent(tick: m.tick, textID: id)))
            placed.append(Placed(tick: m.tick, name: m.name, textID: id, action: "added"))
        }
        // Stable sort by position: Logic keeps sequences in time order.
        let ordered = all.enumerated().sorted { ($0.element.tick, $0.offset) < ($1.element.tick, $1.offset) }.map(\.element)
        var seqPayload = ordered.flatMap(\.bytes)
        seqPayload += [0xF1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x3F, 0, 0, 0, 0, 0, 0, 0, 0]
        payloads[seq] = seqPayload
        try file.edit(payloads: payloads, insertBefore: newTexts.isEmpty ? [:] : [textInsertIndex(file): newTexts])
        return placed
    }

    /// Removes markers at the given ticks (all markers when `ticks` is nil). Their text records stay.
    @discardableResult
    public static func delete(_ file: inout ProjectDataFile, ticks: Set<Int>?) throws -> Int {
        guard let seq = sequenceRecord(file) else { throw StudioError("no_marker_track", "This project has no marker sequence") }
        var all = events(file.payload(of: seq))
        let before = all.count
        all.removeAll { $0.bytes[0] == 0x12 && (ticks?.contains($0.tick) ?? true) }
        let removed = before - all.count
        guard removed > 0 else { return 0 }
        try file.edit(payloads: [seq: all.flatMap(\.bytes) + [0xF1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x3F, 0, 0, 0, 0, 0, 0, 0, 0]])
        return removed
    }
}

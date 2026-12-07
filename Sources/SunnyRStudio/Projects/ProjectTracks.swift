import Foundation

/// The Tracks-area track list of a saved project, with track-stack nesting (Logic 13 ProjectData).
///
/// The arrange sequence is the `MSeq` of class 0x17, index 4 (named after the project). Right after it
/// come its `Trak` records, one per track row, in display order (header +18 = row number), ended by a
/// `Trak` with row 0x7FFFFFFF and no payload. A row's 58-byte payload holds: u16 type at +0 (1 track,
/// 3 output/master), u16 Envi index at +8 (the channel strip, object id `0000LLHH`), u16 nesting level at
/// +14 (0 top level, 1 inside a stack, 2 inside a stack inside a stack). A stack's main track is the row
/// right before its first deeper row; its subtracks are the following rows one level deeper.
/// Byte +40 has bit 0x40 set on stack main tracks (summing and Drum Machine Designer stacks alike).
public enum ProjectTracks {
    public struct Row: Codable, Sendable, Equatable {
        public let row: Int
        public let name: String
        public let objectID: String
        public let level: Int
        public let parent: String?
        public let isStack: Bool
        enum CodingKeys: String, CodingKey { case row, name, level, parent; case objectID = "object_id"; case isStack = "is_stack" }
    }

    public struct Stack: Codable, Sendable, Equatable {
        public let name: String
        public let objectID: String
        public let row: Int
        public let level: Int
        public let subtracks: [String]
        enum CodingKeys: String, CodingKey { case name, row, level, subtracks; case objectID = "object_id" }
    }

    static func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }

    /// Index of the arrange MSeq.
    static func arrangeSequence(_ file: ProjectDataFile) -> Int? {
        file.records.indices.first { file.records[$0].tag == "MSeq" && file.classAndIndex($0) == (0x17, 4) }
    }

    public static func read(_ file: ProjectDataFile) -> [Row] {
        guard let seq = arrangeSequence(file) else { return [] }
        let b = [UInt8](file.data)
        var names: [String: String] = [:]
        for s in file.strips { names[s.objectID] = s.name }
        var raw: [(row: Int, oid: String, level: Int, stackFlag: Bool)] = []
        var i = seq + 1
        while i < file.records.count, file.records[i].tag == "Trak" {
            let r = file.records[i]
            defer { i += 1 }
            guard r.payloadLength >= 42 else { break }  // the end marker has no payload
            let po = r.payloadOffset
            let env = u16(b, po + 8)
            raw.append((u16(b, r.offset + 18), String(format: "0000%02x%02x", env & 0xFF, env >> 8),
                        u16(b, po + 14), b[po + 40] & 0x40 != 0))
        }
        raw.sort { $0.row < $1.row }
        var out: [Row] = []
        var path: [String] = []  // stack names by level
        for (k, t) in raw.enumerated() {
            let name = names[t.oid] ?? "(strip \(t.oid))"
            let opensStack = k + 1 < raw.count && raw[k + 1].level > t.level
            path = Array(path.prefix(t.level))
            let parent = t.level > 0 && path.count == t.level ? path[t.level - 1] : nil
            out.append(Row(row: t.row, name: name, objectID: t.oid, level: t.level, parent: parent, isStack: opensStack || t.stackFlag))
            if path.count == t.level { path.append(name) }
        }
        return out
    }

    public static func stacks(_ rows: [Row]) -> [Stack] {
        rows.filter(\.isStack).map { s in
            Stack(name: s.name, objectID: s.objectID, row: s.row, level: s.level,
                  subtracks: rows.filter { $0.parent == s.name && $0.level == s.level + 1 && $0.row > s.row }.map(\.name))
        }
    }
}

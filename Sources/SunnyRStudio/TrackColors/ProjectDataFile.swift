import Foundation

/// Read-only walker + single-byte patcher for Logic's binary `ProjectData`
/// (`<project>.logicx/Alternatives/NNN/ProjectData`).
///
/// Format (reverse-engineered, Logic 13.0): header chunks, then a flat stream of records.
/// Record = 36-byte header (byte-reversed ASCII 4CC tag at +0, object id at +8, u64 LE payload
/// length at +28) + payload. Channel strips are `Envi` records: name length at payload +158,
/// UTF-8 name at +160, color flag at +154, track color id (TrackColorPalette) at +155.
public struct ProjectDataFile {
    public struct Record: Sendable {
        public let offset: Int
        public let tag: String
        public let objectID: String
        public let payloadOffset: Int
        public let payloadLength: Int
    }

    public struct Strip: Codable, Sendable, Equatable {
        public let objectID: String
        public let name: String
        public let colorID: Int
        public let colorFlag: Int
        public let kind: Int
        /// File offset of the color byte.
        public let colorOffset: Int
        /// Plug-in container (AuCU header +14) this strip owns, if any. Stored as container+1 in
        /// a u16 right after the name, at the next even offset. Inferred from templates where
        /// every strip's chain matched its name (e.g. "|| ms EQ" → Pro-Q 3, Click → Klopfgeist).
        public let pluginContainer: Int?

        enum CodingKeys: String, CodingKey {
            case name, kind
            case pluginContainer = "plugin_container"
            case objectID = "object_id", colorID = "color_id", colorFlag = "color_flag", colorOffset = "color_offset"
        }
    }

    static let headerSize = 36
    static let colorOffset = 155
    static let flagOffset = 154
    static let nameLengthOffset = 158
    static let nameOffset = 160

    public private(set) var data: Data
    public private(set) var records: [Record]

    public init(data: Data) throws {
        self.data = data
        self.records = try Self.walk(data)
    }

    /// For files that are a bare record stream with no ProjectData header (e.g. `.cst`
    /// channel strip settings, `#Root.cst` inside `.patch` bundles).
    public init(recordStream data: Data) throws {
        self.data = data
        self.records = try Self.walkRecords([UInt8](data), from: 0)
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    static func isTag(_ b: [UInt8], _ o: Int, range: ClosedRange<UInt8>) -> Bool {
        o + 4 <= b.count && (o..<o + 4).allSatisfy { range.contains(b[$0]) }
    }

    static func u64(_ b: [UInt8], _ o: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) }
    }

    static func walk(_ data: Data) throws -> [Record] {
        let b = [UInt8](data)
        let n = b.count
        guard n > 0x3C + headerSize, b[0] == 0x23, b[1] == 0x47, b[2] == 0xC0, b[3] == 0xAB else {
            throw StudioError("not_project_data", "Not a Logic ProjectData file")
        }
        // Find the first offset where a consistent walk of 20 records begins.
        var start: Int?
        var o = 0x3C + headerSize
        search: while o + headerSize <= n {
            defer { o += 1 }
            guard isTag(b, o, range: 65...122) else { continue }
            var p = o
            for _ in 0..<20 {
                guard p + headerSize <= n else { continue search }
                let len = u64(b, p + 28)
                guard len <= UInt64(n) else { continue search }
                p += headerSize + Int(len)
                if p == n { break }
                guard isTag(b, p, range: 32...126) else { continue search }
            }
            start = o
            break
        }
        guard let start else { throw StudioError("not_project_data", "Could not find the record stream") }
        return try walkRecords(b, from: start)
    }

    static func walkRecords(_ b: [UInt8], from start: Int) throws -> [Record] {
        let n = b.count
        guard n >= headerSize, isTag(b, start, range: 32...126) else { throw StudioError("not_project_data", "No records found") }
        var p = start
        var out: [Record] = []
        while p + headerSize <= n {
            let len = u64(b, p + 28)
            guard len <= UInt64(n - p - headerSize) else {
                throw StudioError("corrupt_project_data", "Record at \(p) overruns the file")
            }
            let tag = String(decoding: b[p..<p + 4].reversed(), as: UTF8.self)
            let oid = b[p + 8..<p + 12].map { String(format: "%02x", $0) }.joined()
            out.append(Record(offset: p, tag: tag, objectID: oid, payloadOffset: p + headerSize, payloadLength: Int(len)))
            p += headerSize + Int(len)
        }
        guard p == n else { throw StudioError("corrupt_project_data", "Trailing \(n - p) bytes after the last record") }
        return out
    }

    /// Named channel strips (`Envi` records with a name), in file order.
    public var strips: [Strip] {
        let b = [UInt8](data)
        return records.compactMap { r in
            guard r.tag == "Envi", r.payloadLength > Self.nameOffset else { return nil }
            let po = r.payloadOffset
            let len = Int(b[po + Self.nameLengthOffset])
            guard len > 0, Self.nameOffset + len <= r.payloadLength else { return nil }
            let name = String(decoding: b[po + Self.nameOffset..<po + Self.nameOffset + len], as: UTF8.self)
            var container: Int?
            let co = (Self.nameOffset + len + 1) & ~1
            if co + 2 <= r.payloadLength {
                let v = Int(b[po + co]) | Int(b[po + co + 1]) << 8
                if v > 0 && v < 0xFF00 { container = v - 1 }
            }
            return Strip(
                objectID: r.objectID, name: name,
                colorID: Int(b[po + Self.colorOffset]), colorFlag: Int(b[po + Self.flagOffset]),
                kind: Int(b[po + 45]), colorOffset: po + Self.colorOffset, pluginContainer: container
            )
        }
    }

    /// Replaces one record's payload (resizing it), fixes its length field and the file-level length
    /// at offset 16 (file size − 24), then re-walks the result as a check.
    public mutating func replacePayload(recordIndex: Int, with payload: [UInt8]) throws {
        let r = records[recordIndex]
        var header = [UInt8](data[data.startIndex + r.offset..<data.startIndex + r.payloadOffset])
        let len = UInt64(payload.count)
        for k in 0..<8 { header[28 + k] = UInt8(truncatingIfNeeded: len >> (8 * UInt64(k))) }
        var b = [UInt8](data)
        b.replaceSubrange(r.offset..<r.payloadOffset + r.payloadLength, with: header + payload)
        let isProjectData = b.count > 24 && b[0] == 0x23 && b[1] == 0x47 && b[2] == 0xC0 && b[3] == 0xAB
        if isProjectData {
            let total = UInt64(b.count - 24)
            for k in 0..<8 { b[16 + k] = UInt8(truncatingIfNeeded: total >> (8 * UInt64(k))) }
        }
        let check = isProjectData ? try ProjectDataFile(data: Data(b)) : try ProjectDataFile(recordStream: Data(b))
        guard check.records.count == records.count else { throw StudioError("internal", "Record count changed after rewrite") }
        self = check
    }

    /// Sets the color byte of each strip. Length-preserving; re-walks the result as a check.
    public mutating func setColor(_ id: Int, objectIDs: Set<String>) throws {
        guard TrackColorPalette.idRange.contains(id) else { throw StudioError("invalid_color", "Color id must be 1...120") }
        let targets = strips.filter { objectIDs.contains($0.objectID) }
        guard targets.count == objectIDs.count else { throw StudioError("strip_not_found", "Some strips are not in this file") }
        for s in targets { data[data.startIndex + s.colorOffset] = UInt8(id) }
        let check = try ProjectDataFile(data: data)
        guard check.records.count == records.count else { throw StudioError("internal", "Record count changed after patch") }
    }
}

/// Finds the ProjectData inside a `.logicx` package (or accepts a direct ProjectData path).
public enum LogicProjectLocator {
    public struct Located: Sendable {
        public let project: URL
        public let projectData: URL
        public let alternative: String
        public var projectName: String { project.deletingPathExtension().lastPathComponent }
    }

    public static func locate(_ path: String, alternative: Int? = nil) throws -> Located {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let fm = FileManager.default
        if url.lastPathComponent == "ProjectData" {
            guard fm.fileExists(atPath: url.path) else { throw StudioError("project_not_found", "No file at \(url.path)") }
            let alt = url.deletingLastPathComponent()
            return Located(project: alt.deletingLastPathComponent().deletingLastPathComponent(), projectData: url, alternative: alt.lastPathComponent)
        }
        guard url.pathExtension == "logicx" else {
            throw StudioError("invalid_params", "'project' must be a .logicx package or a ProjectData file")
        }
        let alts = url.appendingPathComponent("Alternatives")
        let names = ((try? fm.contentsOfDirectory(atPath: alts.path)) ?? []).filter {
            fm.fileExists(atPath: alts.appendingPathComponent($0).appendingPathComponent("ProjectData").path)
        }.sorted()
        guard !names.isEmpty else { throw StudioError("project_not_found", "No alternatives with ProjectData in \(url.path)") }
        let chosen: String
        if let alternative {
            let want = String(format: "%03d", alternative)
            guard names.contains(want) else {
                throw StudioError("alternative_not_found", "Alternative \(want) not found; have \(names.joined(separator: ", "))")
            }
            chosen = want
        } else {
            // The most recently saved alternative is the one Logic opens by default.
            func mtime(_ n: String) -> Date {
                let p = alts.appendingPathComponent(n).appendingPathComponent("ProjectData").path
                return ((try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date) ?? .distantPast
            }
            chosen = names.max { mtime($0) < mtime($1) }!
        }
        return Located(project: url, projectData: alts.appendingPathComponent(chosen).appendingPathComponent("ProjectData"), alternative: chosen)
    }
}

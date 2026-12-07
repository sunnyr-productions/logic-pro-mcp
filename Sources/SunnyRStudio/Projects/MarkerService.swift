import Foundation
import MCP

/// Shared guard for offline ProjectData writes: the project must not be open in Logic, and
/// ProjectData is copied into the backup folder first (restore with logic_track_colors restore_backup).
public struct ProjectWriteGuard: Sendable {
    let backupDirectory: URL
    let logicWindowTitles: @Sendable () -> [String]?

    public init(backupDirectory: URL = TrackColorService.defaultBackupDirectory,
                logicWindowTitles: @escaping @Sendable () -> [String]? = { TrackColorLive.windowTitles() }) {
        self.backupDirectory = backupDirectory
        self.logicWindowTitles = logicWindowTitles
    }

    public func ensureClosed(_ loc: LogicProjectLocator.Located) throws {
        guard let titles = logicWindowTitles() else {
            throw StudioError("cannot_check_open", "Can't tell whether the project is open; quit Logic or grant Accessibility")
        }
        if titles.contains(where: { $0.contains(loc.projectName + ".logicx") || $0 == loc.projectName || $0.hasPrefix(loc.projectName + " - ") }) {
            throw StudioError("project_open", "Close '\(loc.projectName)' in Logic first (it would overwrite this on its next save)")
        }
    }

    /// Checks the project is closed, backs up its ProjectData, and writes `file` over it.
    public func write(_ file: ProjectDataFile, to loc: LogicProjectLocator.Located) throws -> String {
        try ensureClosed(loc)
        let fm = FileManager.default
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let id = "\(f.string(from: Date()))_\(loc.projectName.replacingOccurrences(of: "/", with: "_"))_\(loc.alternative)"
        let dir = backupDirectory.appendingPathComponent(id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: loc.projectData, to: dir.appendingPathComponent("ProjectData"))
        try Data(loc.projectData.path.utf8).write(to: dir.appendingPathComponent("source.txt"))
        try file.data.write(to: loc.projectData, options: .atomic)
        return id
    }
}

/// Command layer for the `logic_markers` tool: write named markers into saved projects.
public actor MarkerService {
    public static let commands = ["read", "write", "every", "delete", "clear"]
    let guardian: ProjectWriteGuard

    public init(guardian: ProjectWriteGuard = ProjectWriteGuard()) {
        self.guardian = guardian
    }

    public func handle(_ command: String, _ p: [String: Value]) async -> (Value, Bool) {
        do {
            return (try dispatch(command, p), false)
        } catch let e as StudioError {
            return (.object(["status": "error", "code": .string(e.code), "message": .string(e.message)]), true)
        } catch {
            return (.object(["status": "error", "code": "internal", "message": .string("\(error)")]), true)
        }
    }

    static func beatsPerBar(_ loc: LogicProjectLocator.Located) -> Double {
        let m = ProjectInspector.metadata(loc)
        let num = m["SongSignatureNumerator"] as? Int ?? 4, den = m["SongSignatureDenominator"] as? Int ?? 4
        return Double(num) * 4 / Double(den)
    }

    static func number(_ v: Value?) -> Double? { v?.doubleValue ?? v?.intValue.map(Double.init) }

    /// "Bar {bar}" style names: {bar} is the bar number, {n} the 1-based marker number.
    static func name(_ pattern: String, bar: Double, n: Int) -> String {
        pattern.replacingOccurrences(of: "{bar}", with: String(format: "%g", bar))
            .replacingOccurrences(of: "{n}", with: String(n))
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        guard let path = p["project"]?.stringValue, !path.isEmpty else { throw StudioError("invalid_params", "Give 'project': .logicx path") }
        let loc = try LogicProjectLocator.locate(path, alternative: p["alternative"]?.intValue)
        var file = try ProjectDataFile(contentsOf: loc.projectData)
        let bpb = Self.beatsPerBar(loc)
        let ticksPerBar = 960 * bpb
        func tick(_ bar: Double) -> Int { Int(((bar - 1) * ticksPerBar).rounded()) }
        func markersOnTrack(_ f: ProjectDataFile) -> [ProjectTimeline.Marker] {
            // The marker track's own set: read only that sequence.
            guard let seq = ProjectMarkers.sequenceRecord(f) else { return [] }
            let ticks = Set(ProjectMarkers.events(f.payload(of: seq)).filter { $0.bytes[0] == 0x12 }.map(\.tick))
            let all = ProjectTimeline.read(f, beatsPerBar: bpb).markers
            var seen = Set<Int>()
            return all.filter { ticks.contains($0.tick) && seen.insert($0.tick).inserted }
        }
        let dryRun = p["dry_run"]?.boolValue == true

        switch command {
        case "read":
            return .object(["project": .string(loc.project.path), "markers": try Value(markersOnTrack(file))])

        case "write", "every":
            var wanted: [(tick: Int, name: String)] = []
            if command == "write" {
                guard let arr = p["markers"]?.arrayValue, !arr.isEmpty else {
                    throw StudioError("invalid_params", "Give 'markers': [{ bar, name }]")
                }
                for v in arr {
                    guard let o = v.objectValue, let bar = Self.number(o["bar"]), bar >= 1 else {
                        throw StudioError("invalid_params", "Each marker needs bar >= 1")
                    }
                    guard let n = o["name"]?.stringValue, !n.isEmpty else { throw StudioError("invalid_params", "Each marker needs a name") }
                    wanted.append((tick(bar), n))
                }
            } else {
                let from = Self.number(p["from"]) ?? 1
                guard let to = Self.number(p["to"]), to >= from, from >= 1 else {
                    throw StudioError("invalid_params", "Give 'to' (last bar, >= from); 'from' defaults to 1")
                }
                let step = Self.number(p["step"]) ?? 4
                guard step > 0, (to - from) / step < 1000 else { throw StudioError("invalid_params", "'step' must be > 0 and give at most 1000 markers") }
                let pattern = p["name"]?.stringValue ?? "Bar {bar}"
                var bar = from, n = 1
                while bar <= to + 1e-9 {
                    wanted.append((tick(bar), Self.name(pattern, bar: bar, n: n)))
                    bar += step; n += 1
                }
            }
            let mode = ProjectMarkers.Mode(rawValue: p["mode"]?.stringValue ?? "add")
            guard let mode else { throw StudioError("invalid_params", "'mode' is add or replace") }
            let placed = try ProjectMarkers.write(&file, markers: wanted, mode: mode)
            let after = markersOnTrack(file)
            if dryRun {
                return .object(["status": "dry_run", "placed": try Value(placed), "markers_after": try Value(after)])
            }
            let backup = try guardian.write(file, to: loc)
            return .object([
                "status": "ok", "project": .string(loc.project.path), "backup_id": .string(backup),
                "placed": try Value(placed), "markers_after": try Value(after),
                "note": "Bars use the project's main time signature (\(String(format: "%g", bpb)) beats). Names are plain text. Undo with logic_track_colors restore_backup.",
            ])

        case "delete", "clear":
            var ticks: Set<Int>?
            if command == "delete" {
                guard let bars = p["bars"]?.arrayValue?.compactMap({ Self.number($0) }), !bars.isEmpty else {
                    throw StudioError("invalid_params", "Give 'bars': [Number]")
                }
                ticks = Set(bars.map(tick))
            }
            let removed = try ProjectMarkers.delete(&file, ticks: ticks)
            if dryRun || removed == 0 {
                return .object(["status": dryRun ? "dry_run" : "ok", "removed": .int(removed), "markers_after": try Value(markersOnTrack(file))])
            }
            let backup = try guardian.write(file, to: loc)
            return .object(["status": "ok", "removed": .int(removed), "backup_id": .string(backup), "markers_after": try Value(markersOnTrack(file))])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

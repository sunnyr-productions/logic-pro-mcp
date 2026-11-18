import Foundation
import MCP

/// Command layer for the `logic_automation` tool: read and write track automation in saved projects.
public actor AutomationService {
    public static let commands = ["read", "write_volume", "write_raw", "clear"]
    let logicWindowTitles: @Sendable () -> [String]?
    let backupDirectory: URL

    public init(backupDirectory: URL = TrackColorService.defaultBackupDirectory,
                logicWindowTitles: @escaping @Sendable () -> [String]? = { TrackColorLive.windowTitles() }) {
        self.backupDirectory = backupDirectory
        self.logicWindowTitles = logicWindowTitles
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

    func beatsPerBar(_ loc: LogicProjectLocator.Located) -> Double {
        let m = ProjectInspector.metadata(loc)
        let num = m["SongSignatureNumerator"] as? Int ?? 4, den = m["SongSignatureDenominator"] as? Int ?? 4
        return Double(num) * 4 / Double(den)
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        guard let path = p["project"]?.stringValue else { throw StudioError("invalid_params", "Give 'project': .logicx path") }
        let loc = try LogicProjectLocator.locate(path, alternative: p["alternative"]?.intValue)
        var file = try ProjectDataFile(contentsOf: loc.projectData)
        let bpb = beatsPerBar(loc)
        switch command {
        case "read":
            var lanes = ProjectAutomation.read(file, beatsPerBar: bpb)
            if let s = p["strip"]?.stringValue?.lowercased() { lanes = lanes.filter { $0.strip.lowercased() == s || $0.objectID == s } }
            return .object([
                "project": .string(loc.project.path), "lanes": try Value(lanes),
                "note": "parameter 7 = volume (db given). Other parameter numbers are pan/sends/plug-in parameters (not yet named). Reflects the last save.",
            ])

        case "write_volume", "write_raw", "clear":
            let strip = try TrackColorService.resolveStrips(["strips": .array([p["strip"] ?? .null])], in: file.strips)[0]
            let param = command == "write_volume" ? ProjectAutomation.volumeParameter : (p["parameter"]?.intValue ?? ProjectAutomation.volumeParameter)
            var pts: [(tick: Int, value: Double)] = []
            if command != "clear" {
                guard let arr = p["points"]?.arrayValue, !arr.isEmpty else { throw StudioError("invalid_params", "Give 'points': [{bar, db}] (or {bar, value} for write_raw)") }
                for v in arr {
                    guard let o = v.objectValue, let bar = o["bar"]?.doubleValue ?? o["bar"]?.intValue.map(Double.init), bar >= 1 else {
                        throw StudioError("invalid_params", "Each point needs bar >= 1")
                    }
                    let tick = Int(((bar - 1) * 960 * bpb).rounded())
                    if command == "write_volume" {
                        guard let db = o["db"]?.doubleValue ?? o["db"]?.intValue.map(Double.init), db <= 6 else {
                            throw StudioError("invalid_params", "Each point needs db (max +6)")
                        }
                        pts.append((tick, ProjectAutomation.dbToValue(db)))
                    } else {
                        guard let val = o["value"]?.doubleValue ?? o["value"]?.intValue.map(Double.init), (0...127.999).contains(val) else {
                            throw StudioError("invalid_params", "Each point needs value 0...127")
                        }
                        pts.append((tick, val))
                    }
                }
            }
            try ProjectAutomation.write(&file, objectID: strip.objectID, parameter: param, points: pts)
            let after = ProjectAutomation.read(file, beatsPerBar: bpb).first { $0.objectID == strip.objectID && $0.parameter == param }
            if p["dry_run"]?.boolValue == true {
                return .object(["status": "dry_run", "strip": .string(strip.name), "parameter": .int(param), "points": try Value(after?.points ?? [])])
            }
            guard let titles = logicWindowTitles() else { throw StudioError("cannot_check_open", "Can't tell whether the project is open; quit Logic or grant Accessibility") }
            if titles.contains(where: { $0.contains(loc.projectName + ".logicx") }) {
                throw StudioError("project_open", "Close '\(loc.projectName)' in Logic first (it would overwrite this on its next save)")
            }
            let backup = try backUp(loc)
            try file.data.write(to: loc.projectData, options: .atomic)
            return .object(["status": "ok", "strip": .string(strip.name), "parameter": .int(param), "backup_id": .string(backup),
                            "points": try Value(after?.points ?? []), "note": "Open the project in Logic; ramps between points are drawn by Logic. Undo with logic_track_colors restore_backup."])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }

    private func backUp(_ loc: LogicProjectLocator.Located) throws -> String {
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
        return id
    }
}

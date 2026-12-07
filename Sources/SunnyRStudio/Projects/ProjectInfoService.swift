import Foundation
import MCP

/// Command layer for the `logic_project_info` tool (read-only).
public actor ProjectInfoService {
    public static let commands = ["summary", "plugins", "timeline", "tracks", "find_projects", "hygiene", "trash_unreferenced_audio"]
    let makeNames: @Sendable () -> PluginNameTable
    let logicWindowTitles: @Sendable () -> [String]?
    private var names: PluginNameTable?

    public init(names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() },
                logicWindowTitles: @escaping @Sendable () -> [String]? = { TrackColorLive.windowTitles() }) {
        self.makeNames = names
        self.logicWindowTitles = logicWindowTitles
    }

    public func handle(_ command: String, _ p: [String: Value]) -> (Value, Bool) {
        do {
            return (try dispatch(command, p), false)
        } catch let e as StudioError {
            return (.object(["status": "error", "code": .string(e.code), "message": .string(e.message)]), true)
        } catch {
            return (.object(["status": "error", "code": "internal", "message": .string("\(error)")]), true)
        }
    }

    private var table: PluginNameTable {
        if let names { return names }
        let n = makeNames()
        names = n
        return n
    }

    static func value(_ any: Any) -> Value {
        switch any {
        case let b as Bool where type(of: any) == Bool.self || String(describing: type(of: any)) == "__NSCFBoolean": return .bool(b)
        case let i as Int: return .int(i)
        case let d as Double: return .double(d)
        case let s as String: return .string(s)
        case let a as [Any]: return .array(a.map(value))
        case let d as [String: Any]: return .object(d.mapValues(value))
        default: return .string("\(any)")
        }
    }

    private func locate(_ p: [String: Value]) throws -> LogicProjectLocator.Located {
        guard let path = p["project"]?.stringValue, !path.isEmpty else {
            throw StudioError("invalid_params", "Give 'project': path to a .logicx package")
        }
        return try LogicProjectLocator.locate(path, alternative: p["alternative"]?.intValue)
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        switch command {
        case "summary":
            let loc = try locate(p)
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            let plugins = ProjectInspector.plugins(in: file, names: table)
            let system: Set<String> = ["No Output", "MIDI Click", "(Folder)", "Sequencer Input", "Physical Input",
                                       "Input View", "Input Notes", "Preview", "Click", "Master", "Stereo Out", "Output"]
            let containersWithPlugins = Set(plugins.map(\.container))
            let strips = file.strips.filter { s in
                !system.contains(s.name) || s.pluginContainer.map(containersWithPlugins.contains) == true
            }
            let saved = ProjectInspector.metadata(loc)["LastSavedFrom"] as? String ?? ""
            let byContainer = Dictionary(grouping: plugins, by: \.container)
            let stripValues: [Value] = strips.map { s in
                let color = TrackColorPalette.entry(s.colorID)?.name ?? "id \(s.colorID)"
                let chain = s.pluginContainer.flatMap { byContainer[$0] }?.sorted { $0.slot < $1.slot }.map { Value.string($0.name) } ?? []
                return .object(["name": .string(s.name), "object_id": .string(s.objectID), "color": .string(color), "plugins": .array(chain)])
            }
            let missing: [String] = Array(Set(plugins.filter { $0.installed == false }.map { "\($0.name) (\($0.component ?? "?"))" })).sorted()
            var note = "Reflects the last save. track_strips = named channel strips (tracks, auxes, buses). Each strip lists its plug-in chain in slot order."
            if !saved.contains("Logic Pro 13") {
                note += " Colors were decoded for Logic 13 projects; this one was saved by \(saved.isEmpty ? "an unknown version" : saved), so colors may be off."
            }
            let tl = ProjectTimeline.read(file)
            let out: [String: Value] = [
                "tempo_changes": .int(tl.tempo.count),
                "markers": .array(tl.markers.filter { $0.set == 0 }.map { .string("\($0.bar.map { String(format: "%g", $0) } ?? "?"): \($0.name)") }),
                "project": .string(loc.project.path),
                "alternative": .string(loc.alternative),
                "metadata": Self.value(ProjectInspector.metadata(loc)),
                "track_strips": .array(stripValues),
                "plugin_count": .int(plugins.count),
                "missing_plugins": .array(missing.map { Value.string($0) }),
                "note": .string(note),
            ]
            return .object(out)

        case "plugins":
            let loc = try locate(p)
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            var plugins = ProjectInspector.plugins(in: file, names: table)
            if p["missing_only"]?.boolValue == true { plugins = plugins.filter { $0.installed == false } }
            var owner: [Int: String] = [:]
            for s in file.strips { if let c = s.pluginContainer, owner[c] == nil { owner[c] = s.name } }
            let usage = Dictionary(grouping: plugins, by: { $0.name }).mapValues(\.count)
            return .object([
                "project": .string(loc.project.path),
                "plugins": .array(try plugins.map { pl in
                    var v = try Value(pl).objectValue ?? [:]
                    v["track"] = owner[pl.container].map(Value.string) ?? .null
                    return .object(v)
                }),
                "usage": .object(usage.mapValues { .int($0) }),
            ])

        case "find_projects":
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            let roots = p["folders"]?.arrayValue?.compactMap(\.stringValue).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                ?? ["Music/Logic", "Music", "Documents", "Desktop"].map { home.appendingPathComponent($0) }
            let q = p["query"]?.stringValue?.lowercased()
            let limit = min(max(1, p["limit"]?.intValue ?? 50), 500)
            var seen = Set<String>()
            var found: [(URL, Date)] = []
            for root in roots {
                guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
                for case let url as URL in e {
                    if e.level > 5 { e.skipDescendants(); continue }
                    guard url.pathExtension == "logicx" else { continue }
                    e.skipDescendants()
                    if url.path.contains("/Project Templates/") && p["include_templates"]?.boolValue != true { continue }
                    if let q, !url.lastPathComponent.lowercased().contains(q) { continue }
                    guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
                    let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    found.append((url, d))
                }
            }
            found.sort { $0.1 > $1.1 }
            let iso = ISO8601DateFormatter()
            let rows: [Value] = found.prefix(limit).map { url, date in
                var row: [String: Value] = ["name": .string(url.deletingPathExtension().lastPathComponent), "path": .string(url.path), "modified": .string(iso.string(from: date))]
                if let loc = try? LogicProjectLocator.locate(url.path) {
                    let m = ProjectInspector.metadata(loc)
                    for k in ["BeatsPerMinute", "SongKey", "SongGenderKey", "NumberOfTracks", "SampleRate", "LastSavedFrom"] {
                        if let v = m[k] { row[k] = Self.value(v) }
                    }
                }
                return .object(row)
            }
            return .object(["total": .int(found.count), "projects": .array(rows)])

        case "timeline":
            let loc = try locate(p)
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            let meta = ProjectInspector.metadata(loc)
            let num = meta["SongSignatureNumerator"] as? Int ?? 4, den = meta["SongSignatureDenominator"] as? Int ?? 4
            let t = ProjectTimeline.read(file, beatsPerBar: Double(num) * 4 / Double(den))
            return .object([
                "project": .string(loc.project.path),
                "time_signature": .string("\(num)/\(den)"),
                "tempo": try Value(t.tempo),
                "markers": try Value(t.markers),
                "note": "Ticks are 960 per quarter from bar 1. Bars assume the project's main time signature throughout; markers with set > 0 belong to other marker sets. \"##\" in a name is Logic's auto-number.",
            ])

        case "tracks":
            let loc = try locate(p)
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            let rows = ProjectTracks.read(file)
            var stacks = ProjectTracks.stacks(rows)
            if let q = p["stack"]?.stringValue?.lowercased() { stacks = stacks.filter { $0.name.lowercased() == q } }
            return .object([
                "project": .string(loc.project.path),
                "tracks": try Value(rows),
                "stacks": try Value(stacks),
                "note": "Tracks-area rows in order with stack nesting (level 0 = top). A stack's subtracks are the rows one level deeper right after it. Reflects the last save.",
            ])

        case "hygiene":
            let loc = try locate(p)
            let r = ProjectHygiene.analyze(loc.project)
            func mb(_ b: Int) -> Value { .double((Double(b) / 1_048_576 * 10).rounded() / 10) }
            let unrefBytes = r.unreferenced.reduce(0) { $0 + $1.bytes }
            return .object([
                "project": .string(loc.project.path),
                "size_mb": mb(r.totalBytes), "media_mb": mb(r.mediaBytes),
                "project_backups_mb": mb(r.backupBytes), "undo_data_mb": mb(r.undoBytes),
                "alternatives": Self.value(r.alternatives),
                "referenced_audio_files": .int(r.referenced.count),
                "unreferenced_audio": .array(r.unreferenced.map { .object(["path": .string($0.path), "mb": mb($0.bytes)]) }),
                "unreferenced_audio_mb": mb(unrefBytes),
                "missing_audio": .array(r.missing.map(Value.string)),
                "logic_marked_unused": .array(r.logicUnused.map(Value.string)),
                "note": "unreferenced = audio inside the package that no alternative's saved file list mentions. Logic's list is written at save time, so save first for an accurate answer.",
            ])

        case "trash_unreferenced_audio":
            let loc = try locate(p)
            guard let titles = logicWindowTitles() else {
                throw StudioError("cannot_check_open", "Can't tell whether the project is open (no Accessibility permission); quit Logic and retry")
            }
            if titles.contains(where: { $0.contains(loc.projectName + ".logicx") }) {
                throw StudioError("project_open", "Close '\(loc.projectName)' in Logic first")
            }
            let r = ProjectHygiene.analyze(loc.project)
            let urls = r.unreferenced.map { loc.project.appendingPathComponent($0.path).standardizedFileURL }
            if p["dry_run"]?.boolValue == true || p["confirm"]?.boolValue != true {
                if p["dry_run"]?.boolValue != true {
                    throw StudioError("confirmation_required", "This moves \(urls.count) audio file(s) to the Trash; pass dry_run: true to list them or confirm: true")
                }
                return .object(["status": "dry_run", "would_trash": .array(urls.map { .string($0.path) })])
            }
            var done: [Value] = []
            for u in urls {
                var res: NSURL?
                try FileManager.default.trashItem(at: u, resultingItemURL: &res)
                done.append(.string(u.lastPathComponent))
            }
            return .object(["status": "ok", "trashed": .array(done), "note": "Recoverable from the Finder Trash."])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

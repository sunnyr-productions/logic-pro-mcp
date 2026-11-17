import Foundation
import MCP

/// Command layer for the `logic_project_info` tool (read-only).
public actor ProjectInfoService {
    public static let commands = ["summary", "plugins", "find_projects"]
    let makeNames: @Sendable () -> PluginNameTable
    private var names: PluginNameTable?

    public init(names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() }) {
        self.makeNames = names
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
            let strips = file.strips.filter { !system.contains($0.name) }
            let saved = ProjectInspector.metadata(loc)["LastSavedFrom"] as? String ?? ""
            let stripValues: [Value] = strips.map { s in
                let color = TrackColorPalette.entry(s.colorID)?.name ?? "id \(s.colorID)"
                return .object(["name": .string(s.name), "object_id": .string(s.objectID), "color": .string(color)])
            }
            let missing: [String] = Array(Set(plugins.filter { $0.installed == false }.map { "\($0.name) (\($0.component ?? "?"))" })).sorted()
            var note = "Reflects the last save. track_strips = named channel strips (tracks, auxes, buses). Plug-ins are listed by internal container, not yet by track name."
            if !saved.contains("Logic Pro 13") {
                note += " Colors were decoded for Logic 13 projects; this one was saved by \(saved.isEmpty ? "an unknown version" : saved), so colors may be off."
            }
            let out: [String: Value] = [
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
            let usage = Dictionary(grouping: plugins, by: { $0.name }).mapValues(\.count)
            return .object([
                "project": .string(loc.project.path),
                "plugins": try Value(plugins),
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

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

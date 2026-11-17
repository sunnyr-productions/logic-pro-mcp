import Foundation
import MCP

/// Command layer for the `logic_library` tool: the user's Logic content in
/// ~/Music/Audio Music Apps (patches, channel strip settings, plug-in presets, templates,
/// key-command presets). Reads are free; renames/trash stay inside that folder and trash is
/// reversible (Finder Trash).
public actor LibraryService {
    public static let commands = ["overview", "list", "inspect", "audit", "backup", "list_backups", "rename", "trash"]
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Audio Music Apps")
    public static let defaultBackupDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/LibraryBackups")

    /// kind -> (folder, item extension or nil for "any file")
    static let kinds: [String: (folder: String, ext: String?)] = [
        "patches": ("Patches", "patch"),
        "channel_strips": ("Channel Strip Settings", "cst"),
        "plugin_presets": ("Plug-In Settings", nil),
        "templates": ("Project Templates", "logicx"),
        "key_command_presets": ("Key Commands", "logikcs"),
        "step_sequencer": ("Step Sequencer Settings", nil),
    ]

    let root: URL
    let backupDirectory: URL
    let makeNames: @Sendable () -> PluginNameTable
    private var names: PluginNameTable?

    public init(root: URL = LibraryService.defaultRoot, backupDirectory: URL = LibraryService.defaultBackupDirectory,
                names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() }) {
        self.root = root
        self.backupDirectory = backupDirectory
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

    struct Item: Codable {
        let kind: String
        let name: String
        let folder: String
        let path: String
        let modified: String?
        let bytes: Int?
    }

    nonisolated(unsafe) static let iso = ISO8601DateFormatter()  // only used inside the actor

    /// Items of a kind. Bundles (.patch, .logicx) count as one item.
    func items(_ kind: String) -> [Item] {
        guard let k = Self.kinds[kind] else { return [] }
        let base = root.appendingPathComponent(k.folder)
        let fm = FileManager.default
        guard let e = fm.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        var out: [Item] = []
        for case let url as URL in e {
            let ext = url.pathExtension
            let isBundle = ext == "patch" || ext == "logicx"
            if isBundle { e.skipDescendants() }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if let want = k.ext { guard ext == want else { continue } } else if isDir || ext == "plist" || ext == "db" { continue }
            let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let rel = url.deletingLastPathComponent().path.replacingOccurrences(of: base.path, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            out.append(Item(kind: kind, name: url.deletingPathExtension().lastPathComponent, folder: rel, path: url.path,
                            modified: rv?.contentModificationDate.map { Self.iso.string(from: $0) },
                            bytes: isBundle ? nil : rv?.fileSize))
        }
        return out.sorted { ($0.folder, $0.name) < ($1.folder, $1.name) }
    }

    /// Plug-ins inside a .cst / .patch / .logicx.
    func plugins(at url: URL) throws -> [ProjectInspector.Plugin] {
        switch url.pathExtension {
        case "cst": return ProjectInspector.plugins(in: try ProjectDataFile(recordStream: Data(contentsOf: url)), names: table)
        case "patch": return try plugins(at: url.appendingPathComponent("#Root.cst"))
        case "logicx": return ProjectInspector.plugins(in: try ProjectDataFile(contentsOf: LogicProjectLocator.locate(url.path).projectData), names: table)
        default: return []
        }
    }

    private func inLibrary(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard url.path.hasPrefix(base), FileManager.default.fileExists(atPath: url.path) else {
            throw StudioError("outside_library", "'\(path)' is not an existing item inside \(root.path)")
        }
        return url
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        switch command {
        case "overview":
            var out: [String: Value] = ["root": .string(root.path)]
            for kind in Self.kinds.keys.sorted() { out[kind] = .int(items(kind).count) }
            return .object(out)

        case "list":
            guard let kind = p["kind"]?.stringValue, Self.kinds[kind] != nil else {
                throw StudioError("invalid_params", "Give 'kind': \(Self.kinds.keys.sorted().joined(separator: ", "))")
            }
            var list = items(kind)
            if let q = p["query"]?.stringValue?.lowercased(), !q.isEmpty {
                list = list.filter { $0.name.lowercased().contains(q) || $0.folder.lowercased().contains(q) }
            }
            if let f = p["folder"]?.stringValue?.lowercased() { list = list.filter { $0.folder.lowercased().contains(f) } }
            let limit = min(max(1, p["limit"]?.intValue ?? 200), 1000)
            return .object(["total": .int(list.count), "items": try Value(Array(list.prefix(limit)))])

        case "inspect":
            guard let path = p["path"]?.stringValue else { throw StudioError("invalid_params", "Give 'path'") }
            let url = try inLibrary(path)
            var out: [String: Value] = ["path": .string(url.path)]
            let plugins = try plugins(at: url)
            if !plugins.isEmpty || ["cst", "patch", "logicx"].contains(url.pathExtension) {
                out["plugins"] = try Value(plugins)
                out["missing_plugins"] = .array(plugins.filter { $0.installed == false }.map { .string($0.name) })
            }
            if url.pathExtension == "patch",
               let d = NSDictionary(contentsOf: url.appendingPathComponent("data.plist")) as? [String: Any],
               let channels = d["channels"] as? [[String: Any]] {
                out["channels"] = .array(channels.map { c in
                    let sends = (c["Channel_sends"] as? [[String: Any]] ?? []).compactMap { $0["auxTag"] as? String }
                    return .object(["name": .string(c["Channel_name"] as? String ?? "?"), "sends": .array(sends.map(Value.string))])
                })
            }
            return .object(out)

        case "audit":
            var missing: [Value] = []
            var unreadable: [Value] = []
            for kind in ["channel_strips", "patches"] + (p["include_templates"]?.boolValue == true ? ["templates"] : []) {
                for item in items(kind) {
                    do {
                        let gone = try plugins(at: URL(fileURLWithPath: item.path)).filter { $0.installed == false }
                        if !gone.isEmpty {
                            missing.append(.object(["kind": .string(kind), "name": .string(item.name), "path": .string(item.path),
                                                    "missing": .array(Array(Set(gone.map(\.name))).sorted().map(Value.string))]))
                        }
                    } catch {
                        unreadable.append(.string(item.path))
                    }
                }
            }
            // Preset folders whose plug-in isn't on this Mac (by display name; Logic built-ins
            // are matched through Logic's own plug-in name list).
            let fm = FileManager.default
            // Logic's factory preset folders name every built-in, including ones missing from
            // its plug-in name mapping (e.g. Quick Sampler).
            let factory = (try? fm.contentsOfDirectory(atPath: "/Library/Application Support/Logic/Plug-In Settings")) ?? []
            let installedNames = Set((Array(table.allNames) + factory).map { $0.lowercased() })
            let presetBase = root.appendingPathComponent("Plug-In Settings")
            var orphanFolders: [Value] = []
            var emptyFolders = 0
            for folder in ((try? fm.contentsOfDirectory(atPath: presetBase.path)) ?? []).sorted() where !folder.hasPrefix(".") {
                let files = ((try? fm.contentsOfDirectory(atPath: presetBase.appendingPathComponent(folder).path)) ?? [])
                    .filter { $0.hasSuffix(".pst") || $0.hasSuffix(".aupreset") }
                if files.isEmpty { emptyFolders += 1; continue }
                if !installedNames.contains(folder.lowercased()) {
                    orphanFolders.append(.object(["folder": .string(folder), "presets": .int(files.count)]))
                }
            }
            return .object([
                "presets_with_missing_plugins": .array(missing),
                "preset_folders_without_installed_plugin": .array(orphanFolders),
                "empty_preset_folders": .int(emptyFolders),
                "unreadable": .array(unreadable),
                "note": "Folder matching is by plug-in display name, so a renamed plug-in can show up as an orphan.",
            ])

        case "backup":
            let kindsWanted = p["kinds"]?.arrayValue?.compactMap(\.stringValue) ?? ["patches", "channel_strips", "plugin_presets", "key_command_presets", "step_sequencer"]
            let fm = FileManager.default
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let dest = backupDirectory.appendingPathComponent(f.string(from: Date()))
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            var copied: [Value] = []
            for kind in kindsWanted {
                guard let k = Self.kinds[kind] else { throw StudioError("invalid_params", "Unknown kind '\(kind)'") }
                let src = root.appendingPathComponent(k.folder)
                guard fm.fileExists(atPath: src.path) else { continue }
                try fm.copyItem(at: src, to: dest.appendingPathComponent(k.folder))
                copied.append(.string(k.folder))
            }
            return .object(["status": "ok", "backup": .string(dest.path), "folders": .array(copied)])

        case "list_backups":
            let list = ((try? FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted(by: >)
            return .object(["directory": .string(backupDirectory.path), "backups": .array(list.map(Value.string))])

        case "rename":
            guard let path = p["path"]?.stringValue, let newName = p["new_name"]?.stringValue, !newName.isEmpty,
                  !newName.contains("/"), !newName.hasPrefix(".") else {
                throw StudioError("invalid_params", "Give 'path' and 'new_name' (no slashes)")
            }
            let url = try inLibrary(path)
            let ext = url.pathExtension
            let dest = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? newName : "\(newName).\(ext)")
            guard !FileManager.default.fileExists(atPath: dest.path) else { throw StudioError("exists", "\(dest.lastPathComponent) already exists") }
            if p["dry_run"]?.boolValue == true { return .object(["status": "dry_run", "from": .string(url.path), "to": .string(dest.path)]) }
            try FileManager.default.moveItem(at: url, to: dest)
            return .object(["status": "ok", "from": .string(url.path), "to": .string(dest.path)])

        case "trash":
            let paths = p["paths"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard !paths.isEmpty else { throw StudioError("invalid_params", "Give 'paths': [library item paths]") }
            let urls = try paths.map(inLibrary)
            if urls.contains(where: { u in Self.kinds.values.contains { root.appendingPathComponent($0.folder).standardizedFileURL.path == u.path } }) {
                throw StudioError("refused", "Won't trash a whole library folder; pass the items inside it")
            }
            if p["dry_run"]?.boolValue == true { return .object(["status": "dry_run", "would_trash": .array(urls.map { .string($0.path) })]) }
            guard p["confirm"]?.boolValue == true else {
                throw StudioError("confirmation_required", "trash moves \(urls.count) item(s) to the Trash (recoverable from Finder); pass confirm: true or dry_run: true")
            }
            var done: [Value] = []
            for u in urls {
                var result: NSURL?
                try FileManager.default.trashItem(at: u, resultingItemURL: &result)
                done.append(.object(["from": .string(u.path), "trash": .string(result?.path ?? "?")]))
            }
            return .object(["status": "ok", "trashed": .array(done)])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

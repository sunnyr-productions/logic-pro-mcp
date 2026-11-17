import Foundation
import MCP

/// Command layer for the `logic_key_commands` tool.
public actor KeyCommandService {
    public static let commands = [
        "status", "search", "get", "list_assigned", "conflicts", "assign", "unassign",
        "list_presets", "list_backups", "restore_backup", "refresh_catalog",
    ]
    public static let defaultBackupDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/KeyCommandBackups")

    let prefs: KeyCommandPrefs
    let backupDirectory: URL
    let logicRunning: @Sendable () -> Bool
    let loadCatalog: @Sendable (Bool) throws -> KeyCommandCatalog
    private var catalog: KeyCommandCatalog?

    public init(
        prefs: KeyCommandPrefs = KeyCommandPrefs(),
        backupDirectory: URL = KeyCommandService.defaultBackupDirectory,
        logicRunning: @escaping @Sendable () -> Bool = { LogicProcess.isRunning() },
        loadCatalog: @escaping @Sendable (Bool) throws -> KeyCommandCatalog = { try KeyCommandCatalog.load(refresh: $0) }
    ) {
        self.prefs = prefs
        self.backupDirectory = backupDirectory
        self.logicRunning = logicRunning
        self.loadCatalog = loadCatalog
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

    private func cat(refresh: Bool = false) throws -> KeyCommandCatalog {
        if !refresh, let catalog { return catalog }
        let c = try loadCatalog(refresh)
        catalog = c
        return c
    }

    struct Row: Codable {
        let id: Int
        let name: String
        let group: String?
        let shortcut: String?
    }

    private func row(_ id: Int, _ c: KeyCommandCatalog, _ map: [Int: KeyShortcut]) -> Row {
        let cmd = c.commands[id]
        return Row(id: id, name: cmd?.name ?? "Unknown command #\(id)", group: cmd?.group, shortcut: map[id]?.display)
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        switch command {
        case "status":
            let map = prefs.read()
            let c = try cat()
            return .object([
                "logic_version": .string(c.logicVersion),
                "catalog_commands": .int(c.commands.count),
                "assigned": .int(map.count),
                "assigned_with_known_names": .int(map.keys.filter { c.commands[$0] != nil }.count),
                "last_selected_preset": prefs.string("lastSelectedKeyCommandsPath").map(Value.string) ?? .null,
                "logic_running": .bool(logicRunning()),
                "writes_allowed": .bool(!logicRunning()),
            ])

        case "search":
            let c = try cat(), map = prefs.read()
            let q = (p["query"]?.stringValue ?? "").lowercased()
            let group = p["group"]?.stringValue?.lowercased()
            let assigned = p["assigned"]?.boolValue
            var rows = c.commands.values.filter { cmd in
                (q.isEmpty || cmd.name.lowercased().contains(q))
                    && (group == nil || (cmd.group ?? "").lowercased().contains(group!))
                    && (assigned == nil || (map[cmd.id] != nil) == assigned!)
            }.map { row($0.id, c, map) }
            if let sc = p["shortcut"]?.stringValue {
                let s = try KeyShortcut.parse(sc)
                rows = map.filter { $0.value == s }.map { row($0.key, c, map) }
            }
            rows.sort { ($0.name, $0.id) < ($1.name, $1.id) }
            let limit = min(max(1, p["limit"]?.intValue ?? 50), 500)
            return .object(["total": .int(rows.count), "commands": try Value(Array(rows.prefix(limit)))])

        case "get":
            let c = try cat(), map = prefs.read()
            let id = try resolve(p, c)
            return try Value(row(id, c, map))

        case "list_assigned":
            let c = try cat(), map = prefs.read()
            let group = p["group"]?.stringValue?.lowercased()
            var rows = map.keys.map { row($0, c, map) }
            if let group { rows = rows.filter { ($0.group ?? "").lowercased().contains(group) } }
            rows.sort { ($0.group ?? "~", $0.name) < ($1.group ?? "~", $1.name) }
            return .object(["total": .int(rows.count), "commands": try Value(rows)])

        case "conflicts":
            let c = try cat(), map = prefs.read()
            let byShortcut = Dictionary(grouping: map.keys, by: { map[$0]! }).filter { $0.value.count > 1 }
            var definite: [Value] = []
            var possible = 0
            for (s, ids) in byShortcut.sorted(by: { $0.key.display < $1.key.display }) {
                let rows = ids.sorted().map { row($0, c, map) }
                let known = rows.compactMap(\.group)
                if Set(known).count < known.count {
                    definite.append(.object(["shortcut": .string(s.display), "commands": try Value(rows)]))
                } else if Self.clash(rows.map(\.group)) {
                    possible += 1
                }
            }
            return .object([
                "note": "conflicts = one shortcut on several commands of the same window group. possible_overlaps counts shortcuts shared with Global or with commands of unknown group; Logic gives the focused window's own command priority, so these are usually intended.",
                "conflicts": .array(definite), "possible_overlaps": .int(possible),
            ])

        case "assign":
            let c = try cat()
            var map = prefs.read()
            let id = try resolve(p, c)
            guard let text = p["shortcut"]?.stringValue else { throw StudioError("invalid_params", "Give 'shortcut', e.g. \"⌥⌘R\" or \"opt+cmd+r\"") }
            let s = try KeyShortcut.parse(text)
            let others = map.filter { $0.key != id && $0.value == s }.map(\.key).sorted()
            let clashing = others.filter { Self.clash([c.commands[id]?.group, c.commands[$0]?.group]) }
            let replace = p["replace"]?.boolValue == true
            if !clashing.isEmpty && !replace {
                let names = clashing.map { row($0, c, map) }.map { "\($0.name) (\($0.group ?? "?"))" }
                throw StudioError("shortcut_in_use", "\(s.display) is already used by \(names.joined(separator: ", ")). Pass replace: true to move it.")
            }
            let previous = map[id]?.display
            for o in clashing { map.removeValue(forKey: o) }
            map[id] = s
            return try commit(map, p, reason: "assign \(s.display) to #\(id)", summary: [
                "command": try Value(row(id, c, map)),
                "previous_shortcut": previous.map(Value.string) ?? .null,
                "unassigned": try Value(clashing.map { row($0, c, prefs.read()) }),
                "also_used_in_other_windows": try Value(others.filter { !clashing.contains($0) }.map { row($0, c, map) }),
            ])

        case "unassign":
            let c = try cat()
            var map = prefs.read()
            let id = try resolve(p, c)
            guard let old = map.removeValue(forKey: id) else { throw StudioError("no_change", "\(row(id, c, map).name) has no shortcut") }
            return try commit(map, p, reason: "unassign #\(id)", summary: [
                "command": try Value(row(id, c, map)), "previous_shortcut": .string(old.display),
            ])

        case "list_presets":
            let fm = FileManager.default
            let builtin = KeyCommandCatalog.logicApp.appendingPathComponent("Contents/Resources/Key Commands")
            let user = fm.homeDirectoryForCurrentUser.appendingPathComponent("Music/Audio Music Apps/Key Commands")
            func list(_ u: URL) -> [Value] {
                ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter { $0.hasSuffix(".logikcs") }.sorted()
                    .map { .string(u.appendingPathComponent($0).path) }
            }
            return .object([
                "builtin": .array(list(builtin)), "user": .array(list(user)),
                "last_selected": prefs.string("lastSelectedKeyCommandsPath").map(Value.string) ?? .null,
                "note": "Switch presets in Logic: Logic Pro > Key Commands > Presets.",
            ])

        case "list_backups":
            return .object(["directory": .string(backupDirectory.path), "backups": .array(backups().map { .string($0) })])

        case "restore_backup":
            guard let id = p["backup_id"]?.stringValue, !id.contains("/"), !id.contains("..") else {
                throw StudioError("invalid_params", "Give 'backup_id' from list_backups")
            }
            guard p["confirm"]?.boolValue == true else { throw StudioError("confirmation_required", "restore_backup replaces all key-command assignments; pass confirm: true") }
            try requireLogicQuit()
            let url = backupDirectory.appendingPathComponent(id)
            guard let data = try? Data(contentsOf: url),
                  let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw StudioError("backup_not_found", "No backup '\(id)'")
            }
            _ = try backUp(reason: "before restore of \(id)")
            try prefs.writeRaw(raw)
            return .object(["status": "ok", "restored": .string(id), "assigned": .int(raw.count)])

        case "refresh_catalog":
            let c = try cat(refresh: true)
            return .object(["logic_version": .string(c.logicVersion), "catalog_commands": .int(c.commands.count)])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }

    /// Two assignments of one shortcut clash unless both commands belong to different, known,
    /// non-Global windows.
    static func clash(_ groups: [String?]) -> Bool {
        if groups.contains(where: { $0 == nil || $0 == "Global" }) { return true }
        return Set(groups.compactMap { $0 }).count < groups.count
    }

    private func resolve(_ p: [String: Value], _ c: KeyCommandCatalog) throws -> Int {
        if let id = p["command"]?.intValue ?? p["id"]?.intValue { return id }
        guard let ref = p["command"]?.stringValue, !ref.isEmpty else {
            throw StudioError("invalid_params", "Give 'command': a key command name or id (see search)")
        }
        if let id = Int(ref) { return id }
        let exact = c.commands.values.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
        let norm = { (s: String) in s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "") }
        let pool = exact.isEmpty ? c.commands.values.filter { norm($0.name) == norm(ref) } : exact
        if pool.count == 1 { return pool[0].id }
        if pool.count > 1 {
            if let g = p["group"]?.stringValue, let hit = pool.first(where: { $0.group?.caseInsensitiveCompare(g) == .orderedSame }) { return hit.id }
            throw StudioError("command_ambiguous", "'\(ref)' names \(pool.count) commands: \(pool.map { "#\($0.id) (\($0.group ?? "?"))" }.joined(separator: ", ")); pass an id or group")
        }
        let partial = c.commands.values.filter { $0.name.lowercased().contains(ref.lowercased()) }.prefix(8)
        throw StudioError("command_not_found", "No key command named '\(ref)'." + (partial.isEmpty ? "" : " Did you mean: \(partial.map { "\($0.name) (#\($0.id))" }.joined(separator: "; "))?"))
    }

    private func requireLogicQuit() throws {
        if logicRunning() {
            throw StudioError("logic_running", "Logic Pro is running and rewrites its key commands on quit, which would undo this. Quit Logic and retry, or preview with dry_run: true.")
        }
    }

    private func commit(_ map: [Int: KeyShortcut], _ p: [String: Value], reason: String, summary: [String: Value]) throws -> Value {
        var out = summary
        if p["dry_run"]?.boolValue == true {
            out["status"] = "dry_run"
            return .object(out)
        }
        try requireLogicQuit()
        out["backup_id"] = .string(try backUp(reason: reason))
        try prefs.write(map)
        out["status"] = "ok"
        out["note"] = "Takes effect the next time Logic opens."
        return .object(out)
    }

    private func backUp(reason: String) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let id = f.string(from: Date()) + ".plist"
        let raw = prefs.rawValue() ?? [String: Any]()
        let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0)
        try data.write(to: backupDirectory.appendingPathComponent(id), options: .atomic)
        for old in backups().dropFirst(50) { try? fm.removeItem(at: backupDirectory.appendingPathComponent(old)) }
        return id
    }

    private func backups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)) ?? []).filter { $0.hasSuffix(".plist") }.sorted(by: >)
    }
}

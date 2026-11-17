import Foundation
import MCP

/// Command layer for the `logic_plugin_manager` tool.
public actor PluginManagerService {
    public static let bulkConfirmThreshold = 25

    let root: URL
    let backups: TagBackups
    let logicRunning: @Sendable () -> Bool
    let makeNames: @Sendable () -> PluginNameTable
    private var cachedNames: PluginNameTable?

    public init(
        root: URL = PluginTagStore.defaultRoot,
        backups: TagBackups = TagBackups(),
        logicRunning: @escaping @Sendable () -> Bool = { LogicProcess.isRunning() },
        names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() }
    ) {
        self.root = root
        self.backups = backups
        self.logicRunning = logicRunning
        self.makeNames = names
    }

    public static let commands = [
        "status", "list_categories", "list_plugins", "get_plugin",
        "create_category", "rename_category", "delete_category", "move_category", "reorder_categories",
        "assign", "set_favorite", "set_hidden", "set_nickname",
        "list_backups", "restore_backup", "refresh_names",
    ]

    /// Returns (result, isError).
    public func handle(_ command: String, _ p: [String: Value]) -> (Value, Bool) {
        do {
            return (try dispatch(command, p), false)
        } catch let e as StudioError {
            return (.object(["status": "error", "code": .string(e.code), "message": .string(e.message)]), true)
        } catch {
            return (.object(["status": "error", "code": "internal", "message": .string("\(error)")]), true)
        }
    }

    private var names: PluginNameTable {
        if let cachedNames { return cachedNames }
        let n = makeNames()
        cachedNames = n
        return n
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        let names = command == "refresh_names" ? PluginNameTable(audioUnits: [:], logicMapping: [:]) : self.names
        switch command {
        case "status":
            let store = try PluginTagStore(root: root)
            return .object([
                "database": .string(root.path),
                "plugins": .int(store.pluginIDs.count),
                "categories": .int(store.categoryOrder.count),
                "logic_running": .bool(logicRunning()),
                "writes_allowed": .bool(!logicRunning()),
                "backups": .int(backups.list().count),
                "backup_directory": .string(backups.directory.path),
            ])

        case "list_categories":
            let store = try PluginTagStore(root: root)
            return .object(["categories": try Value(store.categoryRecords())])

        case "list_plugins":
            let store = try PluginTagStore(root: root)
            var recs = store.pluginIDs.map { store.record($0, names: names) }
            recs = try Self.filter(recs, p, store: store)
            if p["favorites"]?.boolValue == true { recs = recs.filter(\.favorite) }
            if let h = p["hidden"]?.boolValue { recs = recs.filter { $0.hidden == h } }
            recs.sort { ($0.manufacturer ?? "~", $0.name) < ($1.manufacturer ?? "~", $1.name) }
            let offset = max(0, p["offset"]?.intValue ?? 0)
            let limit = min(max(1, p["limit"]?.intValue ?? 100), 500)
            let page = Array(recs.dropFirst(offset).prefix(limit))
            return .object([
                "total": .int(recs.count), "offset": .int(offset), "returned": .int(page.count),
                "plugins": try Value(page),
            ])

        case "get_plugin":
            let store = try PluginTagStore(root: root)
            guard let ref = p["plugin"]?.stringValue else { throw StudioError("invalid_params", "get_plugin needs 'plugin'") }
            let id = try Self.resolveOne(ref, store: store, names: names)
            return try Value(store.record(id, names: names))

        case "create_category":
            let name = try str(p, "name")
            return try mutate(p, reason: "create_category \(name)") { s in
                try s.createCategory(name, parent: p["parent"]?.stringValue)
            }

        case "rename_category":
            let from = try str(p, "from"), to = try str(p, "to")
            return try mutate(p, reason: "rename_category \(from) → \(to)") { s in
                try s.renameCategory(from: from, to: to, merge: p["merge"]?.boolValue ?? false)
            }

        case "delete_category":
            let name = try str(p, "name")
            if p["dry_run"]?.boolValue != true && p["confirm"]?.boolValue != true {
                throw StudioError("confirmation_required", "delete_category removes '\(name)' and its subcategories from every plug-in; pass confirm: true (or dry_run: true to preview)")
            }
            return try mutate(p, reason: "delete_category \(name)") { s in try s.deleteCategory(name) }

        case "move_category":
            let name = try str(p, "name")
            return try mutate(p, reason: "move_category \(name)") { s in
                try s.moveCategory(name, before: p["before"]?.stringValue, after: p["after"]?.stringValue, position: p["position"]?.intValue)
            }

        case "reorder_categories":
            let order = (p["order"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard !order.isEmpty else { throw StudioError("invalid_params", "reorder_categories needs 'order': [String]") }
            return try mutate(p, reason: "reorder_categories") { s in try s.reorderCategories(order) }

        case "assign":
            let cats = (p["categories"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard !cats.isEmpty else { throw StudioError("invalid_params", "assign needs 'categories': [String]") }
            let modeRaw = p["mode"]?.stringValue ?? "add"
            guard let mode = PluginTagStore.AssignMode(rawValue: modeRaw) else {
                throw StudioError("invalid_params", "mode must be add, remove, or replace")
            }
            return try mutate(p, reason: "assign \(modeRaw) \(cats.joined(separator: ","))") { s in
                try s.assign(try Self.targets(p, store: s, names: names), categories: cats, mode: mode)
            }

        case "set_favorite":
            let enabled = try bool(p, "enabled")
            return try mutate(p, reason: "set_favorite \(enabled)") { s in
                try s.setFavorite(try Self.targets(p, store: s, names: names), enabled)
            }

        case "set_hidden":
            let enabled = try bool(p, "enabled")
            return try mutate(p, reason: "set_hidden \(enabled)") { s in
                try s.setFlag("hide", try Self.targets(p, store: s, names: names), enabled)
            }

        case "set_nickname":
            let ref = try str(p, "plugin")
            return try mutate(p, reason: "set_nickname \(ref)") { s in
                try s.setNickname(try Self.resolveOne(ref, store: s, names: names), p["nickname"]?.stringValue)
            }

        case "list_backups":
            return .object(["directory": .string(backups.directory.path), "backups": try Value(backups.list())])

        case "restore_backup":
            let id = try str(p, "backup_id")
            guard p["confirm"]?.boolValue == true else {
                throw StudioError("confirmation_required", "restore_backup overwrites the current Plug-in Manager files; pass confirm: true")
            }
            try requireLogicClosed()
            let safety = try backups.create(from: root, reason: "before restore_backup \(id)")
            let n = try backups.restore(id, into: root)
            return .object(["status": "applied", "restored_files": .int(n), "backup_id": .string(safety)])

        case "refresh_names":
            cachedNames = nil
            _ = self.names
            return .object(["status": "ok"])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }

    // MARK: - Write pipeline

    private func mutate(_ p: [String: Value], reason: String, _ body: (PluginTagStore) throws -> Void) throws -> Value {
        let dry = p["dry_run"]?.boolValue ?? false
        if !dry { try requireLogicClosed() }
        let store = try PluginTagStore(root: root)
        try body(store)
        let changes = store.changes
        let touchedPlugins = Set(changes.filter { $0.file.hasSuffix(".tagset") }.map(\.file)).count
        guard store.hasChanges else { return .object(["status": "no_change"]) }
        if !dry && touchedPlugins > Self.bulkConfirmThreshold && p["confirm"]?.boolValue != true {
            throw StudioError("confirmation_required", "This changes \(touchedPlugins) plug-ins (over \(Self.bulkConfirmThreshold)); preview with dry_run: true, then pass confirm: true")
        }
        let preview = try Value(Array(changes.prefix(150)))
        if dry {
            return .object(["status": "dry_run", "plugins_affected": .int(touchedPlugins), "change_count": .int(changes.count), "changes": preview])
        }
        let backupID = try backups.create(from: root, reason: reason)
        let written = try store.commit()
        return .object([
            "status": "applied", "backup_id": .string(backupID), "files_written": .int(written.count),
            "plugins_affected": .int(touchedPlugins), "changes": preview,
            "note": "Open Logic (or reopen the Plug-in Manager) to see the changes.",
        ])
    }

    private func requireLogicClosed() throws {
        if logicRunning() {
            throw StudioError("logic_running", "Logic Pro is running and keeps the Plug-in Manager database in memory, so it would overwrite these edits. Quit Logic and retry, or use dry_run: true to preview.")
        }
    }

    // MARK: - Target resolution

    /// Targets from `plugins: [String]` (ids or names) and/or `match: {...}`.
    static func targets(_ p: [String: Value], store: PluginTagStore, names: PluginNameTable) throws -> [PluginID] {
        var out = Set<PluginID>()
        for ref in (p["plugins"]?.arrayValue ?? []).compactMap(\.stringValue) {
            out.insert(try resolveOne(ref, store: store, names: names))
        }
        if let m = p["match"]?.objectValue {
            guard !m.isEmpty else { throw StudioError("invalid_params", "'match' is empty") }
            let recs = try filter(store.pluginIDs.map { store.record($0, names: names) }, m, store: store)
            for r in recs { if let id = PluginID(stem: r.id) { out.insert(id) } }
            if recs.isEmpty { throw StudioError("no_match", "'match' selected no plug-ins") }
        }
        guard !out.isEmpty else { throw StudioError("invalid_params", "Give 'plugins': [names or ids] and/or 'match': {manufacturer, query, category, kind, uncategorized}") }
        return out.sorted()
    }

    static func filter(_ recs: [PluginRecord], _ m: [String: Value], store: PluginTagStore) throws -> [PluginRecord] {
        var r = recs
        if let manu = m["manufacturer"]?.stringValue {
            r = r.filter { ($0.manufacturer ?? "").localizedCaseInsensitiveContains(manu) }
        }
        if let q = m["query"]?.stringValue {
            r = r.filter { $0.name.localizedCaseInsensitiveContains(q) || ($0.nickname ?? "").localizedCaseInsensitiveContains(q) || ($0.manufacturer ?? "").localizedCaseInsensitiveContains(q) }
        }
        if let cat = m["category"]?.stringValue {
            if cat == PluginTagStore.favoritesCategory {
                r = r.filter(\.favorite)
            } else {
                guard store.categoryExists(cat) || r.contains(where: { $0.categories.contains(cat) }) else {
                    throw StudioError("category_not_found", "Category '\(cat)' does not exist")
                }
                r = r.filter { $0.categories.contains(cat) || $0.categories.contains { $0.hasPrefix(cat + ":") } }
            }
        }
        if let k = m["kind"]?.stringValue {
            guard let kind = PluginKind(rawValue: k) else { throw StudioError("invalid_params", "kind must be effect, instrument, midi_effect, or logic_builtin") }
            r = r.filter { $0.kind == kind }
        }
        if m["uncategorized"]?.boolValue == true { r = r.filter { $0.categories.isEmpty } }
        if let inst = m["installed"]?.boolValue { r = r.filter { $0.installed == inst } }
        if m["include_unresolved"]?.boolValue != true && m["query"] != nil {
            r = r.filter { $0.installed }
        }
        return r
    }

    static func resolveOne(_ ref: String, store: PluginTagStore, names: PluginNameTable) throws -> PluginID {
        if let id = PluginID(stem: ref), store.pluginIDs.contains(id) { return id }
        let recs = store.pluginIDs.map { store.record($0, names: names) }
        let q = ref.lowercased().trimmingCharacters(in: .whitespaces)
        func keys(_ r: PluginRecord) -> [String] {
            var k = [r.name.lowercased()]
            if let m = r.manufacturer?.lowercased() { k += ["\(m) \(r.name.lowercased())", "\(m): \(r.name.lowercased())"] }
            if let n = r.nickname?.lowercased() { k.append(n) }
            return k
        }
        let exact = recs.filter { keys($0).contains(q) }
        if exact.count == 1, let id = PluginID(stem: exact[0].id) { return id }
        let pool = exact.isEmpty ? recs.filter { keys($0).contains { $0.contains(q) } } : exact
        if pool.count == 1, let id = PluginID(stem: pool[0].id) { return id }
        let sample = pool.prefix(8).map { "\($0.manufacturer.map { $0 + ": " } ?? "")\($0.name) [\($0.id)]" }
        if pool.isEmpty { throw StudioError("plugin_not_found", "No plug-in matches '\(ref)'") }
        throw StudioError("plugin_ambiguous", "'\(ref)' matches \(pool.count) plug-ins; use an id or a more specific name: \(sample.joined(separator: "; "))")
    }

    private func str(_ p: [String: Value], _ k: String) throws -> String {
        guard let v = p[k]?.stringValue, !v.isEmpty else { throw StudioError("invalid_params", "Missing '\(k)'") }
        return v
    }

    private func bool(_ p: [String: Value], _ k: String) throws -> Bool {
        guard let v = p[k]?.boolValue else { throw StudioError("invalid_params", "Missing boolean '\(k)'") }
        return v
    }
}

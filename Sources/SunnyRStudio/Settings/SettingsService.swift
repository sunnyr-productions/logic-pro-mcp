import Foundation
import MCP

/// Command layer for the `logic_settings` tool: Logic Pro's app preferences (com.apple.logic10).
///
/// Only simple values (Bool, number, string) are exposed. Logic holds its settings in memory and
/// writes them back on quit, so `set` requires Logic to be quit. `snapshot` + `diff` find which key
/// a Settings-window control maps to: snapshot, change the control in Logic, quit, diff.
public actor SettingsService {
    public static let commands = ["search", "get", "set", "snapshot", "diff", "list_snapshots", "restore_snapshot"]
    public static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/SettingsSnapshots")

    /// Keys that must never be touched (window geometry, licensing, migration state, caches).
    static let protectedPrefixes = ["NSWindow Frame", "LgWindow Frame", "NSNav", "JPM", "MAStore", "LCCurrent", "ApplicationLaunchCount",
                                    "InitializedPreferencesVersion", "KeyCommands", "LegacySeqColors", "CoreAudio", "CoreMIDI"]

    /// Plain-language notes for settings whose key name alone is ambiguous (meaning from the key name
    /// and Logic's Settings panes; values not listed are unverified).
    static let notes: [String: String] = [
        "MaxAutoBackups": "Project > number of project backups kept (Settings > General > Project Handling)",
        "PluginDelayCompensation": "Plug-in delay compensation on/off",
        "LowLatencyMode": "Low Latency Monitoring mode",
        "LowLatencyMaxPluginDelay": "Low Latency mode: maximum plug-in delay (ms)",
        "MetronomeVolume": "Metronome (Klopfgeist) MIDI click volume 0-127",
        "BounceBitSize": "Bounce bit depth (16/24/32)",
        "MyInfoArtistName": "My Info: artist name written into bounces",
        "MyInfoComposerName": "My Info: composer name",
        "HideWelcomeWindowOnLaunch": "Skip the project chooser at launch",
        "MostRecentPluginsToShow": "How many recent plug-ins the insert menu lists",
        "AutoMonitor": "Auto input monitoring",
        "PreMetering": "Pre-fader metering",
        "MergeEditAndMixerUndo": "Include mixer changes in the edit undo history",
        "MergeEditAndPluginUndo": "Include plug-in changes in the edit undo history",
        "Automation.NormalRamp": "Automation ramp time (ms)",
        "Automation.SnapOffsets": "Automation snap offset (ticks)",
        "AutomaticBusAssignmentStart": "First bus number used for automatic bus assignment",
        "FileNameTokens_TrackExport": "File-name tokens for Export Tracks as Audio Files",
    ]

    let domain: String
    let directory: URL
    let logicRunning: @Sendable () -> Bool

    public init(domain: String = "com.apple.logic10", directory: URL = SettingsService.defaultDirectory,
                logicRunning: @escaping @Sendable () -> Bool = { LogicProcess.isRunning() }) {
        self.domain = domain
        self.directory = directory
        self.logicRunning = logicRunning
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

    static func isProtected(_ k: String) -> Bool { protectedPrefixes.contains { k.hasPrefix($0) } }

    /// Simple-valued keys and their values.
    func simpleValues() -> [String: Any] {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let keys = CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] else { return [:] }
        var out: [String: Any] = [:]
        for k in keys {
            guard let v = CFPreferencesCopyAppValue(k as CFString, domain as CFString) else { continue }
            if v is String || v is NSNumber { out[k] = v }
        }
        return out
    }

    static func value(_ v: Any) -> Value {
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) { return .double(n.doubleValue) }
            return .int(n.intValue)
        }
        return .string("\(v)")
    }

    static func type(_ v: Any) -> String {
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "bool" }
            return CFNumberIsFloatType(n) ? "number" : "integer"
        }
        return "string"
    }

    func row(_ k: String, _ v: Any) -> Value {
        var o: [String: Value] = ["key": .string(k), "value": Self.value(v), "type": .string(Self.type(v))]
        if let n = Self.notes[k] { o["note"] = .string(n) }
        if Self.isProtected(k) { o["protected"] = true }
        return .object(o)
    }

    private func dispatch(_ command: String, _ p: [String: Value]) throws -> Value {
        switch command {
        case "search":
            let q = (p["query"]?.stringValue ?? "").lowercased()
            let all = simpleValues()
            let rows = all.keys.sorted().filter { k in
                !Self.isProtected(k) && (q.isEmpty || k.lowercased().contains(q) || (Self.notes[k]?.lowercased().contains(q) ?? false))
            }
            let limit = min(max(1, p["limit"]?.intValue ?? 100), 600)
            return .object(["total": .int(rows.count), "settings": .array(rows.prefix(limit).map { row($0, all[$0]!) })])

        case "get":
            guard let k = p["key"]?.stringValue else { throw StudioError("invalid_params", "Give 'key'") }
            guard let v = simpleValues()[k] else { throw StudioError("not_found", "No simple setting '\(k)' (see search)") }
            return row(k, v)

        case "set":
            guard let k = p["key"]?.stringValue, let newValue = p["value"] else { throw StudioError("invalid_params", "Give 'key' and 'value'") }
            guard !Self.isProtected(k) else { throw StudioError("protected", "'\(k)' is managed by Logic or macOS and is not editable here") }
            guard let old = simpleValues()[k] else { throw StudioError("not_found", "No simple setting '\(k)'; only existing keys can be changed") }
            let typed: CFPropertyList
            switch (Self.type(old), newValue) {
            case ("bool", .bool(let b)): typed = b as CFBoolean
            case ("integer", .int(let i)): typed = i as CFNumber
            case ("number", .double(let d)): typed = d as CFNumber
            case ("number", .int(let i)): typed = Double(i) as CFNumber
            case ("string", .string(let s)): typed = s as CFString
            default: throw StudioError("type_mismatch", "'\(k)' is a \(Self.type(old)); value must match")
            }
            if p["dry_run"]?.boolValue == true {
                return .object(["status": "dry_run", "key": .string(k), "from": Self.value(old), "to": newValue])
            }
            guard !logicRunning() else {
                throw StudioError("logic_running", "Logic Pro rewrites its settings on quit, which would undo this. Quit Logic and retry (or dry_run: true).")
            }
            let snap = try saveSnapshot(label: "before set \(k)")
            CFPreferencesSetAppValue(k as CFString, typed, domain as CFString)
            guard CFPreferencesAppSynchronize(domain as CFString) else { throw StudioError("write_failed", "Could not save preferences") }
            return .object(["status": "ok", "key": .string(k), "from": Self.value(old), "to": newValue, "snapshot_id": .string(snap),
                            "note": "Takes effect the next time Logic opens."])

        case "snapshot":
            let id = try saveSnapshot(label: p["label"]?.stringValue ?? "manual")
            return .object(["status": "ok", "snapshot_id": .string(id),
                            "next": "Change the setting in Logic, quit Logic (it writes settings on quit), then call diff with this snapshot_id."])

        case "diff":
            guard let id = p["snapshot_id"]?.stringValue else { throw StudioError("invalid_params", "Give 'snapshot_id'") }
            let old = try loadSnapshot(id)
            let now = simpleValues()
            var changed: [Value] = []
            for k in Set(old.keys).union(now.keys).sorted() where !k.hasPrefix("NSWindow Frame") && !k.hasPrefix("LgWindow Frame") {
                let a = old[k].map { Self.value($0) }, b = now[k].map { Self.value($0) }
                if a != b { changed.append(.object(["key": .string(k), "before": a ?? .null, "after": b ?? .null])) }
            }
            return .object(["snapshot_id": .string(id), "changed": .array(changed),
                            "logic_running": .bool(logicRunning()),
                            "note": logicRunning() ? "Logic is still running; quit it so it writes its settings, then diff again." : ""])

        case "list_snapshots":
            let ids = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".plist") }.sorted(by: >)
            return .object(["directory": .string(directory.path), "snapshots": .array(ids.map { .string(String($0.dropLast(6))) })])

        case "restore_snapshot":
            guard let id = p["snapshot_id"]?.stringValue else { throw StudioError("invalid_params", "Give 'snapshot_id'") }
            guard p["confirm"]?.boolValue == true else { throw StudioError("confirmation_required", "Restores every simple setting to the snapshot; pass confirm: true") }
            guard !logicRunning() else { throw StudioError("logic_running", "Quit Logic first") }
            let old = try loadSnapshot(id)
            let now = simpleValues()
            var restored = 0
            _ = try saveSnapshot(label: "before restore of \(id)")
            for (k, v) in old where !Self.isProtected(k) {
                if now[k].map({ Self.value($0) }) != Self.value(v) {
                    CFPreferencesSetAppValue(k as CFString, v as CFPropertyList, domain as CFString)
                    restored += 1
                }
            }
            CFPreferencesAppSynchronize(domain as CFString)
            return .object(["status": "ok", "restored_keys": .int(restored)])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }

    private func saveSnapshot(label: String) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let id = f.string(from: Date())
        let dict: [String: Any] = ["label": label, "values": simpleValues()]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try data.write(to: directory.appendingPathComponent(id + ".plist"), options: .atomic)
        return id
    }

    private func loadSnapshot(_ id: String) throws -> [String: Any] {
        guard !id.contains("/"), let data = try? Data(contentsOf: directory.appendingPathComponent(id + ".plist")),
              let d = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let values = d["values"] as? [String: Any] else {
            throw StudioError("snapshot_not_found", "No snapshot '\(id)'")
        }
        return values
    }
}

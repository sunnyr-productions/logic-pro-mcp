import Foundation
import MCP

/// Command layer for the `logic_track_colors` tool.
public actor TrackColorService {
    public static let commands = ["palette", "read", "set", "auto_color", "set_live", "list_backups", "restore_backup"]
    public static let defaultBackupDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/ProjectDataBackups")

    let backupDirectory: URL
    let keepBackups: Int
    /// Titles of Logic's windows, or nil if they can't be read (Logic running, no AX permission).
    let logicWindowTitles: @Sendable () -> [String]?

    public init(
        backupDirectory: URL = TrackColorService.defaultBackupDirectory,
        keepBackups: Int = 50,
        logicWindowTitles: @escaping @Sendable () -> [String]? = { TrackColorLive.windowTitles() }
    ) {
        self.backupDirectory = backupDirectory
        self.keepBackups = keepBackups
        self.logicWindowTitles = logicWindowTitles
    }

    public func handle(_ command: String, _ p: [String: Value]) async -> (Value, Bool) {
        do {
            return (try await dispatch(command, p), false)
        } catch let e as StudioError {
            return (.object(["status": "error", "code": .string(e.code), "message": .string(e.message)]), true)
        } catch {
            return (.object(["status": "error", "code": "internal", "message": .string("\(error)")]), true)
        }
    }

    struct StripOut: Codable {
        let objectID: String
        let name: String
        let colorID: Int
        let color: TrackColorPalette.Entry?
        let colorFlag: Int
        enum CodingKeys: String, CodingKey {
            case name, color
            case objectID = "object_id", colorID = "color_id", colorFlag = "color_flag"
        }
        init(_ s: ProjectDataFile.Strip) {
            objectID = s.objectID; name = s.name; colorID = s.colorID; colorFlag = s.colorFlag
            color = TrackColorPalette.entry(s.colorID)
        }
    }

    private func dispatch(_ command: String, _ p: [String: Value]) async throws -> Value {
        switch command {
        case "palette":
            return .object([
                "layout": "24 columns x 5 rows as shown in View > Colors; ids 1...120",
                "colors": try Value(TrackColorPalette.all),
            ])

        case "read":
            let loc = try locate(p)
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            var strips = file.strips
            if let q = p["query"]?.stringValue?.lowercased(), !q.isEmpty {
                strips = strips.filter { $0.name.lowercased().contains(q) }
            }
            return .object([
                "project": .string(loc.project.path),
                "alternative": .string(loc.alternative),
                "note": "Channel strips with names. Track strips usually have color_flag >= 128; aux/output strips use other values. Read reflects the last save.",
                "strips": try Value(strips.map(StripOut.init)),
            ])

        case "set":
            let loc = try locate(p)
            let colorID = try color(p)
            var file = try ProjectDataFile(contentsOf: loc.projectData)
            let targets = try Self.resolveStrips(p, in: file.strips)
            let dry = p["dry_run"]?.boolValue == true
            let changes: [Value] = targets.map {
                .object(["object_id": .string($0.objectID), "name": .string($0.name), "from": .int($0.colorID), "to": .int(colorID)])
            }
            if dry {
                return .object(["status": "dry_run", "color": try Value(TrackColorPalette.entry(colorID)!), "changes": .array(changes)])
            }
            try requireClosed(loc)
            try file.setColor(colorID, objectIDs: Set(targets.map(\.objectID)))
            let backup = try backUp(loc)
            try file.data.write(to: loc.projectData, options: .atomic)
            return .object([
                "status": "ok", "backup_id": .string(backup),
                "color": try Value(TrackColorPalette.entry(colorID)!), "changes": .array(changes),
                "note": "Open the project in Logic to see the change. restore_backup undoes it.",
            ])

        case "auto_color":
            let loc = try locate(p)
            var file = try ProjectDataFile(contentsOf: loc.projectData)
            let rules = try Self.rules(p["rules"])
            let skip: Set<String> = ["No Output", "MIDI Click", "(Folder)", "Sequencer Input", "Physical Input", "Input View",
                                     "Input Notes", "Preview", "Click", "Master", "Stereo Out", "Output", "Not Assigned"]
            var plan: [(ProjectDataFile.Strip, Int, String)] = []
            for strip in file.strips where !skip.contains(strip.name) {
                let lower = strip.name.lowercased()
                if let rule = rules.first(where: { r in r.words.contains { lower.contains($0) } }), strip.colorID != rule.color {
                    plan.append((strip, rule.color, rule.label))
                }
            }
            let changes: [Value] = plan.map { s, c, label in
                .object(["name": .string(s.name), "from": .string(TrackColorPalette.entry(s.colorID)?.name ?? "id \(s.colorID)"),
                         "to": .string(TrackColorPalette.entry(c)!.name), "rule": .string(label)])
            }
            if plan.isEmpty { return .object(["status": "no_change", "changes": .array([])]) }
            if p["dry_run"]?.boolValue == true { return .object(["status": "dry_run", "changes": .array(changes)]) }
            try requireClosed(loc)
            for (color, group) in Dictionary(grouping: plan, by: { $0.1 }) {
                try file.setColor(color, objectIDs: Set(group.map { $0.0.objectID }))
            }
            let backup = try backUp(loc)
            try file.data.write(to: loc.projectData, options: .atomic)
            return .object(["status": "ok", "backup_id": .string(backup), "changes": .array(changes)])

        case "set_live":
            let colorID = try color(p)
            let verify = p["verify"]?.boolValue ?? false
            var before: [String: Int] = [:]
            var located: LogicProjectLocator.Located?
            if verify {
                let path = await MainActor.run { TrackColorLive.openProjectPaths() }.first { $0.hasSuffix(".logicx") || $0.hasSuffix(".logicx/") }
                guard let path else { throw StudioError("project_unknown", "Could not find the open project's path to verify; retry with verify: false") }
                located = try LogicProjectLocator.locate(path)
                for s in try ProjectDataFile(contentsOf: located!.projectData).strips { before[s.objectID] = s.colorID }
            }
            let outcome = try await TrackColorLive.apply(colorID, closePalette: p["close_palette"]?.boolValue ?? true)
            var result: [String: Value] = [
                "status": "clicked",
                "color": try Value(TrackColorPalette.entry(colorID)!),
                "clicked_at": .object(["x": .double(outcome.clickedAt.x), "y": .double(outcome.clickedAt.y)]),
                "palette_frame": .object([
                    "x": .double(outcome.paletteFrame.minX), "y": .double(outcome.paletteFrame.minY),
                    "w": .double(outcome.paletteFrame.width), "h": .double(outcome.paletteFrame.height),
                ]),
            ]
            guard verify, let loc = located else {
                result["note"] = "Applied to the tracks selected in Logic. Not verified: pass verify: true to save and read the result back."
                return .object(result)
            }
            let oldDate = (try? FileManager.default.attributesOfItem(atPath: loc.projectData.path)[.modificationDate] as? Date) ?? nil
            guard await MainActor.run(body: { TrackColorLive.save() }) else { throw StudioError("save_failed", "Could not press File > Save") }
            var changed: [ProjectDataFile.Strip] = []
            for _ in 0..<50 {
                try await Task.sleep(nanoseconds: 100_000_000)
                let d = (try? FileManager.default.attributesOfItem(atPath: loc.projectData.path)[.modificationDate] as? Date) ?? nil
                if d != oldDate, let f = try? ProjectDataFile(contentsOf: loc.projectData) {
                    changed = f.strips.filter { $0.colorID == colorID && before[$0.objectID] != colorID }
                    break
                }
            }
            result["status"] = .string(changed.isEmpty ? "unverified" : "verified")
            result["changed_strips"] = try Value(changed.map(StripOut.init))
            if changed.isEmpty {
                result["note"] = "After saving, no strip newly has this color: either the tracks already had it, nothing was selected, or the click missed."
            }
            return .object(result)

        case "list_backups":
            return .object(["directory": .string(backupDirectory.path), "backups": .array(listBackups().map { .string($0) })])

        case "restore_backup":
            guard let id = p["backup_id"]?.stringValue, !id.contains("/"), !id.contains("..") else {
                throw StudioError("invalid_params", "Give 'backup_id' from list_backups")
            }
            guard p["confirm"]?.boolValue == true else { throw StudioError("confirmation_required", "restore_backup overwrites the project's ProjectData; pass confirm: true") }
            let dir = backupDirectory.appendingPathComponent(id)
            guard let src = try? String(contentsOf: dir.appendingPathComponent("source.txt"), encoding: .utf8) else {
                throw StudioError("backup_not_found", "No backup '\(id)'")
            }
            let loc = try LogicProjectLocator.locate(src.trimmingCharacters(in: .whitespacesAndNewlines))
            try requireClosed(loc)
            let data = try Data(contentsOf: dir.appendingPathComponent("ProjectData"))
            _ = try ProjectDataFile(data: data)
            try data.write(to: loc.projectData, options: .atomic)
            return .object(["status": "ok", "restored": .string(loc.projectData.path)])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }

    struct Rule { let label: String; let words: [String]; let color: Int }

    /// Default family colors; override with rules: [{ match: ["kick","snare"], color: "red" }].
    static let defaultRules: [(String, [String], String)] = [
        ("drums", ["kick", "snare", "hat", "tom", "drum", "perc", "clap", "cymbal", "overhead", "oh ", "room", "808", "dmd", "beat"], "medium red"),
        ("bass", ["bass", "sub"], "medium orange"),
        ("guitar", ["guitar", "gtr", "strat", "acoustic"], "medium gold"),
        ("keys", ["piano", "keys", "rhodes", "wurli", "organ", "clav"], "medium olive"),
        ("synth", ["synth", "pad", "lead", "arp", "prophet", "juno", "moog"], "medium teal"),
        ("vocals", ["vox", "vocal", "voice", "lead vox", "bgv", "harmony", "adlib", "choir"], "medium violet"),
        ("fx & returns", ["verb", "reverb", "dly", "delay", "fx", "crush"], "dark cobalt"),
        ("buses", ["bus", "pre", "post", "mid", "sides", "out"], "dark azure"),
    ]

    static func rules(_ v: Value?) throws -> [Rule] {
        guard let arr = v?.arrayValue else {
            return try defaultRules.map { Rule(label: $0.0, words: $0.1, color: try TrackColorPalette.resolve($0.2)) }
        }
        return try arr.enumerated().map { i, r in
            guard let o = r.objectValue else { throw StudioError("invalid_params", "Each rule is { match: [words], color }") }
            let words = (o["match"]?.arrayValue?.compactMap(\.stringValue) ?? [o["match"]?.stringValue].compactMap { $0 }).map { $0.lowercased() }
            guard !words.isEmpty, let c = o["color"] else { throw StudioError("invalid_params", "Rule \(i) needs match and color") }
            let color = try c.intValue.map { try TrackColorPalette.resolve(String($0)) } ?? TrackColorPalette.resolve(c.stringValue ?? "")
            return Rule(label: o["label"]?.stringValue ?? words.joined(separator: "/"), words: words, color: color)
        }
    }

    private func locate(_ p: [String: Value]) throws -> LogicProjectLocator.Located {
        guard let path = p["project"]?.stringValue, !path.isEmpty else {
            throw StudioError("invalid_params", "Give 'project': path to a .logicx package (or its ProjectData)")
        }
        return try LogicProjectLocator.locate(path, alternative: p["alternative"]?.intValue)
    }

    private func color(_ p: [String: Value]) throws -> Int {
        if let n = p["color"]?.intValue { return try TrackColorPalette.resolve(String(n)) }
        if let s = p["color"]?.stringValue { return try TrackColorPalette.resolve(s) }
        if let o = p["color"]?.objectValue, let r = o["row"]?.intValue, let c = o["column"]?.intValue {
            guard let id = TrackColorPalette.id(row: r, column: c) else { throw StudioError("invalid_color", "Row 0...4, column 0...23") }
            return id
        }
        throw StudioError("invalid_params", "Give 'color': id 1...120, '[shade] hue', '#RRGGBB', 'row,col', or {row, column}")
    }

    static func resolveStrips(_ p: [String: Value], in strips: [ProjectDataFile.Strip]) throws -> [ProjectDataFile.Strip] {
        guard let refs = p["strips"]?.arrayValue?.compactMap(\.stringValue), !refs.isEmpty else {
            throw StudioError("invalid_params", "Give 'strips': [track names or object ids] (see read)")
        }
        let allMatches = p["all_matches"]?.boolValue == true
        var out: [ProjectDataFile.Strip] = []
        for ref in refs {
            var m = strips.filter { $0.objectID == ref.lowercased() }
            if m.isEmpty { m = strips.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame } }
            if m.isEmpty { throw StudioError("strip_not_found", "No channel strip named '\(ref)'") }
            if m.count > 1 && !allMatches {
                throw StudioError("strip_ambiguous", "'\(ref)' names \(m.count) strips (\(m.map(\.objectID).joined(separator: ", "))); use an object id or all_matches: true")
            }
            for s in m where !out.contains(s) { out.append(s) }
        }
        return out
    }

    private func requireClosed(_ loc: LogicProjectLocator.Located) throws {
        guard let titles = logicWindowTitles() else {
            throw StudioError("cannot_check_open", "Logic is running and its windows can't be read (no Accessibility permission), so it's unknown whether this project is open. Quit Logic or grant Accessibility.")
        }
        if titles.contains(where: { $0.contains(loc.projectName + ".logicx") }) {
            throw StudioError("project_open", "'\(loc.projectName)' is open in Logic, which would overwrite this edit on its next save. Close the project, or use set_live.")
        }
    }

    private func backUp(_ loc: LogicProjectLocator.Located) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let safe = loc.projectName.replacingOccurrences(of: "/", with: "_")
        let id = "\(f.string(from: Date()))_\(safe)_\(loc.alternative)"
        let dir = backupDirectory.appendingPathComponent(id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: loc.projectData, to: dir.appendingPathComponent("ProjectData"))
        try Data(loc.projectData.path.utf8).write(to: dir.appendingPathComponent("source.txt"))
        for old in listBackups().dropFirst(keepBackups) { try? fm.removeItem(at: backupDirectory.appendingPathComponent(old)) }
        return id
    }

    private func listBackups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted(by: >)
    }
}

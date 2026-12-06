import Foundation
import MCP

/// Command layer for the `logic_studio_profile` tool.
public actor StudioProfileService {
    public static let commands = ["get", "save", "check_project", "apply_colors"]

    let profileURL: URL
    let makeNames: @Sendable () -> PluginNameTable
    let trackColorService: TrackColorService
    private var names: PluginNameTable?

    public init(
        profileURL: URL = StudioProfile.defaultURL,
        names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() },
        trackColorService: TrackColorService? = nil
    ) {
        self.profileURL = profileURL
        self.makeNames = names
        self.trackColorService = trackColorService ?? TrackColorService(profileURL: profileURL)
    }

    private var table: PluginNameTable {
        if let names { return names }
        let n = makeNames()
        names = n
        return n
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

    private func dispatch(_ command: String, _ p: [String: Value]) async throws -> Value {
        switch command {
        case "get":
            let loaded = StudioProfile.loadOrDefault(from: profileURL)
            return .object([
                "path": .string(profileURL.path),
                "source": .string(loaded.fromDisk ? "disk" : "builtin_default"),
                "profile": try Value(loaded.profile),
            ])

        case "save":
            let next: StudioProfile
            if p["reset_default"]?.boolValue == true {
                next = .sunnyRDefault
            } else if let raw = p["profile"] {
                let data = try JSONEncoder().encode(raw)
                do {
                    next = try JSONDecoder().decode(StudioProfile.self, from: data)
                } catch {
                    throw StudioError("invalid_profile", "Could not decode StudioProfile JSON: \(error)")
                }
            } else {
                next = StudioProfile.loadOrDefault(from: profileURL).profile
            }
            for rule in next.colors.rules {
                if rule.match.isEmpty {
                    throw StudioError("invalid_profile", "Color rule '\(rule.label)' has no match keywords")
                }
                _ = try TrackColorPalette.resolve(rule.color)
            }
            if p["dry_run"]?.boolValue == true {
                return .object(["status": "dry_run", "path": .string(profileURL.path), "profile": try Value(next)])
            }
            try next.save(to: profileURL)
            return .object(["status": "ok", "path": .string(profileURL.path), "profile": try Value(next)])

        case "apply_colors":
            let loaded = StudioProfile.loadOrDefault(from: profileURL).profile
            let rulesValue: Value = .array(loaded.colors.rules.map {
                .object(["label": .string($0.label), "match": .array($0.match.map(Value.string)), "color": .string($0.color)])
            })
            var forwarded = p
            forwarded["rules"] = rulesValue
            let (val, isErr) = await trackColorService.handle("auto_color", forwarded)
            if isErr {
                let msg = val.objectValue?["message"]?.stringValue ?? "auto_color failed"
                let code = val.objectValue?["code"]?.stringValue ?? "auto_color_error"
                throw StudioError(code, msg)
            }
            return val

        case "check_project":
            guard let projectPath = p["project"]?.stringValue, !projectPath.isEmpty else {
                throw StudioError("invalid_params", "Give 'project': path to a .logicx package")
            }
            let loc = try LogicProjectLocator.locate(projectPath, alternative: p["alternative"]?.intValue)
            let profile = StudioProfile.loadOrDefault(from: profileURL).profile
            let file = try ProjectDataFile(contentsOf: loc.projectData)
            let meta = ProjectInspector.metadata(loc)
            let plugins = ProjectInspector.plugins(in: file, names: table)
            let byContainer = Dictionary(grouping: plugins, by: \.container)

            let explicitMode = p["mode"]?.stringValue?.lowercased()
            let stripNames = Set(file.strips.map(\.name))
            let isGame = explicitMode == "game" || (explicitMode == nil && (
                loc.project.path.localizedCaseInsensitiveContains("RhythmGame") ||
                profile.routing.gameStemStacks.contains(where: stripNames.contains)
            ))
            let mode = isGame ? "game" : "song"

            var findings: [Value] = []
            func warn(_ check: String, _ detail: String) {
                findings.append(.object(["severity": "warning", "check": .string(check), "message": .string(detail)]))
            }
            func pass(_ check: String, _ detail: String) {
                findings.append(.object(["severity": "ok", "check": .string(check), "message": .string(detail)]))
            }

            let expectedSR = isGame ? profile.project.gameTemplateSampleRate : profile.project.sampleRate
            if let sr = meta["SampleRate"] as? Int {
                if sr == expectedSR {
                    pass("sample_rate", "\(sr) Hz matches \(mode) profile target")
                } else {
                    warn("sample_rate", "Project is \(sr) Hz; \(mode) profile expects \(expectedSR) Hz")
                }
            }

            let num = meta["SongSignatureNumerator"] as? Int ?? 4
            let den = meta["SongSignatureDenominator"] as? Int ?? 4
            let sig = "\(num)/\(den)"
            if sig == profile.project.timeSignature {
                pass("time_signature", sig)
            } else {
                warn("time_signature", "Project is \(sig); profile expects \(profile.project.timeSignature)")
            }

            let missing = Array(Set(plugins.filter { $0.installed == false }.map(\.name))).sorted()
            if missing.isEmpty {
                pass("missing_plugins", "All \(plugins.count) plug-in instances installed")
            } else {
                warn("missing_plugins", "Missing plug-ins: \(missing.joined(separator: ", "))")
            }

            // Color drift against profile rules
            let resolvedRules = try profile.colors.rules.map {
                (label: $0.label, words: $0.match.map { $0.lowercased() }, color: try TrackColorPalette.resolve($0.color))
            }
            let skip: Set<String> = ["No Output", "MIDI Click", "(Folder)", "Sequencer Input", "Physical Input", "Input View",
                                     "Input Notes", "Preview", "Click", "Master", "Stereo Out", "Output", "Not Assigned"]
            var colorDrifts: [String] = []
            for s in file.strips where !skip.contains(s.name) {
                let lower = s.name.lowercased()
                if let r = resolvedRules.first(where: { rule in rule.words.contains { lower.contains($0) } }), s.colorID != r.color {
                    colorDrifts.append("\(s.name) -> \(r.label)")
                }
            }
            if colorDrifts.isEmpty {
                pass("track_colors", "All matched strips follow \(profile.colors.scheme) rules")
            } else {
                warn("track_colors", "\(colorDrifts.count) strip(s) differ from \(profile.colors.scheme) rules (run apply_colors to align)")
            }

            if isGame {
                // Game-stem bounce contract checks
                let presentStacks = profile.routing.gameStemStacks.filter { stripNames.contains($0) }
                if presentStacks.count == 4 {
                    pass("game_stem_stacks", "Found all 4 stem stacks: \(presentStacks.joined(separator: ", "))")
                } else {
                    warn("game_stem_stacks", "Found \(presentStacks.count)/4 expected game stem stacks (\(presentStacks.joined(separator: ", ")))")
                }

                for outName in ["Stereo Out", "Output", "Master", "MIX BUS", "PREOUT", "POSTOUT"] {
                    for s in file.strips where s.name.caseInsensitiveCompare(outName) == .orderedSame {
                        let chain = s.pluginContainer.flatMap { byContainer[$0] }?.sorted { $0.slot < $1.slot }.map(\.name) ?? []
                        if !chain.isEmpty {
                            warn("game_master_bypass", "'\(s.name)' has plug-ins [\(chain.joined(separator: ", "))] — bypass before bouncing stems so master/monitoring processing doesn't print into stems or break the null test")
                        }
                    }
                }

                let sharedReturns = file.strips.filter { ["Reverb", "Delay", "VERB", "DLY", "PLATE"].contains($0.name) }
                if !sharedReturns.isEmpty {
                    warn("game_shared_returns", "Shared FX return strip(s) present [\(sharedReturns.map(\.name).joined(separator: ", "))] — verify stem subtracks don't send to global returns routed outside their own stem stack")
                }

                let tl = ProjectTimeline.read(file)
                if tl.tempo.count > 1 {
                    warn("game_constant_tempo", "Project has \(tl.tempo.count) tempo events; SongManifest requires a single constant BPM")
                } else {
                    pass("game_constant_tempo", "Constant tempo (\(tl.tempo.first.map { String(format: "%g BPM", $0.bpm) } ?? "1 event"))")
                }
            }

            return .object([
                "project": .string(loc.project.path),
                "mode": .string(mode),
                "profile_scheme": .string(profile.colors.scheme),
                "export_pattern": .string(profile.naming.exportPattern),
                "findings": .array(findings),
            ])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

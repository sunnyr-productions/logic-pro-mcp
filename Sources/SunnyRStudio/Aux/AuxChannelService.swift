import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MCP

/// Command layer for the `logic_aux` tool: list, create, and safely rename Auxiliary channel strips.
public actor AuxChannelService {
    public static let commands = ["list", "create", "rename"]

    public init() {}

    public func handle(_ command: String, _ p: [String: Value]) async -> (Value, Bool) {
        do {
            return (try await dispatch(command, p), false)
        } catch let e as StudioError {
            return (.object(["status": "error", "code": .string(e.code), "message": .string(e.message)]), true)
        } catch {
            return (.object(["status": "error", "code": "internal", "message": .string("\(error)")]), true)
        }
    }

    public struct AuxStripInfo: Codable, Equatable, Sendable {
        public let name: String
        public let objectID: String?
        public let plugins: [String]
    }

    /// Identifies aux/bus strip names from a saved ProjectData strip list (offline helper).
    public static func filterSavedAuxStrips(
        strips: [ProjectDataFile.Strip],
        pluginsByContainer: [Int: [ProjectInspector.Plugin]]
    ) -> [AuxStripInfo] {
        let system: Set<String> = ["No Output", "MIDI Click", "(Folder)", "Sequencer Input", "Physical Input",
                                   "Input View", "Input Notes", "Preview", "Click", "Master", "Stereo Out", "Output", "Not Assigned"]
        return strips.compactMap { s in
            guard !system.contains(s.name) else { return nil }
            let lower = s.name.lowercased()
            // Aux strips in Logic default to "Aux N" or carry colorFlag < 128 (non-track strips) / bus names.
            let looksAux = lower.hasPrefix("aux ") || s.colorFlag < 128
            guard looksAux else { return nil }
            let chain = s.pluginContainer.flatMap { pluginsByContainer[$0] }?.sorted { $0.slot < $1.slot }.map(\.name) ?? []
            return AuxStripInfo(name: s.name, objectID: s.objectID, plugins: chain)
        }
    }

    @MainActor
    private func readLiveAuxStrips(in mixer: AXUIElement) -> [(name: String, element: AXUIElement, frame: CGRect)] {
        let strips = LogicLiveUI.descendants(of: mixer, maxDepth: 6) { el in
            let r = LogicLiveUI.role(el)
            guard r == kAXGroupRole || r == "AXLayoutItem" else { return false }
            let d = LogicLiveUI.desc(el)
            return !d.isEmpty && (d.localizedCaseInsensitiveContains("aux") || d.localizedCaseInsensitiveContains("bus"))
        }
        return strips.compactMap { el in
            guard let f = LogicLiveUI.frame(el), f.width > 20, f.height > 80 else { return nil }
            let label = LogicLiveUI.desc(el).isEmpty ? LogicLiveUI.title(el) : LogicLiveUI.desc(el)
            return (label, el, f)
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    @MainActor
    private func stripNamePoint(in strip: AXUIElement, stripFrame: CGRect) -> CGPoint {
        if let textEl = LogicLiveUI.descendants(of: strip, maxDepth: 4, where: {
            let r = LogicLiveUI.role($0)
            return r == kAXTextFieldRole || r == kAXStaticTextRole
        }).max(by: { (LogicLiveUI.frame($0)?.minY ?? 0) < (LogicLiveUI.frame($1)?.minY ?? 0) }),
           let tf = LogicLiveUI.frame(textEl) {
            return CGPoint(x: tf.midX, y: tf.midY)
        }
        // Fallback: Mixer channel-strip name plate sits near the bottom of the strip.
        return CGPoint(x: stripFrame.midX, y: stripFrame.maxY - 14)
    }

    @MainActor
    private func dispatch(_ command: String, _ p: [String: Value]) async throws -> Value {
        switch command {
        case "list":
            if let projectPath = p["project"]?.stringValue, !projectPath.isEmpty {
                let loc = try LogicProjectLocator.locate(projectPath, alternative: p["alternative"]?.intValue)
                let file = try ProjectDataFile(contentsOf: loc.projectData)
                let plugins = ProjectInspector.plugins(in: file, names: PluginNameTable.system())
                let byContainer = Dictionary(grouping: plugins, by: \.container)
                let auxes = Self.filterSavedAuxStrips(strips: file.strips, pluginsByContainer: byContainer)
                return .object([
                    "source": "saved_project",
                    "project": .string(loc.project.path),
                    "aux_strips": try Value(auxes),
                ])
            }
            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }
            let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
            let live = readLiveAuxStrips(in: mixer)
            return .object([
                "source": "live_mixer",
                "aux_strips": .array(live.map { .string($0.name) }),
            ])

        case "create":
            let newName = p["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let inputBus = p["input_bus"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }
            let mixer = try await LogicLiveUI.findOrShowMixer(in: session)

            let before = readLiveAuxStrips(in: mixer)
            let beforeNames = Set(before.map(\.name))

            // Try Mixer's Options menu button first, then top-level Mix menu.
            var triggered = false
            if let optionsMenuBtn = LogicLiveUI.descendants(of: mixer, maxDepth: 5, where: {
                let r = LogicLiveUI.role($0)
                return (r == kAXMenuButtonRole || r == kAXPopUpButtonRole) &&
                    LogicLiveUI.title($0).caseInsensitiveCompare("Options") == .orderedSame
            }).first, let f = LogicLiveUI.frame(optionsMenuBtn) {
                try await LogicLiveUI.hidClick(at: CGPoint(x: f.midX, y: f.midY))
                try await Task.sleep(nanoseconds: 150_000_000)
                if let menu = LogicLiveUI.descendants(of: session.axApp, maxDepth: 4, limit: 400, where: {
                    LogicLiveUI.role($0) == kAXMenuRole
                }).first {
                    triggered = try await LogicLiveUI.selectInOpenMenu(menu, path: ["Create New Auxiliary Channel Strip"])
                }
            }
            if !triggered {
                triggered = LogicLiveUI.pressMenu(session.axApp, ["Options", "Create New Auxiliary Channel Strip"]) ||
                    LogicLiveUI.pressMenu(session.axApp, ["Mix", "Create New Auxiliary Channel Strip"])
            }
            guard triggered else {
                throw StudioError("menu_not_found", "Could not trigger Options ▸ Create New Auxiliary Channel Strip in the Mixer")
            }

            var after = before
            for _ in 0..<20 {
                try await Task.sleep(nanoseconds: 100_000_000)
                after = readLiveAuxStrips(in: mixer)
                if after.count > before.count { break }
            }
            guard let created = after.first(where: { !beforeNames.contains($0.name) }) ?? after.last,
                  after.count > before.count else {
                throw StudioError("create_unverified", "Create New Auxiliary Channel Strip did not add a visible Aux strip in the Mixer")
            }

            var finalName = created.name
            if let newName, !newName.isEmpty {
                let pt = stripNamePoint(in: created.element, stripFrame: created.frame)
                try await LogicLiveUI.renameViaEditor(at: pt, newName: newName, axApp: session.axApp)
                finalName = newName
            }

            var routedInput: String? = nil
            if let inputBus, !inputBus.isEmpty {
                if let inputSlot = LogicLiveUI.descendants(of: created.element, maxDepth: 4, where: {
                    let r = LogicLiveUI.role($0)
                    let d = LogicLiveUI.desc($0).lowercased()
                    return (r == kAXPopUpButtonRole || r == kAXButtonRole) && d.contains("input")
                }).first, let f = LogicLiveUI.frame(inputSlot) {
                    try await LogicLiveUI.hidClick(at: CGPoint(x: f.midX, y: f.midY))
                    try await Task.sleep(nanoseconds: 150_000_000)
                    if let menu = LogicLiveUI.descendants(of: session.axApp, maxDepth: 4, limit: 400, where: {
                        LogicLiveUI.role($0) == kAXMenuRole
                    }).first,
                       try await LogicLiveUI.selectInOpenMenu(menu, path: ["Bus", inputBus]) {
                        routedInput = inputBus
                    }
                }
            }

            return .object([
                "status": "ok",
                "created_name": .string(finalName),
                "initial_name": .string(created.name),
                "input_bus": routedInput.map(Value.string) ?? .null,
                "note": "Created via Mixer Options ▸ Create New Auxiliary Channel Strip. Rename used AXValue directly (no raw keystrokes).",
            ])

        case "rename":
            guard let from = p["from"]?.stringValue, !from.isEmpty,
                  let to = p["to"]?.stringValue, !to.isEmpty else {
                throw StudioError("invalid_params", "Give 'from' (existing Aux name) and 'to' (new name)")
            }
            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }
            let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
            let live = readLiveAuxStrips(in: mixer)
            guard let target = live.first(where: { $0.name.caseInsensitiveCompare(from) == .orderedSame }) else {
                throw StudioError("aux_not_found", "No visible Aux strip named '\(from)' in the Mixer")
            }
            let pt = stripNamePoint(in: target.element, stripFrame: target.frame)
            try await LogicLiveUI.renameViaEditor(at: pt, newName: to, axApp: session.axApp)
            return .object([
                "status": "ok",
                "from": .string(target.name),
                "to": .string(to),
            ])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

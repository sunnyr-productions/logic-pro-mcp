import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MCP

/// Command layer for the `logic_strip_plugins` tool: list, insert, remove, and bypass
/// Audio FX plug-ins on any Logic Pro channel strip (built-ins and third-party Audio Units).
public actor StripPluginService {
    public static let commands = ["list", "resolve_menu", "insert", "remove", "bypass"]

    let makeNames: @Sendable () -> PluginNameTable
    private var cachedNames: PluginNameTable?

    public init(names: @escaping @Sendable () -> PluginNameTable = { PluginNameTable.system() }) {
        self.makeNames = names
    }

    private var table: PluginNameTable {
        if let cachedNames { return cachedNames }
        let n = makeNames()
        cachedNames = n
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

    public struct SlotInfo: Codable, Equatable, Sendable {
        public let slot: Int
        public let name: String
        public let occupied: Bool
        public let bypassed: Bool?
    }

    private struct LiveSlot {
        let info: SlotInfo
        let element: AXUIElement
        let frame: CGRect
        let bypassElement: AXUIElement?
    }

    @MainActor
    private func findMixerStrip(named stripName: String, in mixer: AXUIElement) throws -> AXUIElement {
        let groups = LogicLiveUI.descendants(of: mixer, maxDepth: 6) { el in
            let r = LogicLiveUI.role(el)
            guard r == kAXGroupRole || r == "AXLayoutItem" else { return false }
            let d = LogicLiveUI.desc(el)
            let t = LogicLiveUI.title(el)
            return d.caseInsensitiveCompare(stripName) == .orderedSame ||
                t.caseInsensitiveCompare(stripName) == .orderedSame ||
                d.localizedCaseInsensitiveContains("“\(stripName)”") ||
                d.localizedCaseInsensitiveContains("\"\(stripName)\"")
        }
        guard let hit = groups.first else {
            throw StudioError("strip_not_found", "Could not find Mixer channel strip named '\(stripName)'. Ensure the Mixer is showing the strip (All/Tracks view).")
        }
        return hit
    }

    @MainActor
    private func readAudioFXSlots(in strip: AXUIElement) -> [LiveSlot] {
        let candidates = LogicLiveUI.descendants(of: strip, maxDepth: 5) { el in
            let r = LogicLiveUI.role(el)
            let d = LogicLiveUI.desc(el).lowercased()
            return (r == kAXButtonRole || r == kAXPopUpButtonRole) &&
                (d.contains("audio fx") || d.contains("insert") || d.contains("plug-in"))
        }
        var seenFrames: [CGRect] = []
        var slots: [LiveSlot] = []
        for el in candidates {
            guard let f = LogicLiveUI.frame(el), f.width > 12, f.height > 8 else { continue }
            if seenFrames.contains(where: { abs($0.midY - f.midY) < 4 }) { continue }
            seenFrames.append(f)

            let rawTitle = LogicLiveUI.title(el).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawDesc = LogicLiveUI.desc(el).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawTitle.isEmpty ? rawDesc : rawTitle
            let lower = name.lowercased()
            let occupied = !name.isEmpty && !lower.contains("audio fx") && lower != "no plug-in" && lower != "empty"

            let bypassBtn = LogicLiveUI.descendants(of: el, maxDepth: 2) {
                let r = LogicLiveUI.role($0)
                let d = LogicLiveUI.desc($0).lowercased()
                return r == kAXCheckBoxRole || d.contains("bypass")
            }.first
            let bypassed: Bool? = bypassBtn.flatMap { LogicLiveUI.intValue($0).map { $0 == 0 } }
            slots.append(LiveSlot(
                info: SlotInfo(slot: slots.count + 1, name: occupied ? name : "", occupied: occupied, bypassed: bypassed),
                element: el,
                frame: f,
                bypassElement: bypassBtn
            ))
        }
        slots.sort { $0.frame.minY < $1.frame.minY }
        return slots.enumerated().map { idx, s in
            LiveSlot(
                info: SlotInfo(slot: idx + 1, name: s.info.name, occupied: s.info.occupied, bypassed: s.info.bypassed),
                element: s.element,
                frame: s.frame,
                bypassElement: s.bypassElement
            )
        }
    }

    @MainActor
    private func openSlotMenu(_ slot: LiveSlot, axApp: AXUIElement) async throws -> AXUIElement {
        // Clicking the right third of an Audio FX slot opens Logic's insert/replace popup menu
        // (left third toggles bypass, middle opens the plug-in window).
        let menuPoint = CGPoint(x: slot.frame.maxX - max(4, slot.frame.width * 0.14), y: slot.frame.midY)
        try await LogicLiveUI.hidClick(at: menuPoint)
        for _ in 0..<15 {
            if let menu = LogicLiveUI.descendants(of: axApp, maxDepth: 4, limit: 400, where: { LogicLiveUI.role($0) == kAXMenuRole }).first {
                return menu
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        throw StudioError("menu_not_opened", "Clicking Audio FX slot \(slot.info.slot) did not open a plug-in popup menu")
    }

    @MainActor
    private func pickTargetSlot(_ p: [String: Value], in slots: [LiveSlot], requireOccupied: Bool) throws -> LiveSlot {
        if let idx = p["slot"]?.intValue {
            guard let hit = slots.first(where: { $0.info.slot == idx }) else {
                throw StudioError("slot_out_of_range", "Slot \(idx) not found on strip (visible slots: 1...\(slots.count))")
            }
            if requireOccupied && !hit.info.occupied {
                throw StudioError("slot_empty", "Audio FX slot \(idx) is empty")
            }
            return hit
        }
        if let plugin = p["plugin"]?.stringValue, !plugin.isEmpty {
            guard let hit = slots.first(where: { $0.info.occupied && $0.info.name.localizedCaseInsensitiveContains(plugin) }) else {
                throw StudioError("plugin_not_found", "No occupied Audio FX slot matching '\(plugin)'")
            }
            return hit
        }
        if !requireOccupied, let firstEmpty = slots.first(where: { !$0.info.occupied }) {
            return firstEmpty
        }
        throw StudioError("invalid_params", requireOccupied ? "Give 'slot' (1-based) or 'plugin' name" : "No empty Audio FX slot found; pass an explicit 'slot'")
    }

    @MainActor
    private func liveList(stripName: String) async throws -> Value {
        let session = try await LogicLiveUI.activateMainWindow()
        defer { session.restore(restoreApp: true) }
        let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
        let strip = try findMixerStrip(named: stripName, in: mixer)
        let slots = readAudioFXSlots(in: strip)
        return .object([
            "source": "live_mixer",
            "strip": .string(stripName),
            "slots": try Value(slots.map(\.info)),
        ])
    }

    @MainActor
    private func liveInsert(stripName: String, menuPath: [String], p: [String: Value]) async throws -> Value {
        let session = try await LogicLiveUI.activateMainWindow()
        defer { session.restore(restoreApp: true) }
        let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
        let strip = try findMixerStrip(named: stripName, in: mixer)
        let slots = readAudioFXSlots(in: strip)
        let target = try pickTargetSlot(p, in: slots, requireOccupied: false)

        let menu = try await openSlotMenu(target, axApp: session.axApp)
        let picked = try await LogicLiveUI.selectInOpenMenu(menu, path: menuPath)
        guard picked else {
            throw StudioError("menu_item_not_found", "Could not navigate Audio FX menu path \(menuPath.joined(separator: " ▸ "))")
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        let updated = readAudioFXSlots(in: strip)
        let slotAfter = updated.first { $0.info.slot == target.info.slot }?.info
        return .object([
            "status": "ok",
            "strip": .string(stripName),
            "slot": .int(target.info.slot),
            "menu_path": .array(menuPath.map(Value.string)),
            "slot_after": try slotAfter.map { try Value($0) } ?? .null,
        ])
    }

    @MainActor
    private func liveRemove(stripName: String, p: [String: Value]) async throws -> Value {
        let session = try await LogicLiveUI.activateMainWindow()
        defer { session.restore(restoreApp: true) }
        let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
        let strip = try findMixerStrip(named: stripName, in: mixer)
        let slots = readAudioFXSlots(in: strip)
        let target = try pickTargetSlot(p, in: slots, requireOccupied: true)

        let menu = try await openSlotMenu(target, axApp: session.axApp)
        let picked = try await LogicLiveUI.selectInOpenMenu(menu, path: ["No Plug-in"])
        guard picked else {
            throw StudioError("menu_item_not_found", "Could not find 'No Plug-in' in the Audio FX slot menu")
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        let updated = readAudioFXSlots(in: strip)
        let slotAfter = updated.first { $0.info.slot == target.info.slot }?.info
        return .object([
            "status": "ok",
            "strip": .string(stripName),
            "removed": .string(target.info.name),
            "slot": .int(target.info.slot),
            "slot_after": try slotAfter.map { try Value($0) } ?? .null,
        ])
    }

    @MainActor
    private func liveBypass(stripName: String, wantBypassed: Bool, p: [String: Value]) async throws -> Value {
        let session = try await LogicLiveUI.activateMainWindow()
        defer { session.restore(restoreApp: true) }
        let mixer = try await LogicLiveUI.findOrShowMixer(in: session)
        let strip = try findMixerStrip(named: stripName, in: mixer)
        let slots = readAudioFXSlots(in: strip)
        let target = try pickTargetSlot(p, in: slots, requireOccupied: true)

        if target.info.bypassed == wantBypassed {
            return .object([
                "status": "no_change",
                "strip": .string(stripName),
                "slot": try Value(target.info),
            ])
        }
        if let btn = target.bypassElement, let bf = LogicLiveUI.frame(btn) {
            try await LogicLiveUI.hidClick(at: CGPoint(x: bf.midX, y: bf.midY))
        } else {
            // Left edge of an Audio FX slot is Logic's power/bypass button.
            let powerPt = CGPoint(x: target.frame.minX + max(5, target.frame.width * 0.12), y: target.frame.midY)
            try await LogicLiveUI.hidClick(at: powerPt)
        }
        try await Task.sleep(nanoseconds: 180_000_000)
        let updated = readAudioFXSlots(in: strip)
        let slotAfter = updated.first { $0.info.slot == target.info.slot }?.info
        return .object([
            "status": "ok",
            "strip": .string(stripName),
            "requested_bypassed": .bool(wantBypassed),
            "slot_after": try slotAfter.map { try Value($0) } ?? .null,
        ])
    }

    private func dispatch(_ command: String, _ p: [String: Value]) async throws -> Value {
        switch command {
        case "resolve_menu":
            guard let plugin = p["plugin"]?.stringValue, !plugin.isEmpty else {
                throw StudioError("invalid_params", "Give 'plugin': plug-in name (e.g. 'Pro-Q 4', 'Channel EQ')")
            }
            let explicit = p["menu_path"]?.arrayValue?.compactMap(\.stringValue)
            let path = LogicLiveUI.resolvePluginMenuPath(
                plugin: plugin,
                category: p["category"]?.stringValue,
                manufacturer: p["manufacturer"]?.stringValue,
                format: p["format"]?.stringValue ?? "Stereo",
                explicitPath: explicit,
                table: table
            )
            return .object([
                "plugin": .string(plugin),
                "menu_path": .array(path.map(Value.string)),
            ])

        case "list":
            guard let stripName = p["strip"]?.stringValue, !stripName.isEmpty else {
                throw StudioError("invalid_params", "Give 'strip': channel strip name")
            }
            if let projectPath = p["project"]?.stringValue, !projectPath.isEmpty {
                let loc = try LogicProjectLocator.locate(projectPath, alternative: p["alternative"]?.intValue)
                let file = try ProjectDataFile(contentsOf: loc.projectData)
                guard let strip = file.strips.first(where: { $0.name.caseInsensitiveCompare(stripName) == .orderedSame }),
                      let container = strip.pluginContainer else {
                    throw StudioError("strip_not_found", "No strip named '\(stripName)' in \(loc.projectName)")
                }
                let chain = ProjectInspector.plugins(in: file, names: table)
                    .filter { $0.container == container }
                    .sorted { $0.slot < $1.slot }
                    .enumerated()
                    .map { idx, pl in SlotInfo(slot: idx + 1, name: pl.name, occupied: true, bypassed: nil) }
                return .object([
                    "source": "saved_project",
                    "strip": .string(strip.name),
                    "slots": try Value(chain),
                ])
            }
            return try await liveList(stripName: stripName)

        case "insert":
            guard let stripName = p["strip"]?.stringValue, !stripName.isEmpty,
                  let plugin = p["plugin"]?.stringValue, !plugin.isEmpty else {
                throw StudioError("invalid_params", "Give 'strip' and 'plugin' (optional: slot, category, manufacturer, format, menu_path)")
            }
            let explicit = p["menu_path"]?.arrayValue?.compactMap(\.stringValue)
            let menuPath = LogicLiveUI.resolvePluginMenuPath(
                plugin: plugin,
                category: p["category"]?.stringValue,
                manufacturer: p["manufacturer"]?.stringValue,
                format: p["format"]?.stringValue ?? "Stereo",
                explicitPath: explicit,
                table: table
            )
            return try await liveInsert(stripName: stripName, menuPath: menuPath, p: p)

        case "remove":
            guard let stripName = p["strip"]?.stringValue, !stripName.isEmpty else {
                throw StudioError("invalid_params", "Give 'strip' and 'slot' (1-based) or 'plugin'")
            }
            return try await liveRemove(stripName: stripName, p: p)

        case "bypass":
            guard let stripName = p["strip"]?.stringValue, !stripName.isEmpty,
                  let wantBypassed = p["bypassed"]?.boolValue else {
                throw StudioError("invalid_params", "Give 'strip', 'bypassed': Bool, and 'slot' or 'plugin'")
            }
            return try await liveBypass(stripName: stripName, wantBypassed: wantBypassed, p: p)

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Shared live-UI and Accessibility helpers for `SunnyRStudio` tools that drive Logic Pro 13.0.
///
/// Robustness rules (recorded from Logic 13.0 + Stage Manager testing on 2026-12-06):
/// - Under Stage Manager, an off-stage Logic window shrinks to a ~160x180 thumbnail. Always check
///   `isOffStageThumbnail` before trusting coordinates or screenshots, and activate Logic first.
/// - `AXPress` on disclosure triangles and `AXSelectedChildren` on track headers report success
///   while doing nothing in Logic 13; use HID clicks at the AX frame while Logic is frontmost,
///   then restore the cursor and previously frontmost app.
/// - NEVER send raw CGEvent keystrokes to rename a track or aux strip: if the inline editor is
///   not focused, letters fire Logic key commands (e.g. D, E, S). Always double-click the label,
///   verify `kAXFocusedUIElementAttribute` is an `AXTextField`, set `kAXValueAttribute` directly,
///   and confirm only while that editor is confirmed focused.
public enum LogicLiveUI {
    public static let bundleID = "com.apple.logic10"

    /// Minimum width/height (pt) for a real on-stage Logic main window.
    /// Stage Manager off-stage thumbnails are ~160x180 pt.
    public static let minOnStageWidth: CGFloat = 350
    public static let minOnStageHeight: CGFloat = 250

    public static func isOffStageThumbnail(_ frame: CGRect) -> Bool {
        frame.width < minOnStageWidth || frame.height < minOnStageHeight
    }

    public struct VisibleHeaderRow: Codable, Equatable, Sendable {
        public let number: Int
        public let name: String
        public let isStack: Bool
        public let expanded: Bool?
        public var hiddenDescendants: Int

        public init(number: Int, name: String, isStack: Bool, expanded: Bool?, hiddenDescendants: Int = 0) {
            self.number = number
            self.name = name
            self.isStack = isStack
            self.expanded = expanded
            self.hiddenDescendants = hiddenDescendants
        }
    }

    /// Parses Logic 13's Tracks-header `AXLayoutItem` description/title, e.g. `Track 5 “Bass”`,
    /// `Track 5 "Bass"`, or `Track 5 Bass`.
    public static func parseTrackHeaderLabel(_ raw: String) -> (number: Int, name: String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasPrefix("track ") else { return nil }
        let rest = s.dropFirst(6).trimmingCharacters(in: .whitespaces)
        var digits = ""
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx].isNumber {
            digits.append(rest[idx])
            idx = rest.index(after: idx)
        }
        guard let num = Int(digits), num > 0 else { return nil }
        var name = String(rest[idx...]).trimmingCharacters(in: .whitespaces)
        let quotePairs: [(Character, Character)] = [("\u{201C}", "\u{201D}"), ("\"", "\""), ("'", "'")]
        for (open, close) in quotePairs {
            if name.first == open && name.last == close && name.count >= 2 {
                name = String(name.dropFirst().dropLast())
                break
            }
        }
        return (num, name)
    }

    /// Computes how many rows are hidden beneath each visible row from Logic's track-number gaps.
    /// A collapsed stack at track N followed by visible track M hides `M - N - 1` descendants.
    public static func annotateHiddenCounts(_ rows: [VisibleHeaderRow]) -> [VisibleHeaderRow] {
        guard !rows.isEmpty else { return [] }
        var out = rows
        for i in 0..<(out.count - 1) {
            let gap = out[i + 1].number - out[i].number - 1
            if gap > 0 {
                out[i].hiddenDescendants = gap
            }
        }
        return out
    }

    /// Resolves a plug-in's menu path in Logic's Audio FX popup menu.
    /// - Explicit `menuPath` wins as-is.
    /// - Installed 3rd-party Audio Units resolve to `["Audio Units", manufacturer, pluginName, format?]`.
    /// - Logic built-ins resolve to `[category?, pluginName, format?]`.
    public static func resolvePluginMenuPath(
        plugin: String,
        category: String? = nil,
        manufacturer: String? = nil,
        format: String? = nil,
        explicitPath: [String]? = nil,
        table: PluginNameTable? = nil
    ) -> [String] {
        if let explicitPath, !explicitPath.isEmpty {
            return explicitPath
        }
        var path: [String] = []
        let q = plugin.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mfr = manufacturer, !mfr.isEmpty {
            path = ["Audio Units", mfr, q]
        } else if let table, let match = table.audioUnits.values.first(where: { au in
            if au.name.caseInsensitiveCompare(q) == .orderedSame { return true }
            if let m = au.manufacturer, "\(m): \(au.name)".caseInsensitiveCompare(q) == .orderedSame { return true }
            return false
        }) {
            if let mfr = match.manufacturer, !mfr.isEmpty, mfr.caseInsensitiveCompare("Apple") != .orderedSame {
                path = ["Audio Units", mfr, match.name]
            } else {
                if let category, !category.isEmpty { path.append(category) }
                path.append(match.name)
            }
        } else {
            if let category, !category.isEmpty { path.append(category) }
            path.append(q)
        }
        if let format, !format.isEmpty {
            path.append(format)
        }
        return path
    }

    // MARK: - Live AppKit / AX / HID primitives

    public struct LiveSession: @unchecked Sendable {
        public let app: NSRunningApplication
        public let axApp: AXUIElement
        public let mainWindow: AXUIElement
        public let windowFrame: CGRect
        public let previousApp: NSRunningApplication?
        public let savedCursor: CGPoint?

        @MainActor
        public func restore(restoreApp: Bool = true) {
            if let savedCursor {
                CGWarpMouseCursorPosition(savedCursor)
            }
            if restoreApp, let previousApp, previousApp.bundleIdentifier != LogicLiveUI.bundleID {
                previousApp.activate()
            }
        }
    }

    public static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    public static func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) ?? [] }
    public static func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) ?? "" }
    public static func subrole(_ e: AXUIElement) -> String { attr(e, kAXSubroleAttribute) ?? "" }
    public static func title(_ e: AXUIElement) -> String { attr(e, kAXTitleAttribute) ?? "" }
    public static func desc(_ e: AXUIElement) -> String { attr(e, kAXDescriptionAttribute) ?? "" }
    public static func stringValue(_ e: AXUIElement) -> String? { attr(e, kAXValueAttribute) }
    public static func intValue(_ e: AXUIElement) -> Int? {
        if let n: NSNumber = attr(e, kAXValueAttribute) { return n.intValue }
        return nil
    }

    public static func frame(_ e: AXUIElement) -> CGRect? {
        guard let pv: AXValue = attr(e, kAXPositionAttribute),
              let sv: AXValue = attr(e, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p)
        AXValueGetValue(sv, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// Breadth-first search of AX descendants up to `maxDepth`.
    public static func descendants(
        of root: AXUIElement,
        maxDepth: Int = 10,
        limit: Int = 2000,
        where predicate: (AXUIElement) -> Bool
    ) -> [AXUIElement] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var matches: [AXUIElement] = []
        var visited = 0
        while !queue.isEmpty && visited < limit {
            let (node, depth) = queue.removeFirst()
            visited += 1
            if depth > 0 && predicate(node) {
                matches.append(node)
            }
            if depth < maxDepth {
                for c in children(node) {
                    queue.append((c, depth + 1))
                }
            }
        }
        return matches
    }

    /// Activates Logic Pro and guarantees its main window is on-stage (not a Stage Manager thumbnail).
    @MainActor
    public static func activateMainWindow() async throws -> LiveSession {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            throw StudioError("logic_not_running", "Logic Pro is not running")
        }
        guard AXIsProcessTrusted() else {
            throw StudioError("accessibility_denied", "Grant Accessibility permission in System Settings ▸ Privacy & Security ▸ Accessibility")
        }
        guard !TrackColorLive.isScreenLocked else {
            throw StudioError("screen_locked", "The Mac's screen is locked; live UI control requires an unlocked screen")
        }

        let prev = NSWorkspace.shared.frontmostApplication
        let savedCursor = CGEvent(source: nil)?.location
        let axApp = AXUIElementCreateApplication(app.processIdentifier)

        app.activate()
        var bestWindow: (AXUIElement, CGRect)?
        for _ in 0..<20 {
            let windows: [AXUIElement] = attr(axApp, kAXWindowsAttribute) ?? []
            if let hit = windows.compactMap({ w -> (AXUIElement, CGRect)? in
                guard let f = frame(w) else { return nil }
                return (w, f)
            }).max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height }) {
                bestWindow = hit
                if !isOffStageThumbnail(hit.1) { break }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        guard let (win, winFrame) = bestWindow else {
            throw StudioError("window_not_found", "Logic Pro has no open project window")
        }
        if isOffStageThumbnail(winFrame) {
            throw StudioError(
                "stage_manager_thumbnail",
                "Logic Pro's window is still an off-stage Stage Manager thumbnail (\(Int(winFrame.width))x\(Int(winFrame.height)) pt). Bring Logic onto the active stage and retry."
            )
        }
        return LiveSession(
            app: app,
            axApp: axApp,
            mainWindow: win,
            windowFrame: winFrame,
            previousApp: prev,
            savedCursor: savedCursor
        )
    }

    /// Posts a left-button HID click (or double-click) at `point`.
    @MainActor
    public static func hidClick(at point: CGPoint, clicks: Int = 1) async throws {
        for clickIndex in 1...max(1, clicks) {
            if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                down.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: 35_000_000)
            if let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                up.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: 55_000_000)
        }
    }

    /// Presses a top-level Logic Pro menu bar item path, e.g. `["Track", "Other", "New Track With Duplicate Settings"]`.
    public static func pressMenu(_ axApp: AXUIElement, _ path: [String]) -> Bool {
        guard let bar: AXUIElement = attr(axApp, kAXMenuBarAttribute) else { return false }
        var node = bar
        for (i, name) in path.enumerated() {
            var items = children(node)
            if i > 0, let submenu = items.first {
                items = children(submenu)
            }
            guard let next = items.first(where: { title($0).caseInsensitiveCompare(name) == .orderedSame }) else {
                return false
            }
            node = next
        }
        return AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
    }

    /// Walks an already-open popup `AXMenu` along `path` and presses the final leaf item.
    @MainActor
    public static func selectInOpenMenu(_ rootMenu: AXUIElement, path: [String]) async throws -> Bool {
        guard !path.isEmpty else { return false }
        var currentMenu = rootMenu
        for (idx, step) in path.enumerated() {
            let items = children(currentMenu)
            guard let item = items.first(where: {
                let t = title($0)
                return t.caseInsensitiveCompare(step) == .orderedSame ||
                    t.localizedCaseInsensitiveContains(step)
            }) else {
                return false
            }
            if idx == path.count - 1 {
                if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                    return true
                }
                if let f = frame(item) {
                    try await hidClick(at: CGPoint(x: f.midX, y: f.midY))
                    return true
                }
                return false
            } else {
                if let f = frame(item) {
                    CGWarpMouseCursorPosition(CGPoint(x: f.midX, y: f.midY))
                    try await Task.sleep(nanoseconds: 180_000_000)
                }
                guard let submenu = children(item).first(where: { role($0) == kAXMenuRole }) else {
                    return false
                }
                currentMenu = submenu
            }
        }
        return false
    }

    /// Double-clicks a track/aux label to open Logic's inline `AXTextField`, sets `kAXValueAttribute`
    /// directly (NEVER typing raw keystrokes), and confirms only while that editor is verified focused.
    @MainActor
    public static func renameViaEditor(at labelPoint: CGPoint, newName: String, axApp: AXUIElement) async throws {
        try await hidClick(at: labelPoint, clicks: 2)
        var editor: AXUIElement?
        for _ in 0..<15 {
            if let focused: AXUIElement = attr(axApp, kAXFocusedUIElementAttribute),
               role(focused) == kAXTextFieldRole {
                editor = focused
                break
            }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        guard let field = editor else {
            throw StudioError(
                "editor_not_focused",
                "Inline rename editor did not open after double-clicking the label; aborted safely without sending keystrokes."
            )
        }
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, newName as CFTypeRef) == .success else {
            throw StudioError("rename_set_failed", "Could not set AXValue on the focused inline rename text field")
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        // Confirm via AXConfirm first; fall back to Return ONLY if `field` is still the focused AXTextField.
        if AXUIElementPerformAction(field, kAXConfirmAction as CFString) != .success {
            if let stillFocused: AXUIElement = attr(axApp, kAXFocusedUIElementAttribute),
               role(stillFocused) == kAXTextFieldRole {
                let returnKey: CGKeyCode = 36
                CGEvent(keyboardEventSource: nil, virtualKey: returnKey, keyDown: true)?.post(tap: .cghidEventTap)
                try await Task.sleep(nanoseconds: 30_000_000)
                CGEvent(keyboardEventSource: nil, virtualKey: returnKey, keyDown: false)?.post(tap: .cghidEventTap)
            }
        }
        try await Task.sleep(nanoseconds: 120_000_000)
    }

    /// Ensures Logic's Mixer area is visible (either docked inside the main window or in a separate Mixer window).
    @MainActor
    public static func findOrShowMixer(in session: LiveSession) async throws -> AXUIElement {
        func findMixer() -> AXUIElement? {
            let windows: [AXUIElement] = attr(session.axApp, kAXWindowsAttribute) ?? []
            for w in windows {
                if title(w).localizedCaseInsensitiveContains("Mixer"), let f = frame(w), !isOffStageThumbnail(f) {
                    return w
                }
            }
            return descendants(of: session.mainWindow, maxDepth: 6) { el in
                let d = desc(el).lowercased()
                let t = title(el).lowercased()
                return (role(el) == kAXGroupRole || role(el) == kAXScrollAreaRole) &&
                    (d.contains("mixer") || t.contains("mixer"))
            }.first
        }

        if let existing = findMixer() { return existing }
        _ = pressMenu(session.axApp, ["View", "Show Mixer"])
        for _ in 0..<15 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if let found = findMixer() { return found }
        }
        throw StudioError("mixer_not_visible", "Mixer is hidden and View ▸ Show Mixer did not reveal it. Open the Mixer (X) and retry.")
    }
}

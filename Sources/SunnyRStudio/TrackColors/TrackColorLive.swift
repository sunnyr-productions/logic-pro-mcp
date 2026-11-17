import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Sets a track color in the running Logic Pro by clicking a swatch in the Colors palette
/// (View ▸ Colors). The palette's swatches have no accessibility elements, so the click point
/// is computed from the palette window's frame. Applies to the tracks currently selected in Logic.
///
/// Needs: Accessibility permission for the server binary, the screen unlocked, and Logic's
/// palette on screen. It moves the mouse for one click and puts it back.
public enum TrackColorLive {
    public static let bundleID = "com.apple.logic10"

    /// Swatch grid insets inside the palette window, in points, measured on Logic 13.0
    /// (palette window ≈ 727 × 149 pt). Centers of the corner swatches.
    struct Geometry {
        static let leftInset = 56.0, rightInset = 28.1, topInset = 46.8, bottomInset = 20.6
        static let expectedSize = CGSize(width: 727.5, height: 149)
    }

    public static func swatchCenter(row: Int, column: Int, paletteFrame f: CGRect) -> CGPoint {
        let colPitch = (f.width - Geometry.leftInset - Geometry.rightInset) / Double(TrackColorPalette.columns - 1)
        let rowPitch = (f.height - Geometry.topInset - Geometry.bottomInset) / Double(TrackColorPalette.rows - 1)
        return CGPoint(x: f.minX + Geometry.leftInset + Double(column) * colPitch,
                       y: f.minY + Geometry.topInset + Double(row) * rowPitch)
    }

    static var logicApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    public static var isScreenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    // MARK: AX helpers

    static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) ?? [] }

    static func title(_ e: AXUIElement) -> String { attr(e, kAXTitleAttribute) ?? "" }

    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let pv: AXValue = attr(e, kAXPositionAttribute), let sv: AXValue = attr(e, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p)
        AXValueGetValue(sv, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    static func pressMenu(_ app: AXUIElement, _ path: [String]) -> Bool {
        guard let bar: AXUIElement = attr(app, kAXMenuBarAttribute) else { return false }
        var node = bar
        for (i, name) in path.enumerated() {
            var items = children(node)
            if i > 0, let menu = items.first { items = children(menu) }  // menu bar item -> AXMenu -> items
            guard let next = items.first(where: { title($0).caseInsensitiveCompare(name) == .orderedSame }) else { return false }
            node = next
        }
        return AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
    }

    /// The open project's document path, from the main window's AXDocument.
    public static func openProjectPaths() -> [String] {
        guard let app = logicApp else { return [] }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        let windows: [AXUIElement] = attr(ax, kAXWindowsAttribute) ?? []
        return windows.compactMap { w -> String? in
            guard let doc: String = attr(w, kAXDocumentAttribute) else { return nil }
            return URL(string: doc)?.path ?? doc
        }
    }

    /// Titles of Logic's windows (used to tell whether a project is open). nil = can't tell.
    public static func windowTitles() -> [String]? {
        guard let app = logicApp else { return [] }
        guard AXIsProcessTrusted() else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        let windows: [AXUIElement] = attr(ax, kAXWindowsAttribute) ?? []
        return windows.map(title)
    }

    /// Palette frame in global top-left points: an AX window titled "Color", else a Logic
    /// on-screen window whose size matches the palette.
    static func paletteFrame(_ ax: AXUIElement, pid: pid_t) -> CGRect? {
        let windows: [AXUIElement] = attr(ax, kAXWindowsAttribute) ?? []
        if let w = windows.first(where: { ["color", "colors"].contains(title($0).lowercased()) }), let f = frame(w) { return f }
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        for w in info where (w[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { continue }
            if abs(r.width - Geometry.expectedSize.width) < 80, abs(r.height - Geometry.expectedSize.height) < 40 { return r }
        }
        return nil
    }

    public struct Outcome: Sendable {
        public let clickedAt: CGPoint
        public let paletteFrame: CGRect
        public let openedPalette: Bool
    }

    /// Clicks the swatch for `id` for the currently selected track(s).
    @MainActor
    public static func apply(_ id: Int, closePalette: Bool = true) async throws -> Outcome {
        guard let (row, col) = TrackColorPalette.position(of: id) else { throw StudioError("invalid_color", "Color id must be 1...120") }
        guard let app = logicApp else { throw StudioError("logic_not_running", "Logic Pro is not running") }
        guard AXIsProcessTrusted() else {
            throw StudioError("accessibility_denied", "Grant Accessibility to SunnyRStudioMCP (System Settings ▸ Privacy & Security ▸ Accessibility)")
        }
        guard !isScreenLocked else { throw StudioError("screen_locked", "The Mac's screen is locked; live color changes need it unlocked. Use 'set' on a closed project instead.") }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        app.activate()
        try await Task.sleep(nanoseconds: 250_000_000)

        var opened = false
        var f = paletteFrame(ax, pid: app.processIdentifier)
        if f == nil {
            guard pressMenu(ax, ["View", "Colors"]) else { throw StudioError("menu_not_found", "Could not press View ▸ Colors") }
            opened = true
            for _ in 0..<20 where f == nil {
                try await Task.sleep(nanoseconds: 100_000_000)
                f = paletteFrame(ax, pid: app.processIdentifier)
            }
        }
        guard let frame = f else { throw StudioError("palette_not_found", "The Colors palette did not appear on screen") }

        let pt = swatchCenter(row: row, column: col, paletteFrame: frame)
        let saved = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        if let saved { CGWarpMouseCursorPosition(saved) }
        if closePalette && opened {
            try await Task.sleep(nanoseconds: 150_000_000)
            _ = pressMenu(ax, ["View", "Colors"])
        }
        return Outcome(clickedAt: pt, paletteFrame: frame, openedPalette: opened)
    }

    /// File ▸ Save in Logic (used to read back the result).
    @MainActor
    public static func save() -> Bool {
        guard let app = logicApp else { return false }
        return pressMenu(AXUIElementCreateApplication(app.processIdentifier), ["File", "Save"])
    }
}

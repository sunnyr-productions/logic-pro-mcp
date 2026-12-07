import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MCP

/// Command layer for the `logic_stacks` tool: live track-stack inspection, expand/collapse,
/// and creating new subtracks inside a stack (Logic Pro 13.0).
public actor TrackStackService {
    public static let commands = ["list", "expand", "collapse", "create_in_stack"]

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

    private struct LiveHeaderElement {
        let row: LogicLiveUI.VisibleHeaderRow
        let item: AXUIElement
        let frame: CGRect
        let disclosure: AXUIElement?
    }

    @MainActor
    private func readVisibleHeaders(in mainWindow: AXUIElement) -> [LiveHeaderElement] {
        let headerGroup = LogicLiveUI.descendants(of: mainWindow, maxDepth: 7) { el in
            LogicLiveUI.role(el) == kAXGroupRole &&
                LogicLiveUI.desc(el).caseInsensitiveCompare("Tracks header") == .orderedSame
        }.first

        let searchRoot = headerGroup ?? mainWindow
        let items = LogicLiveUI.descendants(of: searchRoot, maxDepth: 4) { el in
            let r = LogicLiveUI.role(el)
            return r == "AXLayoutItem" || r == kAXRowRole
        }

        var found: [LiveHeaderElement] = []
        for item in items {
            let label = LogicLiveUI.desc(item).isEmpty ? LogicLiveUI.title(item) : LogicLiveUI.desc(item)
            guard let parsed = LogicLiveUI.parseTrackHeaderLabel(label),
                  let f = LogicLiveUI.frame(item),
                  f.width > 10, f.height > 10 else { continue }
            let tri = LogicLiveUI.descendants(of: item, maxDepth: 3) {
                LogicLiveUI.role($0) == kAXDisclosureTriangleRole
            }.first
            let expanded: Bool? = tri.flatMap { LogicLiveUI.intValue($0).map { $0 != 0 } }
            let row = LogicLiveUI.VisibleHeaderRow(
                number: parsed.number,
                name: parsed.name,
                isStack: tri != nil,
                expanded: expanded
            )
            found.append(LiveHeaderElement(row: row, item: item, frame: f, disclosure: tri))
        }
        found.sort { $0.row.number < $1.row.number }
        let annotated = LogicLiveUI.annotateHiddenCounts(found.map(\.row))
        return zip(found, annotated).map {
            LiveHeaderElement(row: $1, item: $0.item, frame: $0.frame, disclosure: $0.disclosure)
        }
    }

    @MainActor
    private func resolveStack(_ p: [String: Value], in headers: [LiveHeaderElement]) throws -> LiveHeaderElement {
        let stacks = headers.filter { $0.row.isStack }
        if let num = p["stack"]?.intValue {
            guard let hit = stacks.first(where: { $0.row.number == num }) else {
                throw StudioError("stack_not_found", "No visible track stack at track number \(num)")
            }
            return hit
        }
        guard let name = p["stack"]?.stringValue, !name.isEmpty else {
            throw StudioError("invalid_params", "Give 'stack': stack name or track number")
        }
        guard let hit = stacks.first(where: { $0.row.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            let available = stacks.map(\.row.name).joined(separator: ", ")
            throw StudioError("stack_not_found", "No visible track stack named '\(name)' (visible stacks: \(available))")
        }
        return hit
    }

    @MainActor
    private func setExpanded(_ targetExpanded: Bool, stackParam: [String: Value], session: LogicLiveUI.LiveSession) async throws -> (LiveHeaderElement, Bool) {
        let headers = readVisibleHeaders(in: session.mainWindow)
        let stack = try resolveStack(stackParam, in: headers)
        guard let tri = stack.disclosure, let triFrame = LogicLiveUI.frame(tri) else {
            throw StudioError("triangle_not_found", "Track '\(stack.row.name)' has no disclosure triangle frame")
        }
        if stack.row.expanded == targetExpanded {
            return (stack, false)
        }
        try await LogicLiveUI.hidClick(at: CGPoint(x: triFrame.midX, y: triFrame.midY))
        for _ in 0..<15 {
            try await Task.sleep(nanoseconds: 80_000_000)
            let after = readVisibleHeaders(in: session.mainWindow)
            if let updated = after.first(where: { $0.row.number == stack.row.number }),
               updated.row.expanded == targetExpanded {
                return (updated, true)
            }
        }
        throw StudioError("toggle_unverified", "Clicked disclosure triangle for '\(stack.row.name)' but its expanded state did not flip to \(targetExpanded)")
    }

    @MainActor
    private func dispatch(_ command: String, _ p: [String: Value]) async throws -> Value {
        switch command {
        case "list":
            var out: [String: Value] = [:]
            if let projectPath = p["project"]?.stringValue, !projectPath.isEmpty {
                let loc = try LogicProjectLocator.locate(projectPath, alternative: p["alternative"]?.intValue)
                let file = try ProjectDataFile(contentsOf: loc.projectData)
                let tracks = ProjectTracks.read(file)
                out["saved_project"] = .string(loc.project.path)
                out["saved_stacks"] = try Value(ProjectTracks.stacks(tracks))
            }
            if p["offline_only"]?.boolValue == true {
                return .object(out)
            }
            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }
            let headers = readVisibleHeaders(in: session.mainWindow)
            out["window_frame"] = .object([
                "w": .double(session.windowFrame.width),
                "h": .double(session.windowFrame.height),
            ])
            out["visible_rows"] = try Value(headers.map(\.row))
            out["visible_stacks"] = try Value(headers.filter { $0.row.isStack }.map(\.row))
            return .object(out)

        case "expand", "collapse":
            let wantExpanded = (command == "expand")
            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }
            let (updated, changed) = try await setExpanded(wantExpanded, stackParam: p, session: session)
            return .object([
                "status": .string(changed ? "ok" : "already_\(wantExpanded ? "expanded" : "collapsed")"),
                "stack": try Value(updated.row),
            ])

        case "create_in_stack":
            guard p["stack"] != nil else {
                throw StudioError("invalid_params", "Give 'stack': stack name or track number")
            }
            let newName = p["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let templateSubtrack = p["template_subtrack"]?.stringValue
            let restoreCollapsed = p["restore_collapsed"]?.boolValue ?? false

            let session = try await LogicLiveUI.activateMainWindow()
            defer { session.restore(restoreApp: true) }

            // 1. Expand stack if currently collapsed, recording whether it was closed.
            let initialHeaders = readVisibleHeaders(in: session.mainWindow)
            let initialStack = try resolveStack(p, in: initialHeaders)
            let wasCollapsed = (initialStack.row.expanded == false)
            if wasCollapsed {
                _ = try await setExpanded(true, stackParam: p, session: session)
            }

            // 2. Find target subtrack inside the stack (the row immediately below stack, or matching template_subtrack).
            let expandedHeaders = readVisibleHeaders(in: session.mainWindow)
            guard let stackIdx = expandedHeaders.firstIndex(where: { $0.row.number == initialStack.row.number }),
                  stackIdx + 1 < expandedHeaders.count else {
                throw StudioError("stack_empty", "Expanded stack '\(initialStack.row.name)' has no visible subtrack to duplicate")
            }
            let subtrack: LiveHeaderElement
            if let wantSub = templateSubtrack, !wantSub.isEmpty {
                guard let hit = expandedHeaders[(stackIdx + 1)...].first(where: {
                    $0.row.name.caseInsensitiveCompare(wantSub) == .orderedSame
                }) else {
                    throw StudioError("subtrack_not_found", "No visible subtrack named '\(wantSub)' under '\(initialStack.row.name)'")
                }
                subtrack = hit
            } else {
                subtrack = expandedHeaders[stackIdx + 1]
            }

            // 3. Select the subtrack by HID click, then Track ▸ Other ▸ New Track With Duplicate Settings.
            let beforeCount = expandedHeaders.count
            try await LogicLiveUI.hidClick(at: CGPoint(x: subtrack.frame.minX + 60, y: subtrack.frame.midY))
            try await Task.sleep(nanoseconds: 120_000_000)

            let menuOK = LogicLiveUI.pressMenu(session.axApp, ["Track", "Other", "New Track With Duplicate Settings"])
            guard menuOK else {
                throw StudioError("menu_not_found", "Could not press Track ▸ Other ▸ New Track With Duplicate Settings")
            }

            var afterHeaders = expandedHeaders
            for _ in 0..<20 {
                try await Task.sleep(nanoseconds: 100_000_000)
                afterHeaders = readVisibleHeaders(in: session.mainWindow)
                if afterHeaders.count > beforeCount { break }
            }
            guard afterHeaders.count > beforeCount else {
                throw StudioError("create_unverified", "Duplicate Settings did not add a visible row under '\(initialStack.row.name)'")
            }

            let createdNumber = subtrack.row.number + 1
            var created = afterHeaders.first { $0.row.number == createdNumber } ?? afterHeaders[min(stackIdx + 2, afterHeaders.count - 1)]

            // 4. Optional safe rename via inline AXTextField AXValue (never raw keystrokes).
            if let newName, !newName.isEmpty {
                let labelPt = CGPoint(x: created.frame.minX + min(90, created.frame.width * 0.45), y: created.frame.midY)
                try await LogicLiveUI.renameViaEditor(at: labelPt, newName: newName, axApp: session.axApp)
                let renamedHeaders = readVisibleHeaders(in: session.mainWindow)
                if let refreshed = renamedHeaders.first(where: { $0.row.number == created.row.number }) {
                    created = refreshed
                }
            }

            if restoreCollapsed && wasCollapsed {
                _ = try await setExpanded(false, stackParam: p, session: session)
            }

            return .object([
                "status": "ok",
                "stack": .string(initialStack.row.name),
                "duplicated_from": .string(subtrack.row.name),
                "created_track": try Value(created.row),
                "note": "Created inside '\(initialStack.row.name)' via Duplicate Settings. Rename used AXValue directly (no raw keystrokes).",
            ])

        default:
            throw StudioError("unknown_command", "Unknown command '\(command)'. Commands: \(Self.commands.joined(separator: ", "))")
        }
    }
}

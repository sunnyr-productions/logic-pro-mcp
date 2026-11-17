import Foundation
import MCP
import Testing
@testable import SunnyRStudio

@Suite struct KeyShortcutTests {
    @Test func parsesAndFormats() throws {
        let a = try KeyShortcut.parse("⌥⌘R")
        #expect(a == KeyShortcut(flags: 0, modifier: 40, key: 114, charCode: 114))
        #expect(try KeyShortcut.parse("opt+cmd+r") == a)
        #expect(a.display == "⌥⌘R")
        #expect(try KeyShortcut.parse("space") == KeyShortcut(flags: 0, modifier: 0, key: 32, charCode: 32))
        #expect(try KeyShortcut.parse("keypad enter") == KeyShortcut(flags: 1, modifier: 0, key: 76, charCode: 0))
        #expect(try KeyShortcut.parse("shift+F5").display == "⇧F5")
        #expect(try KeyShortcut.parse("ctrl+up").display == "⌃↑")
        #expect(try KeyShortcut.parse("cmd++").charCode == 43)
        #expect(throws: StudioError.self) { try KeyShortcut.parse("hyper+r") }
        #expect(throws: StudioError.self) { try KeyShortcut.parse("cmd+banana") }
    }
}

@Suite(.serialized) struct KeyCommandServiceTests {
    static let catalog = KeyCommandCatalog(logicVersion: "test", commands: [
        535: .init(id: 535, name: "Play or Stop", group: "Global"),
        7: .init(id: 7, name: "Record", group: "Global"),
        900: .init(id: 900, name: "Solo Row", group: "Step Sequencer"),
        901: .init(id: 901, name: "Show Track", group: "Mixer"),
        902: .init(id: 902, name: "Open Key Commands…", group: "Global"),
    ])

    func make(running: Bool = false) throws -> (KeyCommandService, KeyCommandPrefs, URL) {
        let domain = "com.sunnyr.tests.keycommands-\(UUID().uuidString)"
        let prefs = KeyCommandPrefs(domain: domain)
        try prefs.write([535: try KeyShortcut.parse("space"), 7: try KeyShortcut.parse("r"), 900: try KeyShortcut.parse("shift+s")])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kc-\(UUID().uuidString)")
        let svc = KeyCommandService(prefs: prefs, backupDirectory: dir, logicRunning: { running }, loadCatalog: { _ in Self.catalog })
        return (svc, prefs, dir)
    }

    @Test func searchAndGet() async throws {
        let (svc, _, _) = try make()
        let (v, err) = await svc.handle("search", ["query": "record"])
        #expect(!err)
        #expect(v.objectValue?["commands"]?.arrayValue?.first?.objectValue?["shortcut"]?.stringValue == "R")
        let (w, _) = await svc.handle("search", ["shortcut": "space"])
        #expect(w.objectValue?["commands"]?.arrayValue?.first?.objectValue?["name"]?.stringValue == "Play or Stop")
        let (g, _) = await svc.handle("get", ["command": "open key commands..."])
        #expect(g.objectValue?["id"]?.intValue == 902)
    }

    @Test func assignDetectsConflictsAndReplaces() async throws {
        let (svc, prefs, dir) = try make()
        let (c, cErr) = await svc.handle("assign", ["command": "Open Key Commands…", "shortcut": "r"])
        #expect(cErr && c.objectValue?["code"]?.stringValue == "shortcut_in_use")
        let (ok, okErr) = await svc.handle("assign", ["command": 902, "shortcut": "r", "replace": true])
        #expect(!okErr, "\(ok)")
        let map = prefs.read()
        #expect(map[902]?.display == "R" && map[7] == nil)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(try #require(ok.objectValue?["backup_id"]?.stringValue)).path))
    }

    @Test func differentWindowsMayShareAShortcut() async throws {
        let (svc, prefs, _) = try make()
        let (v, err) = await svc.handle("assign", ["command": "Show Track", "shortcut": "shift+s"])
        #expect(!err, "\(v)")
        #expect(prefs.read()[900]?.display == "⇧S" && prefs.read()[901]?.display == "⇧S")
    }

    @Test func refusesWhileLogicRunsButAllowsDryRun() async throws {
        let (svc, prefs, _) = try make(running: true)
        let (v, err) = await svc.handle("unassign", ["command": "Record"])
        #expect(err && v.objectValue?["code"]?.stringValue == "logic_running")
        let (d, dErr) = await svc.handle("unassign", ["command": "Record", "dry_run": true])
        #expect(!dErr && d.objectValue?["status"]?.stringValue == "dry_run")
        #expect(prefs.read()[7] != nil)
    }

    @Test func backupRestoreRoundTrip() async throws {
        let (svc, prefs, _) = try make()
        let (u, _) = await svc.handle("unassign", ["command": "Record"])
        let backup = try #require(u.objectValue?["backup_id"]?.stringValue)
        #expect(prefs.read()[7] == nil)
        let (_, err) = await svc.handle("restore_backup", ["backup_id": .string(backup), "confirm": true])
        #expect(!err)
        #expect(prefs.read()[7]?.display == "R")
    }
}

/// Runs against the installed Logic; skipped when it is absent.
@Suite struct KeyCommandCatalogTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/Logic Pro.app")))
    func extractsKnownDefaults() throws {
        let c = try KeyCommandCatalog.extract(version: "test")
        #expect(c.commands.count > 1500)
        #expect(c.commands[535]?.name == "Play or Stop")
        #expect(c.commands[3]?.name == "Play")
        #expect(c.commands[735]?.name == "Show/Hide Mixer")
        #expect(c.commands[2666]?.name == "Double Tempo")
    }
}

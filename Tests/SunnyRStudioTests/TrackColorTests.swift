import Foundation
import MCP
import Testing
@testable import SunnyRStudio

/// Fixture: a Logic 13 project with tracks Audio 1-3 where Audio 2 was colored with the
/// palette's top-left swatch (id 97) and Audio 1/3 kept their defaults (16, 18).
private func fixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func makeProject(name: String = "Song") throws -> (root: URL, project: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tc-\(UUID().uuidString)")
    let alt = root.appendingPathComponent("\(name).logicx/Alternatives/000")
    try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
    try fixtureData().write(to: alt.appendingPathComponent("ProjectData"))
    return (root, root.appendingPathComponent("\(name).logicx"))
}

@Suite struct TrackColorPaletteTests {
    @Test func mappingMatchesMeasuredSwatches() {
        // (row, col) -> id observed in Logic 13.0.
        let measured = [(0, 0, 97), (0, 1, 98), (4, 23, 72), (3, 0, 25), (1, 5, 78), (2, 10, 11)]
        for (r, c, id) in measured {
            #expect(TrackColorPalette.id(row: r, column: c) == id)
            #expect(TrackColorPalette.position(of: id)! == (r, c))
        }
    }

    @Test func everyIdRoundTrips() {
        let all = TrackColorPalette.all
        #expect(all.count == 120)
        #expect(Set(all.map(\.id)) == Set(1...120))
        for e in all { #expect(TrackColorPalette.id(row: e.row, column: e.column) == e.id) }
    }

    @Test func resolvesSpecs() throws {
        #expect(try TrackColorPalette.resolve("97") == 97)
        #expect(try TrackColorPalette.resolve("0,0") == 97)
        #expect(try TrackColorPalette.resolve("red") == 1)  // medium shade = row 2
        #expect(try TrackColorPalette.resolve("deep violet") == 72)
        #expect(try TrackColorPalette.resolve("Bright Red") == 97)
        #expect(try TrackColorPalette.resolve("#3A3E6D") == 72)
        #expect(try TrackColorPalette.resolve("#3B3F6E") == 72)  // nearest, not exact
        #expect(throws: StudioError.self) { try TrackColorPalette.resolve("0") }
        #expect(throws: StudioError.self) { try TrackColorPalette.resolve("plaid") }
    }
}

@Suite struct ProjectDataFileTests {
    @Test func readsStripsAndColors() throws {
        let f = try ProjectDataFile(data: fixtureData())
        #expect(f.records.count > 400)
        let byName = Dictionary(uniqueKeysWithValues: f.strips.filter { $0.name.hasPrefix("Audio") }.map { ($0.name, $0.colorID) })
        #expect(byName == ["Audio 1": 16, "Audio 2": 97, "Audio 3": 18])
    }

    @Test func patchIsLengthPreservingAndReadable() throws {
        var f = try ProjectDataFile(data: fixtureData())
        let original = f.data
        let a3 = try #require(f.strips.first { $0.name == "Audio 3" })
        try f.setColor(120, objectIDs: [a3.objectID])
        #expect(f.data.count == original.count)
        let diff = zip(original, f.data).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(diff == [a3.colorOffset])
        let again = try ProjectDataFile(data: f.data)
        #expect(again.strips.first { $0.name == "Audio 3" }?.colorID == 120)
    }

    @Test func rejectsNonProjectData() {
        #expect(throws: StudioError.self) { try ProjectDataFile(data: Data(repeating: 7, count: 500)) }
    }
}

@Suite struct TrackColorServiceTests {
    func service(_ root: URL, titles: [String]? = []) -> TrackColorService {
        TrackColorService(backupDirectory: root.appendingPathComponent("backups"), logicWindowTitles: { titles })
    }

    @Test func readSetAndRestore() async throws {
        let (root, project) = try makeProject()
        let svc = service(root)
        let (read, readErr) = await svc.handle("read", ["project": .string(project.path), "query": "audio"])
        #expect(!readErr)
        #expect(read.objectValue?["strips"]?.arrayValue?.count == 3)

        let (dry, _) = await svc.handle("set", ["project": .string(project.path), "strips": ["Audio 1"], "color": "dark teal", "dry_run": true])
        #expect(dry.objectValue?["status"]?.stringValue == "dry_run")

        let (set, setErr) = await svc.handle("set", ["project": .string(project.path), "strips": ["Audio 1", "audio 3"], "color": "dark teal"])
        #expect(!setErr, "\(set)")
        let pd = project.appendingPathComponent("Alternatives/000/ProjectData")
        let colors = Dictionary(uniqueKeysWithValues: try ProjectDataFile(contentsOf: pd).strips.map { ($0.name, $0.colorID) })
        let teal = try TrackColorPalette.resolve("dark teal")
        #expect(colors["Audio 1"] == teal && colors["Audio 3"] == teal && colors["Audio 2"] == 97)

        let backup = try #require(set.objectValue?["backup_id"]?.stringValue)
        let (_, noConfirm) = await svc.handle("restore_backup", ["backup_id": .string(backup)])
        #expect(noConfirm)
        let (_, restoreErr) = await svc.handle("restore_backup", ["backup_id": .string(backup), "confirm": true])
        #expect(!restoreErr)
        #expect(try ProjectDataFile(contentsOf: pd).strips.first { $0.name == "Audio 1" }?.colorID == 16)
    }

    @Test func refusesWhenProjectIsOpenOrUnknown() async throws {
        let (root, project) = try makeProject(name: "Live Set")
        let params: [String: Value] = ["project": .string(project.path), "strips": ["Audio 2"], "color": 5]
        let (open, openErr) = await service(root, titles: ["Live Set.logicx - Untitled - Tracks"]).handle("set", params)
        #expect(openErr && open.objectValue?["code"]?.stringValue == "project_open")
        let (unknown, unknownErr) = await service(root, titles: nil).handle("set", params)
        #expect(unknownErr && unknown.objectValue?["code"]?.stringValue == "cannot_check_open")
        #expect(try ProjectDataFile(contentsOf: project.appendingPathComponent("Alternatives/000/ProjectData")).strips.first { $0.name == "Audio 2" }?.colorID == 97)
    }

    @Test func unknownStripErrors() async throws {
        let (root, project) = try makeProject()
        let (v, err) = await service(root).handle("set", ["project": .string(project.path), "strips": ["Vocals"], "color": 5])
        #expect(err && v.objectValue?["code"]?.stringValue == "strip_not_found")
    }

    @Test func swatchGeometryCornersMatchMeasurement() {
        let f = CGRect(x: 440.4, y: 66.4, width: 727.5, height: 149)
        let tl = TrackColorLive.swatchCenter(row: 0, column: 0, paletteFrame: f)
        let br = TrackColorLive.swatchCenter(row: 4, column: 23, paletteFrame: f)
        #expect(abs(tl.x - 496.4) < 1 && abs(tl.y - 113.2) < 1)
        #expect(abs(br.x - 1139.8) < 1 && abs(br.y - 194.9) < 1.5)
    }
}

@Suite struct ProjectInspectorTests {
    @Test func parsesAudioUnitAndBuiltinPayloads() {
        // name\0, then byte-reversed manufacturer/type/subtype, as Logic 13 writes them.
        var au = [UInt8](repeating: 0, count: 40) + Array("Decapitator".utf8) + [0]
        au += Array("yoTS".utf8) + Array("xfua".utf8) + Array(" CED".utf8) + [0, 0] + Array("<?xml aufx".utf8)
        let p = ProjectInspector.parsePlugin(au, container: 21, slot: 6, names: nil)
        #expect(p?.name == "Decapitator" && p?.component == "aufx:DEC :SToy" && p?.kind == "audio_unit")

        let builtin = [UInt8](repeating: 0, count: 12) + Array("#default.pst".utf8) + [0, 0] + Array("Linear EQ".utf8) + [0] + Array("GAMETSPP".utf8)
        let b = ProjectInspector.parsePlugin(builtin, container: 20, slot: 7, names: nil)
        #expect(b?.name == "Linear EQ" && b?.kind == "logic_builtin")

        #expect(ProjectInspector.parsePlugin(Array("bplist00 nothing here".utf8), container: 0, slot: 16, names: nil) == nil)
    }
}

@Suite struct ProjectTimelineTests {
    @Test func readsTempoFromFixture() throws {
        let url = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        let t = ProjectTimeline.read(try ProjectDataFile(contentsOf: url))
        #expect(t.tempo == [.init(tick: 0, bpm: 120)])
        #expect(t.markers.isEmpty)
    }

    @Test func decodesMarkerText() {
        var plain = [UInt8](repeating: 0, count: 50) + Array("Chorus }".utf8)
        plain[24] = 0x14
        #expect(ProjectTimeline.text(plain) == "Chorus")
        let rtf = [UInt8](repeating: 0, count: 26) + Array(#"{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0\fs24 \cf2 Pre Chorus}"#.utf8)
        #expect(ProjectTimeline.text(rtf) == "Pre Chorus")
    }
}

@Suite struct StripContainerTests {
    @Test func fixtureStripsPointAtTheirPluginContainers() throws {
        let url = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        let f = try ProjectDataFile(contentsOf: url)
        let c = Dictionary(uniqueKeysWithValues: f.strips.filter { $0.name.hasPrefix("Audio") }.map { ($0.name, $0.pluginContainer) })
        #expect(c == ["Audio 1": 0, "Audio 2": 1, "Audio 3": 2])
        let containers = Set(ProjectInspector.plugins(in: f, names: nil).map(\.container))
        #expect(containers.isSuperset(of: [0, 1, 2]))
    }
}

@Suite struct AutoColorTests {
    @Test func appliesRulesByName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ac-\(UUID().uuidString)")
        let alt = root.appendingPathComponent("Song.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        let url = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: url, to: alt.appendingPathComponent("ProjectData"))
        let svc = TrackColorService(backupDirectory: root.appendingPathComponent("b"), logicWindowTitles: { [] })
        let project = Value.string(root.appendingPathComponent("Song.logicx").path)
        let (v, err) = await svc.handle("auto_color", ["project": project, "rules": [["match": ["audio 3"], "color": "deep violet"]]])
        #expect(!err, "\(v)")
        let strips = try ProjectDataFile(contentsOf: alt.appendingPathComponent("ProjectData")).strips
        #expect(strips.first { $0.name == "Audio 3" }?.colorID == 72)
        #expect(strips.first { $0.name == "Audio 1" }?.colorID == 16)
    }
}

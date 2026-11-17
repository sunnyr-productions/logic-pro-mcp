import Foundation
import MCP
import Testing
@testable import SunnyRStudio

@Suite struct LibraryServiceTests {
    func make() throws -> (LibraryService, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Channel Strip Settings/Track"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Plug-In Settings/Channel EQ"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Plug-In Settings/Gone Synth"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Plug-In Settings/Empty"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Plug-In Settings/Channel EQ/phone.pst"))
        try Data("x".utf8).write(to: root.appendingPathComponent("Plug-In Settings/Gone Synth/pad.aupreset"))
        // A one-record .cst stream holding an AU plug-in that isn't installed.
        var payload = [UInt8](repeating: 0, count: 40) + Array("Ghost Comp".utf8) + [0]
        payload += Array("tsoG".utf8) + Array("xfua".utf8) + Array("pmoC".utf8) + [UInt8](repeating: 0, count: 20)
        var header = Array("UCuA".utf8) + [UInt8](repeating: 0, count: 32)
        header[18] = 6
        withUnsafeBytes(of: UInt64(payload.count).littleEndian) { for (i, b) in $0.enumerated() { header[28 + i] = b } }
        try Data(header + payload).write(to: root.appendingPathComponent("Channel Strip Settings/Track/Ghost.cst"))
        let names = PluginNameTable(audioUnits: [:], logicMapping: ["x": "Channel EQ"])
        return (LibraryService(root: root, backupDirectory: root.appendingPathComponent("_backups"), names: { names }), root)
    }

    @Test func listInspectAudit() async throws {
        let (svc, root) = try make()
        let (o, _) = await svc.handle("overview", [:])
        #expect(o.objectValue?["channel_strips"]?.intValue == 1 && o.objectValue?["plugin_presets"]?.intValue == 2)
        let cst = root.appendingPathComponent("Channel Strip Settings/Track/Ghost.cst").path
        let (i, iErr) = await svc.handle("inspect", ["path": .string(cst)])
        #expect(!iErr, "\(i)")
        #expect(i.objectValue?["missing_plugins"]?.arrayValue?.first?.stringValue == "Ghost Comp")
        let (a, _) = await svc.handle("audit", [:])
        let orphans = a.objectValue?["preset_folders_without_installed_plugin"]?.arrayValue?.compactMap { $0.objectValue?["folder"]?.stringValue }
        #expect(orphans == ["Gone Synth"])
        #expect(a.objectValue?["presets_with_missing_plugins"]?.arrayValue?.count == 1)
    }

    @Test func renameAndTrashStayInsideLibrary() async throws {
        let (svc, root) = try make()
        let pst = root.appendingPathComponent("Plug-In Settings/Channel EQ/phone.pst").path
        let (r, rErr) = await svc.handle("rename", ["path": .string(pst), "new_name": "Phone Speaker"])
        #expect(!rErr, "\(r)")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Plug-In Settings/Channel EQ/Phone Speaker.pst").path))
        let (o, oErr) = await svc.handle("trash", ["paths": ["/etc/hosts"], "dry_run": true])
        #expect(oErr && o.objectValue?["code"]?.stringValue == "outside_library")
        let (w, wErr) = await svc.handle("trash", ["paths": .array([.string(root.appendingPathComponent("Plug-In Settings").path)]), "confirm": true])
        #expect(wErr && w.objectValue?["code"]?.stringValue == "refused")
        let (b, _) = await svc.handle("backup", ["kinds": ["plugin_presets"]])
        #expect(b.objectValue?["status"]?.stringValue == "ok")
    }
}

@Suite struct ProjectHygieneTests {
    @Test func findsUnreferencedAndMissingAudio() throws {
        let fm = FileManager.default
        let pkg = fm.temporaryDirectory.appendingPathComponent("hy-\(UUID().uuidString)/Song.logicx")
        try fm.createDirectory(at: pkg.appendingPathComponent("Media/Audio Files"), withIntermediateDirectories: true)
        try fm.createDirectory(at: pkg.appendingPathComponent("Alternatives/000"), withIntermediateDirectories: true)
        try Data(count: 10).write(to: pkg.appendingPathComponent("Media/Audio Files/used.wav"))
        try Data(count: 10).write(to: pkg.appendingPathComponent("Media/Audio Files/stray.wav"))
        let meta: NSDictionary = ["AudioFiles": ["Audio Files/used.wav", "Audio Files/gone.wav"], "UnusedAudioFiles": []]
        meta.write(to: pkg.appendingPathComponent("Alternatives/000/MetaData.plist"), atomically: true)
        let r = ProjectHygiene.analyze(pkg)
        #expect(r.unreferenced.map(\.path) == ["Media/Audio Files/stray.wav"])
        #expect(r.missing == ["Media/Audio Files/gone.wav"])
        #expect(r.referenced.count == 2)
    }
}

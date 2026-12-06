import Foundation
import MCP
import Testing
@testable import SunnyRStudio

@Suite struct StudioProfileTests {
    @Test func leadVoxMatchesVocalsBeforeSynth() throws {
        let rules = try TrackColorService.rules(nil, profileURL: FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString).json"))
        let leadVox = rules.first { r in r.words.contains { "lead vox".contains($0) } }
        let leadSynth = rules.first { r in r.words.contains { "lead synth".contains($0) } }
        #expect(leadVox?.label == "vocals")
        #expect(leadVox?.color == (try TrackColorPalette.resolve("medium violet")))
        #expect(leadSynth?.label == "synth")
        #expect(leadSynth?.color == (try TrackColorPalette.resolve("medium teal")))
    }

    @Test func saveGetAndCheckProject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID().uuidString)")
        let profileURL = root.appendingPathComponent("studio-profile.json")
        let alt = root.appendingPathComponent("Song.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        let fixture = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: fixture, to: alt.appendingPathComponent("ProjectData"))

        let tc = TrackColorService(backupDirectory: root.appendingPathComponent("backups"), profileURL: profileURL, logicWindowTitles: { [] })
        let svc = StudioProfileService(profileURL: profileURL, names: { PluginNameTable(audioUnits: [:], logicMapping: [:]) }, trackColorService: tc)

        let (initial, err0) = await svc.handle("get", [:])
        #expect(!err0)
        #expect(initial.objectValue?["source"]?.stringValue == "builtin_default")

        // Customize profile with an "audio" color rule and save it to disk.
        var custom = StudioProfile.sunnyRDefault
        custom.colors.rules.insert(.init(label: "audio", match: ["audio 1"], color: "deep violet"), at: 0)
        let (saved, err1) = await svc.handle("save", ["profile": try Value(custom)])
        #expect(!err1, "\(saved)")
        #expect(FileManager.default.fileExists(atPath: profileURL.path))

        // TrackColorService auto_color with no explicit rules now uses the saved StudioProfile.
        let projectPath = Value.string(root.appendingPathComponent("Song.logicx").path)
        let (applied, err2) = await tc.handle("auto_color", ["project": projectPath])
        #expect(!err2, "\(applied)")
        let strips = try ProjectDataFile(contentsOf: alt.appendingPathComponent("ProjectData")).strips
        #expect(strips.first { $0.name == "Audio 1" }?.colorID == 72)

        let (checked, err3) = await svc.handle("check_project", ["project": projectPath, "mode": "song"])
        #expect(!err3, "\(checked)")
        #expect(checked.objectValue?["mode"]?.stringValue == "song")
        #expect(checked.objectValue?["export_pattern"]?.stringValue == "$Project_$TrackName")
    }
}

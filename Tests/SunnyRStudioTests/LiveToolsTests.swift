import CoreGraphics
import Foundation
import MCP
import Testing
@testable import SunnyRStudio

@Suite struct LiveToolsTests {
    @Test func detectsStageManagerOffStageThumbnails() {
        #expect(LogicLiveUI.isOffStageThumbnail(CGRect(x: 10, y: 120, width: 160, height: 180)))
        #expect(LogicLiveUI.isOffStageThumbnail(CGRect(x: 0, y: 0, width: 320, height: 200)))
        #expect(!LogicLiveUI.isOffStageThumbnail(CGRect(x: 0, y: 25, width: 1440, height: 875)))
    }

    @Test func parsesTrackHeaderLabelsAndHiddenStackGaps() {
        let p1 = LogicLiveUI.parseTrackHeaderLabel("Track 1 \u{201C}Foundation_Ln1\u{201D}")
        #expect(p1?.number == 1 && p1?.name == "Foundation_Ln1")
        let p2 = LogicLiveUI.parseTrackHeaderLabel("Track 26 \"Low_Ln2\"")
        #expect(p2?.number == 26 && p2?.name == "Low_Ln2")
        let p3 = LogicLiveUI.parseTrackHeaderLabel("Track 28 Body_Ln3")
        #expect(p3?.number == 28 && p3?.name == "Body_Ln3")
        #expect(LogicLiveUI.parseTrackHeaderLabel("Not a track") == nil)

        let rows = LogicLiveUI.annotateHiddenCounts([
            .init(number: 1, name: "Foundation_Ln1", isStack: true, expanded: false),
            .init(number: 26, name: "Low_Ln2", isStack: true, expanded: false),
            .init(number: 28, name: "Body_Ln3", isStack: true, expanded: true),
            .init(number: 29, name: "Keys", isStack: false, expanded: nil),
        ])
        #expect(rows[0].hiddenDescendants == 24)
        #expect(rows[1].hiddenDescendants == 1)
        #expect(rows[2].hiddenDescendants == 0)
        #expect(rows[3].hiddenDescendants == 0)
    }

    @Test func resolvesPluginMenuPathsForThirdPartyAndBuiltins() {
        let fabID = PluginID(stem: "61756d66-46513470-46616246")!
        let table = PluginNameTable(
            audioUnits: [fabID: PluginName(name: "Pro-Q 4", manufacturer: "FabFilter", source: "audio_unit_registry")],
            logicMapping: [:]
        )
        let thirdParty = LogicLiveUI.resolvePluginMenuPath(plugin: "Pro-Q 4", format: "Stereo", table: table)
        #expect(thirdParty == ["Audio Units", "FabFilter", "Pro-Q 4", "Stereo"])

        let builtin = LogicLiveUI.resolvePluginMenuPath(plugin: "Channel EQ", category: "EQ", format: "Stereo", table: table)
        #expect(builtin == ["EQ", "Channel EQ", "Stereo"])

        let explicit = LogicLiveUI.resolvePluginMenuPath(plugin: "Ignored", explicitPath: ["Dynamics", "Compressor", "Mono"], table: table)
        #expect(explicit == ["Dynamics", "Compressor", "Mono"])
    }

    @Test func stripPluginsResolveMenuAndOfflineList() async throws {
        let fabID = PluginID(stem: "61756d66-46513470-46616246")!
        let table = PluginNameTable(
            audioUnits: [fabID: PluginName(name: "Pro-Q 4", manufacturer: "FabFilter", source: "audio_unit_registry")],
            logicMapping: [:]
        )
        let svc = StripPluginService(names: { table })

        let (resolved, err) = await svc.handle("resolve_menu", ["plugin": "Pro-Q 4"])
        #expect(!err)
        let resolvedPath = resolved.objectValue?["menu_path"]?.arrayValue?.compactMap { $0.stringValue }
        #expect(resolvedPath == ["Audio Units", "FabFilter", "Pro-Q 4", "Stereo"])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sp-plug-\(UUID().uuidString)")
        let alt = root.appendingPathComponent("Song.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        let fixture = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: fixture, to: alt.appendingPathComponent("ProjectData"))

        let (listed, listErr) = await svc.handle("list", ["strip": .string("Audio 1"), "project": .string(root.appendingPathComponent("Song.logicx").path)])
        #expect(!listErr, "\(listed)")
        #expect(listed.objectValue?["source"]?.stringValue == "saved_project")
    }

    @Test func auxServiceOfflineListAndValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aux-\(UUID().uuidString)")
        let alt = root.appendingPathComponent("Song.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        let fixture = try #require(Bundle.module.url(forResource: "ColorExp-B", withExtension: "ProjectData", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: fixture, to: alt.appendingPathComponent("ProjectData"))

        let svc = AuxChannelService()
        let (listed, err) = await svc.handle("list", ["project": .string(root.appendingPathComponent("Song.logicx").path)])
        #expect(!err, "\(listed)")
        #expect(listed.objectValue?["source"]?.stringValue == "saved_project")

        let (_, badRename) = await svc.handle("rename", ["from": "Aux 1"])
        #expect(badRename)
    }
}

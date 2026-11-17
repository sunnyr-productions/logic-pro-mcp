import Foundation
import MCP
import Testing
@testable import SunnyRStudio

/// A throwaway Tags folder shaped like Logic 13's.
struct Fixture {
    let root: URL
    let backups: URL

    static let compressor = "61756678-636f6d70-46616246"   // aufx/comp/FabF
    static let eq = "61756678-70726f71-46616246"           // aufx/proq/FabF
    static let synth = "61756d75-73796e31-41636d65"        // aumu/syn1/Acme
    static let builtin = "0000008b-00000000-454d4147"      // EMAG 0139
    static let tagless = "61756678-74726173-41636d65"      // aufx/tras/Acme
    static let gone = "61756678-6f6c6431-42727778"         // aufx/old1/Brwx, not in the AU registry

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("srs-\(UUID().uuidString)")
        root = base.appendingPathComponent("Tags")
        backups = base.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("MusicApps.properties", ["sorting": ["Delay", "Dynamics", "EQ", "Favorites", "Mixing"], "OS13_scanned": "property"])
        try write("MusicApps.tagpool", ["": -2147483648, "Delay": 12, "Dynamics": 37, "EQ": 26, "Favorites": 0, "Mixing": 4])
        try write(Self.compressor + ".tagset", ["tags": ["Dynamics": "tag", "Mixing": "user"], "nickname": "*Pro-C"])
        try write(Self.eq + ".tagset", ["tags": ["EQ": "user", "Favorites": "user"]])
        try write(Self.synth + ".tagset", ["tags": ["": "default"]])
        try write(Self.builtin + ".tagset", ["favorite": "tag", "tags": ["": "default"]])
        try write(Self.tagless + ".tagset", ["hide": ""])
        try write(Self.gone + ".tagset", ["tags": ["Mixing": "user"], "nickname": "Old Bx"])
    }

    func write(_ name: String, _ dict: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: root.appendingPathComponent(name))
    }

    func read(_ name: String) throws -> [String: Any] {
        try PluginTagStore.readPlist(root.appendingPathComponent(name))
    }

    func tags(_ stem: String) throws -> [String: String] {
        (try read(stem + ".tagset")["tags"] as? [String: String]) ?? [:]
    }

    var names: PluginNameTable {
        func id(_ s: String) -> PluginID { PluginID(stem: s)! }
        return PluginNameTable(
            audioUnits: [
                id(Self.compressor): PluginName(name: "Pro-C 2", manufacturer: "FabFilter", source: "audio_unit_registry"),
                id(Self.eq): PluginName(name: "Pro-Q 4", manufacturer: "FabFilter", source: "audio_unit_registry"),
                id(Self.synth): PluginName(name: "SynthOne", manufacturer: "Acme", source: "audio_unit_registry"),
                id(Self.tagless): PluginName(name: "Transient", manufacturer: "Acme", source: "audio_unit_registry"),
            ],
            logicMapping: ["EMAG|0139|0000": "Channel EQ"]
        )
    }

    func service(logicRunning: Bool = false) -> PluginManagerService {
        let n = names
        return PluginManagerService(
            root: root, backups: TagBackups(directory: backups),
            logicRunning: { logicRunning }, names: { n }
        )
    }
}

@Suite struct PluginIDTests {
    @Test func parsesAudioUnitStem() throws {
        let id = try #require(PluginID(stem: "61756678-636f6d70-46616246.tagset"))
        #expect(id.typeCode == "aufx")
        #expect(id.manufacturerCode == "FabF")
        #expect(id.kind == .effect)
        #expect(id.stem == "61756678-636f6d70-46616246")
    }

    @Test func builtinUsesPaddedMappingKey() throws {
        let id = try #require(PluginID(stem: Fixture.builtin))
        #expect(id.kind == .logicBuiltIn)
        #expect(id.defaultMappingKeys.first == "EMAG|0139|0000")
    }

    @Test func appleAUMappingKeyIsManuSubtypeType() throws {
        // appl / AUDelay: "appl|1684368505|1635083896"
        let id = PluginID(first: 1635083896, second: 1684368505, manufacturer: 0x6170706c)
        #expect(id.defaultMappingKeys == ["appl|1684368505|1635083896"])
    }

    @Test func rejectsMalformedStems() {
        #expect(PluginID(stem: "nope") == nil)
        #expect(PluginID(stem: "6175667-636f6d70-46616246") == nil)
    }
}

@Suite struct PluginTagStoreTests {
    @Test func readsMembershipAndFlags() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        let comp = PluginID(stem: Fixture.compressor)!
        #expect(s.categories(of: comp) == ["Dynamics", "Mixing"])
        #expect(s.nickname(comp) == "*Pro-C")
        #expect(s.isFavorite(PluginID(stem: Fixture.eq)!))
        #expect(s.isFavorite(PluginID(stem: Fixture.builtin)!))
        #expect(s.isHidden(PluginID(stem: Fixture.tagless)!))
        #expect(s.categories(of: PluginID(stem: Fixture.synth)!).isEmpty)
        let counts = Dictionary(uniqueKeysWithValues: s.categoryRecords().map { ($0.name, $0.pluginCount) })
        #expect(counts["Dynamics"] == 1 && counts["Favorites"] == 2 && counts["Delay"] == 0)
    }

    @Test func createCategoryInsertsAlphabeticallyAndIntoPool() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.createCategory("Bus Glue")
        try s.createCategory("Tape", parent: "Mixing")
        try s.commit()
        let order = try f.read("MusicApps.properties")["sorting"] as? [String]
        #expect(order == ["Bus Glue", "Delay", "Dynamics", "EQ", "Favorites", "Mixing", "Mixing:Tape"])
        let pool = try f.read("MusicApps.tagpool")
        #expect(pool["Bus Glue"] as? Int == 0)
        #expect(pool["Mixing:Tape"] as? Int == 0)
        #expect(try f.read("MusicApps.properties")["OS13_scanned"] as? String == "property")
    }

    @Test func createRejectsDuplicatesAndColons() throws {
        let s = try PluginTagStore(root: try Fixture().root)
        #expect(throws: StudioError.self) { try s.createCategory("eq".uppercased()) }
        #expect(throws: StudioError.self) { try s.createCategory("A:B") }
        #expect(throws: StudioError.self) { try s.createCategory("   ") }
        #expect(throws: StudioError.self) { try s.createCategory("X", parent: "Nope") }
    }

    @Test func assignAddDropsUncategorizedMarkerAndPreservesKeys() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.assign([PluginID(stem: Fixture.synth)!], categories: ["Mixing"], mode: .add)
        try s.assign([PluginID(stem: Fixture.builtin)!], categories: ["EQ"], mode: .add)
        try s.commit()
        #expect(try f.tags(Fixture.synth) == ["Mixing": "user"])
        let builtin = try f.read(Fixture.builtin + ".tagset")
        #expect(builtin["favorite"] as? String == "tag")
        #expect(builtin["tags"] as? [String: String] == ["EQ": "user"])
    }

    @Test func assignRemoveTombstonesFactoryTags() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.assign([PluginID(stem: Fixture.compressor)!], categories: ["Dynamics"], mode: .remove)
        try s.commit()
        #expect(try f.tags(Fixture.compressor) == ["Dynamics": "", "Mixing": "user"])
        #expect(try PluginTagStore(root: f.root).categories(of: PluginID(stem: Fixture.compressor)!) == ["Mixing"])
    }

    @Test func assignReplaceKeepsFavorites() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.assign([PluginID(stem: Fixture.eq)!], categories: ["Mixing"], mode: .replace)
        try s.commit()
        #expect(try f.tags(Fixture.eq) == ["EQ": "", "Favorites": "user", "Mixing": "user"])
    }

    @Test func assignRefusesUnknownCategoryAndFavorites() throws {
        let s = try PluginTagStore(root: try Fixture().root)
        let id = PluginID(stem: Fixture.eq)!
        #expect(throws: StudioError.self) { try s.assign([id], categories: ["Nope"], mode: .add) }
        #expect(throws: StudioError.self) { try s.assign([id], categories: ["Favorites"], mode: .add) }
    }

    @Test func renameMovesMembersAndSubcategories() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.createCategory("Tape", parent: "Mixing")
        try s.commit()
        let s2 = try PluginTagStore(root: f.root)
        try s2.renameCategory(from: "Mixing", to: "Mix Bus")
        try s2.commit()
        let order = try f.read("MusicApps.properties")["sorting"] as? [String]
        #expect(order == ["Delay", "Dynamics", "EQ", "Favorites", "Mix Bus", "Mix Bus:Tape"])
        let pool = try f.read("MusicApps.tagpool")
        #expect(pool["Mix Bus"] as? Int == 4 && pool["Mixing"] == nil)
        #expect(try f.tags(Fixture.compressor) == ["Dynamics": "tag", "Mixing": "", "Mix Bus": "user"])
    }

    @Test func renameIntoExistingNeedsMerge() throws {
        let s = try PluginTagStore(root: try Fixture().root)
        #expect(throws: StudioError.self) { try s.renameCategory(from: "Mixing", to: "EQ") }
        try s.renameCategory(from: "Mixing", to: "EQ", merge: true)
        #expect(s.categoryOrder == ["Delay", "Dynamics", "EQ", "Favorites"])
    }

    @Test func deleteRemovesFromSidebarAndPlugins() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.deleteCategory("Dynamics")
        #expect(throws: StudioError.self) { try s.deleteCategory("Favorites") }
        try s.commit()
        #expect((try f.read("MusicApps.properties")["sorting"] as? [String])?.contains("Dynamics") == false)
        #expect(try f.tags(Fixture.compressor)["Dynamics"] == "")
    }

    @Test func moveAndReorder() throws {
        let s = try PluginTagStore(root: try Fixture().root)
        try s.moveCategory("Mixing", before: "Delay")
        #expect(s.categoryOrder.first == "Mixing")
        try s.moveCategory("Mixing", after: "EQ")
        #expect(s.categoryOrder == ["Delay", "Dynamics", "EQ", "Mixing", "Favorites"])
        try s.reorderCategories(["Favorites", "EQ"])
        #expect(s.categoryOrder == ["Favorites", "EQ", "Delay", "Dynamics", "Mixing"])
    }

    @Test func favoritesForAUsAndBuiltins() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.setFavorite([PluginID(stem: Fixture.builtin)!, PluginID(stem: Fixture.eq)!], false)
        try s.setFavorite([PluginID(stem: Fixture.synth)!], true)
        try s.commit()
        #expect(try f.read(Fixture.builtin + ".tagset")["favorite"] as? String == "")
        #expect(try f.tags(Fixture.eq)["Favorites"] == "")
        #expect(try f.tags(Fixture.synth) == ["Favorites": "user"])
    }

    @Test func hiddenFlagAndNickname() throws {
        let f = try Fixture()
        let s = try PluginTagStore(root: f.root)
        try s.setFlag("hide", [PluginID(stem: Fixture.tagless)!], false)
        try s.setFlag("hide", [PluginID(stem: Fixture.synth)!], true)
        try s.setNickname(PluginID(stem: Fixture.compressor)!, nil)
        try s.commit()
        #expect(try f.read(Fixture.tagless + ".tagset")["hide"] == nil)
        #expect(try f.read(Fixture.synth + ".tagset")["hide"] as? String == "")
        #expect(try f.read(Fixture.compressor + ".tagset")["nickname"] == nil)
    }

    @Test func noCommitMeansNoWrites() throws {
        let f = try Fixture()
        let before = try Data(contentsOf: f.root.appendingPathComponent(Fixture.compressor + ".tagset"))
        let s = try PluginTagStore(root: f.root)
        try s.assign([PluginID(stem: Fixture.compressor)!], categories: ["EQ"], mode: .add)
        #expect(s.hasChanges)
        #expect(try Data(contentsOf: f.root.appendingPathComponent(Fixture.compressor + ".tagset")) == before)
    }
}

@Suite struct PluginManagerServiceTests {
    func call(_ svc: PluginManagerService, _ cmd: String, _ p: [String: Value] = [:]) async -> (Value, Bool) {
        await svc.handle(cmd, p)
    }

    @Test func writesRefusedWhileLogicRuns() async throws {
        let f = try Fixture()
        let svc = f.service(logicRunning: true)
        let (v, err) = await call(svc, "create_category", ["name": "Bus"])
        #expect(err)
        #expect(v.objectValue?["code"]?.stringValue == "logic_running")
        let (dry, dryErr) = await call(svc, "create_category", ["name": "Bus", "dry_run": true])
        #expect(!dryErr)
        #expect(dry.objectValue?["status"]?.stringValue == "dry_run")
        #expect(!(try PluginTagStore(root: f.root).categoryExists("Bus")))
    }

    @Test func applyTakesBackupAndRestoreWorks() async throws {
        let f = try Fixture()
        let svc = f.service()
        let (v, err) = await call(svc, "assign", ["plugins": ["Pro-Q 4"], "categories": ["Mixing"]])
        #expect(!err)
        #expect(v.objectValue?["status"]?.stringValue == "applied")
        let backupID = try #require(v.objectValue?["backup_id"]?.stringValue)
        #expect(try f.tags(Fixture.eq)["Mixing"] == "user")

        let (refused, rErr) = await call(svc, "restore_backup", ["backup_id": .string(backupID)])
        #expect(rErr && refused.objectValue?["code"]?.stringValue == "confirmation_required")
        let (_, restoreErr) = await call(svc, "restore_backup", ["backup_id": .string(backupID), "confirm": true])
        #expect(!restoreErr)
        #expect(try f.tags(Fixture.eq)["Mixing"] == nil)
    }

    @Test func resolvesNamesManufacturerPrefixAndNicknames() async throws {
        let f = try Fixture()
        let svc = f.service()
        for ref in ["pro-c 2", "FabFilter: Pro-C 2", "*Pro-C", Fixture.compressor] {
            let (v, err) = await call(svc, "get_plugin", ["plugin": .string(ref)])
            #expect(!err, "ref \(ref)")
            #expect(v.objectValue?["id"]?.stringValue == Fixture.compressor)
        }
        let (amb, ambErr) = await call(svc, "get_plugin", ["plugin": "Pro"])
        #expect(ambErr && amb.objectValue?["code"]?.stringValue == "plugin_ambiguous")
        let (b, _) = await call(svc, "get_plugin", ["plugin": "Channel EQ"])
        #expect(b.objectValue?["kind"]?.stringValue == "logic_builtin")
    }

    @Test func matchSelectsByManufacturer() async throws {
        let f = try Fixture()
        let svc = f.service()
        let (v, err) = await call(svc, "assign", ["match": ["manufacturer": "fabfilter"], "categories": ["Mixing"], "dry_run": true])
        #expect(!err)
        #expect(v.objectValue?["plugins_affected"]?.intValue == 1) // Pro-C already in Mixing
        let (list, _) = await call(svc, "list_plugins", ["uncategorized": true])
        #expect(list.objectValue?["total"]?.intValue == 3)
    }

    @Test func uninstalledAudioUnitsAreLabelledAndFilterable() async throws {
        let f = try Fixture()
        let svc = f.service()
        let (gone, _) = await call(svc, "list_plugins", ["installed": false])
        let plugins = gone.objectValue?["plugins"]?.arrayValue ?? []
        #expect(plugins.count == 1)
        #expect(plugins.first?.objectValue?["name_source"]?.stringValue == "not_installed")
        #expect(plugins.first?.objectValue?["manufacturer"]?.stringValue == "Brwx")
        let (byNick, err) = await call(svc, "get_plugin", ["plugin": "Old Bx"])
        #expect(!err && byNick.objectValue?["id"]?.stringValue == Fixture.gone)
    }

    @Test func deleteNeedsConfirm() async throws {
        let f = try Fixture()
        let svc = f.service()
        let (v, err) = await call(svc, "delete_category", ["name": "Mixing"])
        #expect(err && v.objectValue?["code"]?.stringValue == "confirmation_required")
        let (_, ok) = await call(svc, "delete_category", ["name": "Mixing", "confirm": true])
        #expect(!ok)
    }

    @Test func noChangeIsReported() async throws {
        let f = try Fixture()
        let (v, _) = await call(f.service(), "assign", ["plugins": ["Pro-C 2"], "categories": ["Mixing"]])
        #expect(v.objectValue?["status"]?.stringValue == "no_change")
    }
}

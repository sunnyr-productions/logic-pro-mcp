import Foundation
import MCP
import Testing
@testable import SunnyRStudio

/// Fixture: Audio 1 volume drawn in Logic 13 as 0 dB @1, -6.0 dB @9.17, -23.1 dB @13.2;
/// Audio 3 at 0 dB @1 and @7.15.
@Suite struct AutomationTests {
    func fixture() throws -> URL {
        try #require(Bundle.module.url(forResource: "ColorExp-Automation", withExtension: "ProjectData", subdirectory: "Fixtures"))
    }

    @Test func dbConversionMatchesLogicLabels() {
        #expect(ProjectAutomation.valueToDb(90) == 0)
        #expect(ProjectAutomation.valueToDb(63.78) == -6.0)
        #expect(ProjectAutomation.valueToDb(23.809) == -23.1)
        #expect(abs(ProjectAutomation.dbToValue(-12) - 63.73) > 10)  // sanity: -12 dB is well below -6
        #expect(abs(ProjectAutomation.dbToValue(6) - 127) < 0.2)
    }

    @Test func readsDrawnAutomation() throws {
        let lanes = ProjectAutomation.read(try ProjectDataFile(contentsOf: fixture()))
        let a1 = try #require(lanes.first { $0.strip == "Audio 1" && $0.parameter == 7 })
        #expect(a1.points.map(\.db) == [0, -6.0, -23.1])
        #expect(a1.points.map(\.bar) == [1, 9.167, 13.208])
        let a3 = try #require(lanes.first { $0.strip == "Audio 3" })
        #expect(a3.points.count == 2)
        #expect(!lanes.contains { $0.strip == "Audio 2" })
    }

    @Test func writeRoundTripsAndKeepsFileConsistent() throws {
        var f = try ProjectDataFile(contentsOf: fixture())
        let a2 = try #require(f.strips.first { $0.name == "Audio 2" })
        try ProjectAutomation.write(&f, objectID: a2.objectID, parameter: 7,
                                    points: [(0, 90), (15360, ProjectAutomation.dbToValue(-12)), (30720, 90)])
        let b = [UInt8](f.data)
        let total = (0..<8).reduce(0) { $0 | Int(b[16 + $1]) << (8 * $1) }
        #expect(total == b.count - 24)
        let again = try ProjectDataFile(data: f.data)
        let lane = try #require(ProjectAutomation.read(again).first { $0.strip == "Audio 2" })
        #expect(lane.points.map(\.db) == [0, -12, 0])
        #expect(lane.points.map(\.bar) == [1, 5, 9])
        // Audio 1 untouched.
        #expect(ProjectAutomation.read(again).first { $0.strip == "Audio 1" }?.points.count == 3)
    }

    @Test func serviceRefusesOpenProjectAndWritesWhenClosed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("au-\(UUID().uuidString)")
        let alt = root.appendingPathComponent("Mix.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture(), to: alt.appendingPathComponent("ProjectData"))
        let project = Value.string(root.appendingPathComponent("Mix.logicx").path)
        let params: [String: Value] = ["project": project, "strip": "Audio 3", "points": [["bar": 1, "db": -3], ["bar": 3.5, "db": -10]]]
        let (o, oErr) = await AutomationService(backupDirectory: root.appendingPathComponent("b"), logicWindowTitles: { ["Mix.logicx - Tracks"] })
            .handle("write_volume", params)
        #expect(oErr && o.objectValue?["code"]?.stringValue == "project_open")
        let svc = AutomationService(backupDirectory: root.appendingPathComponent("b"), logicWindowTitles: { [] })
        let (w, wErr) = await svc.handle("write_volume", params)
        #expect(!wErr, "\(w)")
        let (r, _) = await svc.handle("read", ["project": project, "strip": "Audio 3"])
        let pts = r.objectValue?["lanes"]?.arrayValue?.first?.objectValue?["points"]?.arrayValue
        #expect(pts?.compactMap { $0.objectValue?["db"].flatMap { $0.doubleValue ?? $0.intValue.map(Double.init) } } == [-3, -10])
    }
}

import Foundation
import MCP
import Testing
@testable import SunnyRStudio

/// ColorExp-Automation has two markers made in Logic 13 (RTF names); ColorExp-B has an empty marker track
/// and no text records at all.
@Suite struct MarkerTests {
    func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "ProjectData", subdirectory: "Fixtures"))
    }

    func fileLengthConsistent(_ f: ProjectDataFile) -> Bool {
        let b = [UInt8](f.data)
        return (0..<8).reduce(0) { $0 | Int(b[16 + $1]) << (8 * $1) } == b.count - 24
    }

    @Test func findsTheMarkerSequence() throws {
        for name in ["ColorExp-Automation", "ColorExp-B"] {
            let f = try ProjectDataFile(contentsOf: fixture(name))
            #expect(ProjectMarkers.sequenceRecord(f) != nil)
        }
    }

    @Test func addsNamedMarkersToAnEmptyProject() throws {
        var f = try ProjectDataFile(contentsOf: fixture("ColorExp-B"))
        let before = f.records.count
        let bars = Array(stride(from: 1, through: 57, by: 4))
        let placed = try ProjectMarkers.write(&f, markers: bars.map { ((($0 - 1) * 3840), "Bar \($0)") })
        #expect(placed.count == 15)
        #expect(placed.allSatisfy { $0.action == "added" })
        #expect(Set(placed.map(\.textID)).count == 15)
        #expect(f.records.count == before + 15)
        #expect(fileLengthConsistent(f))
        let again = try ProjectDataFile(data: f.data)
        let read = ProjectTimeline.read(again).markers
        #expect(read.map(\.name) == bars.map { "Bar \($0)" })
        #expect(read.map(\.bar) == bars.map { Double($0) })
        // New text records sit together, before the undo stack.
        let tags = again.records.map(\.tag)
        let firstText = try #require(tags.firstIndex(of: "TxSq"))
        #expect(tags[firstText..<firstText + 15].allSatisfy { $0 == "TxSq" })
        #expect(tags.firstIndex(of: "UStk").map { $0 > firstText } ?? true)
    }

    @Test func addKeepsExistingAndRenamesAtTheSameBar() throws {
        var f = try ProjectDataFile(contentsOf: fixture("ColorExp-Automation"))
        let old = ProjectTimeline.read(f).markers
        #expect(old.count == 2)
        let first = old[0]
        let placed = try ProjectMarkers.write(&f, markers: [(first.tick, "Intro"), (first.tick + 3840 * 40, "Late")])
        #expect(placed.map(\.action) == ["renamed", "added"])
        let now = ProjectTimeline.read(try ProjectDataFile(data: f.data)).markers
        #expect(now.count == 3)
        #expect(now.first { $0.tick == first.tick }?.name == "Intro")
        #expect(now.contains { $0.name == old[1].name && $0.tick == old[1].tick })
        // New text ids continue after the highest existing one (8 → 12).
        #expect(placed[1].textID == 12)
    }

    @Test func replaceReusesTextRecords() throws {
        var f = try ProjectDataFile(contentsOf: fixture("ColorExp-Automation"))
        let before = f.records.count
        try ProjectMarkers.write(&f, markers: [(0, "A"), (3840, "B"), (7680, "C")], mode: .replace)
        #expect(f.records.count == before + 1)  // two reused, one new
        let now = ProjectTimeline.read(try ProjectDataFile(data: f.data)).markers
        #expect(now.map(\.name) == ["A", "B", "C"])
    }

    @Test func deleteAndClear() throws {
        var f = try ProjectDataFile(contentsOf: fixture("ColorExp-B"))
        try ProjectMarkers.write(&f, markers: [(0, "One"), (3840, "Two")])
        #expect(try ProjectMarkers.delete(&f, ticks: [3840]) == 1)
        #expect(ProjectTimeline.read(f).markers.map(\.name) == ["One"])
        #expect(try ProjectMarkers.delete(&f, ticks: nil) == 1)
        #expect(ProjectTimeline.read(f).markers.isEmpty)
        #expect(fileLengthConsistent(f))
    }

    @Test func rejectsBadInput() throws {
        var f = try ProjectDataFile(contentsOf: fixture("ColorExp-B"))
        #expect(throws: StudioError.self) { try ProjectMarkers.write(&f, markers: [(-1, "x")]) }
        #expect(throws: StudioError.self) { try ProjectMarkers.write(&f, markers: [(0, "")]) }
        #expect(throws: StudioError.self) { try ProjectMarkers.write(&f, markers: [(0, "a"), (0, "b")]) }
    }

    @Test func plainTextPayloadLayout() {
        let p = ProjectMarkers.textPayload("Intro")
        #expect(p.count == 104)
        #expect(p[0] == 104 && p[16] == 0x62 && p[20] == 104 && p[24] == 0x14)
        #expect(Array(p[98...]) == Array("Intro".utf8) + [0])
        #expect(ProjectTimeline.text(p) == "Intro")
    }

    @Test func everyCommandNamesByPattern() {
        #expect(MarkerService.name("Bar {bar}", bar: 57, n: 15) == "Bar 57")
        #expect(MarkerService.name("{n}: bar {bar}", bar: 9, n: 3) == "3: bar 9")
    }

    @Test func serviceWritesWithBackupAndRefusesOpenProjects() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("markers-\(UUID().uuidString)")
        let proj = tmp.appendingPathComponent("Song.logicx/Alternatives/000")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture("ColorExp-B"), to: proj.appendingPathComponent("ProjectData"))
        defer { try? FileManager.default.removeItem(at: tmp) }
        let path = tmp.appendingPathComponent("Song.logicx").path

        let open = MarkerService(guardian: ProjectWriteGuard(backupDirectory: tmp.appendingPathComponent("b"), logicWindowTitles: { ["Song.logicx - Tracks"] }))
        let (_, refused) = await open.handle("every", ["project": .string(path), "to": 9])
        #expect(refused)

        let svc = MarkerService(guardian: ProjectWriteGuard(backupDirectory: tmp.appendingPathComponent("b"), logicWindowTitles: { [] }))
        let (v, err) = await svc.handle("every", ["project": .string(path), "from": 1, "to": 57, "step": 4])
        #expect(!err)
        #expect(v.objectValue?["backup_id"]?.stringValue != nil)
        let (r, _) = await svc.handle("read", ["project": .string(path)])
        let names = r.objectValue?["markers"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue }
        #expect(names?.first == "Bar 1" && names?.last == "Bar 57" && names?.count == 15)
    }
}

/// RhythmGame4LaneStart (Logic 13, 2026-12-06) after logic_markers every 1...57: four summing stacks, a Drum
/// Machine Designer stack inside Foundation_Ln1, REF and Stereo Out at the top level.
@Suite struct ProjectTracksTests {
    func file() throws -> ProjectDataFile {
        try ProjectDataFile(contentsOf: try #require(Bundle.module.url(forResource: "RhythmGame4Lane-Markers", withExtension: "ProjectData", subdirectory: "Fixtures")))
    }

    @Test func readsStackNesting() throws {
        let rows = ProjectTracks.read(try file())
        #expect(rows.count == 36)
        #expect(rows.filter { $0.level == 0 }.map(\.name) == ["Foundation_Ln1", "Low_Ln2", "Body_Ln3", "Lead_Ln4", "REF", "Stereo Out"])
        let stacks = ProjectTracks.stacks(rows)
        #expect(stacks.map(\.name) == ["Foundation_Ln1", "Electronic Pop", "Low_Ln2", "Body_Ln3", "Lead_Ln4"])
        #expect(stacks.first { $0.name == "Body_Ln3" }?.subtracks == ["Keys", "Synth", "Guitar"])
        #expect(stacks.first { $0.name == "Low_Ln2" }?.subtracks == ["Bass"])
        #expect(stacks.first { $0.name == "Lead_Ln4" }?.subtracks == ["Vocals"])
        #expect(stacks.first { $0.name == "Foundation_Ln1" }?.subtracks == ["Electronic Pop"])
        #expect(stacks.first { $0.name == "Electronic Pop" }?.subtracks.count == 24)
        #expect(rows.first { $0.name == "REF" }?.parent == nil)
    }

    @Test func templateMarkersReadBack() throws {
        let m = ProjectTimeline.read(try file()).markers
        #expect(m.count == 15 && m.first?.name == "Bar 1" && m.last?.bar == 57)
    }
}

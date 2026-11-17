import Foundation
import MCP
import Testing
@testable import SunnyRStudio

@Suite struct SettingsServiceTests {
    func make(running: Bool = false) -> (SettingsService, String) {
        let domain = "com.sunnyr.tests.settings-\(UUID().uuidString)"
        CFPreferencesSetAppValue("MetronomeVolume" as CFString, 100 as CFNumber, domain as CFString)
        CFPreferencesSetAppValue("LowLatencyMode" as CFString, false as CFBoolean, domain as CFString)
        CFPreferencesSetAppValue("NSWindow Frame Bounce" as CFString, "1 2 3 4" as CFString, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("set-\(UUID().uuidString)")
        return (SettingsService(domain: domain, directory: dir, logicRunning: { running }), domain)
    }

    @Test func searchHidesProtectedKeys() async {
        let (svc, _) = make()
        let (v, _) = await svc.handle("search", [:])
        let keys = v.objectValue?["settings"]?.arrayValue?.compactMap { $0.objectValue?["key"]?.stringValue }
        #expect(keys == ["LowLatencyMode", "MetronomeVolume"])
    }

    @Test func setChecksTypeAndLogicAndDiffsWork() async {
        let (svc, domain) = make()
        let (bad, badErr) = await svc.handle("set", ["key": "MetronomeVolume", "value": true])
        #expect(badErr && bad.objectValue?["code"]?.stringValue == "type_mismatch")
        let (snap, _) = await svc.handle("snapshot", [:])
        let id = snap.objectValue?["snapshot_id"]?.stringValue ?? ""
        let (ok, okErr) = await svc.handle("set", ["key": "MetronomeVolume", "value": 64])
        #expect(!okErr, "\(ok)")
        #expect((CFPreferencesCopyAppValue("MetronomeVolume" as CFString, domain as CFString) as? Int) == 64)
        let (d, _) = await svc.handle("diff", ["snapshot_id": .string(id)])
        #expect(d.objectValue?["changed"]?.arrayValue?.count == 1)
        let (p, pErr) = await svc.handle("set", ["key": "NSWindow Frame Bounce", "value": "x"])
        #expect(pErr && p.objectValue?["code"]?.stringValue == "protected")
    }

    @Test func refusesWhileLogicRuns() async {
        let (svc, _) = make(running: true)
        let (v, err) = await svc.handle("set", ["key": "LowLatencyMode", "value": true])
        #expect(err && v.objectValue?["code"]?.stringValue == "logic_running")
    }
}

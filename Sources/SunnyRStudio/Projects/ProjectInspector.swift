import Foundation

/// Read-only facts about a saved Logic project: metadata, channel strips, plug-in instances.
///
/// Plug-ins are `AuCU` records in ProjectData (Logic 13). Header +14 (u16) = an internal
/// container number shared by a channel strip's plug-ins, +18 (u16) = slot (6… = insert slots;
/// 16/17 hold channel-strip/Smart Control archives). Third-party/Apple AUs carry their name
/// followed by byte-reversed manufacturer/type/subtype 4CCs; Logic built-ins carry their name
/// followed by `GAME`. Containers are not yet linked to named strips (needs a differential test).
public enum ProjectInspector {
    public struct Plugin: Codable, Sendable, Equatable {
        public let container: Int
        public let slot: Int
        public let name: String
        public let kind: String  // audio_unit | logic_builtin
        public let component: String?  // "aufx:DEC :SToy"
        public let manufacturer: String?
        public let preset: String?
        public let installed: Bool?
        public let installedName: String?

        enum CodingKeys: String, CodingKey {
            case container, slot, name, kind, component, manufacturer, preset, installed
            case installedName = "installed_name"
        }
    }

    static let auTypes: Set<String> = ["aufx", "aumf", "aumu", "aumi", "aumx", "augn", "aufc", "auol", "aupn"]

    static func printableRuns(_ b: ArraySlice<UInt8>, min: Int = 3) -> [(start: Int, text: String)] {
        var out: [(Int, String)] = []
        var start = -1
        for i in b.indices {
            let c = b[i]
            if c >= 0x20 && c < 0x7F {
                if start < 0 { start = i }
            } else {
                if start >= 0 && i - start >= min { out.append((start, String(decoding: b[start..<i], as: UTF8.self))) }
                start = -1
            }
        }
        if start >= 0 && b.endIndex - start >= min { out.append((start, String(decoding: b[start..<b.endIndex], as: UTF8.self))) }
        return out
    }

    static func fourCC(_ b: [UInt8], _ o: Int) -> String? {
        guard o >= 0, o + 4 <= b.count else { return nil }
        let r = b[o..<o + 4].reversed()
        guard r.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(decoding: Array(r), as: UTF8.self)
    }

    static func u32le(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }

    /// Parses one AuCU payload; nil when it is not a plug-in (archives, empty slots).
    static func parsePlugin(_ pl: [UInt8], container: Int, slot: Int, names: PluginNameTable?) -> Plugin? {
        var head = Array(pl.prefix(1024))
        // Stop before embedded state archives so their text can't be mistaken for 4CCs.
        for marker in [Array("<?xml".utf8), Array("bplist".utf8)] {
            if let cut = (0...max(0, head.count - marker.count)).first(where: { Array(head[$0..<$0 + marker.count]) == marker }) {
                head = Array(head.prefix(cut))
            }
        }
        let runs = printableRuns(head[...])
        let preset = runs.first { $0.text.hasSuffix(".aupreset") || ($0.text.hasSuffix(".pst") && !$0.text.hasPrefix("#")) }?.text
        // Audio Unit: <name>\0 ... manu(rev) type(rev) sub(rev)
        var i = 4
        while i + 8 <= head.count {
            if let t = fourCC(head, i), auTypes.contains(t), let manu = fourCC(head, i - 4), let sub = fourCC(head, i + 4) {
                let nameRun = runs.last { $0.start + $0.text.count <= i - 4 && !$0.text.hasSuffix(".aupreset") }
                let name = nameRun?.text.trimmingCharacters(in: .whitespaces) ?? "\(manu) \(sub)"
                var installed: Bool?
                var installedName: String?
                var manufacturer: String?
                if let names {
                    let id = PluginID(first: u32le(head, i), second: u32le(head, i + 4), manufacturer: u32le(head, i - 4))
                    let n = names.name(for: id)
                    installed = n.source == "audio_unit_registry" || n.source == "logic_default_mapping"
                    installedName = installed == true ? n.name : nil
                    manufacturer = n.manufacturer
                }
                // Logic truncates stored names (~11 chars); prefer the installed plug-in's full name.
                return Plugin(container: container, slot: slot, name: installedName ?? name, kind: "audio_unit", component: "\(t):\(sub):\(manu)",
                              manufacturer: manufacturer ?? manu, preset: preset, installed: installed, installedName: installedName)
            }
            i += 1
        }
        // Logic built-in: <name> ... "GAME"
        if let g = runs.firstIndex(where: { $0.text.hasPrefix("GAME") }) {
            let name = runs[..<g].last { !$0.text.hasPrefix("#") && !$0.text.hasSuffix(".pst") }?.text ?? "Logic plug-in"
            return Plugin(container: container, slot: slot, name: name, kind: "logic_builtin", component: nil,
                          manufacturer: "Logic Pro", preset: preset, installed: true, installedName: nil)
        }
        return nil
    }

    public static func plugins(in file: ProjectDataFile, names: PluginNameTable?) -> [Plugin] {
        let b = [UInt8](file.data)
        return file.records.compactMap { r in
            guard r.tag == "AuCU", r.payloadLength > 60 else { return nil }
            let container = Int(b[r.offset + 14]) | Int(b[r.offset + 15]) << 8
            let slot = Int(b[r.offset + 18]) | Int(b[r.offset + 19]) << 8
            guard slot < 16 else { return nil }
            return parsePlugin(Array(b[r.payloadOffset..<r.payloadOffset + r.payloadLength]), container: container, slot: slot, names: names)
        }
    }

    public static func metadata(_ loc: LogicProjectLocator.Located) -> [String: Any] {
        var out: [String: Any] = [:]
        let alt = loc.projectData.deletingLastPathComponent()
        if let meta = NSDictionary(contentsOf: alt.appendingPathComponent("MetaData.plist")) as? [String: Any] {
            for (k, v) in meta where !(v is [Any]) || k == "UnusedAudioFiles" { out[k] = v }
            if let files = meta["AudioFiles"] as? [Any] { out["AudioFileCount"] = files.count }
        }
        if let info = NSDictionary(contentsOf: loc.project.appendingPathComponent("Resources/ProjectInformation.plist")) as? [String: Any] {
            out["LastSavedFrom"] = info["LastSavedFrom"]
            if let v = info["VariantNames"] as? [String: String] { out["AlternativeNames"] = v }
        }
        return out
    }
}

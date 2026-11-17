import AVFoundation
import AudioToolbox
import Foundation

public struct PluginName: Sendable, Equatable {
    public let name: String
    public let manufacturer: String?
    /// Where the name came from: `audio_unit_registry`, `logic_default_mapping`, or `unresolved`.
    public let source: String

    public init(name: String, manufacturer: String?, source: String) {
        self.name = name
        self.manufacturer = manufacturer
        self.source = source
    }
}

/// Resolves `.tagset` identities to human names.
///
/// - Audio Units: the system AU registry (`AVAudioUnitComponentManager`), which covers
///   third-party plug-ins Logic itself has no names for.
/// - Logic built-ins and Apple AUs: Logic's own `DefaultPluginMapping.plist`.
public struct PluginNameTable: Sendable {
    private let audioUnits: [PluginID: PluginName]
    private let logicMapping: [String: String]

    public init(audioUnits: [PluginID: PluginName], logicMapping: [String: String]) {
        self.audioUnits = audioUnits
        self.logicMapping = logicMapping
    }

    public static let logicMappingPath =
        "Contents/Frameworks/MAContentTagging.framework/Versions/A/Resources/DefaultPluginMapping.plist"

    /// Builds the table from this Mac's AU registry and the installed Logic bundle.
    public static func system(logicAppPath: String = "/Applications/Logic Pro.app") -> PluginNameTable {
        var aus: [PluginID: PluginName] = [:]
        let all = AVAudioUnitComponentManager.shared().components(matching: AudioComponentDescription())
        for c in all {
            let d = c.audioComponentDescription
            let id = PluginID(first: d.componentType, second: d.componentSubType, manufacturer: d.componentManufacturer)
            aus[id] = PluginName(name: c.name, manufacturer: c.manufacturerName, source: "audio_unit_registry")
        }
        var mapping: [String: String] = [:]
        let url = URL(fileURLWithPath: logicAppPath).appendingPathComponent(logicMappingPath)
        if let data = try? Data(contentsOf: url),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] {
            mapping = plist
        }
        return PluginNameTable(audioUnits: aus, logicMapping: mapping)
    }

    /// Every display name known on this Mac: registered Audio Units plus Logic's built-ins.
    public var allNames: Set<String> {
        Set(audioUnits.values.map(\.name)).union(logicMapping.values)
    }

    public func name(for id: PluginID, nickname: String? = nil) -> PluginName {
        if let au = audioUnits[id] { return au }
        for key in id.defaultMappingKeys {
            if let n = logicMapping[key] {
                let manu = id.manufacturerCode == "appl" ? "Apple" : (id.isAudioUnit ? nil : "Logic Pro")
                return PluginName(name: n, manufacturer: manu, source: "logic_default_mapping")
            }
        }
        if let nickname, !nickname.isEmpty, !id.isAudioUnit {
            return PluginName(name: nickname, manufacturer: nil, source: "nickname")
        }
        let label = [id.typeCode, id.manufacturerCode].compactMap { $0 }.joined(separator: "/")
        if id.isAudioUnit {
            // Logic scanned it once, but the AU is no longer registered on this Mac.
            return PluginName(name: "Not installed (\(label) \(id.stem))", manufacturer: id.manufacturerCode, source: "not_installed")
        }
        return PluginName(name: "Unknown (\(label) \(id.stem))", manufacturer: nil, source: "unresolved")
    }
}

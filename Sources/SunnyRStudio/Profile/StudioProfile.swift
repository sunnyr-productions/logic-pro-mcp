import Foundation

/// User-wide Sunny*R studio conventions applied across `logic-studio` tools.
public struct StudioProfile: Codable, Equatable, Sendable {
    public struct ProjectDefaults: Codable, Equatable, Sendable {
        public var sampleRate: Int
        public var gameTemplateSampleRate: Int
        public var timeSignature: String

        public init(sampleRate: Int = 48_000, gameTemplateSampleRate: Int = 44_100, timeSignature: String = "4/4") {
            self.sampleRate = sampleRate
            self.gameTemplateSampleRate = gameTemplateSampleRate
            self.timeSignature = timeSignature
        }
    }

    public struct NamingRules: Codable, Equatable, Sendable {
        public var sources: String
        public var buses: String
        public var duplicates: String
        public var exportPattern: String

        public init(
            sources: String = "TitleCase",
            buses: String = "UPPERCASE",
            duplicates: String = "TitleCase <n> or TitleCase <Role> (e.g. Guitar 2, Guitar DI)",
            exportPattern: String = "$Project_$TrackName"
        ) {
            self.sources = sources
            self.buses = buses
            self.duplicates = duplicates
            self.exportPattern = exportPattern
        }
    }

    public struct ColorRule: Codable, Equatable, Sendable {
        public var label: String
        public var match: [String]
        public var color: String

        public init(label: String, match: [String], color: String) {
            self.label = label
            self.match = match
            self.color = color
        }
    }

    public struct ColorPreferences: Codable, Equatable, Sendable {
        public var scheme: String
        public var rules: [ColorRule]

        public init(scheme: String = "instrument_family", rules: [ColorRule] = StudioProfile.defaultColorRules) {
            self.scheme = scheme
            self.rules = rules
        }
    }

    public struct ChainPreferences: Codable, Equatable, Sendable {
        public var standardTail: [String]
        public var unmappedSourcesUseStandardTail: Bool
        public var bySource: [String: [String]]
        public var buses: [String: [String]]
        public var monitoring: [String]

        public init(
            standardTail: [String],
            unmappedSourcesUseStandardTail: Bool = true,
            bySource: [String: [String]],
            buses: [String: [String]],
            monitoring: [String]
        ) {
            self.standardTail = standardTail
            self.unmappedSourcesUseStandardTail = unmappedSourcesUseStandardTail
            self.bySource = bySource
            self.buses = buses
            self.monitoring = monitoring
        }
    }

    public struct RoutingPreferences: Codable, Equatable, Sendable {
        public var voxPath: [String]
        public var voxSends: [String]
        public var instrumentPath: [String]
        public var masterPath: [String]
        public var gameStemStacks: [String]

        public init(
            voxPath: [String],
            voxSends: [String],
            instrumentPath: [String],
            masterPath: [String],
            gameStemStacks: [String]
        ) {
            self.voxPath = voxPath
            self.voxSends = voxSends
            self.instrumentPath = instrumentPath
            self.masterPath = masterPath
            self.gameStemStacks = gameStemStacks
        }
    }

    public struct TemplateMap: Codable, Equatable, Sendable {
        public var song: String
        public var mastering: String
        public var game: String
        public var monitoring: String

        public init(song: String, mastering: String, game: String, monitoring: String) {
            self.song = song
            self.mastering = mastering
            self.game = game
            self.monitoring = monitoring
        }
    }

    public var version: Int
    public var project: ProjectDefaults
    public var naming: NamingRules
    public var colors: ColorPreferences
    public var chains: ChainPreferences
    public var routing: RoutingPreferences
    public var templates: TemplateMap
    public var keyCommands: [String: String]

    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SunnyRStudio/studio-profile.json")

    /// Vocals precede synth so "Lead Vox" resolves to vocals (violet) while "Lead Synth" / "Lead" resolves to synth (teal).
    public static let defaultColorRules: [ColorRule] = [
        ColorRule(
            label: "vocals",
            match: ["vox", "vocal", "voice", "lead vox", "bgv", "harmony", "adlib", "choir"],
            color: "medium violet"
        ),
        ColorRule(
            label: "drums",
            match: ["kick", "snare", "hat", "tom", "drum", "perc", "clap", "cymbal", "overhead", "oh ", "room", "808", "dmd", "beat", "shaker", "tambourine", "conga", "bongo", "stomp", "foundation"],
            color: "medium red"
        ),
        ColorRule(
            label: "bass",
            match: ["bass", "sub", "low_ln"],
            color: "medium orange"
        ),
        ColorRule(
            label: "guitar",
            match: ["guitar", "gtr", "strat", "acoustic"],
            color: "medium gold"
        ),
        ColorRule(
            label: "keys",
            match: ["piano", "keys", "rhodes", "wurli", "organ", "clav", "electra", "body_ln"],
            color: "medium olive"
        ),
        ColorRule(
            label: "synth",
            match: ["synth", "pad", "lead", "arp", "prophet", "juno", "moog", "es2", "fm "],
            color: "medium teal"
        ),
        ColorRule(
            label: "fx & returns",
            match: ["verb", "reverb", "dly", "delay", "plate", "fx", "crush"],
            color: "dark cobalt"
        ),
        ColorRule(
            label: "buses",
            match: ["bus", "pre", "post", "mid", "sides", "out", "rear", "ll nyc", "aux"],
            color: "dark azure"
        ),
    ]

    public static let sunnyRDefault = StudioProfile(
        version: 1,
        project: ProjectDefaults(sampleRate: 48_000, gameTemplateSampleRate: 44_100, timeSignature: "4/4"),
        naming: NamingRules(),
        colors: ColorPreferences(scheme: "instrument_family", rules: defaultColorRules),
        chains: ChainPreferences(
            standardTail: ["Ghz Loudness 3", "Model N Channel", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
            unmappedSourcesUseStandardTail: true,
            bySource: [
                "vox": ["Denoiser Classic", "Vocal Rider (m)", "Ghz Loudness 3", "Model N Channel", "Melodyne", "Pro-G", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
                "guitar": ["Denoiser Classic", "Ghz Loudness 3", "Morgan Amps Suite", "Model N Channel", "Pro-G", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
                "bass": ["Denoiser Classic", "Ghz Loudness 3", "Bass Amp", "Model N Channel", "Pro-G", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
                "rhodes": ["UADx Electra 88 Vintage Keys", "Ghz Loudness 3", "Model N Channel", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
                "prophet": ["Model 80 Five Voice Synthesizer", "Ghz Loudness 3", "Model N Channel", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
                "drums": ["BFD3", "Ghz Loudness 3", "Model N Channel", "Pro-Q 4", "Saturn 2", "Pro-C 3"],
            ],
            buses: [
                "VERB": ["Pro-R 2"],
                "PLATE": ["SuperPlate"],
                "DLY": ["Tape Delay"],
                "CRUSH": ["Decapitator", "Vulf Compressor"],
                "REAR": ["Kotelnikov", "API 2500"],
                "LL NYC": ["Distressor", "Vulf Compressor", "Channel EQ"],
                "INST BUS": ["Mello-Fi"],
                "VOX PRE": ["Manley Voxbox"],
                "PREOUT": ["Oxford Inflator"],
                "POSTOUT": ["Ampex ATR-102", "Pro-L 2"],
                "MID": ["Midside Matrix"],
                "SIDES": ["Midside Matrix"],
            ],
            monitoring: ["Gain", "Monitoring3", "FreqAnalyst", "SPAN", "Loudness", "CanOpener"]
        ),
        routing: RoutingPreferences(
            voxPath: ["VOX PRE", "VOX POST", "PREOUT", "POSTOUT"],
            voxSends: ["VERB", "DLY"],
            instrumentPath: ["INST BUS", "PREOUT", "POSTOUT"],
            masterPath: ["PREOUT", "POSTOUT", "Stereo Out"],
            gameStemStacks: ["Foundation_Ln1", "Low_Ln2", "Body_Ln3", "Lead_Ln4"]
        ),
        templates: TemplateMap(
            song: "BasicSetUp26",
            mastering: "MasteringWorkflow Template 103 Single Parallel and AB",
            game: "RhythmGame4LaneStart",
            monitoring: "MonitoringTemplate"
        ),
        keyCommands: [:]
    )

    public static func loadOrDefault(from url: URL = StudioProfile.defaultURL) -> (profile: StudioProfile, fromDisk: Bool) {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(StudioProfile.self, from: data) {
            return (decoded, true)
        }
        return (.sunnyRDefault, false)
    }

    public func save(to url: URL = StudioProfile.defaultURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
